package core

import (
	"bytes"
	"encoding/json"
	"io"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"time"
)

const nativeCatalogTTL = 15 * time.Minute

const nativeProviderStatesFile = "provider-states.json"

type nativeCatalogState struct {
	UpdatedAt time.Time `json:"updatedAt"`
	Page      int       `json:"page"`
	HasMore   bool      `json:"hasMore"`
	Warning   string    `json:"warning,omitempty"`
}

type nativeCatalogDisk struct {
	Version          int                                  `json:"version"`
	Catalogs         map[string][]LibraryDrama            `json:"catalogs"`
	States           map[string]nativeCatalogState        `json:"states"`
	Categories       map[string][]Category                `json:"categories,omitempty"`
	CategoryVersions map[string]string                    `json:"categoryVersions,omitempty"`
	HongguoApp       json.RawMessage                      `json:"hongguoApp,omitempty"`
	ProviderStates   map[string]json.RawMessage           `json:"providerStates,omitempty"`
	Recommendations  map[string]nativeRecommendationState `json:"recommendations,omitempty"`
}

func (engine *nativeEngine) commitProviderStateLocked(source string) {
	source, _, _ = strings.Cut(source, "|")
	p, ok := engine.downloader.provider(source)
	if !ok {
		return
	}
	stateful, ok := providerAs[CatalogStateful](p)
	if !ok {
		return
	}
	if engine.providerStates == nil {
		engine.providerStates = map[string]json.RawMessage{}
	}
	if raw := stateful.CatalogState(); len(raw) > 0 {
		engine.providerStates[p.Descriptor().ID] = raw
	} else {
		delete(engine.providerStates, p.Descriptor().ID)
	}
}

func (engine *nativeEngine) restoreProviderStates(disk nativeCatalogDisk) {
	if engine.downloader == nil {
		return
	}
	states := disk.ProviderStates
	if _, ok := states["hongguo"]; !ok && len(disk.HongguoApp) > 0 {
		if states == nil {
			states = map[string]json.RawMessage{}
		}
		states["hongguo"] = disk.HongguoApp
	}
	if body, err := os.ReadFile(filepath.Join(engine.directory, nativeProviderStatesFile)); err == nil {
		var saved map[string]json.RawMessage
		if json.Unmarshal(body, &saved) == nil {
			states, engine.providerStatesSaved = saved, body
		}
	}
	defer engine.writeProviderStatesLocked()
	for source, raw := range states {
		if p, ok := engine.downloader.provider(source); ok {
			if stateful, ok := providerAs[CatalogStateful](p); ok {
				stateful.RestoreCatalogState(raw)
				engine.commitProviderStateLocked(source)
			}
		}
	}
}

func (engine *nativeEngine) writeProviderStatesLocked() error {
	filtered := make(map[string]json.RawMessage, len(engine.providerStates))
	for source, raw := range engine.providerStates {
		if !engine.skipDiskSourceLocked(source) {
			filtered[source] = raw
		}
	}
	if len(filtered) == 0 {
		// 状态清空必须删文件：只跳过写入的话旧文件还在，
		// 重启后已清状态复活。
		if err := os.Remove(filepath.Join(engine.directory, nativeProviderStatesFile)); err != nil &&
			!os.IsNotExist(err) {
			return err
		}
		engine.providerStatesSaved = nil
		return nil
	}
	body, err := json.Marshal(filtered)
	if err != nil || bytes.Equal(body, engine.providerStatesSaved) {
		return err
	}
	if err = nativeDownloadWrite(filepath.Join(engine.directory, nativeProviderStatesFile), body); err == nil {
		engine.providerStatesSaved = body
	}
	return err
}

