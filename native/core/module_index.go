package core

import (
	"archive/zip"
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"regexp"
	"strings"
	"time"
)

const (
	moduleIndexFormat  = 1
	moduleIndexBytes   = 1 << 20
	moduleFetchTimeout = 10 * time.Second
)

var (
	moduleIndexAddresses = []string{
		"https://raw.githubusercontent.com/guoapp-modules/index/main/index.json",
		"https://cdn.jsdelivr.net/gh/guoapp-modules/index@main/index.json",
		"https://fastly.jsdelivr.net/gh/guoapp-modules/index@main/index.json",
		"https://testingcf.jsdelivr.net/gh/guoapp-modules/index@main/index.json",
		"https://gh-proxy.org/https://raw.githubusercontent.com/guoapp-modules/index/main/index.json",
		"https://gh-proxy.com/https://raw.githubusercontent.com/guoapp-modules/index/main/index.json",
		"https://edgeone.gh-proxy.org/https://raw.githubusercontent.com/guoapp-modules/index/main/index.json",
		"https://ghfast.top/https://raw.githubusercontent.com/guoapp-modules/index/main/index.json",
	}
	moduleFileAddresses = []string{
		"https://raw.githubusercontent.com/%s/%s/%s",
		"https://cdn.jsdelivr.net/gh/%s@%s/%s",
		"https://fastly.jsdelivr.net/gh/%s@%s/%s",
		"https://testingcf.jsdelivr.net/gh/%s@%s/%s",
		"https://gh-proxy.org/https://raw.githubusercontent.com/%s/%s/%s",
		"https://gh-proxy.com/https://raw.githubusercontent.com/%s/%s/%s",
		"https://edgeone.gh-proxy.org/https://raw.githubusercontent.com/%s/%s/%s",
		"https://ghfast.top/https://raw.githubusercontent.com/%s/%s/%s",
	}
	moduleIndexRepo = regexp.MustCompile(`^[A-Za-z0-9-]+/[A-Za-z0-9._-]+$`)
	// tag 写法宽松：v 可有可无、段数不限、允许 -beta 等后缀，
	// 但只允许路径安全字符（tag 直接拼进下载 URL 路径）。
	moduleIndexTag  = regexp.MustCompile(`^[A-Za-z0-9][A-Za-z0-9._+-]*$`)
	moduleIndexHash = regexp.MustCompile(`^[0-9a-f]{64}$`)
)

type moduleIndexEntry struct {
	ID            string            `json:"id"`
	Name          string            `json:"name"`
	Version       string            `json:"version"`
	Description   string            `json:"description"`
	API           int               `json:"api"`
	Adult         bool              `json:"adult"`
	RequiresLogin bool              `json:"requiresLogin,omitempty"`
	Repo          string            `json:"repo"`
	Path          string            `json:"path,omitempty"`
	Tag           string            `json:"tag"`
	SHA256        map[string]string `json:"sha256"`
	Bundled       bool              `json:"bundled,omitempty"`
}

func (entry moduleIndexEntry) usable() bool {
	// api 高于当前版本的上游新模块也列出（清单解析已做
	// 能力降级）；repo/tag/哈希的完整性校验不变，缺哈希
	// 的条目仍不可用（下载无从校验）。
	return entry.API >= moduleMinAPIVersion && moduleIDPattern.MatchString(entry.ID) && strings.TrimSpace(entry.Name) != "" &&
		moduleIndexRepo.MatchString(entry.Repo) && moduleIndexTag.MatchString(entry.Tag) &&
		moduleIndexHash.MatchString(entry.SHA256[moduleManifest]) && moduleIndexHash.MatchString(entry.SHA256[moduleEntry])
}

func prefersIndexEntry(candidate, existing moduleIndexEntry) bool {
	if candidate.API != existing.API {
		return candidate.API > existing.API
	}
	return newerModuleVersion(candidate.Version, existing.Version)
}

