package core

import (
	"context"
	"net"
	"strings"
	"testing"
	"time"
)

// 回环监听被挂起回收失效后 ensureLoopback 重启自愈，
// 已有会话 origin 同步刷新到新端口，不再拼死端口。
func TestStreamLoopbackHealsAndRefreshesSessionOrigin(t *testing.T) {
	stream, err := newNativeStreamServer(&Downloader{})
	if err != nil {
		t.Fatal(err)
	}
	defer func() { _ = stream.server.Close() }()
	_, token := stream.nativeOpen("", ProviderMedia{
		URL:      "https://media.example/video/index.m3u8",
		Playlist: "#EXTM3U\n#EXTINF:4,\nsegment-1.ts\n#EXT-X-ENDLIST",
	})
	defer stream.nativeRelease(token)
	oldAddress := stream.address

	// 模拟监听死亡：关底层服务，address 缓存保留。
	_ = stream.server.Close()
	if err := stream.ensureLoopback(context.Background()); err != nil {
		t.Fatalf("ensureLoopback: %v", err)
	}
	if stream.address == "" {
		t.Fatal("healed address empty")
	}
	dialer := net.Dialer{Timeout: 300 * time.Millisecond}
	conn, err := dialer.Dial("tcp4", strings.TrimPrefix(stream.address, "http://"))
	if err != nil {
		t.Fatalf("healed listener unreachable: %v", err)
	}
	_ = conn.Close()

	stream.mu.Lock()
	session := stream.sessions[token]
	stream.mu.Unlock()
	if session == nil {
		t.Fatal("session lost after heal")
	}
	if session.origin != stream.address {
		t.Fatalf("session origin = %q, want healed %q (old %q)",
			session.origin, stream.address, oldAddress)
	}
}

// 局域网监听失效后 lanOrigin 探活重启，不返回死端口。
func TestStreamLanOriginHealsAfterListenerDies(t *testing.T) {
	stream, err := newNativeStreamServer(&Downloader{})
	if err != nil {
		t.Fatal(err)
	}
	defer func() { _ = stream.server.Close() }()
	stream.lanListen = "127.0.0.1:0"
	origin, err := stream.lanOrigin("127.0.0.1:9")
	if err != nil {
		t.Fatal(err)
	}
	defer stream.lanClose()

	stream.mu.Lock()
	_ = stream.lan.Close()
	stream.mu.Unlock()

	healed, err := stream.lanOrigin("127.0.0.1:9")
	if err != nil {
		t.Fatalf("lanOrigin heal: %v", err)
	}
	dialer := net.Dialer{Timeout: 300 * time.Millisecond}
	conn, err := dialer.Dial("tcp4", strings.TrimPrefix(healed, "http://"))
	if err != nil {
		t.Fatalf("healed lan origin %q unreachable (old %q): %v", healed, origin, err)
	}
	_ = conn.Close()
}