func (engine *nativeEngine) loadCatalogCache() {
	var legacyStates nativeCatalogDisk
	defer func() { engine.restoreProviderStates(legacyStates) }()
	file, err := os.Open(filepath.Join(engine.cacheDirectory, "catalogs.json"))
	if err != nil {
		return
	}
	defer file.Close()
	// 超过保存上限的旧文件不再整份丢弃（那会让剧库直接变空）：
	// 读入后按源 LRU 淘汰到上限内；读入本身封顶防异常大文件。
	body, err := io.ReadAll(io.LimitReader(file, 4*nativeCatalogMaxBytes+1))
	if err != nil || len(body) > 4*nativeCatalogMaxBytes {
		return
	}
	var disk nativeCatalogDisk
	if json.Unmarshal(body, &disk) == nil && (disk.Version == 2 || disk.Version == 3) {
		if disk.Catalogs != nil {
			engine.catalogs = disk.Catalogs
			trimNativeCatalogs(engine.catalogs)
			for _, items := range engine.catalogs {
				for index := range items {
					items[index] = migrateNativeDrama(items[index])
				}
			}
		}
		if disk.States != nil {
			engine.catalogStates = disk.States
		}
		engine.categoryOptions = disk.Categories
		engine.categoryVersions = disk.CategoryVersions
		engine.recommendations = make(map[string]nativeRecommendationState)
		for key, state := range disk.Recommendations {
			source, genre, current := strings.Cut(key, "|recommendation:")
			if !current {
				source, genre = "hongguo", key
			}
			if recommender, err := engine.recommender(source); err == nil && state.Page > 0 && recommender.ValidRecommendation(genre, state.Query) == nil {
				engine.recommendations[nativeRecommendationKey(source, genre)] = state
			}
		}
		legacyStates = nativeCatalogDisk{HongguoApp: disk.HongguoApp, ProviderStates: disk.ProviderStates}
		engine.evictCatalogsLocked()
		return
	}
	var legacy map[string][]LibraryDrama
	if json.Unmarshal(body, &legacy) == nil && legacy != nil {
		engine.catalogs = legacy
		trimNativeCatalogs(engine.catalogs)
		for _, items := range engine.catalogs {
			for index := range items {
				items[index] = migrateNativeDrama(items[index])
			}
		}
		engine.evictCatalogsLocked()
	}
}

func (engine *nativeEngine) dramaSearchText(item LibraryDrama) string {
	engine.searchCacheMu.RLock()
	if cached, ok := engine.searchCache[item.ID]; ok &&
		cached.title == item.Title &&
		cached.desc == item.Description &&
		slices.Equal(cached.tags, item.Tags) {
		engine.searchCacheMu.RUnlock()
		return cached.text
	}
	engine.searchCacheMu.RUnlock()
	var builder strings.Builder
	builder.Grow(len(item.Title) + len(item.Description) + len(item.Tags)*12 + 2)
	builder.WriteString(item.Title)
	builder.WriteByte(' ')
	builder.WriteString(item.Description)
	for _, tag := range item.Tags {
		builder.WriteByte(' ')
		builder.WriteString(tag)
	}
	text := NativeSearchText(builder.String())
	engine.searchCacheMu.Lock()
	if engine.searchCache == nil {
		engine.searchCache = make(map[string]nativeSearchEntry, 256)
	} else if len(engine.searchCache) >= 16384 {
		clear(engine.searchCache)
	}
	engine.searchCache[item.ID] = nativeSearchEntry{
		title: item.Title,
		desc:  item.Description,
		tags:  slices.Clone(item.Tags),
		text:  text,
	}
	engine.searchCacheMu.Unlock()
	return text
}

func (engine *nativeEngine) catalogIndexLocked(key string) map[string]int {
	if engine.catalogIndex == nil {
		engine.catalogIndex = map[string]map[string]int{}
	}
	if idx, ok := engine.catalogIndex[key]; ok {
		return idx
	}
	items := engine.catalogs[key]
	idx := make(map[string]int, len(items))
	for i, item := range items {
		idx[item.ID] = i
	}
	engine.catalogIndex[key] = idx
	return idx
}

func (engine *nativeEngine) lookupDramaLocked(source, id string) (LibraryDrama, bool) {
	items := engine.catalogs[source]
	if len(items) == 0 {
		return LibraryDrama{}, false
	}
	if i, ok := engine.catalogIndexLocked(source)[id]; ok && i < len(items) && items[i].ID == id {
		return items[i], true
	}
	return LibraryDrama{}, false
}

func (engine *nativeEngine) invalidateCatalogIndexLocked(key string) {
	if engine.catalogIndex != nil {
		delete(engine.catalogIndex, key)
	}
}

func trimNativeCatalogs(catalogs map[string][]LibraryDrama) {
	for key, items := range catalogs {
		if len(items) > nativeCatalogMaxItems {
			catalogs[key] = append([]LibraryDrama(nil), items[:nativeCatalogMaxItems]...)
		}
	}
}