// parseModuleIndex 兼容入口：不强制签名（第三方仓库/旧测试），
// 但带签名时仍必须验签通过，验不过直接拒绝。
func parseModuleIndex(raw []byte) ([]moduleIndexEntry, error) {
	entries, _, err := parseModuleIndexSigned(raw, false)
	return entries, err
}

func parseModuleIndexSigned(raw []byte, requireSignature bool) ([]moduleIndexEntry, moduleIndexSignatureStatus, error) {
	status, err := verifyModuleIndexSignature(raw, requireSignature)
	if err != nil {
		return nil, "", err
	}
	entries, err := parseModuleIndexEntries(raw)
	if err != nil {
		return nil, "", err
	}
	return entries, status, nil
}

// parseModuleIndexEntries 宽松解析索引条目：顶层对象
// {format, modules}、顶层数组、modules 为 id->条目映射、
// items/list 别名都认；format 缺省/字符串/更高版本都接受
// （条目逐个校验，签名验签在 parseModuleIndexSigned 先行，
// 不因 format 放宽而跳过）。单条形态不对只跳该条，
// 不让整份索引失效。
func parseModuleIndexEntries(raw []byte) ([]moduleIndexEntry, error) {
	raw = trimJSONBOM(raw)
	var items []json.RawMessage
	var keyed map[string]json.RawMessage
	if trimmed := strings.TrimSpace(string(raw)); strings.HasPrefix(trimmed, "[") {
		if json.Unmarshal(raw, &items) != nil {
			return nil, errors.New("索引格式无效")
		}
	} else {
		fields, err := decodeFlexFields(raw)
		if err != nil {
			return nil, errors.New("索引格式无效")
		}
		modulesRaw, ok := fields.get("modules", "items", "list")
		if !ok {
			return nil, errors.New("索引格式无效")
		}
		if json.Unmarshal(modulesRaw, &items) != nil &&
			json.Unmarshal(modulesRaw, &keyed) != nil {
			return nil, errors.New("索引格式无效")
		}
	}
	decoded := []moduleIndexEntry{}
	for _, item := range items {
		var entry moduleIndexEntry
		if json.Unmarshal(item, &entry) == nil {
			decoded = append(decoded, entry)
		}
	}
	for id, item := range keyed {
		var entry moduleIndexEntry
		if json.Unmarshal(item, &entry) == nil {
			if entry.ID == "" {
				entry.ID = strings.ToLower(strings.TrimSpace(id))
			}
			if entry.Name == "" {
				entry.Name = entry.ID
			}
			decoded = append(decoded, entry)
		}
	}
	entries := []moduleIndexEntry{}
	positions := map[string]int{}
	for _, entry := range decoded {
		if !entry.usable() {
			continue
		}
		if pos, exists := positions[entry.ID]; exists {
			if prefersIndexEntry(entry, entries[pos]) {
				entries[pos] = entry
			}
			continue
		}
		positions[entry.ID] = len(entries)
		entries = append(entries, entry)
	}
	return entries, nil
}

func indexAddresses(selected string) []string {
	selected = strings.TrimSpace(selected)
	if selected == "" {
		return moduleIndexAddresses
	}
	// 选中的仓库地址优先，其镜像由地址形态推导；推导不出就只用原地址。
	addresses := []string{selected}
	if rest, ok := strings.CutPrefix(selected, "https://raw.githubusercontent.com/"); ok {
		parts := strings.SplitN(rest, "/", 4)
		if len(parts) == 4 {
			repo, branch, file := parts[0]+"/"+parts[1], parts[2], parts[3]
			for _, host := range []string{"cdn.jsdelivr.net", "fastly.jsdelivr.net", "testingcf.jsdelivr.net"} {
				addresses = append(addresses, "https://"+host+"/gh/"+repo+"@"+branch+"/"+file)
			}
			for _, proxy := range []string{"https://gh-proxy.org/", "https://gh-proxy.com/", "https://edgeone.gh-proxy.org/", "https://ghfast.top/"} {
				addresses = append(addresses, proxy+selected)
			}
		}
	}
	return addresses
}

