package core

import (
	"context"
	"crypto/ed25519"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"net/url"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"time"
)

const (
	managedModuleFormat    = 1
	managedModuleMetaBytes = 64 << 10
	managedModuleTimeout   = 15 * time.Second
	managedModuleClient    = "guoapp"
)

var (
	nativeModuleUpdateServer    = ""
	nativeModuleUpdatePublicKey = ""
	managedModulePathPattern    = regexp.MustCompile(`^[A-Za-z0-9._-]+$`)
)

type managedModuleManifest struct {
	Format int                             `json:"format"`
	APIs   map[string]managedModuleRelease `json:"apis"`
}

type managedModuleRelease struct {
	Version string `json:"version"`
	SHA256  string `json:"sha256"`
	Sig     string `json:"sig"`
	Path    string `json:"path"`
}

type managedModuleUpdateResult struct {
	Updated bool               `json:"updated"`
	ID      string             `json:"id,omitempty"`
	Version string             `json:"version,omitempty"`
	Sources []nativeSourceInfo `json:"sources,omitempty"`
}

// 未配置更新服务器时默认从本仓库 docs 拉取内置模块清单：
// raw 直连优先、Pages 次之，gh-proxy 镜像只作包传输加速。
// 无公钥时清单（含 sha256）只能来自直连官方源，包可经镜像
// 传输并以清单 sha256 校验——镜像篡改清单+包同源伪造
// 因此不成立；镜像本身永不作信任源。
var defaultModuleUpdateServers = []string{
	"https://raw.githubusercontent.com/jiaguoliang2022/guoapp/main/docs",
	"https://jiaguoliang2022.github.io/guoapp",
	"https://gh-proxy.org/https://raw.githubusercontent.com/jiaguoliang2022/guoapp/main/docs",
}

// moduleUpdateServerTrusted 精确匹配官方直连源：scheme/host/
// path 全等，无 userinfo/非标端口/query。子串包含判断会被
// evil.com/jiaguoliang2022.github.io/guoapp、
// jiaguoliang2022.github.io.evil.com 等绕过，禁止再用。
func moduleUpdateServerTrusted(server string) bool {
	parsed, err := url.Parse(strings.TrimSpace(server))
	if err != nil || parsed.Scheme != "https" || parsed.User != nil ||
		parsed.RawQuery != "" || parsed.Fragment != "" {
		return false
	}
	if port := parsed.Port(); port != "" && port != "443" {
		return false
	}
	path := strings.TrimSuffix(parsed.Path, "/")
	switch strings.ToLower(parsed.Hostname()) {
	case "raw.githubusercontent.com":
		return path == "/jiaguoliang2022/guoapp/main/docs"
	case "jiaguoliang2022.github.io":
		return path == "/guoapp"
	}
	return false
}

// moduleUpdateServersTrusted 是否含至少一个可信清单源。
func moduleUpdateServersTrusted(servers []string) bool {
	return len(trustedManifestServers(servers)) > 0
}

// trustedManifestServers 过滤出可信直连源，raw 优先于 Pages。
func trustedManifestServers(servers []string) []string {
	var raw, pages []string
	for _, server := range servers {
		if !moduleUpdateServerTrusted(server) {
			continue
		}
		if strings.Contains(server, "raw.githubusercontent.com") {
			raw = append(raw, server)
		} else {
			pages = append(pages, server)
		}
	}
	return append(raw, pages...)
}

func nativeModuleUpdateServers() []string {
	raw := strings.TrimSpace(nativeModuleUpdateServer)
	if raw == "" {
		raw = nativeUpdateServer
	}
	if strings.TrimSpace(raw) == "" {
		return append([]string{}, defaultModuleUpdateServers...)
	}
	servers := []string{}
	for _, server := range strings.Split(raw, ",") {
		if server = strings.TrimRight(strings.TrimSpace(server), "/"); server != "" {
			servers = append(servers, server)
		}
	}
	return servers
}

