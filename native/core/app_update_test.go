package core

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"
)

func TestInstallIDConcurrentInitialization(t *testing.T) {
	dir := t.TempDir()
	engine := &nativeEngine{directory: dir}

	const workers = 16
	ids := make([]string, workers)
	errs := make([]error, workers)
	start := make(chan struct{})
	var wg sync.WaitGroup
	for i := 0; i < workers; i++ {
		wg.Add(1)
		go func(index int) {
			defer wg.Done()
			<-start
			ids[index], errs[index] = engine.installID()
		}(i)
	}
	close(start)
	wg.Wait()

	for i, err := range errs {
		if err != nil {
			t.Fatalf("worker %d returned error: %v", i, err)
		}
		if !nativeInstallIDPattern.MatchString(ids[i]) {
			t.Fatalf("worker %d returned invalid id %q", i, ids[i])
		}
		if ids[i] != ids[0] {
			t.Fatalf("worker %d returned id %q, want %q", i, ids[i], ids[0])
		}
	}

	raw, err := os.ReadFile(filepath.Join(dir, "install-id"))
	if err != nil {
		t.Fatalf("read install-id: %v", err)
	}
	if string(raw) != ids[0] {
		t.Fatalf("disk install-id = %q, want %q", string(raw), ids[0])
	}
}

func TestNativeReleaseDownloadURL(t *testing.T) {
	originalProject := nativeProjectURL
	t.Cleanup(func() { nativeProjectURL = originalProject })
	nativeProjectURL = "https://github.com/Xanerix/guoapp"

	cases := []struct {
		goos, goarch string
		portable     bool
		want         string
	}{
		{"android", "arm64", false, "https://github.com/Xanerix/guoapp/releases/download/app-v2.0.7-120/guoapp-2.0.7%2B120-arm64-v8a.apk"},
		{"android", "arm", false, "https://github.com/Xanerix/guoapp/releases/download/app-v2.0.7-120/guoapp-2.0.7%2B120-armeabi-v7a.apk"},
		{"android", "amd64", false, "https://github.com/Xanerix/guoapp/releases/download/app-v2.0.7-120/guoapp-2.0.7%2B120-x86_64.apk"},
		{"windows", "amd64", false, "https://github.com/Xanerix/guoapp/releases/download/app-v2.0.7-120/guoapp-2.0.7%2B120-windows-x64-setup.exe"},
		{"windows", "amd64", true, "https://github.com/Xanerix/guoapp/releases/download/app-v2.0.7-120/guoapp-2.0.7%2B120-windows-x64.zip"},
		{"darwin", "arm64", false, "https://github.com/Xanerix/guoapp/releases/download/app-v2.0.7-120/guoapp-2.0.7%2B120-macos-universal.dmg"},
		{"ios", "arm64", false, "https://github.com/Xanerix/guoapp/releases/download/app-v2.0.7-120/guoapp-2.0.7%2B120-ios-unsigned.ipa"},
		{"linux", "amd64", false, "https://github.com/Xanerix/guoapp/releases/download/app-v2.0.7-120/guoapp-2.0.7%2B120-linux-x86_64.AppImage"},
		{"linux", "arm64", false, ""},
	}
	releaseURL := "https://github.com/Xanerix/guoapp/releases/tag/app-v2.0.7-120"
	for _, tc := range cases {
		got := nativeReleaseDownloadURL("2.0.7+120", releaseURL, tc.goos, tc.goarch, tc.portable)
		if got != tc.want {
			t.Fatalf("nativeReleaseDownloadURL(%s/%s, portable=%v) = %q, want %q", tc.goos, tc.goarch, tc.portable, got, tc.want)
		}
	}
}

