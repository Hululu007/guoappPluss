package core

import (
	"context"
	"fmt"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
)

// index.js.md5 型接口 + Basic Auth：md5 校验文件、同目录 index.js
// 导出 sites，相对 api 按配置地址补全。
func TestCatvodJSConfigMD5BasicAuth(t *testing.T) {
	indexJS := `
import spider from "./spider.js";
const sites = [
  {key: "demo", name: "演示站", type: 3, api: "./js/demo.js", searchable: 1, ext: {a: 1}},
  {key: "cms", name: "采集站", type: 4, api: "https://example.invalid/api.php"}
];
export default {sites, lives: []};
`
	var sawAuth bool
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		user, pass, ok := r.BasicAuth()
		if !ok || user != "u" || pass != "p" {
			w.WriteHeader(http.StatusUnauthorized)
			return
		}
		sawAuth = true
		switch r.URL.Path {
		case "/cat/index.js.md5":
			fmt.Fprint(w, catvodMD5Hex([]byte(indexJS)))
		case "/cat/index.js":
			fmt.Fprint(w, indexJS)
		default:
			w.WriteHeader(http.StatusNotFound)
		}
	}))
	defer server.Close()
	engine := &nativeEngine{downloader: &Downloader{
		cfg: Config{dataDir: t.TempDir()}, client: server.Client(),
	}}
	address := strings.Replace(server.URL, "http://", "http://u:p@", 1) + "/cat/index.js.md5"
	result, err := engine.catvodSites(context.Background(), address, "")
	if err != nil {
		t.Fatalf("catvodSites = %v", err)
	}
	if !sawAuth {
		t.Fatal("basic auth not sent")
	}
	sites, _ := result["sites"].([]catvodSite)
	if len(sites) != 2 {
		t.Fatalf("sites = %+v", sites)
	}
	if !sites[0].Supported || !strings.HasSuffix(sites[0].API, "/cat/js/demo.js") {
		t.Fatalf("js site = %+v", sites[0])
	}
	if !sites[1].Supported {
		t.Fatalf("type4 site = %+v", sites[1])
	}
}

// 导出函数 / CommonJS / 顶层 sites 三种形态都能提取。
func TestParseCatvodJSConfigForms(t *testing.T) {
	forms := []string{
		`export default () => ({sites: [{key: "a", name: "A", type: 3, api: "./a.js"}]});`,
		`module.exports = {sites: [{key: "a", name: "A", type: 3, api: "./a.js"}]};`,
		`const sites = [{key: "a", name: "A", type: 3, api: "./a.js"}];`,
		`export const config = {sites: [{key: "a", name: "A", type: 3, api: "./a.js"}]};`,
	}
	for _, form := range forms {
		raw, err := parseCatvodJSConfig([]byte(form))
		if err != nil || !strings.Contains(string(raw), `"key":"a"`) {
			t.Fatalf("form %q = %s, %v", form, raw, err)
		}
	}
	if _, err := parseCatvodJSConfig([]byte(`export default {lives: []};`)); err == nil {
		t.Fatal("empty sites accepted")
	}
	if !isCatvodJSConfigURL("https://example.invalid/cat/index.js.md5") ||
		!isCatvodJSConfigURL("https://example.invalid/cat/index.js") ||
		isCatvodJSConfigURL("https://example.invalid/tv.json") {
		t.Fatal("url detection wrong")
	}
}
