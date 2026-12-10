package core

import (
	"context"
	"crypto/aes"
	"crypto/cipher"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

const catvodTestManifest = `{"id":"catvod-demo","name":"演示爬虫","version":"1.0.0",` +
	`"runtime":"catvod-js","api":1,"adult":false,"hosts":[],` +
	`"capabilities":["search"],"allowEmptyCatalog":true,` +
	`"catvod":{"siteKey":"demo","ext":{"media_url":"https://media.example.invalid/play.m3u8"},"searchable":1}}`

const catvodTestSpider = `
import {Spider, aesX, htmlQuery, page, sha256X} from "catvod";

export default class Demo extends Spider {
  async init(extend) {
    this.extend = JSON.parse(extend);
    this.local.set("seen", {count: 1});
  }
  homeContent(filter) {
    return {class: [{type_id: "movie", type_name: "电影"}],
      filters: filter ? {movie: [{key: "area", name: "地区",
        value: [{n: "全部", v: ""}, {n: "大陆", v: "cn"}]}]} : undefined};
  }
  async categoryContent(tid, pg, filter, extend) {
    await this.net.sleep(1);
    const data = await this.net.json("https://api.example.invalid/list");
    const rows = htmlQuery(data.html, {queries: {videos: {
      selector: "article.video",
      fields: {id: {attribute: "data-id"}, title: {selector: "h2"}},
    }}}).videos;
    const plain = aesX("GCM", false,
      "0388dace60b6a392f328c2b971b2fe78ab6e47d42cec13bdf53a67b21257bddf",
      false, "00000000000000000000000000000000",
      "000000000000000000000000", true);
    if (plain !== "AAAAAAAAAAAAAAAAAAAAAA==") throw new Error("aesX 异常");
    if (sha256X("abc") !==
        "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad") {
      throw new Error("sha256X 异常");
    }
    return page(rows.map((row) => ({
      vod_id: row.id, vod_name: row.title.trim() + (extend.area || ""), vod_pic: "",
      vod_remarks: "更新至 2 集",
    })), pg, 20);
  }
  searchContent(key, quick, pg) {
    return page([{vod_id: "demo-01", vod_name: key + "之作"}], pg, 20);
  }
  detailContent(ids) {
    return {list: [{
      vod_id: ids[0], vod_name: "演示剧", vod_content: "<p>简介</p>",
      vod_play_from: "主要线$$$备用线",
      vod_play_url: "第1集$play/1$$$第1集$play/backup-1",
    }]};
  }
  playerContent(flag, id, vipFlags) {
    if (!((flag === "主要线" && id === "play/1") ||
        (flag === "备用线" && id === "play/backup-1"))) {
      return {parse: 0, msg: "参数异常"};
    }
    return {parse: 0, url: this.extend.media_url,
      header: {Referer: "https://example.invalid/", "User-Agent": "DemoUA"}};
  }
}
`

type catvodTestHost struct {
	moduleTestHost
}

func (host *catvodTestHost) Fetch(_ context.Context, request HTTPRequest) (HTTPResponse, error) {
	host.requests = append(host.requests, request)
	body := `{"html":"<article class=\"video\" data-id=\"demo-01\"><h2> 演示剧 </h2></article>"}`
	return HTTPResponse{Status: 200, Header: map[string][]string{},
		Body: []byte(body), URL: request.URL}, nil
}

func TestCatvodSpiderFiveEntries(t *testing.T) {
	directory := writeTestModule(t, catvodTestManifest, catvodTestSpider)
	module, err := readModule(directory)
	if err != nil {
		t.Fatal(err)
	}
	host := &catvodTestHost{}
	host.state = map[string][]byte{}
	p := module.provider(host)
	ctx := context.Background()

	categories, err := p.Categories(ctx, false)
	if err != nil || len(categories) != 1 || categories[0].ID != "movie" {
		t.Fatalf("categories = %v, %v", categories, err)
	}
	dramas, more, err := p.CatalogPage(ctx, 1, "movie")
	if err != nil || more || len(dramas) != 1 || dramas[0].Title != "演示剧" ||
		dramas[0].ID != "catvod-demo:demo-01" {
		t.Fatalf("catalog = %+v, more %v, %v", dramas, more, err)
	}
	if len(host.requests) != 1 || !host.requests[0].PublicNetworkOnly {
		t.Fatalf("catvod 请求应走公网校验：%+v", host.requests)
	}
	searcher, ok := providerAs[Searcher](p)
	if !ok {
		t.Fatal("search capability missing")
	}
	found, _, err := searcher.Search(ctx, 1, "演示")
	if err != nil || len(found) != 1 || found[0].Title != "演示之作" {
		t.Fatalf("search = %+v, %v", found, err)
	}
	drama, chapters, err := p.Detail(ctx, "demo-01")
	if err != nil || drama.Title != "演示剧" || len(chapters) != 1 ||
		chapters[0].Title != "第1集" {
		t.Fatalf("detail = %+v, %+v, %v", drama, chapters, err)
	}
	detailer, ok := providerAs[LineDetailer](p)
	if !ok {
		t.Fatal("line detailer capability missing")
	}
	_, lines, err := detailer.DetailLines(ctx, "demo-01")
	if err != nil || len(lines) != 2 || lines[0].Name != "主要线" ||
		lines[1].Name != "备用线" || len(lines[1].Chapters) != 1 {
		t.Fatalf("lines = %+v, %v", lines, err)
	}
	media, err := p.ResolveMedia(ctx, Task{Chapter: lines[1].Chapters[0]})
	if err != nil || media.URL != "https://media.example.invalid/play.m3u8" {
		t.Fatalf("backup line media = %+v, %v", media, err)
	}
	media, err = p.ResolveMedia(ctx, Task{Chapter: chapters[0]})
	if err != nil || media.URL != "https://media.example.invalid/play.m3u8" ||
		media.Referer != "https://example.invalid/" ||
		media.Credentials == nil || media.Credentials.UserAgent != "DemoUA" {
		t.Fatalf("media = %+v, %v", media, err)
	}
}

func TestCatvodAddressPolicy(t *testing.T) {
	for _, raw := range []string{
		"https://example.com/a.js",
		"http://cdn.example.com:80/x",
	} {
		if _, err := catvodAddress(raw); err != nil {
			t.Fatalf("%s 应放行：%v", raw, err)
		}
	}
	for _, raw := range []string{
		"http://127.0.0.1/x",
		"http://192.168.1.1/x",
		"http://10.0.0.5:8080/x",
		"https://localhost/x",
		"https://nas.local/x",
		"https://example.com:8443/x",
		"https://user:pass@example.com/x",
		"file:///etc/passwd",
	} {
		if _, err := catvodAddress(raw); err == nil {
			t.Fatalf("%s 应拒绝", raw)
		}
	}
}

func TestCatvodConfigClassify(t *testing.T) {
	base, _ := url.Parse("https://example.com/config.json")
	sites := []catvodSite{
		{Key: "js", Name: "JS站", Type: 3, API: "./spider.js"},
		{Key: "jar", Name: "Jar站", Type: 3, API: "csp_Demo",
			Spider: "https://example.com/spider.jar;abc123"},
		{Key: "py", Name: "Py站", Type: 3, API: "https://example.com/spider.py"},
		{Key: "cms", Name: "CMS站", Type: 1, API: "https://example.com/api.php"},
	}
	// 非安卓：JS 可装，Java/Python 说明仅安卓跳过。
	for index := range sites {
		classifyCatvodSiteFor(&sites[index], base, "linux")
	}
	if !sites[0].Supported || sites[0].API != "https://example.com/spider.js" {
		t.Fatalf("js site = %+v", sites[0])
	}
	for _, site := range sites[1:] {
		if site.Supported || site.Reason == "" {
			t.Fatalf("应置灰：%+v", site)
		}
	}
	if !strings.Contains(sites[1].Reason, "仅安卓") ||
		!strings.Contains(sites[2].Reason, "仅安卓") {
		t.Fatalf("Java/Python 应说明仅安卓：%+v %+v", sites[1], sites[2])
	}
	if id := catvodModuleID("My Site!"); id != "catvod-my-site" {
		t.Fatalf("module id = %s", id)
	}
	// 中文 key 归一有损，哈希后缀与 Dart androidSpiderSiteId 对齐，
	// 不再全部撞成 catvod-site。
	if id := catvodModuleID("凝光"); id != "catvod-site-4fd5ed2d" {
		t.Fatalf("chinese module id = %s", id)
	}
	if catvodModuleID("凝光") == catvodModuleID("素笺") {
		t.Fatal("chinese keys collide")
	}
	if catvodModuleID("") != "catvod-site" {
		t.Fatal("empty key id changed")
	}
}

func TestResolveCatvodExt(t *testing.T) {
	base, _ := url.Parse("https://example.com/dir/config.json")
	cases := []struct{ ext, want string }{
		{`"./ext.json"`, `"https://example.com/dir/ext.json"`},
		{`"../ext.json"`, `"https://example.com/ext.json"`},
		{`"/ext.json"`, `"https://example.com/ext.json"`},
		{`"json/ext.json"`, `"https://example.com/dir/json/ext.json"`},
		// 加密串/token/域名/JSON 文本/纯数字原样透传，不拼配置域名。
		{`"Acf4n+FgSJlps29/o2jh4T6D4bOxYn8j=="`, `"Acf4n+FgSJlps29/o2jh4T6D4bOxYn8j=="`},
		{`"7lj763gg0939791h1l3888jig44gi291li"`, `"7lj763gg0939791h1l3888jig44gi291li"`},
		{`"1"`, `"1"`},
		{`"www.example.com"`, `"www.example.com"`},
		{`" {\"a\":1}"`, `" {\"a\":1}"`},
		{`{"a":1}`, `{"a":1}`},
		{`"https://x.com/ext.json"`, `"https://x.com/ext.json"`},
	}
	for _, item := range cases {
		site := catvodSite{Ext: json.RawMessage(item.ext)}
		resolveCatvodExt(&site, base)
		if string(site.Ext) != item.want {
			t.Fatalf("ext %s -> %s, want %s", item.ext, site.Ext, item.want)
		}
	}
}

func TestCatvodConfigClassifyAndroid(t *testing.T) {
	base, _ := url.Parse("https://example.com/dir/config.json")
	sites := []catvodSite{
		{Key: "jar", Name: "Jar站", Type: 3, API: "csp_Demo",
			Spider: "./spider.jar;abc123;deadbeef", Ext: json.RawMessage(`"./ext.json"`)},
		{Key: "ownjar", Name: "自带Jar站", Type: 3, API: "csp_Own",
			Jar: "https://cdn.example.com/own.jar;def456"},
		{Key: "nojar", Name: "无Jar站", Type: 3, API: "csp_None"},
		{Key: "py", Name: "Py站", Type: 3, API: "./spider.py"},
		{Key: "pylocal", Name: "本地Py站", Type: 3, API: "spider.py"},
		{Key: "js", Name: "JS站", Type: 3, API: "./spider.js"},
		{Key: "cms4", Name: "type4站", Type: 4, API: "https://example.com/api.php"},
	}
	for index := range sites {
		classifyCatvodSiteFor(&sites[index], base, "android")
	}
	// 配置级 spider 相对地址补全且保留 ;md5;hash 后缀，ext 同样补全。
	if !sites[0].Supported ||
		sites[0].Spider != "https://example.com/dir/spider.jar;abc123;deadbeef" ||
		string(sites[0].Ext) != `"https://example.com/dir/ext.json"` {
		t.Fatalf("android jar site = %+v ext %s", sites[0], sites[0].Ext)
	}
	if !sites[1].Supported {
		t.Fatalf("站点自带 jar 应可装：%+v", sites[1])
	}
	if sites[2].Supported || !strings.Contains(sites[2].Reason, "spider jar") {
		t.Fatalf("无 jar 应置灰说明：%+v", sites[2])
	}
	if !sites[3].Supported || sites[3].API != "https://example.com/dir/spider.py" {
		t.Fatalf("android py site = %+v", sites[3])
	}
	if !sites[4].Supported {
		t.Fatalf("有配置地址时相对 py 应补全可装：%+v", sites[4])
	}
	// 粘贴配置（无 base）时相对 .py 不是 http(s) 链接，置灰。
	local := catvodSite{Key: "py", Type: 3, API: "spider.py"}
	classifyCatvodSiteFor(&local, nil, "android")
	if local.Supported || local.Reason == "" {
		t.Fatalf("相对 py 应置灰：%+v", local)
	}
	if !sites[5].Supported || !sites[6].Supported {
		t.Fatalf("JS/type4 安卓同样可装：%+v %+v", sites[5], sites[6])
	}
}

func TestCatvodSitesSpiderDownfill(t *testing.T) {
	engine := &nativeEngine{}
	result, err := engine.catvodSites(context.Background(), "", `{
		"spider": "https://example.com/spider.jar;abc123;deadbeef",
		"sites": [
			{"key": "a", "name": "甲站", "type": 3, "api": "csp_A"},
			{"key": "b", "name": "乙站", "type": 3, "api": "csp_B",
			 "spider": "https://example.com/other.jar;def456"},
			{"key": "c", "name": "丙站", "type": 3,
			 "api": "https://example.com/spider.js"}
		]}`)
	if err != nil {
		t.Fatal(err)
	}
	sites, ok := result["sites"].([]catvodSite)
	if !ok || len(sites) != 3 {
		t.Fatalf("sites = %+v", result["sites"])
	}
	if sites[0].Spider != "https://example.com/spider.jar;abc123;deadbeef" {
		t.Fatalf("顶层 spider 应下发：%+v", sites[0])
	}
	if sites[1].Spider != "https://example.com/other.jar;def456" {
		t.Fatalf("站点自带 spider 不应被覆盖：%+v", sites[1])
	}
	if sites[2].Spider == "" {
		t.Fatalf("JS 站点 raw 也应带 spider：%+v", sites[2])
	}
}

func TestPrepareCatvodSiteRejectsAndroidKinds(t *testing.T) {
	engine := &nativeEngine{}
	for _, raw := range []string{
		`{"key":"a","name":"甲站","type":3,"api":"csp_A",` +
			`"spider":"https://example.com/spider.jar;abc123"}`,
		`{"key":"b","name":"乙站","type":3,"api":"https://example.com/spider.py"}`,
	} {
		if _, err := engine.prepareCatvodSite(
			context.Background(), json.RawMessage(raw)); err == nil ||
			!strings.Contains(err.Error(), "安卓通道") {
			t.Fatalf("Java/Python 误入 Go prepare 应报错走安卓通道：%v", err)
		}
	}
}

// TestCatvodDemoSpider 用 FongMi 官方 Demo 验证五入口；仓库外文件不存在时跳过。
func TestCatvodDemoSpider(t *testing.T) {
	path := filepath.Join("..", "..", "..", "fongmi-spider",
		"examples", "javascript", "spider.js")
	code, err := os.ReadFile(path)
	if err != nil {
		t.Skip("未找到 FongMi Demo spider.js")
	}
	directory := writeTestModule(t, catvodTestManifest, string(code))
	module, err := readModule(directory)
	if err != nil {
		t.Fatal(err)
	}
	host := &catvodTestHost{}
	host.state = map[string][]byte{}
	p := module.provider(host)
	ctx := context.Background()
	categories, err := p.Categories(ctx, false)
	if err != nil || len(categories) == 0 {
		t.Fatalf("categories = %v, %v", categories, err)
	}
	dramas, _, err := p.CatalogPage(ctx, 1, "vod_portrait")
	if err != nil || len(dramas) == 0 {
		t.Fatalf("catalog = %+v, %v", dramas, err)
	}
	drama, chapters, err := p.Detail(ctx, dramas[0].SourceID)
	if err != nil || len(chapters) == 0 || drama.Title == "" {
		t.Fatalf("detail = %+v, %d chapters, %v", drama, len(chapters), err)
	}
	media, err := p.ResolveMedia(ctx, Task{Chapter: chapters[0]})
	if err != nil || media.URL != "https://media.example.invalid/play.m3u8" {
		t.Fatalf("media = %+v, %v", media, err)
	}
}

func TestCatvodFiltersAndLegacyEncoding(t *testing.T) {
	directory := writeTestModule(t, catvodTestManifest, catvodTestSpider)
	module, err := readModule(directory)
	if err != nil {
		t.Fatal(err)
	}
	host := &catvodTestHost{}
	host.state = map[string][]byte{}
	p := module.provider(host)
	ctx := context.Background()
	categories, err := p.Categories(ctx, false)
	if err != nil || len(categories) != 1 || len(categories[0].Filters) != 1 ||
		categories[0].Filters[0].Key != "area" ||
		len(categories[0].Filters[0].Values) != 2 {
		t.Fatalf("filters = %+v, %v", categories, err)
	}
	selection, _ := json.Marshal(map[string]string{"area": "cn"})
	encoded := "movie~f~" + base64.RawURLEncoding.EncodeToString(selection)
	dramas, _, err := p.CatalogPage(ctx, 1, encoded)
	if err != nil || len(dramas) != 1 || dramas[0].Title != "演示剧cn" {
		t.Fatalf("filtered catalog = %+v, %v", dramas, err)
	}
	if got := decodeLegacyText(encodeLegacyText("中文测试", "gbk"), "gbk"); got != "中文测试" {
		t.Fatalf("gbk roundtrip = %q", got)
	}
	if got := decodeLegacyText(encodeLegacyText("繁體測試", "big5"), "big5"); got != "繁體測試" {
		t.Fatalf("big5 roundtrip = %q", got)
	}
	// local 持久化：新 provider 实例应读到落盘的 catvod: 键。
	if err := p.(*jsProvider).storeCache("catvod:seen", `{"count":2}`, 0); err != nil {
		t.Fatal(err)
	}
	reloaded := module.provider(host)
	if value, found := reloaded.(*jsProvider).cached("catvod:seen"); !found || value != `{"count":2}` {
		t.Fatalf("persistent local = %q, %v", value, found)
	}
}

func TestCatvodRefreshFromSubscription(t *testing.T) {
	spiderV2 := strings.Replace(catvodTestSpider, "演示剧", "新版剧", 1)
	var server *httptest.Server
	server = httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/config.json":
			fmt.Fprintf(w, `{"sites":[{"key":"demo","name":"演示站","type":3,`+
				`"api":"%s/spider.js","searchable":1}]}`, server.URL)
		case "/spider.js":
			fmt.Fprint(w, spiderV2)
		default:
			http.NotFound(w, r)
		}
	}))
	defer server.Close()
	dataDir := t.TempDir()
	engine := &nativeEngine{downloader: &Downloader{
		cfg: Config{dataDir: dataDir}, client: server.Client(),
	}}
	root := engine.downloader.moduleRoot()
	directory := filepath.Join(root, "catvod-demo")
	if err := os.MkdirAll(directory, 0o700); err != nil {
		t.Fatal(err)
	}
	manifest := strings.Replace(catvodTestManifest,
		`"searchable":1}}`,
		fmt.Sprintf(`"searchable":1,"configUrl":"%s/config.json",`+
			`"apiUrl":"%s/spider.js","codeHash":"old"}}`, server.URL, server.URL), 1)
	for name, content := range map[string]string{
		moduleManifest: manifest, moduleEntry: catvodTestSpider,
		catvodLocalFile: `{"catvod:keep":"1"}`,
	} {
		if err := os.WriteFile(filepath.Join(directory, name), []byte(content), 0o600); err != nil {
			t.Fatal(err)
		}
	}
	result, err := engine.catvodRefresh(context.Background(), "catvod-demo", true)
	if err != nil || !result.Updated {
		t.Fatalf("refresh = %+v, %v", result, err)
	}
	code, _ := os.ReadFile(filepath.Join(directory, moduleEntry))
	if !strings.Contains(string(code), "新版剧") {
		t.Fatal("spider code not updated")
	}
	if raw, _ := os.ReadFile(filepath.Join(directory, catvodLocalFile)); string(raw) != `{"catvod:keep":"1"}` {
		t.Fatalf("local data lost: %s", raw)
	}
	again, err := engine.catvodRefresh(context.Background(), "catvod-demo", false)
	if err != nil || !again.Skipped {
		t.Fatalf("throttled refresh = %+v, %v", again, err)
	}
}

