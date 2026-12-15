package core

import (
	"errors"
	"io/fs"
	"os"
	"path/filepath"
	"time"
)

func nativeTreeSize(root string) int64 {
	var total int64
	_ = filepath.WalkDir(root, func(_ string, entry fs.DirEntry, err error) error {
		if err != nil || entry.IsDir() || entry.Type()&os.ModeSymlink != 0 {
			return nil
		}
		if info, err := entry.Info(); err == nil {
			total += info.Size()
		}
		return nil
	})
	return total
}

func nativeClearDirectory(directory string) []string {
	entries, err := os.ReadDir(directory)
	if err != nil {
		if os.IsNotExist(err) {
			return nil
		}
		return []string{directory + "：" + err.Error()}
	}
	var leftover []string
	for _, entry := range entries {
		path := filepath.Join(directory, entry.Name())
		if err := os.RemoveAll(path); err != nil {
			leftover = append(leftover, path+"："+err.Error())
		}
	}
	return leftover
}

func (cache *nativeCoverCache) clear() {
	cache.scanMu.Lock()
	defer cache.scanMu.Unlock()
	cache.mu.Lock()
	defer cache.mu.Unlock()
	_ = os.RemoveAll(cache.directory)
	cache.entries = map[string]nativeCoverEntry{}
	cache.size = 0
	cache.scanned = true
	cache.dirReady = false
	cache.memory = map[string]nativeMemoryCover{}
	cache.memorySize = 0
}

func (engine *nativeEngine) cacheBytes() int64 {
	return nativeTreeSize(engine.cacheDirectory)
}

// clearCatalogMemoryLocked 清掉内存里的剧库缓存与保存错误标记：
// 只删文件不清内存时，旧条目继续展示、保存错误继续挡刷新，
// 清缓存无法自愈。providerStates 是设备/账号状态，不在此清。
// 调用方须持有 engine.mu。
func (engine *nativeEngine) clearCatalogMemoryLocked() {
	engine.catalogs = map[string][]LibraryDrama{}
	engine.catalogIndex = map[string]map[string]int{}
	engine.catalogStates = map[string]nativeCatalogState{}
	engine.categoryOptions = nil
	engine.categoryVersions = nil
	engine.recommendations = map[string]nativeRecommendationState{}
	engine.catalogTouched = map[string]time.Time{}
	engine.catalogSaveError = nil
	engine.catalogSaveFailures = 0
	engine.catalogSaveRetryAt = time.Time{}
	engine.searchCacheMu.Lock()
	engine.searchCache = nil
	engine.searchCacheMu.Unlock()
}

func (engine *nativeEngine) clearCache() error {
	engine.downloads.mu.Lock()
	root := engine.downloads.root
	engine.downloads.mu.Unlock()
	if nativePathInside(engine.cacheDirectory, engine.directory) || nativePathInside(engine.cacheDirectory, root) {
		return errors.New("缓存目录包含应用数据，无法清理")
	}
	engine.mu.Lock()
	engine.cancelPendingCatalogFlush()
	engine.catalogDiskVersion++
	catalogVersion := engine.catalogDiskVersion
	// 内存与错误标记同步清：清完下一次拉取就是干净重建，
	// 不再被旧条目/保存错误挡住（自愈）。
	engine.clearCatalogMemoryLocked()
	engine.mu.Unlock()
	engine.catalogWriteMu.Lock()
	defer engine.catalogWriteMu.Unlock()
	if catalogVersion > engine.catalogWrittenVersion {
		engine.catalogWrittenVersion = catalogVersion
	}
	if engine.downloader != nil {
		rankings := &engine.downloader.rankings
		rankings.mu.Lock()
		rankings.version++
		rankingVersion := rankings.version
		rankings.pages = map[string]RankingPage{}
		rankings.mu.Unlock()
		rankings.writeMu.Lock()
		defer rankings.writeMu.Unlock()
		if rankingVersion > rankings.writtenVersion {
			rankings.writtenVersion = rankingVersion
		}
	}
	engine.covers.clear()
	if leftover := nativeClearDirectory(engine.cacheDirectory); len(leftover) > 0 {
		return errors.New("部分缓存正在使用，未能全部清理")
	}
	return nil
}

func (engine *nativeEngine) deleteAllData() ([]string, error) {
	manager := engine.downloads
	engine.mu.Lock()
	defer engine.mu.Unlock()
	engine.cancelPendingCatalogFlush()
	engine.catalogDiskVersion++
	catalogVersion := engine.catalogDiskVersion
	engine.clearCatalogMemoryLocked()
	engine.catalogWriteMu.Lock()
	defer engine.catalogWriteMu.Unlock()
	if catalogVersion > engine.catalogWrittenVersion {
		engine.catalogWrittenVersion = catalogVersion
	}
	engine.providerStatesSaved = nil
	if engine.downloader != nil {
		rankings := &engine.downloader.rankings
		rankings.mu.Lock()
		rankings.version++
		rankingVersion := rankings.version
		rankings.mu.Unlock()
		rankings.writeMu.Lock()
		defer rankings.writeMu.Unlock()
		if rankingVersion > rankings.writtenVersion {
			rankings.writtenVersion = rankingVersion
		}
	}
	manager.mu.Lock()
	if manager.moving {
		manager.mu.Unlock()
		return nil, errors.New("下载目录正在处理，请稍后重试")
	}
	if len(manager.converting) > 0 {
		manager.mu.Unlock()
		return nil, errors.New("请等待下载的分集处理完成后再删除")
	}
	manager.moving = true
	for _, cancel := range manager.active {
		cancel()
	}
	root := manager.root
	manager.mu.Unlock()
	manager.workers.Wait()
	if engine.covers != nil {
		engine.covers.clear()
	}
	var leftover []string
	if filepath.IsAbs(root) && filepath.Dir(root) != root {
		if err := os.RemoveAll(root); err != nil {
			leftover = append(leftover, root+"："+err.Error())
		}
	}
	leftover = append(leftover, nativeClearDirectory(engine.cacheDirectory)...)
	leftover = append(leftover, nativeClearDirectory(engine.directory)...)
	return leftover, nil
}