func TestResolveUpdateDownloadSelectsHealthyMirror(t *testing.T) {
	originalProject := nativeProjectURL
	originalMirrors := releaseMirrorPrefixes
	t.Cleanup(func() {
		nativeProjectURL = originalProject
		releaseMirrorPrefixes = originalMirrors
	})
	nativeProjectURL = "https://github.com/Xanerix/guoapp"

	htmlMirror := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "text/html; charset=utf-8")
		w.WriteHeader(http.StatusOK)
		_, _ = w.Write([]byte("<html>blocked</html>"))
	}))
	defer htmlMirror.Close()

	slowMirror := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		select {
		case <-r.Context().Done():
			return
		case <-time.After(300 * time.Millisecond):
		}
		w.Header().Set("Content-Type", "application/octet-stream")
		w.WriteHeader(http.StatusPartialContent)
	}))
	defer slowMirror.Close()

	fastMirror := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("Range") != "bytes=0-0" {
			w.WriteHeader(http.StatusBadRequest)
			return
		}
		w.Header().Set("Content-Type", "application/vnd.android.package-archive")
		w.WriteHeader(http.StatusPartialContent)
		_, _ = w.Write([]byte("P"))
	}))
	defer fastMirror.Close()

	releaseMirrorPrefixes = []string{htmlMirror.URL + "/", slowMirror.URL + "/", fastMirror.URL + "/"}
	engine := &nativeEngine{downloader: &Downloader{client: fastMirror.Client()}}
	direct := "https://github.com/Xanerix/guoapp/releases/download/app-v2.0.7-120/guoapp-2.0.7%2B120-arm64-v8a.apk"

	resolved, err := engine.resolveUpdateDownload(context.Background(), direct)
	if err != nil {
		t.Fatalf("resolveUpdateDownload failed: %v", err)
	}
	want := fastMirror.URL + "/" + direct
	if resolved != want {
		t.Fatalf("resolved = %q, want %q", resolved, want)
	}
}

func TestResolveUpdateDownloadRejectsForeignURL(t *testing.T) {
	originalProject := nativeProjectURL
	t.Cleanup(func() { nativeProjectURL = originalProject })
	nativeProjectURL = "https://github.com/Xanerix/guoapp"

	engine := &nativeEngine{downloader: &Downloader{client: http.DefaultClient}}
	_, err := engine.resolveUpdateDownload(context.Background(), "https://evil.example/releases/download/a/b.apk")
	if err == nil || !strings.Contains(err.Error(), "不属于本项目") {
		t.Fatalf("expected foreign URL rejection, got: %v", err)
	}
}

func TestNativeUpdateNotesAndPublishedAt(t *testing.T) {
	// 新清单：说明清洗去空、发布时间原样透传。
	notes := nativeUpdateNotes([]string{" 修复播放 ", "", "新增热搜"})
	if len(notes) != 2 || notes[0] != "修复播放" || notes[1] != "新增热搜" {
		t.Fatalf("nativeUpdateNotes = %v", notes)
	}
	if got := nativeUpdatePublishedAt("2026-12-15T08:40:12Z"); got != "2026-12-15T08:40:12Z" {
		t.Fatalf("nativeUpdatePublishedAt = %q", got)
	}
	// 旧清单/异常值：退回空，弹窗不展示对应行。
	if nativeUpdateNotes(nil) != nil || nativeUpdateNotes([]string{"", " "}) != nil {
		t.Fatal("empty notes must stay nil")
	}
	if got := nativeUpdatePublishedAt("not-a-date"); got != "" {
		t.Fatalf("invalid publishedAt = %q, want empty", got)
	}
	long := make([]string, 30)
	for i := range long {
		long[i] = strings.Repeat("条", 300)
	}
	cleaned := nativeUpdateNotes(long)
	if len(cleaned) != 20 || len([]rune(cleaned[0])) != 200 {
		t.Fatalf("notes cap = %d lines / %d runes", len(cleaned), len([]rune(cleaned[0])))
	}
}

func TestNativeUpdateManifestCompatibility(t *testing.T) {
	// 旧清单（无 notes/publishedAt）可读，新字段为空。
	var old nativeUpdate
	if err := json.Unmarshal([]byte(`{"available":true,"version":"2.5.56+250","url":"https://example.com/r","size":62825113}`), &old); err != nil {
		t.Fatal(err)
	}
	if old.Notes != nil || old.PublishedAt != "" || old.Size != 62825113 {
		t.Fatalf("old manifest = %+v", old)
	}
	// 新清单多出的字段正常解析；旧客户端靠忽略未知字段兼容新清单。
	var latest nativeUpdate
	raw := `{"available":true,"version":"2.6.0+260","url":"https://example.com/r","notes":["修复播放"],"publishedAt":"2026-12-15T08:40:12Z","futureField":1}`
	if err := json.Unmarshal([]byte(raw), &latest); err != nil {
		t.Fatal(err)
	}
	if len(latest.Notes) != 1 || latest.PublishedAt == "" {
		t.Fatalf("new manifest = %+v", latest)
	}
	// 回给 Dart 时空字段省略，旧 Dart 不会读到假说明/假时间。
	encoded, err := json.Marshal(nativeUpdate{Available: true, Version: "2.5.56+250"})
	if err != nil {
		t.Fatal(err)
	}
	if strings.Contains(string(encoded), "notes") || strings.Contains(string(encoded), "publishedAt") {
		t.Fatalf("empty fields must be omitted: %s", encoded)
	}
}
