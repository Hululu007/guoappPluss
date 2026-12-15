package core

// mihomo 代理内核（MetaCubeX/mihomo，Clash.Meta 后继）。
//
// 设置「网络与代理」里管理：下载内核、订阅地址、本地配置、
// 开启/停止、测速、选节点、状态与运行日志、自启开关。
// 与手动代理形成闭环：全局连接方式与站源单独代理都新增
// 「mihomo 内核」选项（mode=mihomo），选中后该范围的请求
// （站源请求、模块 JS/type4、播放流、下载、封面，均走 Go
// 核心 proxyRouter）经内核 mixed 端口出去；未开启时触发
// 一次懒启动并明确报错，不悄悄直连。
//
// 全端：安卓/Windows/macOS/Linux 由 Go 核心下载对应架构
// 内核并以子进程运行。安卓 targetSdk>=29 起 W^X 策略禁止
// 直接 exec 应用数据目录里的下载文件（permission denied），
// 改经系统 linker（/system/bin/linker64，32 位 linker）加载
// 执行内核，保留下载/更新内核能力且不把 60MB 内核塞进
// APK；linker 不可用时回退直接执行。iOS 沙盒禁止执行
// 下载的二进制，明确标注不支持，选 mihomo 同样报错提示。

import (
	"archive/zip"
	"bytes"
	"compress/gzip"
	"context"
	"crypto/rand"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/url"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"sort"
	"strconv"
	"strings"
	"sync"
	"time"
)

const (
	mihomoDefaultMixedPort      = 31600
	mihomoDefaultControllerPort = 19090
	mihomoMaxConfigBytes        = 8 << 20
	mihomoMaxKernelBytes        = 128 << 20
)

type mihomoSettings struct {
	SubscriptionURL string `json:"subscriptionUrl,omitempty"`
	AutoStart       bool   `json:"autoStart,omitempty"`
	MixedPort       int    `json:"mixedPort,omitempty"`
	ControllerPort  int    `json:"controllerPort,omitempty"`
	Secret          string `json:"secret,omitempty"`
	ConfigSource    string `json:"configSource,omitempty"` // subscription | local
}

type mihomoManager struct {
	mu          sync.Mutex
	engine      *nativeEngine
	settings    mihomoSettings
	cmd         *exec.Cmd
	running     bool
	ready       bool
	downloading bool
	lastError   string
	logs        []string
	// lazyTried/lazyErr 懒启动失败冷却：冷却内 proxyURL
	// 直接报错，不让每批请求都排队重试拉起坏内核。
	lazyTried     time.Time
	lazyErr       error
	lazyStart     *mihomoLazyStart
	stoppedByUser bool
	startMu       sync.Mutex
	// done 广播关闭：launch 探活、退出监听、stop 三方都要等
	// 进程退出，单值 chan error 只有一个消费者能收到，
	// 其余永久阻塞（stop 白等 3 秒、监听 goroutine 泄漏）。
	done chan struct{}
	// configGen 配置代际：订阅下载在途时改地址/存本地配置/
	// 再更新，旧下载完成不得覆盖新配置。
	configGen int64
}

// mihomoLazyStart 一次在途懒启动：并发 proxyURL 合并等待
// 同一次 start，共享结果（singleflight）。
type mihomoLazyStart struct {
	done chan struct{}
	err  error
}

const mihomoLazyCooldown = 30 * time.Second

func (engine *nativeEngine) mihomo() *mihomoManager {
	engine.mihomoOnce.Do(func() {
		engine.mihomoManager = &mihomoManager{engine: engine}
		engine.mihomoManager.load()
	})
	return engine.mihomoManager
}

func mihomoSupported() bool { return runtime.GOOS != "ios" }

func (m *mihomoManager) dir() string {
	return filepath.Join(m.engine.directory, "mihomo")
}

// kernelPath 内核文件按平台+架构区分（手机 arm64 与电视
// 盒子 armv7 不共用同一文件）：换包/恢复备份带入的异架构
// 内核不会被误执行，下载也只下本机架构。
func (m *mihomoManager) kernelPath() string {
	name := "mihomo-" + runtime.GOOS + "-" + runtime.GOARCH
	if runtime.GOOS == "windows" {
		name += ".exe"
	}
	return filepath.Join(m.dir(), name)
}

func (m *mihomoManager) legacyKernelPath() string {
	name := "mihomo"
	if runtime.GOOS == "windows" {
		name += ".exe"
	}
	return filepath.Join(m.dir(), name)
}

// mihomoELFArch 读 ELF e_machine 判架构；非 ELF 返回空。
func mihomoELFArch(path string) string {
	file, err := os.Open(path)
	if err != nil {
		return ""
	}
	defer file.Close()
	header := make([]byte, 20)
	if _, err := io.ReadFull(file, header); err != nil {
		return ""
	}
	if header[0] != 0x7f || header[1] != 'E' || header[2] != 'L' || header[3] != 'F' {
		return ""
	}
	machine := int(header[18]) | int(header[19])<<8
	if header[5] == 2 { // big-endian
		machine = int(header[18])<<8 | int(header[19])
	}
	switch machine {
	case 183:
		return "arm64"
	case 40:
		return "arm"
	case 62:
		return "amd64"
	case 3:
		return "386"
	}
	return ""
}

func (m *mihomoManager) load() {
	m.mu.Lock()
	defer m.mu.Unlock()
	data, err := os.ReadFile(filepath.Join(m.dir(), "settings.json"))
	if err == nil {
		_ = json.Unmarshal(data, &m.settings)
	}
	if m.settings.MixedPort == 0 {
		m.settings.MixedPort = mihomoDefaultMixedPort
	}
	if m.settings.ControllerPort == 0 {
		m.settings.ControllerPort = mihomoDefaultControllerPort
	}
	if m.settings.Secret == "" {
		raw := make([]byte, 16)
		if _, err := rand.Read(raw); err == nil {
			m.settings.Secret = hex.EncodeToString(raw)
		}
	}
}

func (m *mihomoManager) saveLocked() error {
	if err := os.MkdirAll(m.dir(), 0700); err != nil {
		return err
	}
	data, err := json.Marshal(m.settings)
	if err != nil {
		return err
	}
	return nativeDownloadWrite(filepath.Join(m.dir(), "settings.json"), data)
}

func (m *mihomoManager) logLocked(line string) {
	line = strings.TrimRight(line, "\r\n")
	if line == "" {
		return
	}
	if len(line) > 512 {
		line = line[:512]
	}
	m.logs = append(m.logs, time.Now().Format("15:04:05")+" "+line)
	if len(m.logs) > 200 {
		m.logs = m.logs[len(m.logs)-200:]
	}
}

func (m *mihomoManager) logf(format string, args ...any) {
	m.mu.Lock()
	m.logLocked(fmt.Sprintf(format, args...))
	m.mu.Unlock()
}

// oneClick 傻瓜式一键开启：没内核自动按本机架构下载，
// 有订阅自动更新并转换格式，没订阅但有本地配置直接用，
// 然后启动、自动测速选最快节点、打开自启。用户只需
// 先填一次订阅地址（或粘贴本地配置），其余全自动。
func (m *mihomoManager) oneClick(ctx context.Context) error {
	if !mihomoSupported() {
		return errors.New("iOS 不支持运行 mihomo 内核，请改用手动代理")
	}
	m.mu.Lock()
	installed := m.kernelInstalledLocked()
	hasSub := m.settings.SubscriptionURL != ""
	configReady := m.configReadyLocked()
	m.mu.Unlock()
	if !hasSub && !configReady {
		return errors.New("先填订阅地址，或粘贴本地配置，再点一键开启")
	}
	if !installed {
		m.logf("一键开启：下载本机架构内核")
		if err := m.downloadKernel(ctx); err != nil {
			return err
		}
	}
	if hasSub {
		m.logf("一键开启：更新订阅（自动识别转换格式）")
		if err := m.updateSubscription(ctx); err != nil {
			// 订阅更新失败但已有旧配置可用时不挡开启。
			m.mu.Lock()
			ready := m.configReadyLocked()
			m.mu.Unlock()
			if !ready {
				return err
			}
			m.logf("订阅更新失败，沿用已有配置：%v", err)
		}
	}
	m.mu.Lock()
	m.stoppedByUser = false
	m.settings.AutoStart = true
	_ = m.saveLocked()
	m.mu.Unlock()
	if err := m.start(ctx); err != nil {
		return err
	}
	if err := m.autoSelectBest(ctx); err != nil {
		m.logf("自动选节点失败，可手动选：%v", err)
	}
	m.logf("一键开启完成")
	return nil
}

