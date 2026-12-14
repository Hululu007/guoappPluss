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

type sniffGuardTransport struct {
	base    http.RoundTripper
	guarded *bool
}

func (transport sniffGuardTransport) RoundTrip(request *http.Request) (*http.Response, error) {
	if requiresPublicNetworkOnly(request.Context()) {
		*transport.guarded = true
	}
	return transport.base.RoundTrip(request)
}

func TestSniffWebMediaStripsCredentialsCrossHost(t *testing.T) {
	var frameCookie, frameAuth, frameToken string
	frame := httptest.NewServer(http.HandlerFunc(
		func(writer http.ResponseWriter, request *http.Request) {
			frameCookie = request.Header.Get("Cookie")
			frameAuth = request.Header.Get("Authorization")
			frameToken = request.Header.Get("X-Token")
			_, _ = writer.Write([]byte(`source:"https://cdn.x.com/movie.m3u8"`))
		}))
	defer frame.Close()
	var pageCookie, pageAuth string
	page := httptest.NewServer(http.HandlerFunc(
		func(writer http.ResponseWriter, request *http.Request) {
			pageCookie = request.Header.Get("Cookie")
			pageAuth = request.Header.Get("Authorization")
			_, _ = writer.Write([]byte(
				`<iframe src="` + frame.URL + `/player"></iframe>`))
		}))
	defer page.Close()
	guarded := false
	client := &http.Client{Transport: sniffGuardTransport{
		base: http.DefaultTransport, guarded: &guarded}}
	downloader := &Downloader{client: client, limiter: newRequestLimiter(3, 0)}
	media, err := downloader.sniffWebMedia(context.Background(), ProviderMedia{
		URL:   page.URL + "/watch/1",
		Parse: true,
		Credentials: &MediaCredentials{
			Cookie:  "session=secret",
			Headers: map[string]string{"Authorization": "Bearer secret", "X-Token": "secret"},
		},
	})
	if err != nil {
		t.Fatal(err)
	}
	if media.URL != "https://cdn.x.com/movie.m3u8" {
		t.Fatalf("media = %+v", media)
	}
	if pageCookie != "session=secret" || pageAuth != "Bearer secret" {
		t.Fatalf("same-host page lost credentials: cookie=%q auth=%q", pageCookie, pageAuth)
	}
	if frameCookie != "" || frameAuth != "" || frameToken != "" {
		t.Fatalf("cross-host iframe got credentials: cookie=%q auth=%q token=%q",
			frameCookie, frameAuth, frameToken)
	}
	if !guarded {
		t.Fatal("sniff requests did not carry public-network-only guard")
	}
}