// touchCatalogSourceLocked 记录源的最近使用时间（LRU 淘汰依据）。
// 调用方须持有 engine.mu（初始化加载期除外）。
func (engine *nativeEngine) touchCatalogSourceLocked(source string) {
	base := nativeBaseSource(source)
	if base == "" {
		return
	}
	if engine.catalogTouched == nil {
		engine.catalogTouched = map[string]time.Time{}
	}
	engine.catalogTouched[base] = time.Now()
}

func estimateCatalogItemsBytes(items []LibraryDrama) int64 {
	var total int64
	for _, item := range items {
		total += 256 + int64(len(item.ID)+len(item.Source)+len(item.SourceID)+
			len(item.Title)+len(item.Description)+len(item.Cover)+
			len(item.Category)+len(item.Heat)+len(item.Views)+
			len(item.OnlineDate)+len(item.Score)+len(item.ReleaseStatus)+
			len(item.Badge)+len(item.Remark))
		for _, tag := range item.Tags {
			total += int64(len(tag)) + 4
		}
	}
	return total
}

// evictCatalogsLocked 剧库超保存上限时按源 LRU 淘汰：
// 最久未用的源整组（目录/分类目录/推荐/状态）先走，
// 只剩一个源仍超限时裁该源最旧条目（推荐裁头部、目录裁尾部）。
// 以前超限直接写盘失败、错误标记常驻，首页永远旧数据；
// 现在淘汰后照常落盘，新数据能进来。无痕源不落盘、不参与。
// 调用方须持有 engine.mu（初始化加载期除外）。
func (engine *nativeEngine) evictCatalogsLocked() {
	type group struct {
		base   string
		keys   []string
		bytes  int64
		recent time.Time
	}
	groups := map[string]*group{}
	var rough int64
	for key, items := range engine.catalogs {
		if engine.skipDiskSourceLocked(key) {
			continue
		}
		base := nativeBaseSource(key)
		g := groups[base]
		if g == nil {
			g = &group{base: base, recent: engine.catalogTouched[base]}
			groups[base] = g
		}
		g.keys = append(g.keys, key)
		if state, ok := engine.catalogStates[key]; ok && state.UpdatedAt.After(g.recent) {
			g.recent = state.UpdatedAt
		}
		rough += estimateCatalogItemsBytes(items) + int64(len(key)) + 64
	}
	// 粗估明显未超限时不做精确 marshal，常规快照零额外成本。
	if rough <= nativeCatalogMaxBytes*85/100 {
		return
	}
	keyBytes := map[string]int64{}
	var total int64
	for _, g := range groups {
		for _, key := range g.keys {
			body, _ := json.Marshal(engine.catalogs[key])
			size := int64(len(body)) + int64(len(key)) + 8
			if state, ok := engine.catalogStates[key]; ok {
				stateBody, _ := json.Marshal(state)
				size += int64(len(stateBody)) + int64(len(key)) + 8
			}
			if rec, ok := engine.recommendations[key]; ok {
				recBody, _ := json.Marshal(rec)
				size += int64(len(recBody)) + int64(len(key)) + 8
			}
			keyBytes[key] = size
			g.bytes += size
			total += size
		}
	}
	// 分类/版本等固定开销精确计入，留少量余量给 JSON 结构本身。
	if body, err := json.Marshal(engine.categoryOptions); err == nil {
		total += int64(len(body))
	}
	if body, err := json.Marshal(engine.categoryVersions); err == nil {
		total += int64(len(body))
	}
	total += 4096
	if total <= nativeCatalogMaxBytes {
		return
	}
	ordered := make([]*group, 0, len(groups))
	for _, g := range groups {
		ordered = append(ordered, g)
	}
	slices.SortFunc(ordered, func(a, b *group) int {
		if !a.recent.Equal(b.recent) {
			if a.recent.Before(b.recent) {
				return -1
			}
			return 1
		}
		return int(b.bytes - a.bytes)
	})
	remaining := len(ordered)
	for _, g := range ordered {
		if total <= nativeCatalogMaxBytes || remaining <= 1 {
			break
		}
		for _, key := range g.keys {
			delete(engine.catalogs, key)
			delete(engine.catalogStates, key)
			delete(engine.recommendations, key)
			engine.invalidateCatalogIndexLocked(key)
			delete(keyBytes, key)
		}
		delete(engine.catalogTouched, g.base)
		total -= g.bytes
		remaining--
	}
	// 单源仍超限：反复把最大的一组条目砍半（最旧一端）直到装得下。
	for total > nativeCatalogMaxBytes {
		largest := ""
		for key, size := range keyBytes {
			if len(engine.catalogs[key]) > 0 && (largest == "" || size > keyBytes[largest]) {
				largest = key
			}
		}
		if largest == "" {
			return
		}
		items := engine.catalogs[largest]
		cut := max(1, len(items)/2)
		if strings.Contains(largest, "|recommendation:") {
			items = items[cut:]
		} else {
			items = items[:len(items)-cut]
		}
		engine.catalogs[largest] = append([]LibraryDrama(nil), items...)
		engine.invalidateCatalogIndexLocked(largest)
		body, _ := json.Marshal(engine.catalogs[largest])
		size := int64(len(body)) + int64(len(largest)) + 8
		if state, ok := engine.catalogStates[largest]; ok {
			stateBody, _ := json.Marshal(state)
			size += int64(len(stateBody)) + int64(len(largest)) + 8
		}
		if rec, ok := engine.recommendations[largest]; ok {
			recBody, _ := json.Marshal(rec)
			size += int64(len(recBody)) + int64(len(largest)) + 8
		}
		total -= keyBytes[largest] - size
		keyBytes[largest] = size
	}
}