// proxyURL 供 proxyRouter：内核就绪才返回 mixed 端口地址。
// 未启动但已装内核且有配置时同步懒启动并等待就绪（最长
// 约 12 秒，受请求 ctx 约束），首批图片/剧集请求不再因
// 内核启动竞态整批失败、时灵时不灵；用户手动停止后不拉起。
func (m *mihomoManager) proxyURL(ctx context.Context) (*url.URL, error) {
	if !mihomoSupported() {
		return nil, errors.New("iOS 不支持运行 mihomo 内核，请改用手动代理")
	}
	m.mu.Lock()
	if m.ready {
		port := m.settings.MixedPort
		m.mu.Unlock()
		return &url.URL{Scheme: "http", Host: net.JoinHostPort("127.0.0.1", strconv.Itoa(port))}, nil
	}
	ready := m.kernelInstalledLocked() && m.configReadyLocked()
	stopped := m.stoppedByUser
	if !ready {
		m.mu.Unlock()
		return nil, errors.New("mihomo 内核未就绪：请在设置「网络与代理」下载内核并填写订阅或本地配置")
	}
	if stopped {
		m.mu.Unlock()
		return nil, errors.New("mihomo 内核未开启：请在设置「网络与代理」开启")
	}
	// singleflight：已有在途懒启动就合并等待同一次结果，
	// 不再每请求各起一个 goroutine 排队串行重试 start。
	attempt := m.lazyStart
	if attempt == nil {
		if m.lazyErr != nil && time.Since(m.lazyTried) < mihomoLazyCooldown {
			err := m.lazyErr
			m.mu.Unlock()
			return nil, fmt.Errorf("mihomo 内核启动失败（冷却中，请稍后重试）：%w", err)
		}
		attempt = &mihomoLazyStart{done: make(chan struct{})}
		m.lazyStart = attempt
		safeGo("mihomo-lazy-start", func() {
			// panic 不补齐 attempt 会毒化 singleflight：之后每次
			// 请求都等满 12 秒超时且永不重试。
			defer func() {
				if recovered := recover(); recovered != nil {
					m.mu.Lock()
					if m.lazyStart == attempt {
						m.lazyStart = nil
					}
					m.lazyTried = time.Now()
					m.lazyErr = fmt.Errorf("内核启动异常：%v", recovered)
					attempt.err = m.lazyErr
					m.mu.Unlock()
					close(attempt.done)
					panic(recovered)
				}
			}()
			err := m.start(context.Background())
			m.mu.Lock()
			if m.lazyStart == attempt {
				m.lazyStart = nil
			}
			if err != nil {
				m.lazyTried = time.Now()
				m.lazyErr = err
			} else {
				m.lazyErr = nil
			}
			attempt.err = err
			m.mu.Unlock()
			close(attempt.done)
		})
	}
	m.mu.Unlock()
	timer := time.NewTimer(12 * time.Second)
	defer timer.Stop()
	select {
	case <-attempt.done:
		if attempt.err != nil {
			return nil, fmt.Errorf("mihomo 内核启动失败：%w", attempt.err)
		}
	case <-ctx.Done():
		return nil, ctx.Err()
	case <-timer.C:
		return nil, errors.New("mihomo 内核启动超时，请稍后重试")
	}
	m.mu.Lock()
	defer m.mu.Unlock()
	if !m.ready {
		return nil, errors.New("mihomo 内核未就绪，请稍后重试")
	}
	return &url.URL{Scheme: "http", Host: net.JoinHostPort("127.0.0.1", strconv.Itoa(m.settings.MixedPort))}, nil
}

func (m *mihomoManager) kernelInstalledLocked() bool {
	// 旧版无架构后缀内核：架构对得上就迁移改名继续用，
	// 对不上（手机内核带到电视盒子等）视为未安装，重新下载。
	if _, err := os.Stat(m.kernelPath()); err != nil {
		legacy := m.legacyKernelPath()
		if info, err := os.Stat(legacy); err == nil && info.Size() > 1<<20 {
			if runtime.GOOS == "windows" || mihomoELFArch(legacy) == runtime.GOARCH {
				_ = os.Rename(legacy, m.kernelPath())
			}
		}
	}
	info, err := os.Stat(m.kernelPath())
	if err != nil || !info.Mode().IsRegular() || info.Size() <= 1<<20 {
		return false
	}
	if runtime.GOOS != "windows" {
		if arch := mihomoELFArch(m.kernelPath()); arch != "" && arch != runtime.GOARCH {
			return false
		}
	}
	return true
}

func (m *mihomoManager) configReadyLocked() bool {
	info, err := os.Stat(filepath.Join(m.dir(), "config.yaml"))
	return err == nil && info.Mode().IsRegular() && info.Size() > 0
}

func (m *mihomoManager) kernelVersionLocked() string {
	data, err := os.ReadFile(filepath.Join(m.dir(), "kernel.version"))
	if err != nil {
		return ""
	}
	return strings.TrimSpace(string(data))
}

type mihomoStatus struct {
	Supported        bool     `json:"supported"`
	Platform         string   `json:"platform"`
	Arch             string   `json:"arch"`
	KernelInstalled  bool     `json:"kernelInstalled"`
	KernelVersion    string   `json:"kernelVersion,omitempty"`
	KernelSize       int64    `json:"kernelSize,omitempty"`
	Downloading      bool     `json:"downloading,omitempty"`
	Running          bool     `json:"running"`
	MixedPort        int      `json:"mixedPort"`
	ControllerPort   int      `json:"controllerPort"`
	AutoStart        bool     `json:"autoStart"`
	HasSubscription  bool     `json:"hasSubscription"`
	SubscriptionHost string   `json:"subscriptionHost,omitempty"`
	ConfigReady      bool     `json:"configReady"`
	ConfigSource     string   `json:"configSource,omitempty"`
	Node             string   `json:"node,omitempty"`
	LastError        string   `json:"lastError,omitempty"`
	Logs             []string `json:"logs,omitempty"`
}

func (m *mihomoManager) status(ctx context.Context) mihomoStatus {
	m.mu.Lock()
	status := mihomoStatus{
		Supported:       mihomoSupported(),
		Platform:        runtime.GOOS,
		Arch:            runtime.GOARCH,
		KernelInstalled: m.kernelInstalledLocked(),
		KernelVersion:   m.kernelVersionLocked(),
		Downloading:     m.downloading,
		Running:         m.running,
		MixedPort:       m.settings.MixedPort,
		ControllerPort:  m.settings.ControllerPort,
		AutoStart:       m.settings.AutoStart,
		HasSubscription: m.settings.SubscriptionURL != "",
		ConfigReady:     m.configReadyLocked(),
		ConfigSource:    m.settings.ConfigSource,
		LastError:       m.lastError,
		Logs:            append([]string(nil), m.logs...),
	}
	if parsed, err := url.Parse(m.settings.SubscriptionURL); err == nil {
		status.SubscriptionHost = parsed.Host
	}
	m.mu.Unlock()
	if info, err := os.Stat(m.kernelPath()); err == nil {
		status.KernelSize = info.Size()
	}
	if status.Running {
		if groups, err := m.groups(ctx); err == nil {
			for _, group := range groups {
				if group.Name == "GLOBAL" || status.Node == "" {
					status.Node = group.Now
				}
				if group.Name == "GLOBAL" {
					break
				}
			}
		}
	}
	if len(status.Logs) > 80 {
		status.Logs = status.Logs[len(status.Logs)-80:]
	}
	return status
}

