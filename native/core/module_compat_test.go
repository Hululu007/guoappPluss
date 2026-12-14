package core

import (
	"archive/zip"
	"bytes"
	"context"
	"crypto/ed25519"
	"crypto/rand"
	"encoding/base64"
	"encoding/json"
	"reflect"
	"strings"
	"testing"
)

// 上游/社区模块清单的表示变体：类型宽松、别名、缺字段默认值、
// 未知字段/能力忽略，都应能导入且归一到规范形态。
func TestModuleManifestCompatVariants(t *testing.T) {
	manifest, caps, err := parseModuleManifest([]byte(`{
		"id": "Demo.Module", "title": "演示", "version": "v1.2",
		"desc": "说明", "api": "2", "adult": 0, "requires_login": "yes",
		"hosts": "https://Nav.Example.com:443/path, *.cdn.example.com",
		"capabilities": "Search, futureCap, DANMAKU",
		"skipVIPPrompt": 1, "baseURL": "https://nav.example.com",
		"unknownFutureField": {"x": 1},
		"rankings": ["hot", {"id": "hot", "name": "重复"}, {"name": "无标识"}, {"id": "new"}],
		"mediaAuthPaths": "key/"
	}`))
	if err != nil {
		t.Fatal(err)
	}
	if manifest.ID != "demo.module" || manifest.Name != "演示" ||
		manifest.Version != "1.2.0" || manifest.API != 2 ||
		manifest.Runtime != moduleRuntimeJS ||
		manifest.Adult == nil || *manifest.Adult ||
		!manifest.RequiresLogin || !manifest.SkipVIPPrompt ||
		manifest.BaseURL != "https://nav.example.com" {
		t.Fatalf("manifest = %+v", manifest)
	}
	if len(manifest.Hosts) != 2 || manifest.Hosts[0] != "nav.example.com" ||
		manifest.Hosts[1] != "*.cdn.example.com" {
		t.Fatalf("hosts = %v", manifest.Hosts)
	}
	// 未知能力 futureCap 丢弃，已知能力大小写归一；
	// mediaAuthPaths 补斜杠并补齐 mediaAuth 能力。
	if len(manifest.Capabilities) != 3 ||
		!caps[reflect.TypeFor[Searcher]()] ||
		!caps[reflect.TypeFor[DanmakuProvider]()] ||
		!caps[reflect.TypeFor[MediaAuthorizer]()] ||
		len(manifest.MediaAuthPaths) != 1 || manifest.MediaAuthPaths[0] != "/key/" {
		t.Fatalf("capabilities = %v paths=%v", manifest.Capabilities, manifest.MediaAuthPaths)
	}
	// 榜单：字符串形态认、重复与无标识丢弃、缺名用标识兜底。
	if len(manifest.Rankings) != 2 || manifest.Rankings[0].ID != "hot" ||
		manifest.Rankings[1].Name != "new" {
		t.Fatalf("rankings = %+v", manifest.Rankings)
	}

	// 缺省全套：无 name/runtime/api/adult/version 也能导入。
	minimal, _, err := parseModuleManifest([]byte(`{"id":"bare"}`))
	if err != nil || minimal.Name != "bare" || minimal.API != 1 ||
		minimal.Runtime != moduleRuntimeJS || minimal.Adult == nil || *minimal.Adult {
		t.Fatalf("minimal = %+v, %v", minimal, err)
	}
	// api 缺省但声明 api2 特性时推导为 2；显式 api1 声明
	// dynamicHosts 仍按原口径拒绝（声明自相矛盾）。
	inferred, _, err := parseModuleManifest([]byte(
		`{"id":"dyn","hosts":["nav.example.com"],"dynamicHosts":{"sources":"nav.example.com"}}`))
	if err != nil || inferred.API != 2 || inferred.DynamicHosts.Mode != dynamicHostModeDiscovered {
		t.Fatalf("inferred = %+v, %v", inferred, err)
	}
	if _, _, err := parseModuleManifest([]byte(
		`{"id":"dyn","api":1,"hosts":["nav.example.com"],"dynamicHosts":{"mode":"script"}}`)); err == nil {
		t.Fatal("explicit api1 with dynamicHosts was accepted")
	}
	// api 高于当前版本（上游新模块）接受，未知能力丢弃。
	future, _, err := parseModuleManifest([]byte(
		`{"id":"future","api":9,"capabilities":["search","teleport"]}`))
	if err != nil || future.API != 9 || len(future.Capabilities) != 1 {
		t.Fatalf("future = %+v, %v", future, err)
	}
	// BOM 前缀清单。
	if _, _, err := parseModuleManifest(append([]byte{0xEF, 0xBB, 0xBF},
		[]byte(`{"id":"bom"}`)...)); err != nil {
		t.Fatalf("bom manifest: %v", err)
	}
	// catvod 子对象变体（旧版糖果写回形态）。
	catvod, _, err := parseModuleManifest([]byte(`{
		"id":"catvod-x","runtime":"catvod","api":1,"adult":false,
		"catvod":{"key":"x","type":"3","playURL":"https://p.example/",
		"categories":"电影,电视剧","searchable":true,"configURL":"https://c.example/config.json",
		"api":"https://c.example/x.js","ext":{"a":1}}}`))
	if err != nil || catvod.Runtime != moduleRuntimeCatvod ||
		catvod.Catvod == nil || catvod.Catvod.SiteKey != "x" ||
		catvod.Catvod.Type != 3 || catvod.Catvod.Searchable != 1 ||
		len(catvod.Catvod.Categories) != 2 ||
		catvod.Catvod.ConfigURL != "https://c.example/config.json" ||
		catvod.Catvod.APIURL != "https://c.example/x.js" {
		t.Fatalf("catvod manifest = %+v, %v", catvod, err)
	}
}

