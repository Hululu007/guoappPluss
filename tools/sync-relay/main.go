// 糖果同步中继：跨网同步的密文信箱。只存端到端加密后的快照，
// 凭同步码派生令牌鉴权，ETag 条件写防并发覆盖。单文件、零依赖，
// 部署在任意服务器后把 https://域名 填进 App「中继地址」即可。
//
//	GET /room/{roomId}  Authorization: Bearer <token> -> 密文 + ETag / 404
//	PUT /room/{roomId}  If-Match / If-None-Match: *   -> 204 + 新 ETag / 412
//
// 环境变量：ADDR（默认 :8787）、DATA_DIR（默认 ./data，房间一文件）、
// MAX_BYTES（默认 8MiB）。生产请放在 HTTPS 反代后。
package main

import (
	"crypto/sha256"
	"crypto/subtle"
	"encoding/hex"
	"io"
	"log"
	"net/http"
	"os"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"sync"
)

var roomPattern = regexp.MustCompile(`^[0-9a-f]{64}$`)

type relay struct {
	dir      string
	maxBytes int64
	mu       sync.Mutex // 房间文件读写串行，条件写才原子
}

func etagOf(body []byte) string {
	sum := sha256.Sum256(body)
	return `"` + hex.EncodeToString(sum[:16]) + `"`
}

// 鉴权令牌只存哈希：服务器被拖库也拿不到可直接用的令牌。
func tokenHash(token string) string {
	sum := sha256.Sum256([]byte(token))
	return hex.EncodeToString(sum[:])
}

func (r *relay) roomPath(room string) string {
	return filepath.Join(r.dir, room+".json")
}

func (r *relay) handler(w http.ResponseWriter, req *http.Request) {
	room := strings.TrimPrefix(req.URL.Path, "/room/")
	if !roomPattern.MatchString(room) {
		http.NotFound(w, req)
		return
	}
	token := strings.TrimPrefix(req.Header.Get("Authorization"), "Bearer ")
	if len(token) < 32 {
		http.Error(w, "unauthorized", http.StatusUnauthorized)
		return
	}
	r.mu.Lock()
	defer r.mu.Unlock()
	path := r.roomPath(room)
	authPath := path + ".auth"
	if saved, err := os.ReadFile(authPath); err == nil {
		if subtle.ConstantTimeCompare([]byte(strings.TrimSpace(string(saved))), []byte(tokenHash(token))) != 1 {
			http.Error(w, "unauthorized", http.StatusUnauthorized)
			return
		}
	}
	switch req.Method {
	case http.MethodGet:
		body, err := os.ReadFile(path)
		if err != nil {
			http.NotFound(w, req)
			return
		}
		w.Header().Set("ETag", etagOf(body))
		w.Header().Set("Content-Type", "application/json")
		w.Header().Set("Cache-Control", "no-store")
		_, _ = w.Write(body)
	case http.MethodPut:
		body, err := io.ReadAll(io.LimitReader(req.Body, r.maxBytes+1))
		if err != nil || int64(len(body)) > r.maxBytes {
			http.Error(w, "too large", http.StatusRequestEntityTooLarge)
			return
		}
		current, readErr := os.ReadFile(path)
		exists := readErr == nil
		if match := req.Header.Get("If-Match"); match != "" {
			if !exists || match != etagOf(current) {
				http.Error(w, "conflict", http.StatusPreconditionFailed)
				return
			}
		}
		if req.Header.Get("If-None-Match") == "*" && exists {
			http.Error(w, "conflict", http.StatusPreconditionFailed)
			return
		}
		if err := os.MkdirAll(r.dir, 0o700); err != nil {
			http.Error(w, "storage", http.StatusInternalServerError)
			return
		}
		tmp := path + ".tmp"
		if err := os.WriteFile(tmp, body, 0o600); err != nil {
			http.Error(w, "storage", http.StatusInternalServerError)
			return
		}
		if err := os.Rename(tmp, path); err != nil {
			http.Error(w, "storage", http.StatusInternalServerError)
			return
		}
		_ = os.WriteFile(authPath, []byte(tokenHash(token)), 0o600)
		w.Header().Set("ETag", etagOf(body))
		w.WriteHeader(http.StatusNoContent)
	default:
		http.Error(w, "method", http.StatusMethodNotAllowed)
	}
}

func main() {
	addr := os.Getenv("ADDR")
	if addr == "" {
		addr = ":8787"
	}
	dir := os.Getenv("DATA_DIR")
	if dir == "" {
		dir = "./data"
	}
	maxBytes := int64(8 << 20)
	if raw := os.Getenv("MAX_BYTES"); raw != "" {
		if parsed, err := strconv.ParseInt(raw, 10, 64); err == nil && parsed > 0 {
			maxBytes = parsed
		}
	}
	r := &relay{dir: dir, maxBytes: maxBytes}
	log.Printf("candy sync relay listening on %s, data %s", addr, dir)
	log.Fatal(http.ListenAndServe(addr, http.HandlerFunc(r.handler)))
}