// mihomoSettingsInput 指针区分未传与传空/关：保存订阅地址
// 不能静默关掉自启，切换自启也不能清掉订阅；传空字符串
// 明确表示清除订阅。
type mihomoSettingsInput struct {
	SubscriptionURL *string `json:"subscriptionUrl,omitempty"`
	AutoStart       *bool   `json:"autoStart,omitempty"`
	MixedPort       int     `json:"mixedPort,omitempty"`
	ControllerPort  int     `json:"controllerPort,omitempty"`
}

func (m *mihomoManager) saveSettings(input mihomoSettingsInput) error {
	m.mu.Lock()
	defer m.mu.Unlock()
	// 先校验后一次性提交：校验失败不能污染内存设置，
	// 否则下次任意保存会把未确认的值落盘。
	next := m.settings
	if input.SubscriptionURL != nil {
		subscription := strings.TrimSpace(*input.SubscriptionURL)
		if subscription != "" {
			parsed, err := url.Parse(subscription)
			if err != nil || (parsed.Scheme != "http" && parsed.Scheme != "https") || parsed.Hostname() == "" {
				return errors.New("订阅地址无效，请输入 http/https 地址")
			}
		}
		next.SubscriptionURL = subscription
	}
	if input.AutoStart != nil {
		next.AutoStart = *input.AutoStart
	}
	if input.MixedPort != 0 {
		if input.MixedPort < 1024 || input.MixedPort > 65535 {
			return errors.New("代理端口应在 1024 至 65535")
		}
		next.MixedPort = input.MixedPort
	}
	if input.ControllerPort != 0 {
		if input.ControllerPort < 1024 || input.ControllerPort > 65535 {
			return errors.New("控制端口无效")
		}
		next.ControllerPort = input.ControllerPort
	}
	if next.MixedPort == next.ControllerPort {
		return errors.New("代理端口与控制端口不能相同")
	}
	// 运行中改端口会让 proxyURL/controller 立即指向新端口，
	// 旧内核还在旧端口监听，代理与控制面全断。要求先停止。
	if m.running && (next.MixedPort != m.settings.MixedPort ||
		next.ControllerPort != m.settings.ControllerPort) {
		return errors.New("内核运行中不能改端口，请先停止内核")
	}
	if next.SubscriptionURL != m.settings.SubscriptionURL {
		m.configGen++
	}
	m.settings = next
	return m.saveLocked()
}

// assetPrefixes 当前平台内核资产名前缀（按优先级）。
func mihomoAssetPrefixes() []string {
	switch runtime.GOOS {
	case "android":
		switch runtime.GOARCH {
		case "arm64":
			return []string{"mihomo-android-arm64-v8-"}
		case "arm":
			return []string{"mihomo-android-armv7-"}
		case "amd64":
			return []string{"mihomo-android-amd64-"}
		}
	case "linux":
		switch runtime.GOARCH {
		case "amd64":
			return []string{"mihomo-linux-amd64-compatible-", "mihomo-linux-amd64-"}
		case "arm64":
			return []string{"mihomo-linux-arm64-"}
		case "arm":
			return []string{"mihomo-linux-armv7-"}
		}
	case "darwin":
		return []string{"mihomo-darwin-" + runtime.GOARCH + "-"}
	case "windows":
		return []string{"mihomo-windows-" + runtime.GOARCH + "-"}
	}
	return nil
}

func mihomoPickAsset(names []string, prefixes []string) string {
	for _, prefix := range prefixes {
		for _, name := range names {
			if strings.HasPrefix(name, prefix) &&
				(strings.HasSuffix(name, ".gz") || strings.HasSuffix(name, ".zip")) {
				return name
			}
		}
	}
	return ""
}

// GitHub 加速镜像（与链接诊断同一批）：下载内核前并发测速，
// 自动选最快镜像，直连也参与测速；最快失败再按速度顺延。
var mihomoDownloadMirrors = []string{
	"",
	"https://ghproxy.imciel.com/",
	"https://gh-proxy.org/",
	"https://gh.nny.de5.net/",
	"https://gh.llkk.cc/",
	"https://edgeone.gh-proxy.org/",
	"https://ghfast.top/",
	"https://gh-proxy.com/",
}

// mihomoRankMirrors 并发探测每个镜像拉取目标地址前 64KB 的
// 耗时，按快到慢排序；探测失败的排最后（仍保留作兜底）。
func mihomoRankMirrors(ctx context.Context, client *http.Client, address string) []string {
	type result struct {
		mirror  string
		elapsed time.Duration
		ok      bool
	}
	results := make(chan result, len(mihomoDownloadMirrors))
	for _, mirror := range mihomoDownloadMirrors {
		safeGo("mihomo-mirror-probe", func() {
			defer func() {
				if recovered := recover(); recovered != nil {
					results <- result{mirror: mirror}
					panic(recovered)
				}
			}()
			probeCtx, cancel := context.WithTimeout(ctx, 8*time.Second)
			defer cancel()
			start := time.Now()
			request, err := http.NewRequestWithContext(probeCtx, http.MethodGet, mirror+address, nil)
			if err != nil {
				results <- result{mirror: mirror}
				return
			}
			request.Header.Set("User-Agent", "Candy/mihomo")
			request.Header.Set("Range", "bytes=0-65535")
			response, err := client.Do(request)
			if err != nil {
				results <- result{mirror: mirror}
				return
			}
			_, readErr := io.Copy(io.Discard, io.LimitReader(response.Body, 65536))
			response.Body.Close()
			ok := readErr == nil &&
				(response.StatusCode == http.StatusOK || response.StatusCode == http.StatusPartialContent)
			results <- result{mirror: mirror, elapsed: time.Since(start), ok: ok}
		})
	}
	ranked := make([]result, 0, len(mihomoDownloadMirrors))
	for range mihomoDownloadMirrors {
		ranked = append(ranked, <-results)
	}
	sort.SliceStable(ranked, func(i, j int) bool {
		if ranked[i].ok != ranked[j].ok {
			return ranked[i].ok
		}
		return ranked[i].elapsed < ranked[j].elapsed
	})
	mirrors := make([]string, 0, len(ranked))
	for _, item := range ranked {
		mirrors = append(mirrors, item.mirror)
	}
	return mirrors
}

func mihomoMirrorLabel(mirror string) string {
	if mirror == "" {
		return "GitHub 直连"
	}
	if parsed, err := url.Parse(mirror); err == nil && parsed.Host != "" {
		return parsed.Host
	}
	return mirror
}

// mihomoParseDigest 解析 GitHub 资产 digest（"sha256:<hex>"），
// 格式不对返回空，调用方按无 digest 处理（只许直连）。
func mihomoParseDigest(digest string) string {
	hexPart, ok := strings.CutPrefix(strings.ToLower(strings.TrimSpace(digest)), "sha256:")
	if !ok || len(hexPart) != 64 {
		return ""
	}
	if _, err := hex.DecodeString(hexPart); err != nil {
		return ""
	}
	return hexPart
}