// hosts 安全口径不因兼容放宽：IP/内网/公共后缀条目只丢弃
// 不授予，合法条目保留，模块不整包拒绝。
func TestModuleManifestHostsCompatKeepsSSRFGuard(t *testing.T) {
	manifest, _, err := parseModuleManifest([]byte(`{
		"id":"guard","hosts":["127.0.0.1","192.168.1.1","localhost",
		"nas.local","*.com","com","https://ok.example.com/x","",123]}`))
	if err != nil {
		t.Fatal(err)
	}
	if len(manifest.Hosts) != 1 || manifest.Hosts[0] != "ok.example.com" {
		t.Fatalf("hosts = %v", manifest.Hosts)
	}
	module := &jsModule{manifest: manifest}
	for _, host := range []string{"127.0.0.1", "192.168.1.1", "localhost", "nas.local", "anything.com"} {
		if module.allowsHost(host) {
			t.Fatalf("host %s was granted", host)
		}
	}
	if !module.allowsHost("ok.example.com") {
		t.Fatal("declared host not granted")
	}
}

// dynamicHosts 表示变体：mode 缺省推导、max 钳制、script
// 多余 sources 忽略、类型宽松；来源不在 hosts 内仍拒绝。
func TestDynamicHostsCompatVariants(t *testing.T) {
	manifest, _, err := parseModuleManifest([]byte(`{
		"id":"dyn","api":2,"hosts":["nav.example.com"],
		"dynamicHosts":{"mode":"script","max":"99","sources":["nav.example.com"],
		"https_only":"false","include_subdomains":1}}`))
	if err != nil {
		t.Fatal(err)
	}
	cfg := manifest.DynamicHosts
	if cfg.Max != dynamicHostsMaxLimit || len(cfg.Sources) != 0 ||
		cfg.httpsOnly() || !cfg.IncludeSubdomains {
		t.Fatalf("dynamicHosts = %+v", cfg)
	}
	if _, _, err := parseModuleManifest([]byte(`{
		"id":"dyn","api":2,"hosts":["other.example.com"],
		"dynamicHosts":{"mode":"discovered","sources":["nav.example.com"]}}`)); err == nil ||
		!strings.Contains(err.Error(), "须同时声明在 hosts 中") {
		t.Fatalf("source outside hosts error = %v", err)
	}
}