func managedModulePublicKey() (ed25519.PublicKey, error) {
	encoded := strings.TrimSpace(nativeModuleUpdatePublicKey)
	if encoded == "" {
		// 未配置签名时返回 nil：默认仓库源以 HTTPS + sha256 校验；
		// 自定义服务器无签名则在 updateBundledModules 里拒绝。
		return nil, nil
	}
	decoded, err := base64.StdEncoding.DecodeString(encoded)
	if err != nil {
		decoded, err = base64.RawStdEncoding.DecodeString(encoded)
	}
	if err != nil || len(decoded) != ed25519.PublicKeySize {
		return nil, errors.New("模块更新签名公钥无效")
	}
	return ed25519.PublicKey(decoded), nil
}

func parseManagedModuleRelease(raw []byte) (managedModuleRelease, int, bool, error) {
	var manifest managedModuleManifest
	if err := json.Unmarshal(trimJSONBOM(raw), &manifest); err != nil {
		return managedModuleRelease{}, 0, false, errors.New("云更新清单格式无效")
	}
	// format 缺省/字符串/更高版本都接受：条目仍逐项校验
	// sha256 与签名，format 写法不构成信任差异。
	var release managedModuleRelease
	selectedAPI := 0
	for key, candidate := range manifest.APIs {
		// API 封顶：只接受本壳子支持的槽位（api <= moduleAPIVersion），
		// 超限槽位是给新版壳子的，装进来模块调不到新接口会坏；
		// 有低槽位时回退选最高的受支持槽位，全超限则无更新保留旧版。
		if api, err := strconv.Atoi(strings.TrimSpace(key)); err == nil &&
			api >= moduleMinAPIVersion && api <= moduleAPIVersion && api > selectedAPI {
			release = candidate
			selectedAPI = api
		}
	}
	if selectedAPI == 0 {
		return managedModuleRelease{}, 0, false, nil
	}
	if strings.TrimSpace(release.Version) == "" ||
		!moduleIndexHash.MatchString(strings.ToLower(strings.TrimSpace(release.SHA256))) ||
		!managedModulePathPattern.MatchString(release.Path) ||
		strings.Contains(release.Path, "..") {
		return managedModuleRelease{}, 0, false, errors.New("云更新条目字段无效")
	}
	release.SHA256 = strings.ToLower(strings.TrimSpace(release.SHA256))
	return release, selectedAPI, true, nil
}

func verifyManagedModulePackage(raw []byte, release managedModuleRelease, publicKey ed25519.PublicKey) error {
	sum := sha256.Sum256(raw)
	if hex.EncodeToString(sum[:]) != release.SHA256 {
		return errors.New("云更新包校验和不符")
	}
	if publicKey == nil {
		return nil // 无签名配置：已通过 sha256 校验，来源为默认仓库源
	}
	signature, err := base64.StdEncoding.DecodeString(strings.TrimSpace(release.Sig))
	if err != nil {
		signature, err = base64.RawStdEncoding.DecodeString(strings.TrimSpace(release.Sig))
	}
	if err != nil || len(signature) != ed25519.SignatureSize {
		return errors.New("云更新包签名格式无效")
	}
	if !ed25519.Verify(publicKey, raw, signature) {
		return errors.New("云更新包签名校验失败")
	}
	return nil
}

func (engine *nativeEngine) fetchManagedModuleResource(ctx context.Context, address string, limit int) ([]byte, error) {
	ctx, cancel := context.WithTimeout(ctx, managedModuleTimeout)
	defer cancel()
	request, err := http.NewRequestWithContext(ctx, http.MethodGet, address, nil)
	if err != nil {
		return nil, err
	}
	request.Header.Set("X-App-Client", managedModuleClient)
	response, err := engine.downloader.client.Do(request)
	if err != nil {
		return nil, err
	}
	defer response.Body.Close()
	if response.StatusCode != http.StatusOK {
		return nil, fmt.Errorf("HTTP %d", response.StatusCode)
	}
	return readLimitedBody(response.Body, limit)
}