func (m *mihomoManager) downloadKernel(ctx context.Context) error {
	if !mihomoSupported() {
		return errors.New("iOS 不支持运行 mihomo 内核")
	}
	prefixes := mihomoAssetPrefixes()
	if len(prefixes) == 0 {
		return fmt.Errorf("当前平台 %s/%s 没有可用的 mihomo 内核", runtime.GOOS, runtime.GOARCH)
	}
	m.mu.Lock()
	if m.running {
		m.mu.Unlock()
		return errors.New("请先停止内核再更新")
	}
	if m.downloading {
		m.mu.Unlock()
		return errors.New("内核正在下载")
	}
	m.downloading = true
	m.mu.Unlock()
	defer func() {
		m.mu.Lock()
		m.downloading = false
		m.mu.Unlock()
	}()

	client := &http.Client{Timeout: 120 * time.Second}
	fetch := func(address string, mirrors []string) ([]byte, error) {
		var lastErr error
		for _, mirror := range mirrors {
			request, err := http.NewRequestWithContext(ctx, http.MethodGet, mirror+address, nil)
			if err != nil {
				return nil, err
			}
			request.Header.Set("User-Agent", "Candy/mihomo")
			response, err := client.Do(request)
			if err != nil {
				lastErr = err
				continue
			}
			data, readErr := io.ReadAll(io.LimitReader(response.Body, mihomoMaxKernelBytes+1))
			response.Body.Close()
			if readErr != nil || response.StatusCode != http.StatusOK {
				lastErr = fmt.Errorf("下载失败（%d）", response.StatusCode)
				continue
			}
			if len(data) > mihomoMaxKernelBytes {
				return nil, errors.New("内核文件过大")
			}
			return data, nil
		}
		return nil, lastErr
	}

	// GitHub API 取最新版资产清单：清单决定下载地址与 digest，
	// 只许直连 api.github.com。镜像兜底会让镜像伪造清单+
	// 匹配的 digest，校验同源失效等于任意代码执行；
	// 镜像只传输资产包（有直连清单的 digest 校验）。
	releaseData, err := fetch("https://api.github.com/repos/MetaCubeX/mihomo/releases/latest", []string{""})
	if err != nil {
		return fmt.Errorf("获取 mihomo 最新版本失败：%v", err)
	}
	var release struct {
		TagName string `json:"tag_name"`
		Assets  []struct {
			Name   string `json:"name"`
			URL    string `json:"browser_download_url"`
			Digest string `json:"digest"`
		} `json:"assets"`
	}
	if json.Unmarshal(releaseData, &release) != nil || len(release.Assets) == 0 {
		return errors.New("mihomo 版本信息无效")
	}
	names := make([]string, 0, len(release.Assets))
	urls := map[string]string{}
	digests := map[string]string{}
	for _, asset := range release.Assets {
		names = append(names, asset.Name)
		urls[asset.Name] = asset.URL
		digests[asset.Name] = asset.Digest
	}
	name := mihomoPickAsset(names, prefixes)
	if name == "" {
		return fmt.Errorf("mihomo %s 没有 %s/%s 的内核包", release.TagName, runtime.GOOS, runtime.GOARCH)
	}
	// 自动选择最快镜像：并发测速后按速度下载，失败顺延下一镜像。
	// 每份下载都按 GitHub 清单 digest（sha256）校验，镜像篡改
	// 或截断的包直接换下一镜像，全部不符才报错，绝不装未校验包。
	// 清单无 digest 时只许直连，不经镜像。
	wantDigest := mihomoParseDigest(digests[name])
	mirrors := mihomoRankMirrors(ctx, client, urls[name])
	if wantDigest == "" {
		m.logf("内核清单无 digest，只走 GitHub 直连下载")
		mirrors = []string{""}
	}
	m.logf("下载内核 %s（%s），最快镜像 %s", name, release.TagName, mihomoMirrorLabel(mirrors[0]))
	var archive []byte
	var lastErr error
	for _, mirror := range mirrors {
		data, fetchErr := fetch(urls[name], []string{mirror})
		if fetchErr != nil {
			lastErr = fetchErr
			continue
		}
		if wantDigest != "" {
			sum := sha256.Sum256(data)
			if hex.EncodeToString(sum[:]) != wantDigest {
				lastErr = errors.New("内核包 sha256 校验不符")
				m.logf("镜像 %s 内核包校验不符，换下一镜像", mihomoMirrorLabel(mirror))
				continue
			}
		}
		archive = data
		break
	}
	if archive == nil {
		return fmt.Errorf("下载 mihomo 内核失败：%v", lastErr)
	}
	binary, err := mihomoExtractKernel(name, archive)
	if err != nil {
		return err
	}
	if len(binary) < 1<<20 || len(binary) > mihomoMaxKernelBytes {
		return errors.New("mihomo 内核文件异常")
	}
	m.mu.Lock()
	defer m.mu.Unlock()
	if err := os.MkdirAll(m.dir(), 0700); err != nil {
		return err
	}
	temporary := m.kernelPath() + ".tmp"
	if err := os.WriteFile(temporary, binary, 0755); err != nil {
		return err
	}
	if err := os.Rename(temporary, m.kernelPath()); err != nil {
		_ = os.Remove(temporary)
		return err
	}
	_ = os.Chmod(m.kernelPath(), 0755)
	_ = os.WriteFile(filepath.Join(m.dir(), "kernel.version"), []byte(release.TagName), 0600)
	m.lastError = ""
	m.logLocked("内核已安装 " + release.TagName)
	return nil
}

func mihomoExtractKernel(name string, archive []byte) ([]byte, error) {
	if strings.HasSuffix(name, ".gz") {
		reader, err := gzip.NewReader(bytes.NewReader(archive))
		if err != nil {
			return nil, errors.New("mihomo 内核包损坏")
		}
		defer reader.Close()
		return io.ReadAll(io.LimitReader(reader, mihomoMaxKernelBytes+1))
	}
	if strings.HasSuffix(name, ".zip") {
		reader, err := zip.NewReader(bytes.NewReader(archive), int64(len(archive)))
		if err != nil {
			return nil, errors.New("mihomo 内核包损坏")
		}
		for _, file := range reader.File {
			base := filepath.Base(file.Name)
			if strings.HasPrefix(base, "mihomo") && (strings.HasSuffix(base, ".exe") || !strings.Contains(base, ".")) {
				opened, err := file.Open()
				if err != nil {
					return nil, err
				}
				defer opened.Close()
				return io.ReadAll(io.LimitReader(opened, mihomoMaxKernelBytes+1))
			}
		}
		return nil, errors.New("mihomo 内核包里没有可执行文件")
	}
	return nil, errors.New("mihomo 内核包格式不支持")
}

func (m *mihomoManager) deleteKernel() error {
	m.mu.Lock()
	defer m.mu.Unlock()
	if m.running {
		return errors.New("请先停止内核再删除")
	}
	_ = os.Remove(m.kernelPath())
	_ = os.Remove(m.legacyKernelPath())
	_ = os.Remove(filepath.Join(m.dir(), "kernel.version"))
	m.logLocked("内核已删除")
	return nil
}

// buildConfig 把订阅/本地 YAML 与糖果的端口、控制面设置合并：
// 剥掉顶层冲突/沙箱键后在文件头写入我们的设置，节点与规则原样保留。
// 订阅是第三方内容：listeners/tunnels/dns 等能开额外入站或劫持
// 解析，external-controller* 能开控制面，全部剥掉；引号键、
// 显式键（? key）、标签前缀、合并键（<<）、文档标记等写法
// 一并识别，不能靠换写法绕过剥离（重复键后写覆盖头部同理）。
var mihomoStrippedKeys = map[string]bool{
	"mixed-port": true, "port": true, "socks-port": true, "redir-port": true,
	"tproxy-port": true, "external-controller": true, "external-ui": true,
	"external-ui-name": true, "external-ui-url": true,
	"external-controller-tls": true, "external-controller-cors": true,
	"external-controller-unix": true, "external-controller-pipe": true,
	"external-doh-server": true, "secret": true, "allow-lan": true,
	"bind-address": true, "tun": true, "mode": true, "log-level": true,
	"authentication": true, "users": true, "skip-auth-prefixes": true,
	"lan-allowed-ips": true, "lan-disallowed-ips": true,
	"listeners": true, "tunnels": true, "ss-config": true,
	"vmess-config": true, "dns": true, "hosts": true, "sniffer": true,
	"iptables": true, "ebpf": true, "interface-name": true,
	"routing-mark": true, "find-process-mode": true,
	"geo-auto-update": true, "geox-url": true, "profile": true,
	"<<": true,
}