// 索引形态变体：顶层数组、modules 映射、items 别名、条目
// 别名/repo 完整地址/tag 无 v/大写哈希/类型宽松；单条坏
// 数据与缺哈希条目只跳该条。
func TestModuleIndexCompatVariants(t *testing.T) {
	hash := strings.Repeat("A", 64)
	entry := `{"id":"Alpha","version":"1.2","api":"2","adult":1,
		"repo":"https://github.com/Owner/Alpha.git","tag":"1.2.0",
		"sha256":{"manifest":"` + hash + `","main":"` + hash + `"},
		"futureField":true}`
	bad := `{"id":"bad","repo":"o/r","tag":"v1.0.0"}`
	for name, raw := range map[string]string{
		"array":   `[` + entry + `,` + bad + `,"oops"]`,
		"map":     `{"modules":{"alpha":` + entry + `,"bad":` + bad + `}}`,
		"items":   `{"format":"2","items":[` + entry + `]}`,
		"classic": `{"format":1,"modules":[` + entry + `]}`,
	} {
		entries, err := parseModuleIndex([]byte(raw))
		if err != nil || len(entries) != 1 {
			t.Fatalf("%s entries = %+v, %v", name, entries, err)
		}
		got := entries[0]
		if got.ID != "alpha" || got.Name != "alpha" || got.Version != "1.2.0" ||
			got.API != 2 || !got.Adult || got.Repo != "Owner/Alpha" ||
			got.Tag != "1.2.0" ||
			got.SHA256[moduleManifest] != strings.Repeat("a", 64) ||
			got.SHA256[moduleEntry] != strings.Repeat("a", 64) {
			t.Fatalf("%s entry = %+v", name, got)
		}
	}
	// tag 缺省按 v<version> 推导。
	entries, err := parseModuleIndex([]byte(
		`[{"id":"a","version":"2.0.0","repo":"o/r","sha256":{"manifest.json":"` +
			strings.Repeat("b", 64) + `","main.js":"` + strings.Repeat("b", 64) + `"}}]`))
	if err != nil || len(entries) != 1 || entries[0].Tag != "v2.0.0" {
		t.Fatalf("tag inference = %+v, %v", entries, err)
	}
}

