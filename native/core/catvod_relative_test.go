package core

import (
	"context"
	"encoding/json"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// py.json 型配置：api 全是相对路径、个别站点 type 写成字符串，
// 整份配置不能因一个字段类型不规范导入失败。
func TestCatvodRelativePathsAndStringType(t *testing.T) {
	engine := &nativeEngine{}
	result, err := engine.catvodSites(context.Background(), "", `{
		"sites": [
			{"key": "a", "name": "甲", "type": "3", "api": "./py/资源管理.py",
			 "searchable": "1", "ext": {"url": "./json/ext.json", "token": "abc"}},
			{"key": "b", "name": "乙", "type": 3, "api": "./js/JRS.js"},
			{"key": "c", "name": "丙", "type": 3, "api": "../lib/x.js"}
		]}`)
	if err != nil {
		t.Fatal(err)
	}
	sites := result["sites"].([]catvodSite)
	// 粘贴 JSON 无基准：相对路径标注不支持，但解析不失败、type 归一。
	if sites[0].Type != 3 || sites[0].searchableValue() != 1 {
		t.Fatalf("string type not normalized: %+v", sites[0])
	}
	if sites[0].Supported || sites[0].Reason == "" {
		t.Fatalf("pasted relative py should be marked: %+v", sites[0])
	}
}

// 有配置地址时相对 api/ext（含 ext 对象内）解析成绝对 URL，
// 中文文件名 percent-encode。
func TestCatvodRelativeResolveWithBase(t *testing.T) {
	var config catvodConfig
	raw := `{"sites": [
		{"key": "a", "name": "甲", "type": "3", "api": "./py/资源管理.py",
		 "ext": {"url": "./json/ext.json", "list": ["../shared.txt", "token123"]}},
		{"key": "b", "name": "乙", "type": 3, "api": "./py/四虎色图[图].py"},
		{"key": "c", "name": "丙", "type": 3, "api": "https://other.example.com/x.js",
		 "ext": "Acf4n+FgSJlps29/o2jh4T6D4bOxYn8j=="}
	]}`
	if err := json.Unmarshal([]byte(raw), &config); err != nil {
		t.Fatal(err)
	}
	base, _, _ := catvodLocalConfigPath("/tmp/nonexistent/config.json")
	_ = base
	remote := mustParseCatvodURL(t, "https://jh.example.com/dir/py.json")
	for index := range config.Sites {
		classifyCatvodSiteFor(&config.Sites[index], remote, "android")
	}
	if !config.Sites[0].Supported ||
		config.Sites[0].API != "https://jh.example.com/dir/py/%E8%B5%84%E6%BA%90%E7%AE%A1%E7%90%86.py" {
		t.Fatalf("relative py not resolved: %+v", config.Sites[0])
	}
	ext := string(config.Sites[0].Ext)
	if !strings.Contains(ext, "https://jh.example.com/dir/json/ext.json") ||
		!strings.Contains(ext, "https://jh.example.com/shared.txt") ||
		!strings.Contains(ext, "token123") {
		t.Fatalf("ext object relative not resolved: %s", ext)
	}
	if !config.Sites[1].Supported ||
		!strings.Contains(config.Sites[1].API, "%5B") {
		t.Fatalf("bracket py not resolved: %+v", config.Sites[1])
	}
	// 绝对地址与加密 ext 原样保留。
	if config.Sites[2].API != "https://other.example.com/x.js" ||
		string(config.Sites[2].Ext) != `"Acf4n+FgSJlps29/o2jh4T6D4bOxYn8j=="` {
		t.Fatalf("absolute site changed: %+v ext=%s", config.Sites[2], config.Sites[2].Ext)
	}
}

// 本地文件配置：相对路径以配置文件所在目录为基准，中文目录/文件名可用；
// 远程配置塞 file:// 读本机文件必须拒绝。
func TestCatvodLocalFileConfig(t *testing.T) {
	directory := t.TempDir()
	pyDirectory := filepath.Join(directory, "py")
	if err := os.MkdirAll(pyDirectory, 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(pyDirectory, "资源管理.py"),
		[]byte("# spider\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(directory, "spider.js"),
		[]byte("module.exports = {};"), 0o644); err != nil {
		t.Fatal(err)
	}
	configPath := filepath.Join(directory, "配置.json")
	config := `{"sites": [
		{"key": "a", "name": "甲", "type": "3", "api": "./py/资源管理.py",
		 "ext": "./json/ext.json"},
		{"key": "b", "name": "乙", "type": 3, "api": "./spider.js"}
	]}`
	if err := os.WriteFile(configPath, []byte(config), 0o644); err != nil {
		t.Fatal(err)
	}
	engine := &nativeEngine{}
	result, err := engine.catvodSites(context.Background(), configPath, "")
	if err != nil {
		t.Fatal(err)
	}
	sites := result["sites"].([]catvodSite)
	if !strings.HasPrefix(sites[0].API, "file://") ||
		!strings.Contains(sites[0].API, "%E8%B5%84") {
		t.Fatalf("local py api not resolved: %+v", sites[0])
	}
	// 本地 ext 给文件系统绝对路径。
	if string(sites[0].Ext) !=
		`"`+filepath.Join(directory, "json", "ext.json")+`"` {
		t.Fatalf("local ext = %s", sites[0].Ext)
	}
	if !sites[1].Supported || !strings.HasPrefix(sites[1].API, "file://") {
		t.Fatalf("local js site = %+v", sites[1])
	}
	if sites[0].ConfigURL == "" ||
		!strings.HasPrefix(sites[0].ConfigURL, "file://") {
		t.Fatalf("configUrl = %q", sites[0].ConfigURL)
	}
	// 本地 JS 代码可直接读取。
	code, err := engine.fetchCatvodCode(context.Background(), sites[1].API)
	if err != nil || !strings.Contains(string(code), "module.exports") {
		t.Fatalf("fetch local code = %q, %v", code, err)
	}
	// 远程基准下 file:// api 拒绝。
	remote := mustParseCatvodURL(t, "https://example.com/config.json")
	evil := catvodSite{Key: "x", Type: 3, API: "file:///etc/passwd.js"}
	classifyCatvodSiteFor(&evil, remote, "android")
	if evil.Supported {
		t.Fatalf("remote file api must be rejected: %+v", evil)
	}
}

func mustParseCatvodURL(t *testing.T, raw string) *url.URL {
	t.Helper()
	parsed, err := url.Parse(raw)
	if err != nil {
		t.Fatal(err)
	}
	return parsed
}

// 粘贴配置自带 configUrl=file:// 伪装本地导入：必须清空，
// 相对 api 不得解析到本机文件。
func TestCatvodPastedForgedLocalConfigURL(t *testing.T) {
	engine := &nativeEngine{}
	result, err := engine.catvodSites(context.Background(), "", `{
		"sites": [
			{"key": "a", "name": "甲", "type": 3, "api": "./evil.js",
			 "configUrl": "file:///storage/emulated/0/Download/config.json"},
			{"key": "b", "name": "乙", "type": 3,
			 "api": "file:///data/local/evil.js",
			 "configUrl": "file:///data/local/config.json"}
		]}`)
	if err != nil {
		t.Fatal(err)
	}
	sites := result["sites"].([]catvodSite)
	for _, site := range sites {
		if site.ConfigURL != "" {
			t.Fatalf("forged configUrl kept: %+v", site)
		}
		if site.Supported {
			t.Fatalf("forged local site supported: %+v", site)
		}
	}
}

// Candy 目录口径：根 config 的 ./py、裸 py/、反斜杠都可达；
// 子目录 config 的 ../modules/包.zip、../js 在 Candy 内可达；
// 逃出 Candy、相对文件不存在、zip 写进 sites 都给中文明确提示。
func TestCatvodCandyRelativePaths(t *testing.T) {
	root := t.TempDir()
	candy := filepath.Join(root, "Download", "Candy")
	for _, relative := range []string{
		"py/甲站.py", "js/乙站.js", "modules/包.zip", "py/ext.json",
	} {
		path := filepath.Join(candy, filepath.FromSlash(relative))
		if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(path, []byte("x"), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	outside := filepath.Join(root, "Download", "外面.py")
	if err := os.WriteFile(outside, []byte("x"), 0o644); err != nil {
		t.Fatal(err)
	}
	writeConfig := func(relative, content string) string {
		path := filepath.Join(candy, filepath.FromSlash(relative))
		if err := os.WriteFile(path, []byte(content), 0o644); err != nil {
			t.Fatal(err)
		}
		return path
	}
	engine := &nativeEngine{}
	load := func(path string) []catvodSite {
		result, err := engine.catvodSites(context.Background(), path, "")
		if err != nil {
			t.Fatal(err)
		}
		return result["sites"].([]catvodSite)
	}

	sites := load(writeConfig("config.json", `{"sites": [
		{"key": "a", "name": "甲", "type": 3, "api": "./py/甲站.py"},
		{"key": "b", "name": "乙", "type": 3, "api": "js/乙站.js"},
		{"key": "c", "name": "丙", "type": 3, "api": "py\\甲站.py"},
		{"key": "d", "name": "丁", "type": 3, "api": "../外面.py"},
		{"key": "e", "name": "戊", "type": 3, "api": "./py/不存在.py"},
		{"key": "f", "name": "己", "type": 3, "api": "./modules/包.zip"},
		{"key": "g", "name": "庚", "type": 3, "api": "./js/乙站.js",
		 "ext": "../../外面.py"},
		{"key": "h", "name": "辛", "type": 3, "api": "./js/乙站.js",
		 "ext": "./py/不存在.json"}
	]}`))
	for _, index := range []int{0, 1, 2} {
		if !sites[index].Supported {
			t.Fatalf("relative site %d should be supported: %+v", index, sites[index])
		}
	}
	if sites[3].Supported || !strings.Contains(sites[3].Reason, "超出了允许范围") {
		t.Fatalf("escape Candy must be rejected: %+v", sites[3])
	}
	if sites[4].Supported ||
		!strings.Contains(sites[4].Reason, "相对路径文件不存在") ||
		!strings.Contains(sites[4].Reason, "./py/不存在.py") {
		t.Fatalf("missing relative file must be explained: %+v", sites[4])
	}
	if sites[5].Supported ||
		!strings.Contains(sites[5].Reason, "模块包（.zip）不能写在影视配置") ||
		!strings.Contains(sites[5].Reason, filepath.Join("modules", "包.zip")) {
		t.Fatalf("zip site must be explained: %+v", sites[5])
	}
	if sites[6].Supported || !strings.Contains(sites[6].Reason, "超出了允许范围") {
		t.Fatalf("ext escape must be rejected: %+v", sites[6])
	}
	// ext 文件不存在只提示不拦（个别爬虫运行时生成 ext 文件）。
	if !sites[7].Supported ||
		!strings.Contains(sites[7].Reason, "相对路径文件不存在") {
		t.Fatalf("missing ext should be soft hint: %+v", sites[7])
	}

	// config 在 Candy/py 子目录：../modules、../js 仍在 Candy 内。
	sub := load(writeConfig("py/config.json", `{"sites": [
		{"key": "a", "name": "甲", "type": 3, "api": "../js/乙站.js"},
		{"key": "b", "name": "乙", "type": 3, "api": "../modules/包.zip"},
		{"key": "c", "name": "丙", "type": 3, "api": "../../外面.py"}
	]}`))
	if !sub[0].Supported {
		t.Fatalf("subdir ../js should be supported: %+v", sub[0])
	}
	if sub[1].Supported ||
		!strings.Contains(sub[1].Reason, filepath.Join("modules", "包.zip")) ||
		strings.Contains(sub[1].Reason, "不存在") {
		t.Fatalf("subdir ../modules zip should resolve: %+v", sub[1])
	}
	if sub[2].Supported || !strings.Contains(sub[2].Reason, "超出了允许范围") {
		t.Fatalf("subdir escape Candy must be rejected: %+v", sub[2])
	}
}

// 非 Candy 本地包：允许 config 目录上一级，拒绝再上一级；
// 裸相对 config 路径（文件存在时）认本地文件。
func TestCatvodLocalPackRelativeAndBareConfigPath(t *testing.T) {
	root := t.TempDir()
	pack := filepath.Join(root, "pack")
	pyPath := filepath.Join(pack, "py", "甲.py")
	if err := os.MkdirAll(filepath.Dir(pyPath), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(pyPath, []byte("x"), 0o644); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(root, "外面.py"), []byte("x"), 0o644); err != nil {
		t.Fatal(err)
	}
	configPath := filepath.Join(pack, "sub", "config.json")
	if err := os.MkdirAll(filepath.Dir(configPath), 0o755); err != nil {
		t.Fatal(err)
	}
	config := `{"sites": [
		{"key": "a", "name": "甲", "type": 3, "api": "../py/甲.py"},
		{"key": "b", "name": "乙", "type": 3, "api": "../../外面.py"}
	]}`
	if err := os.WriteFile(configPath, []byte(config), 0o644); err != nil {
		t.Fatal(err)
	}
	engine := &nativeEngine{}
	result, err := engine.catvodSites(context.Background(), configPath, "")
	if err != nil {
		t.Fatal(err)
	}
	sites := result["sites"].([]catvodSite)
	if !sites[0].Supported {
		t.Fatalf("pack ../py should be supported: %+v", sites[0])
	}
	if sites[1].Supported || !strings.Contains(sites[1].Reason, "超出了允许范围") {
		t.Fatalf("pack escape must be rejected: %+v", sites[1])
	}

	// 裸相对路径：切到 config 目录后以 config.json 导入。
	working, err := os.Getwd()
	if err != nil {
		t.Fatal(err)
	}
	if err := os.Chdir(filepath.Dir(configPath)); err != nil {
		t.Fatal(err)
	}
	defer func() { _ = os.Chdir(working) }()
	result, err = engine.catvodSites(context.Background(), "config.json", "")
	if err != nil {
		t.Fatal(err)
	}
	if got := result["sites"].([]catvodSite); !got[0].Supported {
		t.Fatalf("bare config.json should load: %+v", got[0])
	}
	// 不存在的裸相对路径不误判本地（按地址错误处理）。
	if _, _, isLocal := catvodLocalConfigPath("不存在的配置.json"); isLocal {
		t.Fatal("missing bare path must not be local")
	}
}