// 接口 UA 伪装：服务端只对 okhttp UA 下发配置（摸鱼式），
// 且配置藏在图片尾部 base64（饭太硬式），导入应轮换 UA 并还原。
func TestCatvodConfigUserAgentRotation(t *testing.T) {
	config := `{"spider":"https://example.invalid/spider.jar;md5;abc","sites":[` +
		`{"key":"demo","name":"演示站","type":3,"api":"https://example.invalid/spider.js","searchable":1}]}`
	disguised := append([]byte{0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 'J', 'F', 'I', 'F', 0x00},
		[]byte(base64.StdEncoding.EncodeToString([]byte(config)))...)
	var seen []string
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		seen = append(seen, r.UserAgent())
		if !strings.HasPrefix(r.UserAgent(), "okhttp/") {
			fmt.Fprint(w, "<!doctype html><html>落地页</html>")
			return
		}
		_, _ = w.Write(disguised)
	}))
	defer server.Close()
	engine := &nativeEngine{downloader: &Downloader{
		cfg: Config{dataDir: t.TempDir()}, client: server.Client(),
	}}
	result, err := engine.catvodSites(context.Background(), server.URL+"/tv", "")
	if err != nil {
		t.Fatalf("catvodSites = %v (seen UA %v)", err, seen)
	}
	sites, _ := result["sites"].([]catvodSite)
	if len(sites) != 1 || sites[0].Key != "demo" || !sites[0].Supported {
		t.Fatalf("sites = %+v", sites)
	}
	if len(seen) == 0 || seen[0] != "okhttp/3.12.11" {
		t.Fatalf("first UA = %v, want okhttp/3.12.11 first", seen)
	}
	// 粘贴 base64 配置同样还原。
	pasted, err := engine.catvodSites(context.Background(), "",
		base64.StdEncoding.EncodeToString([]byte(config)))
	if err != nil {
		t.Fatalf("pasted base64 = %v", err)
	}
	if sites, _ := pasted["sites"].([]catvodSite); len(sites) != 1 {
		t.Fatalf("pasted sites = %+v", pasted)
	}
	// 落地页/空配置不误判。
	if decodeCatvodConfig([]byte("<html>hi</html>")) != nil {
		t.Fatal("landing page decoded as config")
	}
}

