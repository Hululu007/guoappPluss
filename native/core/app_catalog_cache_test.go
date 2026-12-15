package core

import (
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func catalogCacheTestEngine(t *testing.T) *nativeEngine {
	t.Helper()
	base := t.TempDir()
	directory := filepath.Join(base, "data")
	cache := filepath.Join(base, "cache")
	for _, folder := range []string{directory, cache} {
		if err := os.MkdirAll(folder, 0700); err != nil {
			t.Fatal(err)
		}
	}
	downloader := &Downloader{providers: map[string]Provider{}}
	return &nativeEngine{
		directory:      directory,
		cacheDirectory: cache,
		downloader:     downloader,
		covers:         newNativeCoverCache(cache, downloader),
		catalogs:       map[string][]LibraryDrama{},
		catalogStates:  map[string]nativeCatalogState{},
	}
}

func bulkyCatalog(source string, count, descBytes int) []LibraryDrama {
	items := make([]LibraryDrama, count)
	desc := strings.Repeat("x", descBytes)
	for i := range items {
		items[i] = LibraryDrama{
			ID:          fmt.Sprintf("%s:%d", source, i),
			Source:      source,
			Title:       "剧",
			Description: desc,
		}
	}
	return items
}

func TestEvictCatalogsBySourceLRU(t *testing.T) {
	engine := catalogCacheTestEngine(t)
	now := time.Now()
	// 三个源各约 13MiB，合计超 32MiB 上限：最久未用的整组淘汰，
	// 含其分类目录与推荐状态；最近用的保留。
	for _, spec := range []struct {
		source string
		age    time.Duration
	}{
		{"oldsrc", 2 * time.Hour},
		{"midsrc", time.Hour},
		{"newsrc", 0},
	} {
		engine.catalogs[spec.source] = bulkyCatalog(spec.source, 800, 16<<10)
		engine.catalogStates[spec.source] = nativeCatalogState{
			UpdatedAt: now.Add(-spec.age), Page: 1, HasMore: true,
		}
	}
	engine.catalogs["oldsrc|cat1"] = bulkyCatalog("oldsrc", 3, 16)
	engine.catalogs["oldsrc|recommendation:find_drama"] = bulkyCatalog("oldsrc", 3, 16)
	engine.recommendations = map[string]nativeRecommendationState{
		"oldsrc|recommendation:find_drama": {Page: 1, HasMore: true},
	}

	engine.mu.Lock()
	engine.evictCatalogsLocked()
	engine.mu.Unlock()

	if _, ok := engine.catalogs["oldsrc"]; ok {
		t.Fatal("最久未用的源应被整组淘汰")
	}
	if _, ok := engine.catalogs["oldsrc|cat1"]; ok {
		t.Fatal("被淘汰源的分类目录应一并清除")
	}
	if _, ok := engine.recommendations["oldsrc|recommendation:find_drama"]; ok {
		t.Fatal("被淘汰源的推荐状态应一并清除")
	}
	if len(engine.catalogs["midsrc"]) != 800 || len(engine.catalogs["newsrc"]) != 800 {
		t.Fatalf("最近使用的源不应被淘汰: mid=%d new=%d",
			len(engine.catalogs["midsrc"]), len(engine.catalogs["newsrc"]))
	}
	// 淘汰后能正常落盘，不再因超限永久保存失败。
	if err := engine.flushCatalogDiskWrite(); err != nil {
		t.Fatalf("淘汰后落盘失败: %v", err)
	}
	info, err := os.Stat(filepath.Join(engine.cacheDirectory, "catalogs.json"))
	if err != nil {
		t.Fatal(err)
	}
	if info.Size() > nativeCatalogMaxBytes {
		t.Fatalf("落盘文件 %d 字节仍超上限 %d", info.Size(), nativeCatalogMaxBytes)
	}
}

func TestEvictCatalogsTrimsSingleOversizedSource(t *testing.T) {
	engine := catalogCacheTestEngine(t)
	engine.catalogs["bigsrc"] = bulkyCatalog("bigsrc", 3000, 16<<10)
	engine.catalogStates["bigsrc"] = nativeCatalogState{
		UpdatedAt: time.Now(), Page: 1, HasMore: true,
	}

	engine.mu.Lock()
	engine.evictCatalogsLocked()
	engine.mu.Unlock()

	items := engine.catalogs["bigsrc"]
	if len(items) == 0 || len(items) >= 3000 {
		t.Fatalf("单源超限应裁剪条目，剩余 %d", len(items))
	}
	if items[0].ID != "bigsrc:0" {
		t.Fatalf("目录裁尾部应保留头部新条目，首条为 %s", items[0].ID)
	}
	if err := engine.flushCatalogDiskWrite(); err != nil {
		t.Fatalf("裁剪后落盘失败: %v", err)
	}
}

func TestClearCacheClearsMemoryAndSaveError(t *testing.T) {
	base := t.TempDir()
	engine := testDataEngine(t,
		filepath.Join(base, "data"),
		filepath.Join(base, "data", "cache"),
		filepath.Join(base, "data", "downloads"))
	engine.downloader = &Downloader{providers: map[string]Provider{}}
	engine.catalogs = map[string][]LibraryDrama{
		"hongguo": {{ID: "hongguo:1", Source: "hongguo", Title: "旧剧"}},
	}
	engine.catalogStates = map[string]nativeCatalogState{
		"hongguo": {UpdatedAt: time.Now(), Page: 1},
	}
	engine.catalogSaveError = errNativeCatalogLimit
	engine.catalogSaveFailures = 3
	engine.catalogSaveRetryAt = time.Now().Add(time.Hour)
	engine.searchCache = map[string]nativeSearchEntry{"hongguo:1": {title: "旧剧"}}
	writeDataFile(t, filepath.Join(engine.cacheDirectory, "catalogs.json"))

	if err := engine.clearCache(); err != nil {
		t.Fatal(err)
	}
	if len(engine.catalogs) != 0 || len(engine.catalogStates) != 0 {
		t.Fatal("清缓存应同步清内存剧库")
	}
	if engine.catalogSaveError != nil || engine.catalogSaveFailures != 0 ||
		!engine.catalogSaveRetryAt.IsZero() {
		t.Fatal("清缓存应清保存错误标记与退避窗口，否则无法自愈")
	}
	if len(engine.searchCache) != 0 {
		t.Fatal("清缓存应清搜索文本缓存")
	}
	// 自愈：清完立刻能重新保存并落盘，不被旧错误挡住。
	result := nativeCatalogResult{
		Items: []LibraryDrama{{ID: "hongguo:2", Source: "hongguo", Title: "新剧"}},
		Page:  1,
	}
	if err := engine.saveCatalogCache("hongguo", &result); err != nil {
		t.Fatal(err)
	}
	if err := engine.flushCatalogDiskWrite(); err != nil {
		t.Fatalf("清缓存后重新落盘失败: %v", err)
	}
	body, err := os.ReadFile(filepath.Join(engine.cacheDirectory, "catalogs.json"))
	if err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(string(body), "hongguo:2") ||
		strings.Contains(string(body), "hongguo:1") {
		t.Fatalf("清缓存后应只有新数据: %s", body)
	}
}

func TestCatalogSaveRetryBackoff(t *testing.T) {
	if catalogSaveBackoff(1) != 5*time.Second ||
		catalogSaveBackoff(2) != 10*time.Second ||
		catalogSaveBackoff(3) != 20*time.Second ||
		catalogSaveBackoff(30) != 5*time.Minute {
		t.Fatal("退避间隔应 5s 起翻倍、封顶 5 分钟")
	}
	engine := catalogCacheTestEngine(t)
	engine.catalogSaveError = errors.New("disk full")
	engine.catalogSaveFailures = 2
	engine.catalogSaveRetryAt = time.Now().Add(time.Minute)
	if retried, err := engine.retryCatalogSave(); retried || err != nil {
		t.Fatalf("退避窗口内不应重试: retried=%v err=%v", retried, err)
	}
	engine.catalogSaveRetryAt = time.Now().Add(-time.Second)
	if retried, err := engine.retryCatalogSave(); !retried || err != nil {
		t.Fatalf("退避到期应重试并成功: retried=%v err=%v", retried, err)
	}
	if engine.catalogSaveError != nil || engine.catalogSaveFailures != 0 {
		t.Fatal("重试成功应清错误标记与失败计数")
	}
}

func TestSaveCatalogCacheDebouncesDiskWrite(t *testing.T) {
	engine := catalogCacheTestEngine(t)
	result := nativeCatalogResult{
		Items: []LibraryDrama{{ID: "hongguo:1", Source: "hongguo", Title: "甲"}},
		Page:  1,
	}
	if err := engine.saveCatalogCache("hongguo", &result); err != nil {
		t.Fatal(err)
	}
	// 防抖：保存返回时不立即写盘（取消定时器后确定性断言）。
	engine.cancelPendingCatalogFlush()
	if _, err := os.Stat(filepath.Join(engine.cacheDirectory, "catalogs.json")); !os.IsNotExist(err) {
		t.Fatalf("防抖期内不应已落盘: %v", err)
	}
	if err := engine.flushCatalogDiskWrite(); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(filepath.Join(engine.cacheDirectory, "catalogs.json")); err != nil {
		t.Fatalf("flush 后应已落盘: %v", err)
	}
	// 定时器路径：防抖到期自动落盘新数据。
	result2 := nativeCatalogResult{
		Items: []LibraryDrama{{ID: "hongguo:2", Source: "hongguo", Title: "乙"}},
		Page:  1,
	}
	if err := engine.saveCatalogCache("hongguo", &result2); err != nil {
		t.Fatal(err)
	}
	deadline := time.Now().Add(3 * time.Second)
	for {
		body, _ := os.ReadFile(filepath.Join(engine.cacheDirectory, "catalogs.json"))
		if strings.Contains(string(body), "hongguo:2") {
			break
		}
		if time.Now().After(deadline) {
			t.Fatal("防抖到期未自动落盘")
		}
		time.Sleep(50 * time.Millisecond)
	}
}