// flushCatalogDiskWrite 立即落盘并取消待执行的防抖写，
// 供测试与需要确定落盘时机的路径使用。
func (engine *nativeEngine) flushCatalogDiskWrite() error {
	engine.cancelPendingCatalogFlush()
	engine.mu.Lock()
	snapshot := engine.snapshotCatalogDiskLocked()
	engine.mu.Unlock()
	return engine.writeCatalogSnapshot(snapshot)
}

func migrateNativeDrama(drama LibraryDrama) LibraryDrama {
	if drama.MetadataSchema == 0 && drama.Source == "huangdou" && drama.VIP != nil && !*drama.VIP {
		drama.VIP = nil
	}
	drama.MetadataSchema = 1
	return drama
}

func (engine *nativeEngine) nativeCached(source string) nativeCatalogResult {
	source = canonicalProviderSource(source)
	engine.mu.Lock()
	items := append([]LibraryDrama{}, engine.catalogs[source]...)
	state, found := engine.catalogStates[source]
	saveErr := engine.catalogSaveError
	if len(items) > 0 {
		engine.touchCatalogSourceLocked(source)
	}
	engine.mu.Unlock()
	for index := range items {
		items[index].Cover = engine.downloader.repairCover(items[index])
	}
	age := time.Since(state.UpdatedAt)
	result := nativeCatalogResult{
		Items: items, Page: max(1, state.Page), HasMore: !found || state.HasMore,
		Fresh:   len(items) > 0 && state.Warning == "" && !state.UpdatedAt.IsZero() && age >= 0 && age < nativeCatalogTTL,
		Warning: state.Warning,
	}
	if saveErr != nil {
		result.Warning = joinNativeWarnings(result.Warning, saveErr.Error())
		result.saveError = saveErr
		result.Fresh, result.HasMore = false, true
	}
	result.CoverPaths = engine.covers.cachedPaths(result.Items)
	return result
}

func mergeNativeCatalog(first, second []LibraryDrama) []LibraryDrama {
	items := append([]LibraryDrama{}, first...)
	indices := make(map[string]int, len(items))
	for index, item := range items {
		indices[item.ID] = index
	}
	for _, item := range second {
		if index, found := indices[item.ID]; found {
			items[index] = MergeNativeDrama(items[index], item)
		} else {
			indices[item.ID] = len(items)
			items = append(items, item)
		}
	}
	return items
}