// mihomoTopLevelKey 提取顶层（行首）YAML 键并归一化：
// 去显式键标记、标签、引号。非顶层/无键行返回空。
func mihomoTopLevelKey(line string) string {
	if line == "" || line[0] == ' ' || line[0] == '\t' || line[0] == '#' ||
		line[0] == '-' {
		return ""
	}
	rest := strings.TrimSpace(line)
	// 显式键：? key / ? "key"
	if strings.HasPrefix(rest, "? ") {
		rest = strings.TrimSpace(rest[2:])
	}
	// 标签前缀：!!str key / !tag key
	if strings.HasPrefix(rest, "!") {
		if _, after, found := strings.Cut(rest, " "); found {
			rest = strings.TrimSpace(after)
		}
	}
	if rest == "" {
		return ""
	}
	if rest[0] == '"' || rest[0] == '\'' {
		quote := rest[0]
		for i := 1; i < len(rest); i++ {
			if quote == '"' && rest[i] == '\\' {
				i++
				continue
			}
			if rest[i] == quote {
				if quote == '\'' && i+1 < len(rest) && rest[i+1] == '\'' {
					i++
					continue
				}
				raw := rest[:i+1]
				if !strings.HasPrefix(strings.TrimSpace(rest[i+1:]), ":") {
					return ""
				}
				if quote == '"' {
					if unquoted, err := strconv.Unquote(raw); err == nil {
						return strings.ToLower(strings.TrimSpace(unquoted))
					}
					return ""
				}
				return strings.ToLower(strings.TrimSpace(
					strings.ReplaceAll(raw[1:len(raw)-1], "''", "'")))
			}
		}
		return ""
	}
	key, _, found := strings.Cut(rest, ":")
	if !found {
		return ""
	}
	return strings.ToLower(strings.TrimSpace(key))
}

func (m *mihomoManager) buildConfigLocked(base []byte) []byte {
	var kept []string
	skipping := false
	for _, line := range strings.Split(string(base), "\n") {
		line = strings.TrimSuffix(line, "\r")
		trimmed := strings.TrimSpace(line)
		// 文档标记/指令剥掉并入同一文档，否则头部设置与订阅
		// 分属两个文档，剥离判断与内核实际读取会对不上。
		if trimmed == "---" || trimmed == "..." ||
			strings.HasPrefix(trimmed, "%YAML") ||
			strings.HasPrefix(trimmed, "%TAG") {
			continue
		}
		// 顶层 flow mapping 与头部块映射拼不到一起，且能藏
		// external-controller 等键，整行丢弃（订阅极少这样写）。
		if strings.HasPrefix(line, "{") {
			skipping = false
			continue
		}
		if key := mihomoTopLevelKey(line); key != "" {
			skipping = mihomoStrippedKeys[key]
			if skipping {
				continue
			}
		} else if skipping {
			// 被剥键的子行：缩进、空行、注释，以及与父键同
			// 缩进的序列项（listeners:\n- name: ...）。
			continue
		}
		kept = append(kept, line)
	}
	// mode: global：进内核的请求全部走选定节点，不再被订阅
	// 规则分流（CN 域名判 DIRECT 导致同一模块不同 CDN 出口
	// 不一致、时灵时不灵）；profile.store-selected 持久化
	// 节点选择，重启不回默认节点。
	header := fmt.Sprintf("mixed-port: %d\nexternal-controller: 127.0.0.1:%d\nsecret: %s\nallow-lan: false\nmode: global\nlog-level: info\nprofile:\n  store-selected: true\n",
		m.settings.MixedPort, m.settings.ControllerPort, m.settings.Secret)
	return []byte(header + strings.Join(kept, "\n"))
}

// mihomoValidConfig 结构校验：顶层 proxies 须有至少一个
// 节点条目，或 proxy-providers 须有至少一个 provider。
// 注释里写 proxies:、空列表 proxies: [] 都不算有效——
// 旧实现 strings.Contains 会把这类垃圾配置放行并覆盖旧配置。
func mihomoValidConfig(data []byte) bool {
	section := ""
	for _, line := range strings.Split(string(data), "\n") {
		line = strings.TrimSuffix(line, "\r")
		trimmed := strings.TrimSpace(line)
		if trimmed == "" || strings.HasPrefix(trimmed, "#") {
			continue
		}
		if key := mihomoTopLevelKey(line); key != "" {
			section = key
			if key != "proxies" && key != "proxy-providers" {
				continue
			}
			// 同行 flow 形态：proxies: [{...}] / proxy-providers: {a: {...}}
			_, rest, _ := strings.Cut(line, ":")
			rest = strings.TrimSpace(rest)
			if rest != "" && rest != "[]" && rest != "{}" &&
				!strings.HasPrefix(rest, "#") &&
				!strings.HasPrefix(rest, "&") &&
				!strings.HasPrefix(rest, "*") &&
				!strings.HasPrefix(rest, "!") {
				return true
			}
			continue
		}
		switch section {
		case "proxies":
			if strings.HasPrefix(trimmed, "- ") || trimmed == "-" {
				return true
			}
		case "proxy-providers":
			// provider 是映射条目：缩进的 key: 行。
			if line[0] == ' ' || line[0] == '\t' {
				if key, _, found := strings.Cut(trimmed, ":"); found &&
					key != "" && !strings.ContainsAny(key, " \t") {
					return true
				}
			}
		}
	}
	return false
}

// mihomoConfigBackup 新配置生效前的旧配置快照：reload/重启
// 失败时回滚文件与 ConfigSource，旧节点选择随旧配置保留。
type mihomoConfigBackup struct {
	source         string
	prevSource     string
	hadConfig      bool
	prevConfig     []byte
	hadSourceFile  bool
	prevSourceFile []byte
}

// applyConfigLocked 校验并落盘新配置：先转换+结构校验，
// 写候选临时文件，校验通过才 rename 覆盖正式文件；
// 返回旧配置备份供激活失败回滚。校验失败旧配置原样不动。
func (m *mihomoManager) applyConfigLocked(base []byte, source string) (mihomoConfigBackup, error) {
	backup := mihomoConfigBackup{source: source, prevSource: m.settings.ConfigSource}
	if len(base) == 0 || len(base) > mihomoMaxConfigBytes {
		return backup, errors.New("配置为空或过大")
	}
	converted, err := convertMihomoSubscription(base)
	if err != nil {
		return backup, err
	}
	base = converted
	if !mihomoValidConfig(base) {
		return backup, errors.New("配置里没有 proxies 节点，不是有效的 Clash/mihomo 配置")
	}
	built := m.buildConfigLocked(base)
	if !mihomoValidConfig(built) {
		return backup, errors.New("配置里没有 proxies 节点，不是有效的 Clash/mihomo 配置")
	}
	if err := os.MkdirAll(m.dir(), 0700); err != nil {
		return backup, err
	}
	sourcePath := filepath.Join(m.dir(), source+".yaml")
	configPath := filepath.Join(m.dir(), "config.yaml")
	if data, err := os.ReadFile(configPath); err == nil {
		backup.hadConfig, backup.prevConfig = true, data
	}
	if data, err := os.ReadFile(sourcePath); err == nil {
		backup.hadSourceFile, backup.prevSourceFile = true, data
	}
	sourceCandidate := sourcePath + ".candidate"
	configCandidate := configPath + ".candidate"
	cleanup := func() {
		_ = os.Remove(sourceCandidate)
		_ = os.Remove(configCandidate)
	}
	if err := nativeDownloadWrite(sourceCandidate, base); err != nil {
		cleanup()
		return backup, err
	}
	if err := nativeDownloadWrite(configCandidate, built); err != nil {
		cleanup()
		return backup, err
	}
	// 候选文件回读再校验一遍，确认落盘内容结构完整才覆盖。
	for _, candidate := range []string{sourceCandidate, configCandidate} {
		data, err := os.ReadFile(candidate)
		if err != nil || !mihomoValidConfig(data) {
			cleanup()
			return backup, errors.New("新配置校验失败，已保留旧配置")
		}
	}
	if err := os.Rename(sourceCandidate, sourcePath); err != nil {
		cleanup()
		return backup, err
	}
	if err := os.Rename(configCandidate, configPath); err != nil {
		cleanup()
		_ = m.restoreConfigLocked(backup)
		return backup, err
	}
	m.settings.ConfigSource = source
	if err := m.saveLocked(); err != nil {
		_ = m.restoreConfigLocked(backup)
		return backup, err
	}
	return backup, nil
}

