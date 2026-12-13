package core

import (
	"context"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"testing/fstest"
)

func TestBundledModulesProtectedFromDeletionAndVersions(t *testing.T) {
	example := filepath.Join("..", "module_example", "jsexample")
	manifest, err := os.ReadFile(filepath.Join(example, moduleManifest))
	if err != nil {
		t.Fatal(err)
	}
	code, err := os.ReadFile(filepath.Join(example, moduleEntry))
	if err != nil {
		t.Fatal(err)
	}
	withVersion := func(version string) []byte {
		return []byte(strings.Replace(string(manifest), `"version": "1.0.0"`, `"version": "`+version+`"`, 1))
	}
	if string(withVersion("9.9.9")) == string(manifest) {
		t.Fatal("example manifest format changed")
	}
	previous := bundledModules
	bundledModules = fstest.MapFS{
		"jsexample/" + moduleManifest: {Data: withVersion("1.2.0")},
		"jsexample/" + moduleEntry:    {Data: code},
	}
	t.Cleanup(func() { bundledModules = previous })

	server := httptest.NewServer(http.HandlerFunc(func(writer http.ResponseWriter, _ *http.Request) {
		http.Error(writer, "down", http.StatusBadGateway)
	}))
	t.Cleanup(server.Close)
	addresses := moduleIndexAddresses
	moduleIndexAddresses = []string{server.URL + "/index.json"}
	t.Cleanup(func() { moduleIndexAddresses = addresses })

	engine := &nativeEngine{downloader: &Downloader{cfg: Config{dataDir: t.TempDir()}, client: server.Client()}, cacheDirectory: t.TempDir()}
	d := engine.downloader
	t.Cleanup(func() {
		// 内置原版不可卸载，测试清理直接删文件并注销，避免污染其他测试。
		loadedModules.Lock()
		_ = os.RemoveAll(filepath.Join(d.moduleRoot(), "jsexample"))
		d.reloadModuleLocked("jsexample")
		loadedModules.Unlock()
	})
	installedVersion := func() string {
		module, err := readModule(filepath.Join(d.moduleRoot(), "jsexample"))
		if err != nil {
			return ""
		}
		return module.manifest.Version
	}

	d.loadModules()
	if installedVersion() != "1.2.0" || !nativeSourceAvailable("jsexample") {
		t.Fatalf("first launch installed %q", installedVersion())
	}

	// 内置模块不能删除：卸载内置原版直接拒绝，模块保持可用、不写移除标记。
	if _, err := engine.uninstallModule("jsexample"); err == nil {
		t.Fatal("uninstalling bundled original was allowed")
	}
	d.loadModules()
	if installedVersion() != "1.2.0" || !nativeSourceAvailable("jsexample") {
		t.Fatalf("bundled original missing after rejected uninstall: %q", installedVersion())
	}
	if d.removedBundledModules()["jsexample"] {
		t.Fatal("rejected uninstall wrote the removal mark")
	}

	// 旧版已被删掉的内置模块（移除标记 + 文件缺失）启动时自动装回并清标记。
	if err := d.markBundledRemoved("jsexample", true); err != nil {
		t.Fatal(err)
	}
	if err := os.RemoveAll(filepath.Join(d.moduleRoot(), "jsexample")); err != nil {
		t.Fatal(err)
	}
	d.loadModules()
	if installedVersion() != "1.2.0" || !nativeSourceAvailable("jsexample") {
		t.Fatalf("previously deleted bundled module was not restored: %q", installedVersion())
	}
	if d.removedBundledModules()["jsexample"] {
		t.Fatal("legacy removal mark was not cleared")
	}

	store, err := engine.moduleStore(context.Background(), "")
	items, _ := store["items"].([]moduleIndexEntry)
	if err != nil || len(items) != 1 || !items[0].Bundled || items[0].Version != "1.2.0" || store["warning"] == nil {
		t.Fatalf("store = %+v, %v", store, err)
	}
	prepared, err := engine.prepareModule(context.Background(), "", "", "jsexample", true)
	if err != nil || prepared.Version != "1.2.0" {
		t.Fatalf("prepare bundled = %+v, %v", prepared, err)
	}
	if _, err := engine.installModule(prepared.Token); err != nil {
		t.Fatal(err)
	}
	if d.removedBundledModules()["jsexample"] {
		t.Fatal("reinstall did not clear the removal mark")
	}
	if installedVersion() != "1.2.0" || !nativeSourceAvailable("jsexample") {
		t.Fatalf("reinstalling bundled module installed %q", installedVersion())
	}

	// 同名第三方替换版（清单字节与内置不一致）卸载后恢复内置原版，
	// 不写移除标记，默认站源不会彻底消失。
	loadedModules.Lock()
	err = d.writeModuleLocked("jsexample", withVersion("2.0.0"), code)
	loadedModules.Unlock()
	if err != nil {
		t.Fatal(err)
	}
	d.loadModules()
	if _, err := engine.uninstallModule("jsexample"); err != nil {
		t.Fatal(err)
	}
	if installedVersion() != "1.2.0" || !nativeSourceAvailable("jsexample") {
		t.Fatalf("bundled module was not restored after uninstalling replacement: %q", installedVersion())
	}
	if d.removedBundledModules()["jsexample"] {
		t.Fatal("uninstalling replacement wrote the removal mark")
	}

	loadedModules.Lock()
	err = d.writeModuleLocked("jsexample", withVersion("2.0.0"), code)
	loadedModules.Unlock()
	if err != nil {
		t.Fatal(err)
	}
	d.loadModules()
	if installedVersion() != "2.0.0" {
		t.Fatalf("newer user install was replaced by %q", installedVersion())
	}

	loadedModules.Lock()
	err = d.writeModuleLocked("jsexample", withVersion("1.1.0"), code)
	loadedModules.Unlock()
	if err != nil {
		t.Fatal(err)
	}
	d.loadModules()
	if installedVersion() != "1.2.0" {
		t.Fatalf("older install was not upgraded, got %q", installedVersion())
	}
}

func TestNewerModuleVersion(t *testing.T) {
	cases := []struct {
		candidate, current string
		newer              bool
	}{
		{"1.0.1", "1.0.0", true},
		{"1.10.0", "1.9.9", true},
		{"1.0.0", "1.0.0", false},
		{"1.0.0", "1.0.1", false},
		{"1.0.0", "dev", false},
		{"latest", "1.0.0", false},
	}
	for _, item := range cases {
		if got := newerModuleVersion(item.candidate, item.current); got != item.newer {
			t.Errorf("newerModuleVersion(%q, %q) = %v", item.candidate, item.current, got)
		}
	}
}