func MergeNativeDrama(previous, fresh LibraryDrama) LibraryDrama {
	previous, fresh = migrateNativeDrama(previous), migrateNativeDrama(fresh)
	if previous.ID != "" && fresh.ID != previous.ID {
		return fresh
	}
	if fresh.Source == "" {
		fresh.Source = previous.Source
	}
	if fresh.SourceID == "" {
		fresh.SourceID = previous.SourceID
	}
	if fresh.Title == "" || fresh.Title == "短剧" {
		fresh.Title = previous.Title
	}
	if fresh.Description == "" {
		fresh.Description = previous.Description
	}
	if fresh.Cover == "" {
		fresh.Cover = previous.Cover
	}
	if fresh.Category == "" || nativeGenericCategory(fresh.Category) && previous.Category != "" && !nativeGenericCategory(previous.Category) {
		fresh.Category = previous.Category
	}
	if fresh.Episodes == 0 {
		fresh.Episodes = previous.Episodes
	}
	if fresh.VIP == nil {
		fresh.VIP = previous.VIP
	}
	if fresh.Heat == "" {
		fresh.Heat = previous.Heat
	}
	if fresh.Views == "" {
		fresh.Views = previous.Views
	}
	if fresh.OnlineDate == "" {
		fresh.OnlineDate = previous.OnlineDate
	}
	if fresh.Score == "" {
		fresh.Score = previous.Score
	}
	if len(fresh.Tags) == 0 {
		fresh.Tags = previous.Tags
	}
	if fresh.ReleaseStatus == "" || fresh.ReleaseStatus == "unknown" {
		fresh.ReleaseStatus = previous.ReleaseStatus
	}
	if fresh.Badge == "" {
		fresh.Badge = previous.Badge
	}
	if fresh.Remark == "" {
		fresh.Remark = previous.Remark
	}
	return fresh
}

func nativeGenericCategory(category string) bool {
	switch category {
	case "短剧", "真人剧", "漫剧", "AI剧", "AI 剧", "AI短剧", "AI 短剧", "AI漫剧", "AI 漫剧":
		return true
	}
	return false
}

func (engine *nativeEngine) saveCatalogCache(source string, result *nativeCatalogResult) error {
	engine.mu.Lock()
	previous := engine.catalogs[source]
	state := engine.catalogStates[source]
	pageItems := result.Items
	var items []LibraryDrama
	if result.Page == 1 {
		items = result.Items
		if len(previous) > 0 {
			old := make(map[string]LibraryDrama, len(previous))
			for _, item := range previous {
				old[item.ID] = item
			}
			for index, item := range items {
				items[index] = MergeNativeDrama(old[item.ID], item)
			}
			fresh := make(map[string]bool, len(items))
			for _, item := range items {
				fresh[item.ID] = true
			}
			for _, item := range previous {
				if !fresh[item.ID] {
					items = append(items, item)
				}
			}
			result.Items = items
			result.Page = max(1, state.Page)
			descriptor, _ := registeredDescriptor(source)
			if !descriptor.ContinuousFeed && state.Page > 1 {
				result.HasMore = state.HasMore
			}
		}
	} else {
		items = mergeNativeCatalog(previous, result.Items)
		if result.Page < state.Page {
			result.Page, result.HasMore = state.Page, state.HasMore
		}
	}
	engine.catalogs[source] = items
	engine.invalidateCatalogIndexLocked(source)
	engine.commitProviderStateLocked(source)
	if result.Warning != "" {
		result.Page = max(1, state.Page)
		result.HasMore = true
	}
	state.Page, state.HasMore = result.Page, result.HasMore
	state.Warning = result.Warning
	if result.Warning == "" {
		state.UpdatedAt = time.Now()
		result.Fresh = true
	}
	engine.catalogStates[source] = state
	if base, _, categorized := strings.Cut(source, "|"); categorized {
		engine.catalogs[base] = mergeNativeCatalog(engine.catalogs[base], pageItems)
		engine.invalidateCatalogIndexLocked(base)
	}
	engine.touchCatalogSourceLocked(source)
	if engine.downloader.isIncognito(source) {
		engine.markIncognitoSourceLocked(source)
		engine.mu.Unlock()
		return nil
	}
	engine.mu.Unlock()
	// 落盘防抖：日历/刷一刷一轮十几页不再每页全量 marshal+写盘，
	// 400ms 内合并成一次。写失败记入 catalogSaveError，
	// 由缓存读透出 warning、目录入口退避重试，不挡本次新数据。
	engine.scheduleCatalogDiskWrite()
	return nil
}

type nativeCatalogSnapshot struct {
	version        uint64
	disk           nativeCatalogDisk
	providerStates map[string]json.RawMessage
}