// restoreConfigLocked 回滚到备份的旧配置（文件与来源）。
func (m *mihomoManager) restoreConfigLocked(backup mihomoConfigBackup) error {
	sourcePath := filepath.Join(m.dir(), backup.source+".yaml")
	configPath := filepath.Join(m.dir(), "config.yaml")
	var firstErr error
	restore := func(path string, existed bool, data []byte) {
		var err error
		if existed {
			err = nativeDownloadWrite(path, data)
		} else {
			err = os.Remove(path)
			if errors.Is(err, os.ErrNotExist) {
				err = nil
			}
		}
		if err != nil && firstErr == nil {
			firstErr = err
		}
	}
	restore(sourcePath, backup.hadSourceFile, backup.prevSourceFile)
	restore(configPath, backup.hadConfig, backup.prevConfig)
	m.settings.ConfigSource = backup.prevSource
	if err := m.saveLocked(); err != nil && firstErr == nil {
		firstErr = err
	}
	return firstErr
}

func (m *mihomoManager) rollbackConfig(backup mihomoConfigBackup) {
	m.mu.Lock()
	err := m.restoreConfigLocked(backup)
	m.mu.Unlock()
	if err != nil {
		m.logf("回滚旧配置失败：%v", err)
	}
}

// activateConfig 新配置落盘后激活：运行中热重载、未运行则
// 启动；失败回滚旧配置并尽量恢复旧内核。手动选过的节点
// 不被更新覆盖：仅首次配置（此前无配置）自动选最快节点，
// 一键开启与手动「自动选择」另行触发 autoSelectBest。
func (m *mihomoManager) activateConfig(ctx context.Context, backup mihomoConfigBackup, running, stoppedByUser bool, label string) error {
	if stoppedByUser && !running {
		// 用户已手动停内核：只落配置（已结构校验），不复活内核。
		m.logf("%s，内核保持停止（用户已手动停止）", label)
		return nil
	}
	var activateErr error
	if running {
		activateErr = m.reload(ctx)
	} else {
		activateErr = m.start(ctx)
	}
	if activateErr != nil {
		m.mu.Lock()
		kernelInstalled := m.kernelInstalledLocked()
		m.mu.Unlock()
		if !kernelInstalled {
			// 内核未下载：配置本身已更新成功，开启内核后可选节点。
			m.logf("%s，内核未开启：%v", label, activateErr)
			return nil
		}
		if !backup.hadConfig {
			// 无旧配置可回滚：保留新配置供修正，明确报错。
			return fmt.Errorf("%s，但内核加载新配置失败：%w", label, activateErr)
		}
		m.rollbackConfig(backup)
		// 恢复旧内核：热重载失败可能已停掉进程，reload 会
		// 在控制面不可达时走重启路径拉起旧配置。
		if err := m.reload(ctx); err != nil {
			m.logf("回滚后恢复旧内核失败：%v", err)
		}
		return fmt.Errorf("新配置加载失败，已回滚旧配置：%w", activateErr)
	}
	if !backup.hadConfig {
		if err := m.autoSelectBest(ctx); err != nil {
			m.logf("自动选节点失败：%v", err)
		}
	}
	return nil
}

func (m *mihomoManager) updateSubscription(ctx context.Context) error {
	m.mu.Lock()
	address := m.settings.SubscriptionURL
	m.configGen++
	generation := m.configGen
	m.mu.Unlock()
	if address == "" {
		return errors.New("请先填写订阅地址")
	}
	request, err := http.NewRequestWithContext(ctx, http.MethodGet, address, nil)
	if err != nil {
		return errors.New("订阅地址无效")
	}
	// 订阅服务按 UA 下发 Clash 配置，必须伪装 Clash 客户端。
	request.Header.Set("User-Agent", "clash.meta")
	client := &http.Client{Timeout: 60 * time.Second}
	response, err := client.Do(request)
	if err != nil {
		return fmt.Errorf("订阅下载失败：%v", err)
	}
	defer response.Body.Close()
	data, err := io.ReadAll(io.LimitReader(response.Body, mihomoMaxConfigBytes+1))
	if err != nil || response.StatusCode != http.StatusOK {
		return fmt.Errorf("订阅下载失败（%d）", response.StatusCode)
	}
	m.mu.Lock()
	if generation != m.configGen || address != m.settings.SubscriptionURL {
		m.mu.Unlock()
		return errors.New("订阅地址已变更，本次更新已丢弃，请重新更新")
	}
	backup, err := m.applyConfigLocked(data, "subscription")
	running := m.running
	stoppedByUser := m.stoppedByUser
	m.mu.Unlock()
	if err != nil {
		return err
	}
	m.logf("订阅已更新（%d 字节）", len(data))
	return m.activateConfig(ctx, backup, running, stoppedByUser, "订阅已更新")
}

func (m *mihomoManager) saveLocalConfig(ctx context.Context, text string) error {
	m.mu.Lock()
	// 存本地配置使在途订阅下载过期，完成时不得覆盖本地配置。
	m.configGen++
	backup, err := m.applyConfigLocked([]byte(text), "local")
	running := m.running
	stoppedByUser := m.stoppedByUser
	m.mu.Unlock()
	if err != nil {
		return err
	}
	m.logf("本地配置已保存")
	return m.activateConfig(ctx, backup, running, stoppedByUser, "本地配置已保存")
}

func (m *mihomoManager) localConfigText() string {
	m.mu.Lock()
	source := m.settings.ConfigSource
	m.mu.Unlock()
	if source != "local" {
		return ""
	}
	data, err := os.ReadFile(filepath.Join(m.dir(), "local.yaml"))
	if err != nil || len(data) > mihomoMaxConfigBytes {
		return ""
	}
	return string(data)
}

func (m *mihomoManager) controller(ctx context.Context, method, path string, body any) ([]byte, error) {
	m.mu.Lock()
	port, secret := m.settings.ControllerPort, m.settings.Secret
	m.mu.Unlock()
	var reader io.Reader
	if body != nil {
		data, _ := json.Marshal(body)
		reader = bytes.NewReader(data)
	}
	request, err := http.NewRequestWithContext(ctx, method,
		"http://127.0.0.1:"+strconv.Itoa(port)+path, reader)
	if err != nil {
		return nil, err
	}
	if secret != "" {
		request.Header.Set("Authorization", "Bearer "+secret)
	}
	if body != nil {
		request.Header.Set("Content-Type", "application/json")
	}
	client := &http.Client{Timeout: 15 * time.Second}
	response, err := client.Do(request)
	if err != nil {
		return nil, err
	}
	defer response.Body.Close()
	data, _ := io.ReadAll(io.LimitReader(response.Body, 4<<20))
	if response.StatusCode >= 300 {
		return nil, fmt.Errorf("内核控制接口返回 %d", response.StatusCode)
	}
	return data, nil
}

