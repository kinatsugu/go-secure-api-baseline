// Package server はデモ用の小さなメモAPIを提供する。
// 外部ライブラリを使わず、標準ライブラリだけで書いている。
// 依存が少ないほど、脆弱性が入りこむ入口も少なくなるため。
package server

import (
	"encoding/json"
	"errors"
	"log/slog"
	"net/http"
	"strconv"
	"strings"
	"sync"
	"time"
	"unicode/utf8"
)

// maxBodyBytes はリクエストボディの上限。巨大なボディでメモリを使い切らせる攻撃を防ぐ。
const maxBodyBytes = 1 << 10 // 1 KiB

// maxTextRunes はメモ本文の最大文字数。
const maxTextRunes = 200

// Note は1件のメモ。
type Note struct {
	ID        int       `json:"id"`
	Text      string    `json:"text"`
	CreatedAt time.Time `json:"created_at"`
}

// Store はメモをメモリ上に保存する。複数のリクエストから同時に触られても壊れないようロックする。
type Store struct {
	mu     sync.RWMutex
	nextID int
	notes  []Note
	now    func() time.Time
}

// NewStore は空のStoreを作る。
func NewStore() *Store {
	return &Store{nextID: 1, now: time.Now}
}

func (s *Store) add(text string) Note {
	s.mu.Lock()
	defer s.mu.Unlock()
	n := Note{ID: s.nextID, Text: text, CreatedAt: s.now().UTC()}
	s.nextID++
	s.notes = append(s.notes, n)
	return n
}

func (s *Store) list() []Note {
	s.mu.RLock()
	defer s.mu.RUnlock()
	out := make([]Note, len(s.notes))
	copy(out, s.notes)
	return out
}

func (s *Store) get(id int) (Note, bool) {
	s.mu.RLock()
	defer s.mu.RUnlock()
	for _, n := range s.notes {
		if n.ID == id {
			return n, true
		}
	}
	return Note{}, false
}

// NewHandler はルーティングと共通の守り（ミドルウェア）をまとめたハンドラを返す。
func NewHandler(store *Store, logger *slog.Logger) http.Handler {
	mux := http.NewServeMux()
	mux.HandleFunc("GET /healthz", func(w http.ResponseWriter, _ *http.Request) {
		writeJSON(w, http.StatusOK, map[string]string{"status": "ok"})
	})
	mux.HandleFunc("GET /notes", func(w http.ResponseWriter, _ *http.Request) {
		writeJSON(w, http.StatusOK, store.list())
	})
	mux.HandleFunc("GET /notes/{id}", func(w http.ResponseWriter, r *http.Request) {
		id, err := strconv.Atoi(r.PathValue("id"))
		if err != nil || id < 1 {
			writeError(w, http.StatusBadRequest, "id must be a positive integer")
			return
		}
		n, ok := store.get(id)
		if !ok {
			writeError(w, http.StatusNotFound, "note not found")
			return
		}
		writeJSON(w, http.StatusOK, n)
	})
	mux.HandleFunc("POST /notes", func(w http.ResponseWriter, r *http.Request) {
		createNote(w, r, store)
	})
	return recoverPanic(logger, securityHeaders(mux))
}

func createNote(w http.ResponseWriter, r *http.Request, store *Store) {
	if ct := r.Header.Get("Content-Type"); !strings.HasPrefix(ct, "application/json") {
		writeError(w, http.StatusUnsupportedMediaType, "Content-Type must be application/json")
		return
	}
	r.Body = http.MaxBytesReader(w, r.Body, maxBodyBytes)
	dec := json.NewDecoder(r.Body)
	dec.DisallowUnknownFields() // 想定外の項目は受け取らない
	var in struct {
		Text string `json:"text"`
	}
	if err := dec.Decode(&in); err != nil {
		var tooBig *http.MaxBytesError
		if errors.As(err, &tooBig) {
			writeError(w, http.StatusRequestEntityTooLarge, "request body too large")
			return
		}
		writeError(w, http.StatusBadRequest, "invalid JSON")
		return
	}
	if dec.More() {
		writeError(w, http.StatusBadRequest, "only one JSON object is allowed")
		return
	}
	text := strings.TrimSpace(in.Text)
	if text == "" || utf8.RuneCountInString(text) > maxTextRunes {
		writeError(w, http.StatusBadRequest, "text must be 1-200 characters")
		return
	}
	writeJSON(w, http.StatusCreated, store.add(text))
}

// securityHeaders はブラウザ経由の攻撃を減らすヘッダーを全レスポンスに付ける。
func securityHeaders(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		h := w.Header()
		h.Set("X-Content-Type-Options", "nosniff")
		h.Set("Content-Security-Policy", "default-src 'none'; frame-ancestors 'none'")
		h.Set("Referrer-Policy", "no-referrer")
		h.Set("Cache-Control", "no-store")
		next.ServeHTTP(w, r)
	})
}

// recoverPanic は処理中のpanicでサーバー全体が落ちるのを防ぎ、中身を外に漏らさず500を返す。
func recoverPanic(logger *slog.Logger, next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		defer func() {
			if v := recover(); v != nil {
				// クライアントが接続を切ったときの合図は、そのまま上に伝える
				if err, ok := v.(error); ok && errors.Is(err, http.ErrAbortHandler) {
					panic(v)
				}
				logger.Error("panic recovered", "path", r.URL.Path, "panic", v)
				writeError(w, http.StatusInternalServerError, "internal server error")
			}
		}()
		next.ServeHTTP(w, r)
	})
}

func writeJSON(w http.ResponseWriter, status int, v any) {
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	w.WriteHeader(status)
	_ = json.NewEncoder(w).Encode(v)
}

func writeError(w http.ResponseWriter, status int, msg string) {
	writeJSON(w, status, map[string]string{"error": msg})
}