func (engine *nativeEngine) snapshotCatalogDiskLocked() nativeCatalogSnapshot {
	engine.catalogDiskVersion++
	for key, items := range engine.catalogs {
		if len(items) > nativeCatalogMaxItems {
			engine.catalogs[key] = append([]LibraryDrama(nil), items[:nativeCatalogMaxItems]...)
			engine.invalidateCatalogIndexLocked(key)
		}
	}
	// 超限先按源 LRU 淘汰再快照，写盘不再因超 32MiB 永久失败。
	engine.evictCatalogsLocked()
	catalogs := make(map[string][]LibraryDrama, len(engine.catalogs))
	for key, items := range engine.catalogs {
		if !engine.skipDiskSourceLocked(key) {
			catalogs[key] = append([]LibraryDrama(nil), items...)
		}
	}
	states := make(map[string]nativeCatalogState, len(engine.catalogStates))
	for key, state := range engine.catalogStates {
		if !engine.skipDiskSourceLocked(key) {
			states[key] = state
		}
	}
	categories := make(map[string][]Category, len(engine.categoryOptions))
	for key, items := range engine.categoryOptions {
		if !engine.skipDiskSourceLocked(key) {
			categories[key] = append([]Category(nil), items...)
		}
	}
	categoryVersions := make(map[string]string, len(engine.categoryVersions))
	for key, version := range engine.categoryVersions {
		if !engine.skipDiskSourceLocked(key) {
			categoryVersions[key] = version
		}
	}
	recommendations := make(map[string]nativeRecommendationState, len(engine.recommendations))
	for key, state := range engine.recommendations {
		if !engine.skipDiskSourceLocked(key) {
			recommendations[key] = state
		}
	}
	providerStates := make(map[string]json.RawMessage, len(engine.providerStates))
	for source, raw := range engine.providerStates {
		if !engine.skipDiskSourceLocked(source) {
			providerStates[source] = raw
		}
	}
	return nativeCatalogSnapshot{
		version: engine.catalogDiskVersion,
		disk: nativeCatalogDisk{
			Version:          3,
			Catalogs:         catalogs,
			States:           states,
			Categories:       categories,
			CategoryVersions: categoryVersions,
			Recommendations:  recommendations,
		},
		providerStates: providerStates,
	}
}

func (engine *nativeEngine) writeCatalogSnapshotLocked(snapshot nativeCatalogSnapshot) (bool, error) {
	if snapshot.version <= engine.catalogWrittenVersion {
		return false, nil
	}
	engine.catalogWrittenVersion = snapshot.version
	body, err := json.Marshal(snapshot.disk)
	if err == nil && len(body) > nativeCatalogMaxBytes {
		err = errNativeCatalogLimit
	}
	if err == nil {
		err = writeNativeCacheFile(filepath.Join(engine.cacheDirectory, "catalogs.json"), body)
	}
	if len(snapshot.providerStates) == 0 {
		// 同 writeProviderStatesLocked：清空删文件防复活。
		if removeErr := os.Remove(filepath.Join(engine.directory, nativeProviderStatesFile)); removeErr != nil &&
			!os.IsNotExist(removeErr) && err == nil {
			err = removeErr
		}
		engine.providerStatesSaved = nil
	} else if stateBody, stateErr := json.Marshal(snapshot.providerStates); stateErr == nil && !bytes.Equal(stateBody, engine.providerStatesSaved) {
		if writeErr := nativeDownloadWrite(filepath.Join(engine.directory, nativeProviderStatesFile), stateBody); writeErr == nil {
			engine.providerStatesSaved = stateBody
		} else if err == nil {
			err = writeErr
		}
	} else if err == nil && stateErr != nil {
		err = stateErr
	}
	return true, err
}

func (engine *nativeEngine) writeCatalogSnapshot(snapshot nativeCatalogSnapshot) error {
	engine.catalogWriteMu.Lock()
	written, err := engine.writeCatalogSnapshotLocked(snapshot)
	engine.catalogWriteMu.Unlock()
	if !written {
		return nil
	}
	saveErr := nativeSaveError("剧库", err)
	engine.mu.Lock()
	if snapshot.version >= engine.catalogSaveErrVersion {
		engine.catalogSaveError = saveErr
		engine.catalogSaveErrVersion = snapshot.version
		engine.noteCatalogSaveResultLocked(err)
	}
	engine.mu.Unlock()
	return saveErr
}