func (engine *nativeEngine) updateBundledModules(ctx context.Context) (managedModuleUpdateResult, error) {
	servers := nativeModuleUpdateServers()
	if len(servers) == 0 {
		return managedModuleUpdateResult{}, nil
	}
	publicKey, err := managedModulePublicKey()
	if err != nil {
		engine.recordManagedModuleUpdate("warn", "", err.Error())
		return managedModuleUpdateResult{}, nil
	}
	manifestServers := servers
	if publicKey == nil {
		manifestServers = trustedManifestServers(servers)
		if len(manifestServers) == 0 {
			engine.recordManagedModuleUpdate("warn", "", "模块更新服务器非官方直连源且未配置签名公钥，拒绝无签名更新")
			return managedModuleUpdateResult{}, nil
		}
	}
	bundled, _ := readBundledModules()
	if len(bundled) == 0 {
		return managedModuleUpdateResult{}, nil
	}
	d := engine.downloader
	removed := d.removedBundledModules()
	var updated managedModuleUpdateResult
	for id := range bundled {
		if removed[id] {
			continue
		}
		installed, err := readModuleManifest(filepath.Join(d.moduleRoot(), id))
		if err != nil {
			continue
		}
		version, changed := engine.updateManagedModule(ctx, servers, manifestServers, publicKey, id, installed.manifest.Version)
		if changed {
			updated = managedModuleUpdateResult{
				Updated: true,
				ID:      id,
				Version: version,
				Sources: engine.sourceList(),
			}
		}
	}
	return updated, nil
}

func (engine *nativeEngine) updateManagedModule(
	ctx context.Context,
	servers []string,
	manifestServers []string,
	publicKey ed25519.PublicKey,
	id, installedVersion string,
) (string, bool) {
	release, selectedAPI, found, mirror, err := engine.fetchManagedModuleRelease(ctx, manifestServers, id)
	if err != nil {
		engine.recordManagedModuleUpdate("warn", id, err.Error())
		return "", false
	}
	if !found || !newerModuleVersion(release.Version, installedVersion) {
		return "", false
	}
	raw, err := engine.fetchManagedModulePackage(ctx, servers, mirror, id, release, publicKey)
	if err != nil {
		engine.recordManagedModuleUpdate("error", id, err.Error())
		return "", false
	}
	manifest, code, err := modulePackageFiles(raw)
	if err != nil {
		engine.recordManagedModuleUpdate("error", id, err.Error())
		return "", false
	}
	module, err := parseModule(manifest, code)
	if err != nil {
		engine.recordManagedModuleUpdate("error", id, err.Error())
		return "", false
	}
	if module.manifest.ID != id {
		engine.recordManagedModuleUpdate("error", id, fmt.Sprintf("云更新包标识不符：%s", module.manifest.ID))
		return "", false
	}
	if module.manifest.API != selectedAPI {
		engine.recordManagedModuleUpdate("error", id, fmt.Sprintf("云更新包接口版本与槽位不一致：%d != %d", module.manifest.API, selectedAPI))
		return "", false
	}
	if module.manifest.API > moduleAPIVersion {
		// 清单选槽已封顶，这里再兜底：超限包拒绝安装保留旧版。
		engine.recordManagedModuleUpdate("error", id, fmt.Sprintf("云更新包接口版本超限：%d > %d，保留旧版", module.manifest.API, moduleAPIVersion))
		return "", false
	}
	if module.manifest.Version != release.Version {
		engine.recordManagedModuleUpdate("error", id, fmt.Sprintf("云更新包版本与清单不一致：%s != %s", module.manifest.Version, release.Version))
		return "", false
	}
	d := engine.downloader
	loadedModules.Lock()
	defer loadedModules.Unlock()
	if d.removedBundledModules()[id] {
		return "", false
	}
	current, err := readModuleManifest(filepath.Join(d.moduleRoot(), id))
	if err != nil || !newerModuleVersion(module.manifest.Version, current.manifest.Version) {
		return "", false
	}
	if err := moduleConflict(module.manifest); err != nil {
		engine.recordManagedModuleUpdate("error", id, err.Error())
		return "", false
	}
	if err := d.writeModuleLocked(id, manifest, code); err != nil {
		engine.recordManagedModuleUpdate("error", id, err.Error())
		return "", false
	}
	d.replaceModuleLocked(module)
	engine.recordManagedModuleUpdate("info", id, fmt.Sprintf("云更新成功：%s -> %s", current.manifest.Version, module.manifest.Version))
	return module.manifest.Version, true
}