func (m *mihomoManager) reload(ctx context.Context) error {
	path := filepath.Join(m.dir(), "config.yaml")
	if _, err := m.controller(ctx, http.MethodPut, "/configs?force=true",
		map[string]string{"path": path}); err != nil {
		m.logf("配置热重载失败，重启内核：%v", err)
		m.startMu.Lock()
		defer m.startMu.Unlock()
		if err := m.stopLocked(); err != nil {
			return err
		}
		m.mu.Lock()
		m.stoppedByUser = false
		m.mu.Unlock()
		return m.startLocked(ctx)
	}
	m.logf("配置已热重载")
	m.engine.resetNetwork()
	return nil
}

type mihomoLogWriter struct{ manager *mihomoManager }

func (writer mihomoLogWriter) Write(data []byte) (int, error) {
	for _, line := range strings.Split(string(data), "\n") {
		writer.manager.mu.Lock()
		writer.manager.logLocked(line)
		writer.manager.mu.Unlock()
	}
	return len(data), nil
}

func (m *mihomoManager) start(ctx context.Context) error {
	// 串行化 start/stop：懒启动与手动并发不双开内核。
	m.startMu.Lock()
	defer m.startMu.Unlock()
	return m.startLocked(ctx)
}

func (m *mihomoManager) startLocked(ctx context.Context) error {
	if !mihomoSupported() {
		return errors.New("iOS 不支持运行 mihomo 内核")
	}
	m.mu.Lock()
	m.stoppedByUser = false
	if m.running {
		m.mu.Unlock()
		return nil
	}
	if !m.kernelInstalledLocked() {
		m.mu.Unlock()
		return errors.New("请先下载 mihomo 内核")
	}
	if !m.configReadyLocked() {
		m.mu.Unlock()
		return errors.New("请先填写订阅地址更新，或保存本地配置")
	}
	// 端口被占时顺延（避开另一端口、不超 65535），
	// 顺延只在本进程生效不落盘，避免端口漂移持久化。
	for _, port := range []*int{&m.settings.MixedPort, &m.settings.ControllerPort} {
		other := m.settings.ControllerPort
		if port == &m.settings.ControllerPort {
			other = m.settings.MixedPort
		}
		for tries := 0; tries < 20 && *port <= 65535; tries++ {
			if *port == other {
				*port++
				continue
			}
			listener, err := net.Listen("tcp", net.JoinHostPort("127.0.0.1", strconv.Itoa(*port)))
			if err == nil {
				listener.Close()
				break
			}
			*port++
		}
		if *port > 65535 {
			m.mu.Unlock()
			return errors.New("代理端口被占满，无法启动内核")
		}
	}
	// 端口可能顺延，按当前设置重建 config.yaml 头部。
	source := m.settings.ConfigSource
	if source == "" {
		source = "subscription"
	}
	if base, err := os.ReadFile(filepath.Join(m.dir(), source+".yaml")); err == nil {
		_ = nativeDownloadWrite(filepath.Join(m.dir(), "config.yaml"), m.buildConfigLocked(base))
	}
	kernel, dir := m.kernelPath(), m.dir()
	mixedPort := m.settings.MixedPort
	m.mu.Unlock()

	_ = os.Chmod(kernel, 0755)
	_ = os.MkdirAll(filepath.Join(dir, "tmp"), 0700)
	var lastErr error
	for _, args := range mihomoLaunchCommands(kernel, dir) {
		if err := m.launch(ctx, args, dir, mixedPort); err != nil {
			lastErr = err
			m.logf("内核启动方式 %s 失败：%v", args[0], err)
			continue
		}
		// 手动/自动启动成功清掉懒启动失败冷却。
		m.mu.Lock()
		m.lazyErr = nil
		m.mu.Unlock()
		return nil
	}
	m.mu.Lock()
	m.lastError = "内核启动失败：" + lastErr.Error()
	m.logLocked(m.lastError)
	m.mu.Unlock()
	return errors.New(m.lastError)
}

// mihomoLaunchCommands 内核启动命令候选（按优先级）。
// 安卓经系统 linker 执行：直接 exec 数据目录文件会被 W^X
// 拦截报 permission denied，linker 加载 PIE 内核不受此限
// （与 FongMi 类壳子下载运行内核同一机制）；linker 缺失
// 或加载失败再回退直接执行。其它平台直接执行。
func mihomoLaunchCommands(kernel, dir string) [][]string {
	return mihomoLaunchCommandsFor(runtime.GOOS, runtime.GOARCH, kernel, dir,
		func(path string) bool {
			info, err := os.Stat(path)
			return err == nil && !info.IsDir()
		})
}

func mihomoLaunchCommandsFor(goos, goarch, kernel, dir string, exists func(string) bool) [][]string {
	args := []string{"-d", dir, "-f", filepath.Join(dir, "config.yaml")}
	direct := append([]string{kernel}, args...)
	if goos != "android" {
		return [][]string{direct}
	}
	linker := "/system/bin/linker64"
	if goarch == "arm" || goarch == "386" {
		linker = "/system/bin/linker"
	}
	if !exists(linker) {
		return [][]string{direct}
	}
	viaLinker := append([]string{linker, kernel}, args...)
	return [][]string{viaLinker, direct}
}

// launch 以一种方式启动内核并等控制面就绪；进程秒退或
// 控制面超时则杀掉清理，返回错误供上层换下一种方式。
func (m *mihomoManager) launch(ctx context.Context, args []string, dir string, mixedPort int) error {
	command := exec.Command(args[0], args[1:]...)
	command.Stdout = mihomoLogWriter{m}
	command.Stderr = mihomoLogWriter{m}
	// 安卓没有 /tmp，内核临时文件落数据目录。
	command.Env = append(os.Environ(), "TMPDIR="+filepath.Join(dir, "tmp"), "HOME="+dir)
	if err := command.Start(); err != nil {
		return err
	}
	m.mu.Lock()
	m.cmd = command
	m.running = true
	m.ready = false
	m.lastError = ""
	m.mu.Unlock()
	done := make(chan struct{})
	var waitErr error
	m.mu.Lock()
	m.done = done
	m.mu.Unlock()
	// 广播关闭：探活/退出监听/stop 都能收到，不抢单值。
	safeGo("mihomo-kernel-wait", func() {
		// defer 关闭：Wait panic 时 done 不关，start 的
		// Kill 后 <-done 会永久挂死。
		defer close(done)
		waitErr = command.Wait()
	})
	deadline := time.Now().Add(10 * time.Second)
	for time.Now().Before(deadline) {
		select {
		case <-done:
			m.mu.Lock()
			if m.cmd == command {
				m.cmd = nil
				m.running = false
				m.ready = false
			}
			m.mu.Unlock()
			if waitErr != nil {
				return fmt.Errorf("内核启动后立即退出：%v", waitErr)
			}
			return errors.New("内核启动后立即退出，见运行日志")
		default:
		}
		probeCtx, cancel := context.WithTimeout(ctx, 2*time.Second)
		_, err := m.controller(probeCtx, http.MethodGet, "/version", nil)
		cancel()
		if err == nil {
			m.mu.Lock()
			m.ready = true
			m.logLocked(fmt.Sprintf("内核已开启，代理端口 %d", mixedPort))
			m.mu.Unlock()
			safeGo("mihomo-kernel-exit-watch", func() {
				<-done
				err := waitErr
				m.mu.Lock()
				if m.cmd == command {
					m.cmd = nil
					m.running = false
					m.ready = false
					if err != nil {
						m.lastError = "内核已退出：" + err.Error()
						m.logLocked(m.lastError)
					} else {
						m.logLocked("内核已停止")
					}
				}
				m.mu.Unlock()
			})
			m.engine.resetNetwork()
			return nil
		}
		time.Sleep(250 * time.Millisecond)
	}
	_ = command.Process.Kill()
	<-done
	m.mu.Lock()
	if m.cmd == command {
		m.cmd = nil
		m.running = false
		m.ready = false
	}
	m.mu.Unlock()
	return errors.New("内核已启动但控制面未就绪，见运行日志")
}

