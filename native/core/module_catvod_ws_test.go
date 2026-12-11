package core

import (
	"bufio"
	"context"
	"crypto/sha1"
	"encoding/base64"
	"encoding/binary"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func catvodWSEchoServer(t *testing.T) string {
	t.Helper()
	// 本地回显服务在回环上，生产公网策略会拒绝；测试临时放行
	// 校验层（拨号层仍走公网守卫，见下方拒绝用例单独覆盖）。
	previous := catvodWSValidate
	catvodWSValidate = func(string, string) error { return nil }
	previousDial := catvodWSDial
	catvodWSDial = func(base func(context.Context, string, string) (net.Conn, error)) func(context.Context, string, string) (net.Conn, error) {
		return base
	}
	t.Cleanup(func() {
		catvodWSValidate = previous
		catvodWSDial = previousDial
	})
	listener, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = listener.Close() })
	go func() {
		for {
			conn, err := listener.Accept()
			if err != nil {
				return
			}
			go catvodWSEchoConn(conn)
		}
	}()
	return "ws://" + listener.Addr().String() + "/ws"
}

// catvodWSEchoConn 手写最小 WS 服务端（握手+帧回显），
// 避开 bogdanfinn/websocket 与 net/http 的 fhttp 类型冲突。
func catvodWSEchoConn(conn net.Conn) {
	defer conn.Close()
	reader := bufio.NewReader(conn)
	key := ""
	for {
		line, err := reader.ReadString('\n')
		if err != nil {
			return
		}
		if strings.HasPrefix(strings.ToLower(line), "sec-websocket-key:") {
			key = strings.TrimSpace(line[strings.Index(line, ":")+1:])
		}
		if line == "\r\n" {
			break
		}
	}
	sum := sha1.Sum([]byte(key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"))
	_, _ = fmt.Fprintf(conn,
		"HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\n"+
			"Connection: Upgrade\r\nSec-WebSocket-Accept: %s\r\n\r\n",
		base64.StdEncoding.EncodeToString(sum[:]))
	for {
		head := make([]byte, 2)
		if _, err := io.ReadFull(reader, head); err != nil {
			return
		}
		opcode := head[0] & 0x0F
		length := int64(head[1] & 0x7F)
		if length == 126 {
			ext := make([]byte, 2)
			_, _ = io.ReadFull(reader, ext)
			length = int64(binary.BigEndian.Uint16(ext))
		} else if length == 127 {
			ext := make([]byte, 8)
			_, _ = io.ReadFull(reader, ext)
			length = int64(binary.BigEndian.Uint64(ext))
		}
		mask := make([]byte, 4)
		if head[1]&0x80 != 0 {
			_, _ = io.ReadFull(reader, mask)
		}
		payload := make([]byte, length)
		if _, err := io.ReadFull(reader, payload); err != nil {
			return
		}
		for i := range payload {
			payload[i] ^= mask[i%4]
		}
		if opcode == 8 {
			return
		}
		if opcode == 9 {
			_, _ = conn.Write([]byte{0x8A, 0})
			continue
		}
		if string(payload) == "drop" {
			return
		}
		echo := append([]byte("echo:"), payload...)
		frame := []byte{0x80 | opcode}
		if len(echo) < 126 {
			frame = append(frame, byte(len(echo)))
		} else {
			frame = append(frame, 126, byte(len(echo)>>8), byte(len(echo)))
		}
		_, _ = conn.Write(append(frame, echo...))
	}
}

func TestCatvodWebSocketOnceAndConnect(t *testing.T) {
	wsURL := catvodWSEchoServer(t)
	spider := fmt.Sprintf(`
import {Spider} from "catvod";
export default class Demo extends Spider {
  homeContent(filter) {
    return {class: [{type_id: "movie", type_name: "电影"}]};
  }
  detailContent(ids) {
    return {list: [{vod_id: ids[0], vod_name: "演示剧",
      vod_play_from: "线", vod_play_url: "第1集$play/1"}]};
  }
  async playerContent(flag, id, vipFlags) {
    const once = await this.net.ws(%q, {data: "hello", timeout: 5000});
    const events = [];
    const got = await new Promise((resolve) => {
      const socket = this.net.connect(%q, {reconnect: true,
        reconnectDelayMs: 50}, (sock, event) => {
        events.push(event.type);
        if (event.type === "open") {
          const opens = events.filter((e) => e === "open").length;
          sock.send(opens === 1 ? "drop" : "again");
        }
        if (event.type === "message") {
          sock.close();
          resolve(event.content);
        }
      });
    });
    return {parse: 0, url: "https://cdn.example.invalid/v.m3u8?once=" +
      encodeURIComponent(once.code + ":" + once.content) + "&connect=" +
      encodeURIComponent(got) + "&events=" +
      encodeURIComponent(events.join(","))};
  }
}
`, wsURL, wsURL)
	directory := writeTestModule(t, catvodTestManifest, spider)
	module, err := readModule(directory)
	if err != nil {
		t.Fatal(err)
	}
	host := &catvodTestHost{}
	host.state = map[string][]byte{}
	p := module.provider(host).(*jsProvider)
	_, lines, err := p.DetailLines(context.Background(), "demo-01")
	if err != nil || len(lines) != 1 {
		t.Fatalf("detail lines = %+v, %v", lines, err)
	}
	media, err := p.ResolveMedia(context.Background(),
		Task{Chapter: lines[0].Chapters[0]})
	if err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(media.URL, "once=101%3Aecho%3Ahello") ||
		!strings.Contains(media.URL, "connect=echo%3Aagain") ||
		!strings.Contains(media.URL, "retry") {
		t.Fatalf("ws media url = %q", media.URL)
	}
}

func TestCatvodProxyLanAuth(t *testing.T) {
	p, _ := catvodProxyProvider(t, catvodProxySpider)
	// 本机可能无私网地址：有则验基址形态，校验逻辑用手动令牌直测。
	if base, token, err := p.catvodProxyBase(false); err == nil {
		if token == "" || strings.Contains(base, "127.0.0.1") {
			t.Fatalf("lan base = %q token empty=%v", base, token == "")
		}
	}
	p.proxyMu.Lock()
	p.proxyToken = "test-token"
	token := p.proxyToken
	p.proxyMu.Unlock()
	// 模拟局域网来源：无令牌拒绝，带令牌+siteKey 放行，
	// 公网来源即使带令牌也拒绝。
	cases := []struct {
		remote string
		query  string
		status int
	}{
		{"192.168.1.50:1234", "?siteKey=demo", 403},
		{"192.168.1.50:1234", "?siteKey=demo&__cvToken=" + token, 200},
		{"192.168.1.50:1234", "?siteKey=other&__cvToken=" + token, 403},
		{"8.8.8.8:1234", "?siteKey=demo&__cvToken=" + token, 403},
		{"127.0.0.1:1234", "?siteKey=demo", 200},
	}
	for _, item := range cases {
		request := httptest.NewRequest(http.MethodGet,
			"/proxy"+item.query, nil)
		request.RemoteAddr = item.remote
		recorder := httptest.NewRecorder()
		p.serveCatvodProxy(recorder, request)
		if recorder.Code != item.status {
			t.Fatalf("remote %s query %s = %d, want %d",
				item.remote, item.query, recorder.Code, item.status)
		}
		if strings.Contains(recorder.Body.String(), "__cvToken") {
			t.Fatalf("token leaked to spider: %q", recorder.Body.String())
		}
	}
}

// TestCatvodWSRejectsPrivateAddresses 爬虫 WS 不得连内网/环回/
// 本地名/非标准端口（与 HTTP 公网策略一致，防 SSRF）。
func TestCatvodWSRejectsPrivateAddresses(t *testing.T) {
	for _, raw := range []string{
		"ws://127.0.0.1:9978/proxy",
		"ws://10.0.0.1/ws",
		"wss://192.168.1.1/ws",
		"ws://[::1]/ws",
		"ws://localhost/ws",
		"ws://router.local/ws",
		"ws://example.com:8080/ws",
		"http://example.com/ws",
		"ws://user:pass@example.com/ws",
	} {
		if err := validateCatvodWSURL(raw, ""); err == nil {
			t.Fatalf("%s 应被拒绝", raw)
		}
	}
	for _, raw := range []string{
		"ws://example.com/ws", "wss://example.com:443/ws",
	} {
		if err := validateCatvodWSURL(raw, ""); err != nil {
			t.Fatalf("%s 应放行：%v", raw, err)
		}
	}
	// 清单声明接口同源的非标准端口放行，内网仍拒绝。
	if err := validateCatvodWSURL("ws://example.com:8080/ws",
		"http://example.com:8080/api"); err != nil {
		t.Fatalf("声明同源应放行：%v", err)
	}
	if err := validateCatvodWSURL("ws://127.0.0.1:8080/ws",
		"http://127.0.0.1:8080/api"); err == nil {
		t.Fatal("声明同源也不能放行环回")
	}
}

// TestCatvodHotReplaceKeepsLocalAndClosesOldProxy 热替换后
// catvod 本地持久化保留、新模块 directory 补齐、旧代理关闭。
func TestCatvodHotReplaceKeepsLocalAndClosesOldProxy(t *testing.T) {
	downloader := &Downloader{cfg: Config{dataDir: t.TempDir()}}
	code := []byte("module.exports = {homeContent: function() { return {}; }};")
	module, err := parseModule([]byte(catvodTestManifest), code)
	if err != nil {
		t.Fatal(err)
	}
	loadedModules.Lock()
	defer loadedModules.Unlock()
	if err := downloader.writeModuleLocked(module.manifest.ID,
		[]byte(catvodTestManifest), code); err != nil {
		t.Fatal(err)
	}
	directory := filepath.Join(downloader.moduleRoot(), module.manifest.ID)
	local := []byte(`{"catvod:token":"keep"}`)
	if err := os.WriteFile(filepath.Join(directory, catvodLocalFile),
		local, 0o600); err != nil {
		t.Fatal(err)
	}
	downloader.replaceModuleLocked(module)
	if module.directory != directory {
		t.Fatalf("directory = %q", module.directory)
	}
	previous, ok := downloader.provider(module.manifest.ID)
	if !ok {
		t.Fatal("provider missing")
	}
	previousJS := previous.(*jsProvider)
	if _, err := previousJS.catvodProxyURL(); err != nil {
		t.Fatal(err)
	}
	// 热替换新版：持久化保留，旧代理关闭。
	next, err := parseModule([]byte(catvodTestManifest), code)
	if err != nil {
		t.Fatal(err)
	}
	if err := downloader.writeModuleLocked(next.manifest.ID,
		[]byte(catvodTestManifest), code); err != nil {
		t.Fatal(err)
	}
	kept, err := os.ReadFile(filepath.Join(directory, catvodLocalFile))
	if err != nil || string(kept) != string(local) {
		t.Fatalf("local persistence lost: %q, %v", kept, err)
	}
	downloader.replaceModuleLocked(next)
	if _, err := previousJS.catvodProxyURL(); err == nil {
		t.Fatal("old proxy still running after hot replace")
	}
	if next.directory != directory {
		t.Fatalf("next directory = %q", next.directory)
	}
	t.Cleanup(func() { Unregister(module.manifest.ID) })
}
