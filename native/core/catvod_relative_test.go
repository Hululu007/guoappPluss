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
