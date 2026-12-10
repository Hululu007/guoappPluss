package main

import (
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
)

func TestRelayRoundTripAndCAS(t *testing.T) {
	r := &relay{dir: t.TempDir(), maxBytes: 1 << 20}
	room := strings.Repeat("a", 64)
	token := strings.Repeat("b", 64)
	do := func(method, body, ifMatch, ifNone string) *httptest.ResponseRecorder {
		req := httptest.NewRequest(method, "/room/"+room, strings.NewReader(body))
		req.Header.Set("Authorization", "Bearer "+token)
		if ifMatch != "" {
			req.Header.Set("If-Match", ifMatch)
		}
		if ifNone != "" {
			req.Header.Set("If-None-Match", ifNone)
		}
		rec := httptest.NewRecorder()
		r.handler(rec, req)
		return rec
	}
	if rec := do(http.MethodGet, "", "", ""); rec.Code != http.StatusNotFound {
		t.Fatalf("empty get = %d", rec.Code)
	}
	rec := do(http.MethodPut, `{"v":2}`, "", "*")
	if rec.Code != http.StatusNoContent {
		t.Fatalf("create = %d", rec.Code)
	}
	etag := rec.Header().Get("ETag")
	if rec := do(http.MethodPut, `{"v":3}`, "", "*"); rec.Code != http.StatusPreconditionFailed {
		t.Fatalf("duplicate create = %d", rec.Code)
	}
	if rec := do(http.MethodPut, `{"v":3}`, `"stale"`, ""); rec.Code != http.StatusPreconditionFailed {
		t.Fatalf("stale cas = %d", rec.Code)
	}
	if rec := do(http.MethodPut, `{"v":3}`, etag, ""); rec.Code != http.StatusNoContent {
		t.Fatalf("cas = %d", rec.Code)
	}
	if rec := do(http.MethodGet, "", "", ""); rec.Body.String() != `{"v":3}` {
		t.Fatalf("get body = %s", rec.Body.String())
	}
	// 错令牌拒绝。
	req := httptest.NewRequest(http.MethodGet, "/room/"+room, nil)
	req.Header.Set("Authorization", "Bearer "+strings.Repeat("c", 64))
	rec = httptest.NewRecorder()
	r.handler(rec, req)
	if rec.Code != http.StatusUnauthorized {
		t.Fatalf("bad token = %d", rec.Code)
	}
}