func (m *mihomoManager) stop() error {
	m.startMu.Lock()
	defer m.startMu.Unlock()
	return m.stopLocked()
}

func (m *mihomoManager) stopLocked() error {
	m.mu.Lock()
	// 手动停止后懒启动不再拉起，开关关得掉；手动开启才清。
	m.stoppedByUser = true
	command := m.cmd
	done := m.done
	m.cmd = nil
	m.done = nil
	m.running = false
	m.ready = false
	m.mu.Unlock()
	if command == nil || command.Process == nil {
		return nil
	}
	_ = command.Process.Kill()
	if done != nil {
		// 等进程真退出再返回，紧接 start 不撞旧端口。
		select {
		case <-done:
		case <-time.After(3 * time.Second):
		}
	}
	m.logf("内核已停止")
	m.engine.resetNetwork()
	return nil
}

type mihomoNode struct {
	Name  string `json:"name"`
	Type  string `json:"type"`
	Delay int    `json:"delay,omitempty"` // ms，0=未测/超时
}

type mihomoGroup struct {
	Name    string       `json:"name"`
	Type    string       `json:"type"`
	Now     string       `json:"now"`
	Options []mihomoNode `json:"options"`
}

func (m *mihomoManager) groups(ctx context.Context) ([]mihomoGroup, error) {
	data, err := m.controller(ctx, http.MethodGet, "/proxies", nil)
	if err != nil {
		return nil, errors.New("内核未运行或控制面不可达")
	}
	var payload struct {
		Proxies map[string]struct {
			Type    string   `json:"type"`
			Now     string   `json:"now"`
			All     []string `json:"all"`
			History []struct {
				Delay int `json:"delay"`
			} `json:"history"`
		} `json:"proxies"`
	}
	if json.Unmarshal(data, &payload) != nil {
		return nil, errors.New("内核节点数据无效")
	}
	delayOf := func(name string) int {
		entry, ok := payload.Proxies[name]
		if !ok || len(entry.History) == 0 {
			return 0
		}
		return entry.History[len(entry.History)-1].Delay
	}
	groups := []mihomoGroup{}
	for name, entry := range payload.Proxies {
		if len(entry.All) == 0 {
			continue
		}
		group := mihomoGroup{Name: name, Type: entry.Type, Now: entry.Now}
		for _, option := range entry.All {
			group.Options = append(group.Options, mihomoNode{
				Name: option, Type: payload.Proxies[option].Type, Delay: delayOf(option),
			})
		}
		groups = append(groups, group)
	}
	sort.Slice(groups, func(i, j int) bool {
		if (groups[i].Name == "GLOBAL") != (groups[j].Name == "GLOBAL") {
			return groups[i].Name == "GLOBAL"
		}
		return groups[i].Name < groups[j].Name
	})
	return groups, nil
}

func (m *mihomoManager) selectNode(ctx context.Context, group, node string) error {
	if group == "" || node == "" {
		return errors.New("请选择节点")
	}
	if _, err := m.controller(ctx, http.MethodPut,
		"/proxies/"+url.PathEscape(group), map[string]string{"name": node}); err != nil {
		return fmt.Errorf("切换节点失败：%v", err)
	}
	m.logf("节点切换：%s → %s", group, node)
	m.engine.resetNetwork()
	return nil
}

// delayTest 对一个策略组全部节点测速，返回节点→延迟 ms。
func (m *mihomoManager) delayTest(ctx context.Context, group string) (map[string]int, error) {
	if group == "" {
		group = "GLOBAL"
	}
	testURL := url.QueryEscape("https://www.gstatic.com/generate_204")
	data, err := m.controller(ctx, http.MethodGet,
		"/group/"+url.PathEscape(group)+"/delay?url="+testURL+"&timeout=5000", nil)
	if err != nil {
		return nil, fmt.Errorf("测速失败：%v", err)
	}
	result := map[string]int{}
	if json.Unmarshal(data, &result) != nil {
		return nil, errors.New("测速结果无效")
	}
	m.logf("测速完成：%s 共 %d 个节点有响应", group, len(result))
	return result, nil
}

// mihomoPickFastestStable 按多轮测速样本选最快最稳：
// 成功次数多优先，其次综合分（中位 + 抖动/2）低——
// 只比中位会选到偶尔快、经常飙到 200ms 的抖动节点。
func mihomoPickFastestStable(samples map[string][]int) (string, bool) {
	best := ""
	bestOK, bestScore := -1, 0
	names := make([]string, 0, len(samples))
	for name := range samples {
		names = append(names, name)
	}
	sort.Strings(names)
	for _, name := range names {
		delays := samples[name]
		ok := make([]int, 0, len(delays))
		for _, delay := range delays {
			if delay > 0 {
				ok = append(ok, delay)
			}
		}
		if len(ok) == 0 {
			continue
		}
		sort.Ints(ok)
		median := ok[len(ok)/2]
		jitter := ok[len(ok)-1] - ok[0]
		score := median + jitter/2
		if len(ok) > bestOK || (len(ok) == bestOK && score < bestScore) {
			best, bestOK, bestScore = name, len(ok), score
		}
	}
	return best, best != ""
}

// autoSelectBest 全部策略组各测速 3 轮，逐组选中最快最稳
// 的叶子节点（跳过 DIRECT/REJECT 与子策略组）。
func (m *mihomoManager) autoSelectBest(ctx context.Context) error {
	groups, err := m.groups(ctx)
	if err != nil {
		return err
	}
	groupNames := map[string]bool{}
	for _, group := range groups {
		groupNames[group.Name] = true
	}
	selected := 0
	for _, group := range groups {
		if group.Type != "Selector" && group.Name != "GLOBAL" {
			continue
		}
		leaves := map[string]bool{}
		for _, option := range group.Options {
			if option.Name == "DIRECT" || option.Name == "REJECT" ||
				groupNames[option.Name] {
				continue
			}
			leaves[option.Name] = true
		}
		if len(leaves) == 0 {
			continue
		}
		samples := map[string][]int{}
		for round := 0; round < 3; round++ {
			delays, err := m.delayTest(ctx, group.Name)
			if err != nil {
				// 单组测速失败不中断全场，其余组照常选。
				m.logf("自动选节点：%s 测速失败：%v", group.Name, err)
				break
			}
			for name, delay := range delays {
				if leaves[name] {
					samples[name] = append(samples[name], delay)
				}
			}
		}
		best, ok := mihomoPickFastestStable(samples)
		if !ok {
			m.logf("自动选节点：%s 全部节点无响应，保持当前 %s", group.Name, group.Now)
			continue
		}
		if best != group.Now {
			if err := m.selectNode(ctx, group.Name, best); err != nil {
				return err
			}
		}
		selected++
		m.logf("自动选节点：%s → %s（最快最稳）", group.Name, best)
	}
	if selected == 0 {
		return errors.New("没有可测速的节点")
	}
	return nil
}

// autoStartIfEnabled 引擎初始化后调用：自启开且内核与配置
// 就绪才后台启动，失败只进日志不挡应用启动。
func (engine *nativeEngine) mihomoAutoStart() {
	manager := engine.mihomo()
	manager.mu.Lock()
	enabled := manager.settings.AutoStart && manager.kernelInstalledLocked() &&
		manager.configReadyLocked()
	manager.mu.Unlock()
	if enabled && mihomoSupported() {
		safeGo("mihomo-autostart", func() {
			if err := manager.start(context.Background()); err != nil {
				manager.logf("自启失败：%v", err)
			}
		})
	}
}