func (engine *nativeEngine) scheduleCatalogDiskWrite() {
	engine.catalogFlushMu.Lock()
	defer engine.catalogFlushMu.Unlock()
	engine.catalogFlushToken++
	token := engine.catalogFlushToken
	if engine.catalogFlushTimer != nil {
		engine.catalogFlushTimer.Stop()
	}
	engine.catalogFlushTimer = time.AfterFunc(400*time.Millisecond, safeCallback("catalog-disk-flush", func() {
		// defer 解锁：持锁段 panic 被 safeCallback 恢复后
		// engine.mu 不能留在锁定状态毒化全核心。
		var snapshot nativeCatalogSnapshot
		matched := func() bool {
			engine.mu.Lock()
			defer engine.mu.Unlock()
			engine.catalogFlushMu.Lock()
			if engine.catalogFlushToken != token {
				engine.catalogFlushMu.Unlock()
				return false
			}
			engine.catalogFlushTimer = nil
			engine.catalogFlushMu.Unlock()
			snapshot = engine.snapshotCatalogDiskLocked()
			return true
		}()
		if matched {
			_ = engine.writeCatalogSnapshot(snapshot)
		}
	}))
}

func (engine *nativeEngine) cancelPendingCatalogFlush() {
	engine.catalogFlushMu.Lock()
	engine.catalogFlushToken++
	if engine.catalogFlushTimer != nil {
		engine.catalogFlushTimer.Stop()
		engine.catalogFlushTimer = nil
	}
	engine.catalogFlushMu.Unlock()
}

func (engine *nativeEngine) writeCatalogDiskLocked() error {
	snapshot := engine.snapshotCatalogDiskLocked()
	engine.catalogWriteMu.Lock()
	written, err := engine.writeCatalogSnapshotLocked(snapshot)
	engine.catalogWriteMu.Unlock()
	if !written {
		return nil
	}
	saveErr := nativeSaveError("剧库", err)
	if snapshot.version >= engine.catalogSaveErrVersion {
		engine.catalogSaveError = saveErr
		engine.catalogSaveErrVersion = snapshot.version
		engine.noteCatalogSaveResultLocked(err)
	}
	return saveErr
}

func moveLegacyNativeCache(directory, cache string) {
	if filepath.Clean(directory) == filepath.Clean(cache) {
		return
	}
	for _, name := range []string{"catalogs.json", "rankings.json", "covers-v1"} {
		legacy := filepath.Join(directory, name)
		if _, err := os.Lstat(legacy); os.IsNotExist(err) {
			continue
		}
		target := filepath.Join(cache, name)
		if _, err := os.Lstat(target); os.IsNotExist(err) && os.Rename(legacy, target) == nil {
			continue
		}
		_ = os.RemoveAll(legacy)
	}
}

func writeNativeCacheFile(path string, data []byte) error {
	if err := os.MkdirAll(filepath.Dir(path), 0700); err != nil {
		return err
	}
	temporary, err := os.CreateTemp(filepath.Dir(path), ".cache-write-*")
	if err != nil {
		return err
	}
	defer os.Remove(temporary.Name())
	_, writeErr := temporary.Write(data)
	closeErr := temporary.Close()
	if writeErr != nil {
		return writeErr
	}
	if closeErr != nil {
		return closeErr
	}
	return os.Rename(temporary.Name(), path)
}

func (engine *nativeEngine) saveDetailMetadata(drama LibraryDrama) error {
	source := canonicalProviderSource(drama.Source)
	if source == "" {
		source = SourceFromDramaID(drama.ID)
	}
	engine.mu.Lock()
	changed := false
	for key, items := range engine.catalogs {
		if source != "" && nativeBaseSource(key) != source {
			continue
		}
		if idx, ok := engine.catalogIndexLocked(key)[drama.ID]; ok && idx < len(items) && items[idx].ID == drama.ID {
			items[idx] = MergeNativeDrama(items[idx], drama)
			changed = true
		}
	}
	if !changed {
		engine.mu.Unlock()
		return nil
	}
	if engine.downloader.isIncognito(source) {
		engine.markIncognitoSourceLocked(source)
		engine.mu.Unlock()
		return nil
	}
	engine.mu.Unlock()
	engine.scheduleCatalogDiskWrite()
	return nil
}