func (engine *nativeEngine) moduleIndex(ctx context.Context) ([]moduleIndexEntry, int, error) {
	entries, mirror, _, err := engine.moduleIndexFrom(ctx, "")
	return entries, mirror, err
}

func (engine *nativeEngine) moduleIndexFrom(ctx context.Context, selected string) ([]moduleIndexEntry, int, moduleIndexSignatureStatus, error) {
	addresses := indexAddresses(selected)
	count := len(addresses)
	if count == 0 {
		return nil, 0, "", errors.New("读取模块索引失败：无可用镜像")
	}
	requireSignature := moduleIndexRequiresSignature(selected)
	type mirrorResult struct {
		mirror  int
		entries []moduleIndexEntry
		status  moduleIndexSignatureStatus
		err     error
	}
	raceCtx, cancel := context.WithCancel(ctx)
	defer cancel()
	results := make(chan mirrorResult, count)
	launch := func(idx int) {
		address := addresses[idx]
		safeGo("module-index-race", func() {
			defer func() {
				if recovered := recover(); recovered != nil {
					results <- mirrorResult{mirror: idx, err: fmt.Errorf("模块索引读取异常：%v", recovered)}
					panic(recovered)
				}
			}()
			raw, err := engine.fetchModuleResource(raceCtx, address, moduleIndexBytes)
			if err == nil {
				var entries []moduleIndexEntry
				var status moduleIndexSignatureStatus
				if entries, status, err = parseModuleIndexSigned(raw, requireSignature); err == nil {
					results <- mirrorResult{mirror: idx, entries: entries, status: status}
					return
				}
			}
			results <- mirrorResult{mirror: idx, err: err}
		})
	}
	failures := make([]string, count)
	launched, completed := 0, 0
	launch(0)
	launched = 1
	timer := time.NewTimer(250 * time.Millisecond)
	defer timer.Stop()
	for completed < count {
		if launched < count {
			select {
			case out := <-results:
				completed++
				if out.err == nil {
					return out.entries, out.mirror, out.status, nil
				}
				failures[out.mirror] = out.err.Error()
				if completed == launched {
					launch(launched)
					launched++
					if !timer.Stop() {
						select {
						case <-timer.C:
						default:
						}
					}
					timer.Reset(250 * time.Millisecond)
				}
			case <-timer.C:
				launch(launched)
				launched++
				if launched < count {
					timer.Reset(250 * time.Millisecond)
				}
			case <-ctx.Done():
				return nil, 0, "", ctx.Err()
			}
		} else {
			select {
			case out := <-results:
				completed++
				if out.err == nil {
					return out.entries, out.mirror, out.status, nil
				}
				failures[out.mirror] = out.err.Error()
			case <-ctx.Done():
				return nil, 0, "", ctx.Err()
			}
		}
	}
	nonEmpty := failures[:0]
	for _, f := range failures {
		if f != "" {
			nonEmpty = append(nonEmpty, f)
		}
	}
	return nil, 0, "", fmt.Errorf("读取模块索引失败：%s", strings.Join(nonEmpty, "；"))
}

