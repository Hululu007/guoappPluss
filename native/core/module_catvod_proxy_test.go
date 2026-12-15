package core

import (
	"context"
	"io"
	"net/http"
	"strconv"
	"strings"
	"testing"
)

const catvodProxySpider = `
import {Spider} from "catvod";
export default class Demo extends Spider {
  homeContent(filter) {
    return {class: [{type_id: "movie", type_name: "电影"}]};
  }
  detailContent(ids) {
    return {list: [{vod_id: ids[0], vod_name: "演示剧",
      vod_play_from: "线", vod_play_url: "第1集$play/1"}]};
  }
  playerContent(flag, id, vipFlags) {
    return {parse: 0, url: this.proxyUrl({url: "https://cdn.example.invalid/v.m3u8", type: "m3u8"})};
  }
  async proxy(params) {
    if (params.type === "bytes") {
      return [200, "application/octet-stream",
        new Uint8Array([0, 127, 128, 255]),
        {"X-From": "spider", "Content-Length": "999"}];
    }
    if (params.type === "b64") {
      return [200, "text/plain", "aGk=", null, true];
    }
    if (params.type === "stream") {
      return {code: 200, contentType: "video/mp2t",
        stream: new Uint8Array([1, 2, 3]), headers: {}};
    }
    return [200, "application/vnd.apple.mpegurl",
      "#EXTM3U range=" + (params.Range || "") + " do=" + params.do +
      " siteKey=" + params.siteKey + " url=" + params.url,
      {"X-From": "spider"}];
  }
}
`

const catvodProxyOldSpider = `
function home(filter) { return JSON.stringify({class: [{type_id: "m", type_name: "电影"}]}); }
function category(tid, pg, filter, extend) { return JSON.stringify({list: []}); }
function detail(id) {
  return JSON.stringify({list: [{vod_id: id, vod_name: "旧剧",
    vod_play_from: "线", vod_play_url: "第1集$p1"}]});
}
function play(flag, id) {
  return JSON.stringify({parse: 0,
    url: js2Proxy(true, "demo", "url", "https://cdn.example.invalid/old.m3u8")});
}
function proxy2(params) {
  return [200, "text/plain", "old:" + params.url];
}
export function __jsEvalReturn() {
  return {home, category, detail, play, proxy2};
}
`

func catvodProxyProvider(t *testing.T, spider string) (*jsProvider, string) {
	t.Helper()
	directory := writeTestModule(t, catvodTestManifest, spider)
	module, err := readModule(directory)
	if err != nil {
		t.Fatal(err)
	}
	host := &catvodTestHost{}
	host.state = map[string][]byte{}
	p := module.provider(host).(*jsProvider)
	_, lines, err := p.DetailLines(context.Background(), "demo-01")
	if err != nil || len(lines) != 1 || len(lines[0].Chapters) != 1 {
		t.Fatalf("detail lines = %+v, %v", lines, err)
	}
	media, err := p.ResolveMedia(context.Background(),
		Task{Chapter: lines[0].Chapters[0]})
	if err != nil {
		t.Fatal(err)
	}
	if !strings.HasPrefix(media.URL, "http://127.0.0.1:") ||
		!strings.Contains(media.URL, "/proxy?") {
		t.Fatalf("proxy url = %q", media.URL)
	}
	return p, media.URL
}

func TestCatvodProxyDispatch(t *testing.T) {
	_, proxyURL := catvodProxyProvider(t, catvodProxySpider)

	response, err := http.Get(proxyURL)
	if err != nil {
		t.Fatal(err)
	}
	body, _ := io.ReadAll(response.Body)
	_ = response.Body.Close()
	if response.StatusCode != 200 ||
		!strings.Contains(string(body), "#EXTM3U") ||
		!strings.Contains(string(body), "do=js") ||
		!strings.Contains(string(body), "siteKey=demo") ||
		response.Header.Get("X-From") != "spider" {
		t.Fatalf("proxy = %d %q headers %v", response.StatusCode, body,
			response.Header)
	}

	// bytes 返回 + Range 本地切分（爬虫回整段，宿主回 206）。
	base := proxyURL[:strings.Index(proxyURL, "?")]
	request, _ := http.NewRequest(http.MethodGet, base+"?type=bytes", nil)
	request.Header.Set("Range", "bytes=1-2")
	response, err = http.DefaultClient.Do(request)
	if err != nil {
		t.Fatal(err)
	}
	body, _ = io.ReadAll(response.Body)
	_ = response.Body.Close()
	if response.StatusCode != http.StatusPartialContent ||
		len(body) != 2 || body[0] != 127 || body[1] != 128 ||
		response.Header.Get("Content-Range") != "bytes 1-2/4" {
		t.Fatalf("range proxy = %d %v %v", response.StatusCode, body,
			response.Header)
	}

	// 旧五格 base64 旗标与 net.stream 对象形态。
	for query, want := range map[string]string{
		"?type=b64":    "hi",
		"?type=stream": "\x01\x02\x03",
	} {
		response, err = http.Get(base + query)
		if err != nil {
			t.Fatal(err)
		}
		body, _ = io.ReadAll(response.Body)
		_ = response.Body.Close()
		if string(body) != want {
			t.Fatalf("%s body = %q, want %q", query, body, want)
		}
	}
}

func TestCatvodProxyOldJs2Proxy(t *testing.T) {
	_, proxyURL := catvodProxyProvider(t, catvodProxyOldSpider)
	response, err := http.Get(proxyURL)
	if err != nil {
		t.Fatal(err)
	}
	body, _ := io.ReadAll(response.Body)
	_ = response.Body.Close()
	if string(body) != "old:https://cdn.example.invalid/old.m3u8" {
		t.Fatalf("old proxy body = %q", body)
	}
}

// 监听被挂起回收失效后，ensure 不再返回缓存的死端口：
// 探活失败重启自愈，新端口可达。
func TestCatvodProxyServerHealsAfterListenerDies(t *testing.T) {
	p, _ := catvodProxyProvider(t, catvodProxySpider)
	port, err := p.ensureCatvodProxyServer()
	if err != nil || port == 0 {
		t.Fatalf("ensure = %d, %v", port, err)
	}
	// 模拟监听死亡：关底层服务，缓存端口保留。
	p.proxyMu.Lock()
	_ = p.proxyServer.Close()
	p.proxyMu.Unlock()

	healed, err := p.ensureCatvodProxyServer()
	if err != nil || healed == 0 {
		t.Fatalf("healed ensure = %d, %v", healed, err)
	}
	if !probeCatvodListener("127.0.0.1:" + strconv.Itoa(healed)) {
		t.Fatalf("healed port %d not reachable", healed)
	}
	// 新基址经 catvodProxyBase 下发且可达。
	base, _, err := p.catvodProxyBase(true)
	if err != nil || !strings.Contains(base, strconv.Itoa(healed)) {
		t.Fatalf("base = %q, %v", base, err)
	}
	defer p.shutdown()
}
