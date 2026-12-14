package core

import (
	"context"
	"net/http"
	"net/url"
	"testing"
	"time"
)

func TestPlaybackReopensUnreachableLoopback(t *testing.T) {
	ctx := context.Background()
	engine := &nativeEngine{downloader: &Downloader{}}
	stream, err := engine.streamServer()
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = stream.server.Close() })

	choice := nativePlaybackChoices(ProviderMedia{
		URL:      "https://media.example/index.m3u8",
		Playlist: "#EXTM3U\n#EXTINF:4,\nsegment.ts\n#EXT-X-ENDLIST",
	}, 0)
	before, err := engine.nativeOpenPlayback(ctx, choice)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { engine.nativeReleasePlayback(before.Session) })
	if err := stream.server.Close(); err != nil {
		t.Fatal(err)
	}

	after, err := engine.nativeOpenPlayback(ctx, choice)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { engine.nativeReleasePlayback(after.Session) })
	oldURL, _ := url.Parse(before.URL)
	newURL, _ := url.Parse(after.URL)
	if oldURL.Host == newURL.Host {
		t.Fatalf("播放继续使用失效端口 %s", oldURL.Host)
	}
	client := &http.Client{Timeout: time.Second}
	response, err := client.Get(after.URL)
	if err != nil {
		t.Fatal(err)
	}
	defer response.Body.Close()
	if response.StatusCode != http.StatusOK {
		t.Fatalf("新监听返回 HTTP %d", response.StatusCode)
	}
}

func TestPickPreferredQuality(t *testing.T) {
	available := []int{1080, 720, 480, 360}
	for preferred, want := range map[int]int{
		0: 1080, 2160: 1080, 1080: 1080, 900: 720, 720: 720,
		500: 480, 360: 360, 240: 360, // 全高于偏好选最低档，不跳最高档
	} {
		if got := pickPreferredQuality(preferred, available); got != want {
			t.Fatalf("pickPreferredQuality(%d) = %d, want %d", preferred, got, want)
		}
	}
	if got := pickPreferredQuality(720, []int{0, -1}); got != 0 {
		t.Fatalf("no positive quality = %d, want 0", got)
	}
	// 播放线路：偏好 900 无精确档，应只剩 720 线路。
	media := ProviderMedia{URL: "https://media.example/1080.m3u8", Quality: 1080,
		Variants: []ProviderMedia{
			{URL: "https://media.example/720.m3u8", Quality: 720},
			{URL: "https://media.example/480.m3u8", Quality: 480},
		}}
	choice := nativePlaybackChoices(media, 900)
	if len(choice.media) != 1 || choice.media[0].Quality != 720 {
		t.Fatalf("playback choice for 900 = %+v", choice.media)
	}
	choice = nativePlaybackChoices(media, 240)
	if len(choice.media) != 1 || choice.media[0].Quality != 480 {
		t.Fatalf("playback choice for 240 = %+v", choice.media)
	}
	// HLS 选档（预载/下载共用）：偏好 900 选 720，全高于选最低。
	lines := []string{
		"#EXTM3U",
		"#EXT-X-STREAM-INF:BANDWIDTH=5000000,RESOLUTION=1920x1080", "1080.m3u8",
		"#EXT-X-STREAM-INF:BANDWIDTH=2500000,RESOLUTION=1280x720", "720.m3u8",
		"#EXT-X-STREAM-INF:BANDWIDTH=800000,RESOLUTION=854x480", "480.m3u8",
	}
	for preferred, want := range map[int]int{0: 1080, 900: 720, 240: 480} {
		selected, height, master := nativeHLSSelect(lines, preferred)
		if !master || height != want {
			t.Fatalf("nativeHLSSelect(%d) height = %d master=%v, want %d",
				preferred, height, master, want)
		}
		joined := ""
		for _, line := range selected {
			joined += line + "\n"
		}
		if wantURI := map[int]string{1080: "1080.m3u8", 720: "720.m3u8", 480: "480.m3u8"}[want]; !containsLine(selected, wantURI) {
			t.Fatalf("nativeHLSSelect(%d) missing %s:\n%s", preferred, wantURI, joined)
		}
	}
}

func containsLine(lines []string, want string) bool {
	for _, line := range lines {
		if line == want {
			return true
		}
	}
	return false
}