func (engine *nativeEngine) moduleStore(ctx context.Context, selected string) (map[string]any, error) {
	entries, _, status, err := engine.moduleIndexFrom(ctx, selected)
	bundled := bundledIndexEntries()
	if err != nil && len(bundled) == 0 {
		return nil, err
	}
	// 内置与在线索引同 id 去重：留版本新的一条，同版留内置
	// （红果防删/原版优先），列表不再出现两个同名模块。
	items := []moduleIndexEntry{}
	position := map[string]int{}
	for _, entry := range append(bundled, entries...) {
		if at, seen := position[entry.ID]; seen {
			if newerModuleVersion(entry.Version, items[at].Version) {
				items[at] = entry
			}
			continue
		}
		position[entry.ID] = len(items)
		items = append(items, entry)
	}
	result := map[string]any{"items": items, "indexUrl": strings.TrimSpace(selected), "indexSignature": string(status)}
	var warnings []string
	if err != nil {
		warnings = append(warnings, err.Error())
	} else if status == moduleIndexUnsigned {
		// 未签名来源必须让用户看见，不能静默当作可信索引。
		warnings = append(warnings, "当前在线仓库索引未签名，模块清单未经发布者签名校验；安装前请确认来源可信。")
	} else if status == moduleIndexUnverifiable {
		warnings = append(warnings, "当前在线仓库索引带签名，但本机没有可信公钥，未能校验签名；安装前请确认来源可信，或更新应用。")
	}
	if len(warnings) > 0 {
		result["warning"] = strings.Join(warnings, "；")
	}
	return result, nil
}

func (engine *nativeEngine) indexedModulePackage(ctx context.Context, id string, bundled bool, indexAddress ...string) ([]byte, error) {
	if bundled {
		modules, _ := readBundledModules()
		if modules[id].raw == nil {
			return nil, fmt.Errorf("安装包没有内置 %s", id)
		}
		return zipModuleFiles(modules[id].raw, modules[id].code)
	}
	selected := ""
	if len(indexAddress) > 0 {
		selected = indexAddress[0]
	}
	entries, mirror, _, err := engine.moduleIndexFrom(ctx, selected)
	if err != nil {
		return nil, err
	}
	for _, entry := range entries {
		if entry.ID != id {
			continue
		}
		manifest, err := engine.fetchIndexedFile(ctx, entry, mirror, moduleManifest, moduleManifestBytes)
		if err != nil {
			return nil, err
		}
		code, err := engine.fetchIndexedFile(ctx, entry, mirror, moduleEntry, moduleEntryBytes)
		if err != nil {
			return nil, err
		}
		return zipModuleFiles(manifest, code)
	}
	return nil, fmt.Errorf("模块索引里没有 %s", id)
}

func (engine *nativeEngine) fetchIndexedFile(ctx context.Context, entry moduleIndexEntry, mirror int, name string, limit int) ([]byte, error) {
	var failures []string
	for offset := range moduleFileAddresses {
		pattern := moduleFileAddresses[(mirror+offset)%len(moduleFileAddresses)]
		filePath := name
		if entry.Path != "" {
			filePath = strings.Trim(entry.Path, "/") + "/" + name
		}
		data, err := engine.fetchModuleResource(ctx, fmt.Sprintf(pattern, entry.Repo, entry.Tag, filePath), limit)
		if err == nil {
			sum := sha256.Sum256(data)
			if hex.EncodeToString(sum[:]) == entry.SHA256[name] {
				return data, nil
			}
			err = errors.New("文件校验不符")
		}
		failures = append(failures, err.Error())
	}
	return nil, fmt.Errorf("下载 %s 的 %s 失败：%s", entry.Name, name, strings.Join(failures, "；"))
}

func (engine *nativeEngine) fetchModuleResource(ctx context.Context, address string, limit int) ([]byte, error) {
	ctx, cancel := context.WithTimeout(ctx, moduleFetchTimeout)
	defer cancel()
	return engine.fetchLimited(ctx, address, limit)
}

func zipModuleFiles(manifest, code []byte) ([]byte, error) {
	var buffer bytes.Buffer
	archive := zip.NewWriter(&buffer)
	for _, file := range []struct {
		name string
		data []byte
	}{{moduleManifest, manifest}, {moduleEntry, code}} {
		writer, err := archive.Create(file.name)
		if err != nil {
			return nil, err
		}
		if _, err := writer.Write(file.data); err != nil {
			return nil, err
		}
	}
	if err := archive.Close(); err != nil {
		return nil, err
	}
	return buffer.Bytes(), nil
}