func (engine *nativeEngine) fetchManagedModuleRelease(
	ctx context.Context,
	servers []string,
	id string,
) (managedModuleRelease, int, bool, string, error) {
	count := len(servers)
	if count == 0 {
		return managedModuleRelease{}, 0, false, "", fmt.Errorf("检查 %s 云更新失败：无可用服务器", id)
	}
	type releaseResult struct {
		index       int
		release     managedModuleRelease
		selectedAPI int
		found       bool
		err         error
	}
	raceCtx, cancel := context.WithCancel(ctx)
	defer cancel()
	results := make(chan releaseResult, count)
	launch := func(idx int) {
		address := fmt.Sprintf("%s/v1/modules/%s/latest.json", servers[idx], id)
		safeGo("module-cloud-race", func() {
			defer func() {
				if recovered := recover(); recovered != nil {
					results <- releaseResult{index: idx, err: fmt.Errorf("云更新检查异常：%v", recovered)}
					panic(recovered)
				}
			}()
			raw, err := engine.fetchManagedModuleResource(raceCtx, address, managedModuleMetaBytes)
			if err == nil {
				release, selectedAPI, found, parseErr := parseManagedModuleRelease(raw)
				if parseErr == nil {
					results <- releaseResult{index: idx, release: release, selectedAPI: selectedAPI, found: found}
					return
				}
				err = parseErr
			}
			results <- releaseResult{index: idx, err: err}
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
					return out.release, out.selectedAPI, out.found, servers[out.index], nil
				}
				failures[out.index] = out.err.Error()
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
				return managedModuleRelease{}, 0, false, "", ctx.Err()
			}
		} else {
			select {
			case out := <-results:
				completed++
				if out.err == nil {
					return out.release, out.selectedAPI, out.found, servers[out.index], nil
				}
				failures[out.index] = out.err.Error()
			case <-ctx.Done():
				return managedModuleRelease{}, 0, false, "", ctx.Err()
			}
		}
	}
	nonEmpty := failures[:0]
	for _, f := range failures {
		if f != "" {
			nonEmpty = append(nonEmpty, f)
		}
	}
	return managedModuleRelease{}, 0, false, "", fmt.Errorf("检查 %s 云更新失败：%s", id, strings.Join(nonEmpty, "；"))
}

func (engine *nativeEngine) fetchManagedModulePackage(
	ctx context.Context,
	servers []string,
	mirror string,
	id string,
	release managedModuleRelease,
	publicKey ed25519.PublicKey,
) ([]byte, error) {
	// 清单来源优先（同源），其余（含镜像）只作传输兜底，
	// 每份都以清单 sha256/签名校验后才接受。
	ordered := []string{}
	if mirror != "" {
		ordered = append(ordered, mirror)
	}
	for _, server := range servers {
		if server != mirror {
			ordered = append(ordered, server)
		}
	}
	var failures []string
	for _, server := range ordered {
		address := fmt.Sprintf("%s/v1/modules/%s/%s", server, id, release.Path)
		raw, err := engine.fetchManagedModuleResource(ctx, address, modulePackageBytes)
		if err == nil {
			if err = verifyManagedModulePackage(raw, release, publicKey); err == nil {
				return raw, nil
			}
		}
		failures = append(failures, err.Error())
		if ctx.Err() != nil {
			break
		}
	}
	return nil, fmt.Errorf("下载 %s 云更新失败：%s", id, strings.Join(failures, "；"))
}

func (engine *nativeEngine) recordManagedModuleUpdate(level, id, message string) {
	if engine.downloader == nil {
		return
	}
	engine.downloader.recordDiagnostic(diagnosticEvent{
		Time:    time.Now(),
		Level:   level,
		Event:   "module_cloud_update",
		Source:  id,
		Message: message,
	})
}