// AES 型 TVBox 配置（2423/2324）+ 中文 URL 逐段编码防双重编码。
func TestCatvod2423AndChineseURL(t *testing.T) {
	config := `{"sites":[{"key":"demo","name":"演示站","type":3,` +
		`"api":"https://example.invalid/spider.js","searchable":1}]}`
	// 按社区格式自造加密样本：密钥/IV hex 不足 16 字节以 '0' 右补。
	key := padCatvodKey([]byte("abcdef"))
	iv := padCatvodKey([]byte("iv45678901234"))
	block, err := aes.NewCipher(key)
	if err != nil {
		t.Fatal(err)
	}
	plain := []byte(config)
	padding := aes.BlockSize - len(plain)%aes.BlockSize
	for index := 0; index < padding; index++ {
		plain = append(plain, byte(padding))
	}
	cipherText := make([]byte, len(plain))
	cipher.NewCBCEncrypter(block, iv).CryptBlocks(cipherText, plain)
	encoded := "2423" + hex.EncodeToString([]byte("abcdef")) + "2324" +
		hex.EncodeToString(cipherText) + hex.EncodeToString([]byte("iv45678901234"))
	if got := decodeCatvodConfig([]byte(encoded)); string(got) != config {
		t.Fatalf("2423 decode = %s", got)
	}
	// 带 [8位]**base64 外层同样还原。
	wrapped := "abcd1234**" + base64.StdEncoding.EncodeToString([]byte(encoded))
	if got := decodeCatvodConfig([]byte(wrapped)); string(got) != config {
		t.Fatalf("wrapped 2423 decode = %s", got)
	}
	// 中文路径逐段编码，已编码段不双重编码。
	if got := normalizeCatvodURL("http://example.com/中文/剧.js?名=值"); got !=
		"http://example.com/%E4%B8%AD%E6%96%87/%E5%89%A7.js?%E5%90%8D=%E5%80%BC" {
		t.Fatalf("normalize = %s", got)
	}
	already := "http://example.com/%E4%B8%AD%E6%96%87/a.js"
	if got := normalizeCatvodURL(already); got != already {
		t.Fatalf("double encode = %s", got)
	}
}

