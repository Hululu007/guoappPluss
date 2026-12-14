package core

import (
	"context"
	"crypto/sha256"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

const idjTestPluginCode = `
const BASE = "https://api.example.invalid";
async function home() {
  const resp = await host.http.get(BASE + "/home", {headers: {"X-Test": "1"}});
  const data = JSON.parse(resp.body);
  return {categories: [{id: "movie", name: "电影"}],
    items: [{id: "v1", title: data.title, cover: "https://img.example.invalid/1.jpg", remarks: "更新至 2 集"}]};
}
async function category(arg) {
  return {items: [{id: "v1", title: "演示剧" + arg.id}], page: arg.page, hasMore: false};
}
async function search(arg) {
  return {items: [{id: "v1", title: arg.keyword + "之作"}], page: arg.page, hasMore: false};
}
async function detail(arg) {
  return {id: arg.id, title: "演示剧", cover: "", desc: "简介", year: "2026",
    lines: [{name: "主线", episodes: [{id: "play$1#x", name: "第1集"}]}]};
}
async function play(arg) {
  if (arg.episodeId !== "play$1#x") throw host.error("E_PARSE", "episodeId 异常 " + arg.episodeId);
  const decoded = host.codec.base64Decode("aGVsbG8=", {to: "utf8"});
  if (decoded !== "hello") throw new Error("codec 异常");
  return {streams: [{url: "https://media.example.invalid/1.m3u8", format: "hls",
    headers: {Referer: "https://example.invalid/"}}]};
}
export default {home, category, search, detail, play};
`

func idjTestPackage(version string) string {
	sum := sha256.Sum256([]byte(idjTestPluginCode))
	pack := map[string]any{
		"manifest": map[string]any{
			"schema": 1, "id": "com.idj.demo", "name": "演示插件",
			"version": version, "type": "video", "adult": false,
			"entry": "main.js", "capabilities": []string{"home", "category", "search", "detail", "play"},
			"permissions": map[string]any{"http": []string{"api.example.invalid"}},
			"integrity": map[string]any{"files": map[string]string{
				"main.js": "sha256-" + base64.StdEncoding.EncodeToString(sum[:]),
			}},
		},
		"files": map[string]string{"main.js": idjTestPluginCode},
	}
	raw, _ := json.Marshal(pack)
	return string(raw)
}

func TestIdjSubscriptionSynthesizesSites(t *testing.T) {
	engine := &nativeEngine{downloader: &Downloader{cfg: Config{dataDir: t.TempDir()}}}
	result, err := engine.catvodSites(context.Background(), "", `{
		"name": "全部源",
		"plugins": [
			{"id": "com.idj.demo", "name": "演示插件", "manifest": "https://example.invalid/demo.idjplugin", "type": "video", "adult": false, "version": "1.0.0"},
			{"id": "com.idj.adult", "name": "限制插件", "manifest": "https://example.invalid/a.idjplugin", "type": "shortdrama", "adult": true, "version": "1.0.0"},
			{"id": "com.idj.comic", "name": "漫画插件", "manifest": "https://example.invalid/c.idjplugin", "type": "comic", "adult": false, "version": "1.0.0"}
		],
		"cms": [{"name": "采集站", "api": "https://cms.example.invalid/api.php/provide/vod/"}]
	}`)
	if err != nil {
		t.Fatal(err)
	}
	sites := result["sites"].([]catvodSite)
	if len(sites) != 4 {
		t.Fatalf("sites = %+v", sites)
	}
	if !sites[0].Supported || !sites[0].Idj || !sites[0].Subscription || sites[0].Adult {
		t.Fatalf("demo site = %+v", sites[0])
	}
	if !sites[1].Supported || !sites[1].Adult {
		t.Fatalf("adult site should be supported but marked: %+v", sites[1])
	}
	if sites[2].Supported || !strings.Contains(sites[2].Reason, "漫画") {
		t.Fatalf("comic site = %+v", sites[2])
	}
	if sites[3].Type != 4 || !sites[3].Supported || !sites[3].Subscription {
		t.Fatalf("cms site = %+v", sites[3])
	}
}

func TestNoSitesFormatsGetExplicitSites(t *testing.T) {
	engine := &nativeEngine{downloader: &Downloader{cfg: Config{dataDir: t.TempDir()}}}
	result, err := engine.catvodSites(context.Background(), "",
		`{"urls":[{"name":"仓库一","url":"https://example.invalid/one.json"}]}`)
	if err != nil {
		t.Fatal(err)
	}
	sites := result["sites"].([]catvodSite)
	if len(sites) != 1 || sites[0].Supported || !strings.Contains(sites[0].Reason, "多仓") {
		t.Fatalf("multi-repo sites = %+v", sites)
	}
	result, err = engine.catvodSites(context.Background(), "",
		`{"lives":[{"name":"直播","url":"https://example.invalid/live.m3u"}]}`)
	if err != nil {
		t.Fatal(err)
	}
	sites = result["sites"].([]catvodSite)
	if len(sites) != 1 || sites[0].Supported || !strings.Contains(sites[0].Reason, "直播") {
		t.Fatalf("lives sites = %+v", sites)
	}
	// 单个插件包粘贴文本也能识别。
	result, err = engine.catvodSites(context.Background(), "", idjTestPackage("1.0.0"))
	if err != nil {
		t.Fatal(err)
	}
	sites = result["sites"].([]catvodSite)
	if len(sites) != 1 || !sites[0].Idj || sites[0].Key != "com.idj.demo" {
		t.Fatalf("single plugin sites = %+v", sites)
	}
}

func TestIdjPluginInstallAndPlay(t *testing.T) {
	version := "1.0.0"
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		fmt.Fprint(w, idjTestPackage(version))
	}))
	defer server.Close()
	engine := &nativeEngine{
		downloader: &Downloader{
			cfg: Config{dataDir: t.TempDir()}, client: server.Client(),
		},
		cacheDirectory: t.TempDir(),
	}
	raw := fmt.Sprintf(`{"key":"com.idj.demo","name":"演示插件","type":3,`+
		`"api":%q,"idj":true,"idjType":"video","subscription":true,"searchable":1}`,
		server.URL+"/demo.idjplugin")
	info, err := engine.prepareCatvodSite(context.Background(), json.RawMessage(raw))
	if err != nil {
		t.Fatal(err)
	}
	if info.ID != catvodModuleID("com.idj.demo") || info.Version != "1.0.0" || info.Adult {
		t.Fatalf("info = %+v", info)
	}
	if _, err := engine.installModule(info.Token); err != nil {
		t.Fatal(err)
	}
	directory := filepath.Join(engine.downloader.moduleRoot(), info.ID)
	module, err := readModule(directory)
	if err != nil {
		t.Fatal(err)
	}
	if module.manifest.Catvod == nil || !module.manifest.Catvod.Idj {
		t.Fatalf("manifest catvod = %+v", module.manifest.Catvod)
	}
	host := &catvodTestHost{}
	host.state = map[string][]byte{}
	// host.http 走模块网络面：catvodTestHost.Fetch 回罐装 JSON。
	p := module.provider(host)
	ctx := context.Background()
	categories, err := p.Categories(ctx, false)
	if err != nil || len(categories) != 1 || categories[0].Name != "电影" {
		t.Fatalf("categories = %+v, %v", categories, err)
	}
	drama, chapters, err := p.Detail(ctx, "v1")
	if err != nil || drama.Title != "演示剧" || len(chapters) != 1 {
		t.Fatalf("detail = %+v, %+v, %v", drama, chapters, err)
	}
	media, err := p.ResolveMedia(ctx, Task{Chapter: chapters[0]})
	if err != nil || !strings.HasSuffix(media.URL, "1.m3u8") {
		t.Fatalf("media = %+v, %v", media, err)
	}
	// 刷新：新版插件包拉下来更新，不误报订阅站点消失。
	version = "1.0.1"
	result, err := engine.catvodRefresh(ctx, info.ID, true, "")
	if err != nil || !result.Updated {
		t.Fatalf("refresh = %+v, %v", result, err)
	}
	updated, err := readModuleManifest(directory)
	if err != nil || updated.manifest.Version != "1.0.1" {
		t.Fatalf("updated manifest = %+v, %v", updated.manifest, err)
	}
	_ = os.RemoveAll(directory)
}

func TestIdjPackageDirectInstall(t *testing.T) {
	engine := &nativeEngine{
		downloader:     &Downloader{cfg: Config{dataDir: t.TempDir()}},
		cacheDirectory: t.TempDir(),
	}
	file := filepath.Join(t.TempDir(), "demo.idjplugin")
	if err := os.WriteFile(file, []byte(idjTestPackage("2.0.0")), 0o600); err != nil {
		t.Fatal(err)
	}
	info, err := engine.prepareModule(context.Background(), file, "", "", false)
	if err != nil {
		t.Fatal(err)
	}
	if info.Name != "演示插件" || info.Version != "2.0.0" {
		t.Fatalf("info = %+v", info)
	}
	if _, err := engine.installModule(info.Token); err != nil {
		t.Fatal(err)
	}
}
