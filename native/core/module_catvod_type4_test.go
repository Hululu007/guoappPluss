package core

import (
	"context"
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

const catvodType4Manifest = `{"id":"catvod-cms","name":"演示接口站","version":"1.0.0",` +
	`"runtime":"catvod-js","api":1,"adult":false,"hosts":[],` +
	`"capabilities":["search"],"allowEmptyCatalog":true,` +
	`"catvod":{"siteKey":"cms","type":4,` +
	`"apiUrl":"https://cms.example.invalid/api.php/provide/vod/",` +
	`"searchable":1,"filterable":1,"ext":{"headers":{"X-Token":"demo"},` +
	`"filters":{"1":[{"key":"area","name":"地区","value":[` +
	`{"n":"全部","v":""},{"n":"大陆","v":"大陆"}]}]}}}}`

type catvodType4Host struct {
	moduleTestHost
}

func (host *catvodType4Host) Fetch(_ context.Context, request HTTPRequest) (HTTPResponse, error) {
	host.requests = append(host.requests, request)
	parsed, _ := url.Parse(request.URL)
	query := parsed.Query()
	var body string
	switch {
	case query.Get("ac") == "detail" && query.Get("ids") != "":
		body = `{"code":1,"page":1,"pagecount":1,"limit":20,"total":1,"list":[{` +
			`"vod_id":101,"vod_name":"演示剧","vod_pic":"/pic/101.jpg",` +
			`"vod_remarks":"更新至2集","vod_content":"<p>简介</p>","vod_year":"2026",` +
			`"vod_play_from":"线路一$$$线路二",` +
			`"vod_play_url":"第1集$https://media.example.invalid/1.m3u8#第2集$https://media.example.invalid/2.m3u8` +
			`$$$第1集$https://backup.example.invalid/1.mp4"}]}`
	case query.Get("wd") != "":
		body = `{"code":1,"page":1,"pagecount":1,"limit":20,"total":1,"list":[{` +
			`"vod_id":101,"vod_name":"` + query.Get("wd") + `之作","vod_pic":"https://img.example.invalid/101.jpg"}]}`
	case query.Get("t") != "":
		body = `{"code":1,"page":` + query.Get("pg") + `,"pagecount":3,"limit":20,"total":55,"list":[{` +
			`"vod_id":101,"vod_name":"演示剧","vod_pic":"/pic/101.jpg","vod_remarks":"更新至2集"}]}`
	default:
		body = `{"code":1,"page":1,"pagecount":3,"limit":20,"total":55,` +
			`"class":[{"type_id":1,"type_name":"电影","type_pid":0},` +
			`{"type_id":2,"type_name":"剧集","type_pid":0}],"list":[{` +
			`"vod_id":101,"vod_name":"演示剧","vod_pic":"/pic/101.jpg"}]}`
	}
	return HTTPResponse{Status: 200, Header: map[string][]string{},
		Body: []byte(body), URL: request.URL}, nil
}

func TestCatvodType4FiveEntries(t *testing.T) {
	directory := writeTestModule(t, catvodType4Manifest, catvodType4Adapter)
	module, err := readModule(directory)
	if err != nil {
		t.Fatal(err)
	}
	host := &catvodType4Host{}
	host.state = map[string][]byte{}
	p := module.provider(host)
	ctx := context.Background()

	categories, err := p.Categories(ctx, false)
	if err != nil || len(categories) != 2 || categories[0].ID != "1" ||
		categories[0].Name != "电影" || len(categories[0].Filters) != 1 ||
		categories[0].Filters[0].Key != "area" {
		t.Fatalf("categories = %+v, %v", categories, err)
	}
	dramas, more, err := p.CatalogPage(ctx, 2, "1")
	if err != nil || !more || len(dramas) != 1 || dramas[0].Title != "演示剧" ||
		dramas[0].ID != "catvod-cms:101" {
		t.Fatalf("catalog = %+v, more %v, %v", dramas, more, err)
	}
	searcher, ok := providerAs[Searcher](p)
	if !ok {
		t.Fatal("search capability missing")
	}
	found, _, err := searcher.Search(ctx, 1, "演示")
	if err != nil || len(found) != 1 || found[0].Title != "演示之作" {
		t.Fatalf("search = %+v, %v", found, err)
	}
	drama, chapters, err := p.Detail(ctx, "101")
	if err != nil || drama.Title != "演示剧" || len(chapters) != 2 ||
		chapters[1].Title != "第2集" {
		t.Fatalf("detail = %+v, %+v, %v", drama, chapters, err)
	}
	detailer, ok := providerAs[LineDetailer](p)
	if !ok {
		t.Fatal("line detailer capability missing")
	}
	_, lines, err := detailer.DetailLines(ctx, "101")
	if err != nil || len(lines) != 2 || lines[0].Name != "线路一" ||
		lines[1].Name != "线路二" || len(lines[1].Chapters) != 1 {
		t.Fatalf("lines = %+v, %v", lines, err)
	}
	media, err := p.ResolveMedia(ctx, Task{Chapter: lines[1].Chapters[0]})
	if err != nil || media.URL != "https://backup.example.invalid/1.mp4" ||
		media.Referer != "https://cms.example.invalid/" {
		t.Fatalf("media = %+v, %v", media, err)
	}
	// 请求参数与自定义头：ac/t/pg/wd/ids 齐全，ext headers 透传。
	joined := ""
	for _, request := range host.requests {
		joined += request.URL + "\n"
		if request.Header["X-Token"] != "demo" {
			t.Fatalf("ext header missing: %+v", request.Header)
		}
		if !request.PublicNetworkOnly {
			t.Fatalf("type4 请求应走公网校验：%+v", request)
		}
	}
	for _, want := range []string{"ac=list", "t=1", "pg=2", "wd=", "ac=detail", "ids=101"} {
		if !strings.Contains(joined, want) {
			t.Fatalf("requests missing %q:\n%s", want, joined)
		}
	}
}

func TestCatvodType4ClassifyAndPrepare(t *testing.T) {
	base, _ := url.Parse("https://example.com/config.json")
	sites := []catvodSite{
		{Key: "cms4", Name: "接口站", Type: 4, API: "https://cms.example.invalid/api.php/provide/vod/"},
		{Key: "rel4", Name: "相对接口站", Type: 4, API: "./api.php/provide/vod/"},
		{Key: "xml", Name: "XML站", Type: 0, API: "https://example.com/api.php"},
		{Key: "cms1", Name: "CMS1站", Type: 1, API: "https://example.com/api.php"},
		{Key: "other", Name: "其他站", Type: 2, API: "https://example.com/api"},
		{Key: "bad4", Name: "坏接口站", Type: 4, API: "ftp://example.com/api"},
	}
	for index := range sites {
		classifyCatvodSite(&sites[index], base)
	}
	if !sites[0].Supported || sites[0].searchableValue() != 1 {
		t.Fatalf("type4 site = %+v", sites[0])
	}
	if !sites[1].Supported || sites[1].API != "https://example.com/api.php/provide/vod/" {
		t.Fatalf("relative type4 site = %+v", sites[1])
	}
	for _, site := range sites[2:] {
		if site.Supported || !strings.Contains(site.Reason, "仅支持 JS 与 type4") &&
			!strings.Contains(site.Reason, "type4 接口地址") {
			t.Fatalf("应跳过并说明：%+v", site)
		}
	}
	// searchable 显式 0 时尊重配置，不强开搜索。
	off := 0
	if (catvodSite{Type: 4, Searchable: &off}).searchableValue() != 0 {
		t.Fatal("searchable=0 应尊重")
	}

	// prepare 不下载代码：接口域名不可达也应生成内置适配器模块包。
	engine := &nativeEngine{
		downloader:     &Downloader{cfg: Config{dataDir: t.TempDir()}},
		cacheDirectory: t.TempDir(),
	}
	raw, _ := json.Marshal(map[string]any{
		"key": "cms4", "name": "接口站", "type": 4,
		"api": "https://cms.example.invalid/api.php/provide/vod/",
	})
	info, err := engine.prepareCatvodSite(context.Background(), raw)
	if err != nil || info.Token == "" || info.ID != "catvod-cms4" {
		t.Fatalf("prepare type4 = %+v, %v", info, err)
	}
	packed := filepath.Join(engine.cacheDirectory, modulePackageFolder, info.Token+".zip")
	if _, err := os.Stat(packed); err != nil {
		t.Fatal(err)
	}
}

func TestCatvodType4RefreshFromSubscription(t *testing.T) {
	var server *httptest.Server
	server = httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		fmt.Fprintf(w, `{"sites":[{"key":"cms","name":"新接口站","type":4,`+
			`"api":"https://new.example.invalid/api.php/provide/vod/"}]}`)
	}))
	defer server.Close()
	engine := &nativeEngine{downloader: &Downloader{
		cfg: Config{dataDir: t.TempDir()}, client: server.Client(),
	}}
	directory := filepath.Join(engine.downloader.moduleRoot(), "catvod-cms")
	if err := os.MkdirAll(directory, 0o700); err != nil {
		t.Fatal(err)
	}
	manifest := strings.Replace(catvodType4Manifest, `"searchable":1,`,
		fmt.Sprintf(`"searchable":1,"configUrl":"%s/config.json","codeHash":"%s",`,
			server.URL, catvodCodeHash([]byte(catvodType4Adapter))), 1)
	for name, content := range map[string]string{
		moduleManifest: manifest, moduleEntry: catvodType4Adapter,
	} {
		if err := os.WriteFile(filepath.Join(directory, name), []byte(content), 0o600); err != nil {
			t.Fatal(err)
		}
	}
	result, err := engine.catvodRefresh(context.Background(), "catvod-cms", true)
	if err != nil || !result.Updated || result.Name != "新接口站" {
		t.Fatalf("refresh type4 = %+v, %v", result, err)
	}
	updated, err := readModule(directory)
	if err != nil || updated.manifest.Catvod.Type != 4 ||
		updated.manifest.Catvod.APIURL != "https://new.example.invalid/api.php/provide/vod/" {
		t.Fatalf("updated manifest = %+v, %v", updated.manifest.Catvod, err)
	}
}