// 旧式爬虫：assets 副作用 import + CryptoJS/req 全局 + __jsEvalReturn，
// 真机聚合短剧站即此形态，曾报 SyntaxError: Unexpected reserved word。
func TestCatvodLegacyJsEvalReturn(t *testing.T) {
	spider := "import 'assets://js/lib/crypto-js.js';\n" +
		"async function init(cfg) {}\n" +
		"async function home(filter) {\n" +
		"  return JSON.stringify({class: [{type_id: 'a', type_name: '聚合'}]});\n}\n" +
		"async function category(tid, pg, filter, extend) {\n" +
		"  const sign = CryptoJS.MD5('abc').toString(CryptoJS.enc.Hex);\n" +
		"  if (sign !== '900150983cd24fb0d6963f7d28e17f72') throw new Error('md5 ' + sign);\n" +
		"  const enc = CryptoJS.enc.Base64.stringify(CryptoJS.enc.Utf8.parse('hi'));\n" +
		"  if (CryptoJS.enc.Utf8.stringify(CryptoJS.enc.Base64.parse(enc)) !== 'hi') throw new Error('b64');\n" +
		"  if (typeof req !== 'function') throw new Error('req 缺失');\n" +
		"  return JSON.stringify({list: [{vod_id: '1', vod_name: '旧式剧'}], page: 1, pagecount: 1, limit: 20, total: 1});\n}\n" +
		"async function detail(id) { return JSON.stringify({list: [{vod_id: id, vod_name: '旧式剧', vod_play_from: '线', vod_play_url: '第1集$p1'}]}); }\n" +
		"async function play(flag, id) { return JSON.stringify({parse: 0, url: 'https://example.invalid/v.m3u8'}); }\n" +
		"async function search(wd, quick, pg) { return JSON.stringify({list: [], page: 1, pagecount: 1}); }\n" +
		"export function __jsEvalReturn() { return {init, home, category, detail, play, search}; }\n"
	directory := writeTestModule(t, catvodTestManifest, spider)
	module, err := readModule(directory)
	if err != nil {
		t.Fatal(err)
	}
	host := &catvodTestHost{}
	host.state = map[string][]byte{}
	p := module.provider(host)
	ctx := context.Background()
	categories, err := p.Categories(ctx, false)
	if err != nil || len(categories) != 1 || categories[0].ID != "a" {
		t.Fatalf("categories = %v, %v", categories, err)
	}
	dramas, _, err := p.CatalogPage(ctx, 1, "a")
	if err != nil || len(dramas) != 1 || dramas[0].Title != "旧式剧" {
		t.Fatalf("catalog = %+v, %v", dramas, err)
	}
}
