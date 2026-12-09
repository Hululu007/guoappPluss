package core

import (
	"context"
	"encoding/base64"
	"encoding/json"
	"errors"
	"strings"
)

type CategoryFilterValue struct {
	Name  string `json:"name"`
	Value string `json:"value"`
}

type CategoryFilter struct {
	Key    string                `json:"key"`
	Name   string                `json:"name"`
	Values []CategoryFilterValue `json:"values"`
}

type Category struct {
	ID      string           `json:"id"`
	Name    string           `json:"name"`
	Filters []CategoryFilter `json:"filters,omitempty"`
}

func nativeCatalogKey(source, category string) string {
	source = canonicalProviderSource(source)
	if category = strings.TrimSpace(category); category != "" {
		return source + "|" + category
	}
	return source
}

func ValidNativeCategory(source, category string) bool {
	if category == "" {
		return true
	}
	// catvod 筛选选择编码为 基础分类~f~base64url(JSON)，放宽长度并验基础分类。
	if base, encoded, ok := strings.Cut(category, "~f~"); ok {
		if len(category) > 2048 || base == "" || encoded == "" {
			return false
		}
		if _, err := decodeCategoryFilter(encoded); err != nil {
			return false
		}
		category = base
	}
	if len(category) > 128 || strings.ContainsAny(category, "|/\\\x00\r\n") {
		return false
	}
	if descriptor, ok := registeredDescriptor(source); ok {
		return descriptor.ValidCategory != nil && descriptor.ValidCategory(category)
	}
	return false
}

func (engine *nativeEngine) nativeCategories(ctx context.Context, source string, force bool) ([]Category, error) {
	source = canonicalProviderSource(source)
	all := []Category{{Name: "全部"}}
	p, ok := engine.downloader.provider(source)
	if !ok {
		return nil, errors.New("请选择有效站源")
	}
	version := providerModuleVersion(p)
	engine.mu.Lock()
	cached := append([]Category{}, engine.categoryOptions[source]...)
	current := engine.categoryVersions[source] == version
	engine.mu.Unlock()
	// 分类列表先返回本地快照，哪怕模块版本已经变了：进首页不该等一次远程请求。
	// force（用户下拉刷新）才重新拉取；版本变化后的清单留到下次刷新再纠正。
	if len(cached) > 1 && !force {
		return cached, nil
	}
	if !force && current && len(cached) > 1 {
		return cached, nil
	}
	categories, err := p.Categories(ctx, force)
	all = append(all, categories...)
	if errors.Is(err, ErrCategoriesIncomplete) {
		return all, nil
	}
	if err != nil {
		return nil, err
	}
	if len(all) == 1 {
		return nil, errors.New("站源暂未返回内容分类，请稍后重试")
	}
	engine.rememberCategories(source, version, all)
	return all, nil
}

func (engine *nativeEngine) rememberCategories(source, version string, all []Category) {
	engine.mu.Lock()
	if engine.categoryOptions == nil {
		engine.categoryOptions = map[string][]Category{}
	}
	if engine.categoryVersions == nil {
		engine.categoryVersions = map[string]string{}
	}
	engine.categoryOptions[source] = all
	engine.categoryVersions[source] = version
	if engine.downloader.isIncognito(source) {
		engine.markIncognitoSourceLocked(source)
		engine.mu.Unlock()
		return
	}
	engine.mu.Unlock()
	engine.scheduleCatalogDiskWrite()
}

func providerModuleVersion(p Provider) string {
	if module, ok := p.(*jsProvider); ok {
		return module.module.manifest.Version
	}
	return ""
}

func decodeCategoryFilter(encoded string) (map[string]string, error) {
	raw, err := base64.RawURLEncoding.DecodeString(encoded)
	if err != nil {
		return nil, err
	}
	var selection map[string]string
	if err := json.Unmarshal(raw, &selection); err != nil {
		return nil, err
	}
	return selection, nil
}
