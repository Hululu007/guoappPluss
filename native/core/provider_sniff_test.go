package core

import (
	"context"
	"net/http"
	"net/http/httptest"
	"testing"
)

func TestSniffMediaURLAndExtract(t *testing.T) {
	if !isSniffMediaURL("https://x.com/v.m3u8?t=1") {
		t.Fatal("m3u8 should be media")
	}
	if isSniffMediaURL("https://x.com/watch/1") {
		t.Fatal("watch page should not be media")
	}
	if isSniffMediaURL("https://x.com/seg1.ts") {
		t.Fatal("ts segment should not be media")
	}
	html := `var u="https:\/\/cdn.x.com\/v.m3u8?k=1";<img src="https://x.com/a.jpg">`
	if got := extractSniffMediaURL(html); got != "https://cdn.x.com/v.m3u8?k=1" {
		t.Fatalf("extract = %q", got)
	}
	frames := extractSniffFrameURLs(
		`<iframe src="/player?id=1"></iframe>`, "https://x.com/watch/1")
	if len(frames) != 1 || frames[0] != "https://x.com/player?id=1" {
		t.Fatalf("frames = %v", frames)
	}
}

func TestSniffWebMediaFollowsIframe(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(
		func(writer http.ResponseWriter, request *http.Request) {
			if request.URL.Path == "/player" {
				_, _ = writer.Write([]byte(
					`source:"https://cdn.x.com/movie.m3u8"`))
				return
			}
			_, _ = writer.Write([]byte(`<iframe src="/player?id=1"></iframe>`))
		}))
	defer server.Close()
	downloader := &Downloader{client: server.Client(), limiter: newRequestLimiter(3, 0)}
	media, err := downloader.sniffWebMedia(context.Background(), ProviderMedia{
		URL:   server.URL + "/watch/1",
		Parse: true,
	})
	if err != nil {
		t.Fatal(err)
	}
	if media.URL != "https://cdn.x.com/movie.m3u8" || media.Parse {
		t.Fatalf("media = %+v", media)
	}
	if media.Referer != server.URL+"/watch/1" {
		t.Fatalf("referer = %q", media.Referer)
	}
}