// 签名字段别名/编码变体仍须验签通过，篡改仍拒绝。
func TestModuleIndexSignatureCompatAliases(t *testing.T) {
	public, private, err := ed25519.GenerateKey(rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	withModuleIndexKeys(t, map[string]string{"test-2026": base64.StdEncoding.EncodeToString(public)})
	signed := signedModuleIndex(t, private, "test-2026")
	var document map[string]any
	if err := json.Unmarshal(signed, &document); err != nil {
		t.Fatal(err)
	}
	signature := document["signature"].(map[string]any)
	value := signature["value"].(string)
	rawSig, err := base64.StdEncoding.DecodeString(value)
	if err != nil {
		t.Fatal(err)
	}
	document["signature"] = map[string]any{
		"alg":   "Ed25519",
		"kid":   "test-2026",
		"sig":   base64.RawURLEncoding.EncodeToString(rawSig),
		"extra": "ignored",
	}
	aliased, err := json.Marshal(document)
	if err != nil {
		t.Fatal(err)
	}
	entries, status, err := parseModuleIndexSigned(aliased, true)
	if err != nil || status != moduleIndexVerified || len(entries) != 1 {
		t.Fatalf("aliased signature = %+v, %s, %v", entries, status, err)
	}
	tampered := strings.Replace(string(aliased), "guoapp-modules/alpha", "evil/alpha", 1)
	if _, _, err := parseModuleIndexSigned([]byte(tampered), false); err == nil {
		t.Fatal("tampered aliased signature was accepted")
	}
}

// 影视配置形态变体：顶层数组、sites 映射、字段类型宽松、
// categories 字符串、ext 任意形态、lives/parses/jar 忽略、
// 单站坏数据隔离、type 缺省按 .js 推断。
func TestCatvodConfigCompatVariants(t *testing.T) {
	engine := &nativeEngine{}
	raw := `{
		"spider": "https://example.com/spider.jar",
		"wallpaper": "https://example.com/w.jpg",
		"lives": [{"name": "直播", "url": "https://example.com/live.txt"}],
		"parses": [{"name": "解析", "url": "https://example.com/?url="}],
		"flags": ["youku"],
		"sites": [
			{"key": 123, "name": "数字键", "api": "https://example.com/a.js",
			 "searchable": "true", "categories": "电影,电视剧",
			 "ext": {"token": "x"}, "jar": "https://example.com/s.jar"},
			{"name": "无键无type", "api": "https://example.com/b.mjs", "ext": "encrypted=="},
			{"key": "cms", "name": "CMS", "type": "4", "api": "https://example.com/api.php",
			 "playURL": "https://example.com/?url=", "filterable": "yes"},
			{"key": "java", "name": "Java", "type": 3, "api": "CSP_Demo"},
			"oops",
			{"key": "badtype", "name": "坏类型", "type": {"x": 1}, "api": 456}
		]
	}`
	result, err := engine.catvodSites(context.Background(), "", raw)
	if err != nil {
		t.Fatal(err)
	}
	sites := result["sites"].([]catvodSite)
	if len(sites) != 6 {
		t.Fatalf("sites = %+v", sites)
	}
	if sites[0].Key != "123" || !sites[0].Supported || sites[0].Type != 3 ||
		intValue(sites[0].Searchable) != 1 || len(sites[0].Categories) != 2 {
		t.Fatalf("site0 = %+v", sites[0])
	}
	if sites[1].Key != "无键无type" || !sites[1].Supported || sites[1].Type != 3 {
		t.Fatalf("site1 = %+v", sites[1])
	}
	if !sites[2].Supported || sites[2].Type != 4 ||
		sites[2].PlayURL != "https://example.com/?url=" ||
		sites[2].filterableValue() != 1 {
		t.Fatalf("site2 = %+v", sites[2])
	}
	if sites[3].Supported || !strings.Contains(sites[3].Reason, "Java") {
		t.Fatalf("site3 = %+v", sites[3])
	}
	if sites[4].Supported || !strings.Contains(sites[4].Reason, "格式无效") {
		t.Fatalf("site4 = %+v", sites[4])
	}
	// api 数字归一为字符串、type 对象按缺省处理，不整站报错。
	if sites[5].API != "456" {
		t.Fatalf("site5 = %+v", sites[5])
	}

	// 顶层数组与 sites 映射形态。
	for name, text := range map[string]string{
		"array": `[{"key":"a","name":"A","type":3,"api":"https://example.com/a.js"}]`,
		"map":   `{"sites":{"a":{"name":"A","type":3,"api":"https://example.com/a.js"}}}`,
		"data":  `{"data":[{"key":"a","name":"A","type":3,"api":"https://example.com/a.js"}]}`,
	} {
		result, err := engine.catvodSites(context.Background(), "", text)
		if err != nil {
			t.Fatalf("%s: %v", name, err)
		}
		sites := result["sites"].([]catvodSite)
		if len(sites) != 1 || sites[0].Key != "a" || !sites[0].Supported {
			t.Fatalf("%s sites = %+v", name, sites)
		}
	}

	// 注释 + 尾逗号 + 块注释的社区配置。
	commented := "{\n// 注释\n\"sites\": [/* 站 */ {\"key\":\"a\",\"name\":\"A\",\"type\":3,\"api\":\"https://example.com/a.js\",},],\n}"
	if decoded := decodeCatvodConfig([]byte(commented)); decoded == nil {
		t.Fatal("commented config not decoded")
	} else if result, err := engine.catvodSites(context.Background(), "", commented); err != nil ||
		len(result["sites"].([]catvodSite)) != 1 {
		t.Fatalf("commented sites = %+v, %v", result, err)
	}
}

// 模块包形态变体：深层目录、__MACOSX 垃圾、入口声明、
// index.js 入口、清单大小写。
func TestModulePackageCompatVariants(t *testing.T) {
	pack := func(files map[string]string) []byte {
		var buffer bytes.Buffer
		archive := zip.NewWriter(&buffer)
		for name, content := range files {
			writer, err := archive.Create(name)
			if err != nil {
				t.Fatal(err)
			}
			if _, err := writer.Write([]byte(content)); err != nil {
				t.Fatal(err)
			}
		}
		if err := archive.Close(); err != nil {
			t.Fatal(err)
		}
		return buffer.Bytes()
	}
	manifest := `{"id":"demo","name":"演示","version":"1.0.0","runtime":"js","api":1,"adult":false}`
	code := `module.exports = {};`
	for name, files := range map[string]map[string]string{
		"deep":        {"a/b/c/manifest.json": manifest, "a/b/c/main.js": code},
		"macosx":      {"__MACOSX/._manifest.json": "junk", "demo/manifest.json": manifest, "demo/main.js": code, "demo/.DS_Store": "junk"},
		"index-entry": {"manifest.json": manifest, "index.js": code},
		"case":        {"Manifest.JSON": manifest, "main.js": code},
		"declared":    {"manifest.json": `{"id":"demo","entry":"spider.js"}`, "spider.js": code},
		"sole-js":     {"manifest.json": manifest, "only.js": code},
		"split-dirs":  {"manifest.json": manifest, "src/main.js": code},
		"multi":       {"old/manifest.json": `{"id":"old"}`, "manifest.json": manifest, "main.js": code},
	} {
		module, err := unpackModule(pack(files))
		if err != nil || module.manifest.ID != "demo" {
			t.Fatalf("%s = %+v, %v", name, module, err)
		}
	}
	// 穿越条目不认：只有穿越路径清单时明确报错。
	if _, err := unpackModule(pack(map[string]string{
		"../manifest.json": manifest, "../main.js": code,
	})); err == nil {
		t.Fatal("traversal package was accepted")
	}
}

// 版本写法变体比较。
func TestModuleVersionCompat(t *testing.T) {
	for _, tc := range []struct {
		candidate, current string
		want               bool
	}{
		{"v1.2.1", "1.2.0", true},
		{"1.3", "1.2.9", true},
		{"2", "1.9.9", true},
		{"1.2.0-beta", "1.2.0", false},
		{"1.2", "1.2.0", false},
		{"dev", "1.0.0", false},
	} {
		if got := newerModuleVersion(tc.candidate, tc.current); got != tc.want {
			t.Fatalf("newer(%q,%q) = %v, want %v", tc.candidate, tc.current, got, tc.want)
		}
	}
	if normalizeModuleVersion("v1.2") != "1.2.0" ||
		normalizeModuleVersion("dev") != "dev" ||
		!validModuleVersion("1.2") || validModuleVersion("dev") {
		t.Fatal("version normalization mismatch")
	}
}

// 云更新清单形态变体：format 字符串/缺省、条目别名、
// 大写哈希；校验口径不变。
func TestManagedModuleReleaseCompat(t *testing.T) {
	hash := strings.Repeat("C", 64)
	release, api, found, err := parseManagedModuleRelease([]byte(
		`{"format":"2","apis":{"2":{"version":"v2.1","hash":"` + hash +
			`","signature":"c2ln","file":"m.zip"}}}`))
	if err != nil || !found || api != 2 || release.Version != "2.1.0" ||
		release.SHA256 != strings.Repeat("c", 64) || release.Path != "m.zip" {
		t.Fatalf("release = %+v api=%d found=%v err=%v", release, api, found, err)
	}
}
