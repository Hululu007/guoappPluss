package core

import (
	"encoding/json"
	"net/http"
	"testing"
)

func mediaTestRequest(t *testing.T, credentials *MediaCredentials) *http.Request {
	t.Helper()
	request, err := http.NewRequest(http.MethodGet, "https://media.example.invalid/video.mp4", nil)
	if err != nil {
		t.Fatal(err)
	}
	mediaRequestHeaders(request, "https://www.example.invalid/watch/1")
	if err := credentials.apply(request); err != nil {
		t.Fatal(err)
	}
	return request
}

func TestMediaCredentialsKeepFetchMetadataByDefault(t *testing.T) {
	request := mediaTestRequest(t, &MediaCredentials{})
	if request.Header.Get("Sec-Fetch-Mode") != "cors" || request.Header.Get("Sec-Fetch-Dest") != "empty" {
		t.Fatalf("默认应保留 Sec-Fetch 头，得到 %v", request.Header)
	}
}

func TestMediaCredentialsOmitFetchMetadata(t *testing.T) {
	var media jsMedia
	if err := json.Unmarshal([]byte(`{"credentials":{"omitFetchMetadata":true}}`), &media); err != nil {
		t.Fatal(err)
	}
	credentials := media.providerMedia().Credentials
	request := mediaTestRequest(t, credentials)
	for _, name := range []string{"Sec-Fetch-Mode", "Sec-Fetch-Dest"} {
		if value, ok := request.Header[name]; ok {
			t.Fatalf("声明 omitFetchMetadata 后不应发送 %s，得到 %q", name, value)
		}
	}
	if !moduleMedia(media.providerMedia()).Credentials.OmitFetchMetadata {
		t.Fatal("回传给模块时丢失 omitFetchMetadata")
	}
}

func TestMediaCredentialsCustomHeadersApply(t *testing.T) {
	var media jsMedia
	raw := `{"url":"https://media.example.invalid/v.m3u8","credentials":{` +
		`"headers":{"Authorization":"Bearer t","X-Play-Token":"abc",` +
		`"Host":"evil.example.invalid","Content-Length":"9",` +
		`"Cookie":"sid=1"},"origin":"https://media.example.invalid"}}`
	if err := json.Unmarshal([]byte(raw), &media); err != nil {
		t.Fatal(err)
	}
	credentials := media.providerMedia().Credentials
	request := mediaTestRequest(t, credentials)
	if request.Header.Get("Authorization") != "Bearer t" ||
		request.Header.Get("X-Play-Token") != "abc" {
		t.Fatalf("自定义播放头未注入：%v", request.Header)
	}
	if request.Header.Get("Host") != "" ||
		request.Header.Get("Content-Length") != "" {
		t.Fatalf("逐跳头不应透传：%v", request.Header)
	}
	// cookie 经专用字段同源注入（headers 里的 Cookie 不绕过同源门控）。
	credentials.Cookie = "sid=1"
	request = mediaTestRequest(t, credentials)
	if request.Header.Get("Cookie") != "sid=1" {
		t.Fatalf("同源 cookie 应注入：%v", request.Header)
	}
	// 回传模块不丢自定义头。
	back := moduleMedia(media.providerMedia()).Credentials
	if back.Headers["Authorization"] != "Bearer t" {
		t.Fatalf("回传丢失自定义头：%+v", back.Headers)
	}
}
