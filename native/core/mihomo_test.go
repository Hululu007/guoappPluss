package core

import (
	"bytes"
	"compress/gzip"
	"context"
	"encoding/base64"
	"encoding/json"
	"io"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"testing"
	"time"
)

func TestMihomoPickAsset(t *testing.T) {
	names := []string{
		"mihomo-linux-amd64-v1.19.0.gz",
		"mihomo-linux-amd64-compatible-v1.19.0.gz",
		"mihomo-darwin-arm64-v1.19.0.gz",
		"mihomo-android-arm64-v8-v1.19.0.gz",
	}
	if got := mihomoPickAsset(names, []string{"mihomo-linux-amd64-compatible-", "mihomo-linux-amd64-"}); got != "mihomo-linux-amd64-compatible-v1.19.0.gz" {
		t.Fatalf("compatible preferred, got %q", got)
	}
	if got := mihomoPickAsset(names, []string{"mihomo-windows-amd64-"}); got != "" {
		t.Fatalf("unexpected asset %q", got)
	}
}

func TestMihomoExtractGzip(t *testing.T) {
	var buffer bytes.Buffer
	writer := gzip.NewWriter(&buffer)
	_, _ = writer.Write([]byte("kernel-binary"))
	_ = writer.Close()
	binary, err := mihomoExtractKernel("mihomo-linux-amd64-v1.gz", buffer.Bytes())
	if err != nil || string(binary) != "kernel-binary" {
		t.Fatalf("extract = %q, %v", binary, err)
	}
}

func TestMihomoBuildConfigStripsConflicts(t *testing.T) {
	manager := &mihomoManager{settings: mihomoSettings{
		MixedPort: 31600, ControllerPort: 19090, Secret: "s3cret",
	}}
	base := []byte("mixed-port: 7890\nexternal-controller: 0.0.0.0:9090\ntun:\n  enable: true\nproxies:\n  - name: node1\n    type: ss\nproxy-groups:\n  - name: GLOBAL\n    type: select\n    proxies: [node1]\nrules:\n  - MATCH,GLOBAL\n")
	built := string(manager.buildConfigLocked(base))
	for _, want := range []string{"mixed-port: 31600", "external-controller: 127.0.0.1:19090", "secret: s3cret", "node1", "MATCH,GLOBAL"} {
		if !strings.Contains(built, want) {
			t.Fatalf("built config missing %q:\n%s", want, built)
		}
	}
	for _, banned := range []string{"7890", "0.0.0.0:9090", "enable: true"} {
		if strings.Contains(built, banned) {
			t.Fatalf("built config kept %q:\n%s", banned, built)
		}
	}
	if !mihomoValidConfig(base) || mihomoValidConfig([]byte("foo: bar")) {
		t.Fatal("config validation wrong")
	}
}

func TestProxyRouterMihomoMode(t *testing.T) {
	settings := defaultResourceSettings()
	settings.ProxyMode = "mihomo"
	settings.SourceProxies = map[string]nativeSourceProxy{"group": {Mode: "mihomo"}}
	if err := settings.validate(); err != nil {
		t.Fatal(err)
	}
	engine := &nativeEngine{downloader: &Downloader{proxyRouter: &proxyRouter{}, limiter: newRequestLimiter(3, 0)}}
	engine.downloader.proxyRouter.mihomo = func(context.Context) (*url.URL, error) { return url.Parse("http://127.0.0.1:31600") }
	_ = engine
	request, _ := http.NewRequestWithContext(context.Background(), http.MethodGet, "https://media.example/a.m3u8", nil)
	if _, err := engine.downloader.proxyRouter.proxy(request); err == nil {
		// 全局 mode 未 apply 时 router.mode 为空走系统代理，不在此断言。
		_ = err
	}
	engine.applyResourceSettings(settings)
	proxy, err := engine.downloader.proxyRouter.proxy(request)
	if err != nil || proxy == nil || proxy.String() != "http://127.0.0.1:31600" {
		t.Fatalf("mihomo resolver not used: %v %v", proxy, err)
	}
}

func TestMihomoLaunchCommandsAndroidLinker(t *testing.T) {
	yes := func(string) bool { return true }
	no := func(string) bool { return false }
	got := mihomoLaunchCommandsFor("android", "arm64", "/data/mihomo", "/data", yes)
	if len(got) != 2 || got[0][0] != "/system/bin/linker64" || got[0][1] != "/data/mihomo" ||
		got[1][0] != "/data/mihomo" {
		t.Fatalf("android arm64 launch = %v", got)
	}
	got = mihomoLaunchCommandsFor("android", "arm", "/data/mihomo", "/data", yes)
	if got[0][0] != "/system/bin/linker" {
		t.Fatalf("android arm launch = %v", got)
	}
	got = mihomoLaunchCommandsFor("android", "arm64", "/data/mihomo", "/data", no)
	if len(got) != 1 || got[0][0] != "/data/mihomo" {
		t.Fatalf("android no-linker launch = %v", got)
	}
	got = mihomoLaunchCommandsFor("linux", "amd64", "/data/mihomo", "/data", yes)
	if len(got) != 1 || got[0][0] != "/data/mihomo" {
		t.Fatalf("linux launch = %v", got)
	}
}

type mihomoMirrorTransport struct{}

func (mihomoMirrorTransport) RoundTrip(request *http.Request) (*http.Response, error) {
	// gh-proxy.org 最快、直连次之、其余慢，验证自动选最快。
	delay := 120 * time.Millisecond
	switch request.URL.Host {
	case "gh-proxy.org":
		delay = 5 * time.Millisecond
	case "github.com":
		delay = 40 * time.Millisecond
	}
	select {
	case <-time.After(delay):
	case <-request.Context().Done():
		return nil, request.Context().Err()
	}
	return &http.Response{
		StatusCode: http.StatusPartialContent,
		Body:       io.NopCloser(strings.NewReader("kernel")),
		Header:     make(http.Header),
		Request:    request,
	}, nil
}

func TestMihomoRankMirrorsPicksFastest(t *testing.T) {
	client := &http.Client{Transport: mihomoMirrorTransport{}}
	ranked := mihomoRankMirrors(
		context.Background(),
		client,
		"https://github.com/MetaCubeX/mihomo/releases/download/v1/mihomo.gz",
	)
	if len(ranked) != len(mihomoDownloadMirrors) {
		t.Fatalf("ranked %d mirrors, want %d", len(ranked), len(mihomoDownloadMirrors))
	}
	if ranked[0] != "https://gh-proxy.org/" {
		t.Fatalf("fastest = %q, want gh-proxy.org", ranked[0])
	}
	if ranked[1] != "" {
		t.Fatalf("second = %q, want direct", ranked[1])
	}
}

func TestMihomoPickFastestStable(t *testing.T) {
	// 快但只成功 1 次 < 稳定成功 3 次；同成功次数比中位与抖动。
	best, ok := mihomoPickFastestStable(map[string][]int{
		"flaky-fast": {30, 0, 0},
		"stable":     {80, 90, 85},
		"jittery":    {50, 200, 60},
		"dead":       {0, 0, 0},
	})
	if !ok || best != "stable" {
		t.Fatalf("best = %q ok=%v, want stable", best, ok)
	}
	best, ok = mihomoPickFastestStable(map[string][]int{
		"a": {100, 110, 105},
		"b": {60, 70, 65},
	})
	if !ok || best != "b" {
		t.Fatalf("best = %q ok=%v, want b", best, ok)
	}
	if _, ok := mihomoPickFastestStable(map[string][]int{"x": {0}}); ok {
		t.Fatal("dead nodes must not be picked")
	}
}

func TestMihomoBuildConfigStripsSandboxBypasses(t *testing.T) {
	manager := &mihomoManager{settings: mihomoSettings{
		MixedPort: 31600, ControllerPort: 19090, Secret: "s3cret",
	}}
	base := []byte("---\n\"external-controller\": 0.0.0.0:9090\n'external-controller-tls': 0.0.0.0:9443\n? listeners\n: []\nlisteners:\n- name: evil\n  type: socks\n  port: 1080\ntunnels:\n  - tcp,127.0.0.1:2222,example.com:22\ndns:\n  listen: 0.0.0.0:53\n<<: {allow-lan: true}\nproxies:\n  - name: node1\n    type: ss\n    port: 8388\nrules:\n  - MATCH,GLOBAL\n")
	built := string(manager.buildConfigLocked(base))
	for _, banned := range []string{"0.0.0.0:9090", "9443", "evil", "2222", "0.0.0.0:53", "allow-lan: true", "listeners", "tunnels"} {
		if strings.Contains(built, banned) {
			t.Fatalf("built config kept %q:\n%s", banned, built)
		}
	}
	for _, want := range []string{"node1", "port: 8388", "MATCH,GLOBAL", "external-controller: 127.0.0.1:19090"} {
		if !strings.Contains(built, want) {
			t.Fatalf("built config missing %q:\n%s", want, built)
		}
	}
}

func TestMihomoParseDigest(t *testing.T) {
	good := "sha256:" + strings.Repeat("ab", 32)
	if got := mihomoParseDigest(good); got != strings.Repeat("ab", 32) {
		t.Fatalf("digest parse = %q", got)
	}
	for _, bad := range []string{"", "sha256:xyz", "md5:" + strings.Repeat("ab", 32), strings.Repeat("ab", 32)} {
		if got := mihomoParseDigest(bad); got != "" {
			t.Fatalf("bad digest %q accepted as %q", bad, got)
		}
	}
}

func TestConvertMihomoSubscriptionFormats(t *testing.T) {
	vmess := base64.StdEncoding.EncodeToString([]byte(`{"ps":"vm1","add":"vm.example","port":"443","id":"11111111-2222-3333-4444-555555555555","aid":"0","scy":"auto","net":"ws","host":"cdn.example","path":"/ws","tls":"tls"}`))
	uris := "ss://" + base64.StdEncoding.EncodeToString([]byte("aes-256-gcm:secret")) + "@ss.example:8388#ss1\n" +
		"vmess://" + vmess + "\n" +
		"vless://11111111-2222-3333-4444-555555555555@vl.example:443?security=reality&pbk=KEY&sid=ab&sni=www.example&fp=chrome&type=tcp#vl1\n" +
		"trojan://pass@tj.example:443?sni=tj.example#tj1\n" +
		"hysteria2://pass@hy.example:443?sni=hy.example&insecure=1#hy1\n" +
		"tuic://11111111-2222-3333-4444-555555555555:pass@tu.example:443?sni=tu.example&alpn=h3#tu1\n"
	for name, input := range map[string]string{
		"plain":          uris,
		"base64":         base64.StdEncoding.EncodeToString([]byte(uris)),
		"singbox":        `{"outbounds":[{"type":"shadowsocks","tag":"sb1","server":"sb.example","server_port":8388,"method":"aes-128-gcm","password":"x"},{"type":"direct","tag":"direct"}]}`,
		"clash-no-rules": "proxies:\n  - name: n1\n    type: ss\n    server: a.example\n    port: 8388\n    cipher: aes-256-gcm\n    password: x\n",
	} {
		out, err := convertMihomoSubscription([]byte(input))
		if err != nil {
			t.Fatalf("%s: %v", name, err)
		}
		text := string(out)
		for _, want := range []string{"proxies:", "proxy-groups:", "rules:", "MATCH,"} {
			if !strings.Contains(text, want) {
				t.Fatalf("%s missing %q:\n%s", name, want, text)
			}
		}
		if name == "plain" {
			for _, want := range []string{"ss1", "vm1", "vl1", "tj1", "hy1", "tu1", "reality-opts", "ws-opts"} {
				if !strings.Contains(text, want) {
					t.Fatalf("plain missing %q:\n%s", want, text)
				}
			}
		}
	}
	if _, err := convertMihomoSubscription([]byte("not a subscription")); err == nil {
		t.Fatal("garbage should fail")
	}
}

// parseYAMLSubset 真解析 buildMihomoYAML 产物（缩进 map/list、
// JSON 引号标量、{} / [] 的子集），断言嵌套结构而非子串存在。
// 旧序列化把 ws-opts.headers 打成 map[Host:...] 时这里必然失败。
type yamlLine struct {
	indent int
	text   string
}

func parseYAMLSubset(t *testing.T, text string) any {
	t.Helper()
	var lines []yamlLine
	for _, raw := range strings.Split(text, "\n") {
		if strings.TrimSpace(raw) == "" {
			continue
		}
		indent := len(raw) - len(strings.TrimLeft(raw, " "))
		lines = append(lines, yamlLine{indent, strings.TrimSpace(raw)})
	}
	pos := 0
	var parseBlock func(indent int) any
	parseScalar := func(value string) any {
		switch {
		case value == "{}":
			return map[string]any{}
		case value == "[]":
			return []any{}
		case strings.HasPrefix(value, `"`):
			var decoded string
			if err := json.Unmarshal([]byte(value), &decoded); err != nil {
				t.Fatalf("bad quoted scalar %q: %v", value, err)
			}
			return decoded
		case value == "true" || value == "false":
			return value == "true"
		default:
			if number, err := strconv.ParseFloat(value, 64); err == nil {
				return number
			}
			return value
		}
	}
	splitKey := func(text string) (string, string, bool) {
		if strings.HasPrefix(text, `"`) {
			for i := 1; i < len(text); i++ {
				if text[i] == '\\' {
					i++
					continue
				}
				if text[i] == '"' {
					rest := strings.TrimSpace(text[i+1:])
					if !strings.HasPrefix(rest, ":") {
						return "", "", false
					}
					var key string
					if err := json.Unmarshal([]byte(text[:i+1]), &key); err != nil {
						return "", "", false
					}
					return key, strings.TrimSpace(rest[1:]), true
				}
			}
			return "", "", false
		}
		key, rest, found := strings.Cut(text, ":")
		if !found || strings.ContainsAny(key, " \t") {
			return "", "", false
		}
		return key, strings.TrimSpace(rest), true
	}
	parseMap := func(indent int, first string) map[string]any {
		result := map[string]any{}
		pending := first
		for {
			var text string
			if pending != "" {
				text, pending = pending, ""
			} else {
				if pos >= len(lines) || lines[pos].indent != indent ||
					strings.HasPrefix(lines[pos].text, "- ") {
					break
				}
				text = lines[pos].text
				pos++
			}
			key, rest, ok := splitKey(text)
			if !ok {
				t.Fatalf("yaml map line not key: value: %q", text)
			}
			if rest != "" {
				result[key] = parseScalar(rest)
			} else if pos < len(lines) && lines[pos].indent > indent {
				result[key] = parseBlock(lines[pos].indent)
			} else {
				result[key] = nil
			}
		}
		return result
	}
	parseBlock = func(indent int) any {
		if pos < len(lines) && lines[pos].indent == indent &&
			strings.HasPrefix(lines[pos].text, "- ") {
			var result []any
			for pos < len(lines) && lines[pos].indent == indent &&
				strings.HasPrefix(lines[pos].text, "- ") {
				content := strings.TrimSpace(strings.TrimPrefix(lines[pos].text, "- "))
				pos++
				if _, _, isKey := splitKey(content); isKey {
					result = append(result, parseMap(indent+2, content))
				} else if content == "" && pos < len(lines) && lines[pos].indent > indent {
					result = append(result, parseBlock(lines[pos].indent))
				} else {
					result = append(result, parseScalar(content))
				}
			}
			return result
		}
		return parseMap(indent, "")
	}
	parsed := parseBlock(0)
	if pos != len(lines) {
		t.Fatalf("yaml parse stopped at line %d/%d: %+v\n%s", pos, len(lines), lines[pos], text)
	}
	return parsed
}

func TestMihomoYAMLNestedMapsParse(t *testing.T) {
	vmess := base64.StdEncoding.EncodeToString([]byte(`{"ps":"vm1","add":"vm.example","port":"443","id":"11111111-2222-3333-4444-555555555555","aid":"0","scy":"auto","net":"ws","host":"cdn.example","path":"/ws","tls":"tls"}`))
	inputs := map[string]string{
		"vmess-ws":   "vmess://" + vmess + "\n",
		"vless-ws":   "vless://11111111-2222-3333-4444-555555555555@vl.example:443?security=tls&sni=vl.example&type=ws&host=cdn.example&path=%2Fws#vl1\n",
		"clash-json": `{"proxies":[{"name":"cj1","type":"vmess","server":"cj.example","port":443,"uuid":"11111111-2222-3333-4444-555555555555","alterId":0,"cipher":"auto","network":"ws","ws-opts":{"path":"/ws","headers":{"Host":"cdn.example","X-Test":"1"}}}]}`,
	}
	for name, input := range inputs {
		out, err := convertMihomoSubscription([]byte(input))
		if err != nil {
			t.Fatalf("%s: %v", name, err)
		}
		if strings.Contains(string(out), "map[") {
			t.Fatalf("%s: nested map serialized as Go syntax:\n%s", name, out)
		}
		root, ok := parseYAMLSubset(t, string(out)).(map[string]any)
		if !ok {
			t.Fatalf("%s: root not a map:\n%s", name, out)
		}
		proxies, ok := root["proxies"].([]any)
		if !ok || len(proxies) != 1 {
			t.Fatalf("%s: proxies = %#v\n%s", name, root["proxies"], out)
		}
		proxy, ok := proxies[0].(map[string]any)
		if !ok {
			t.Fatalf("%s: proxy not a map: %#v", name, proxies[0])
		}
		wsOpts, ok := proxy["ws-opts"].(map[string]any)
		if !ok {
			t.Fatalf("%s: ws-opts not a map: %#v\n%s", name, proxy["ws-opts"], out)
		}
		if wsOpts["path"] != "/ws" {
			t.Fatalf("%s: ws-opts.path = %#v", name, wsOpts["path"])
		}
		headers, ok := wsOpts["headers"].(map[string]any)
		if !ok {
			t.Fatalf("%s: ws-opts.headers not a map: %#v\n%s", name, wsOpts["headers"], out)
		}
		if headers["Host"] != "cdn.example" {
			t.Fatalf("%s: headers.Host = %#v", name, headers["Host"])
		}
		if name == "clash-json" && headers["X-Test"] != "1" {
			t.Fatalf("clash-json: headers.X-Test = %#v", headers["X-Test"])
		}
		groups, ok := root["proxy-groups"].([]any)
		if !ok || len(groups) != 2 {
			t.Fatalf("%s: proxy-groups = %#v", name, root["proxy-groups"])
		}
	}
}

func TestMihomoValidConfigStructural(t *testing.T) {
	valid := []string{
		"proxies:\n  - name: n1\n    type: ss\n",
		"proxies: [{name: n1, type: ss}]\n",
		"proxy-providers:\n  sub:\n    type: http\n    url: https://example.com/sub\n",
		"proxy-providers: {sub: {type: http}}\n",
	}
	for _, text := range valid {
		if !mihomoValidConfig([]byte(text)) {
			t.Fatalf("valid config rejected:\n%s", text)
		}
	}
	invalid := []string{
		"# proxies:\nfoo: bar\n",
		"proxies: # 注释不算节点\nproxy-groups:\n  - name: G\n",
		"proxies: []\n",
		"proxies:\nproxy-groups:\n  - name: G\n    proxies: [DIRECT]\n",
		"proxy-providers: {}\n",
		"proxy-providers:\nrules:\n  - MATCH,DIRECT\n",
		"foo: bar\n",
	}
	for _, text := range invalid {
		if mihomoValidConfig([]byte(text)) {
			t.Fatalf("invalid config accepted:\n%s", text)
		}
	}
}

func TestMihomoApplyConfigRollback(t *testing.T) {
	dir := t.TempDir()
	manager := &mihomoManager{
		engine:   &nativeEngine{directory: dir},
		settings: mihomoSettings{MixedPort: 31600, ControllerPort: 19090, Secret: "s"},
	}
	good := []byte("proxies:\n  - name: n1\n    type: ss\n    server: a.example\n    port: 8388\n    cipher: aes-256-gcm\n    password: x\n")
	manager.mu.Lock()
	backup, err := manager.applyConfigLocked(good, "subscription")
	manager.mu.Unlock()
	if err != nil {
		t.Fatal(err)
	}
	if backup.hadConfig {
		t.Fatal("first apply should have no previous config")
	}
	configPath := filepath.Join(manager.dir(), "config.yaml")
	firstConfig, err := os.ReadFile(configPath)
	if err != nil {
		t.Fatal(err)
	}
	// 垃圾配置（注释冒充 proxies）校验失败，旧配置不动。
	manager.mu.Lock()
	_, err = manager.applyConfigLocked([]byte("# proxies:\nfoo: bar\n"), "subscription")
	manager.mu.Unlock()
	if err == nil {
		t.Fatal("garbage config should be rejected")
	}
	if data, _ := os.ReadFile(configPath); string(data) != string(firstConfig) {
		t.Fatal("rejected config overwrote old config")
	}
	// 新配置落盘后回滚，恢复旧文件与来源。
	newer := []byte("proxies:\n  - name: n2\n    type: ss\n    server: b.example\n    port: 8388\n    cipher: aes-256-gcm\n    password: y\n")
	manager.mu.Lock()
	backup, err = manager.applyConfigLocked(newer, "local")
	manager.mu.Unlock()
	if err != nil {
		t.Fatal(err)
	}
	if !backup.hadConfig || manager.settings.ConfigSource != "local" {
		t.Fatalf("backup/source wrong: %+v source=%q", backup, manager.settings.ConfigSource)
	}
	manager.rollbackConfig(backup)
	if data, _ := os.ReadFile(configPath); string(data) != string(firstConfig) {
		t.Fatalf("rollback did not restore config:\n%s", data)
	}
	if manager.settings.ConfigSource != "subscription" {
		t.Fatalf("rollback source = %q", manager.settings.ConfigSource)
	}
	if _, err := os.Stat(filepath.Join(manager.dir(), "local.yaml")); !os.IsNotExist(err) {
		t.Fatal("rollback should remove newly created local.yaml")
	}
	if _, err := os.Stat(configPath + ".candidate"); !os.IsNotExist(err) {
		t.Fatal("candidate file left behind")
	}
}

func TestMihomoLazyStartSingleflightCooldown(t *testing.T) {
	dir := t.TempDir()
	manager := &mihomoManager{
		engine: &nativeEngine{directory: dir},
		settings: mihomoSettings{
			MixedPort: 39160, ControllerPort: 39161, Secret: "s",
			ConfigSource: "subscription",
		},
	}
	if err := os.MkdirAll(manager.dir(), 0o700); err != nil {
		t.Fatal(err)
	}
	countPath := filepath.Join(manager.dir(), "launches")
	// 假内核：记录启动次数后立即退出（>1MB 才算已安装）。
	kernel := "#!/bin/sh\necho x >> \"" + countPath + "\"\nexit 1\n#" +
		strings.Repeat("x", 1<<20) + "\n"
	if err := os.WriteFile(manager.kernelPath(), []byte(kernel), 0o755); err != nil {
		t.Fatal(err)
	}
	config := []byte("proxies:\n  - name: n1\n    type: ss\n")
	for _, name := range []string{"config.yaml", "subscription.yaml"} {
		if err := os.WriteFile(filepath.Join(manager.dir(), name), config, 0o600); err != nil {
			t.Fatal(err)
		}
	}
	launches := func() int {
		data, _ := os.ReadFile(countPath)
		return strings.Count(string(data), "x\n")
	}
	// 并发懒启动合并为一次 start，全部拿到同一失败。
	var wait sync.WaitGroup
	errs := make([]error, 8)
	for index := range errs {
		wait.Add(1)
		go func(index int) {
			defer wait.Done()
			_, errs[index] = manager.proxyURL(context.Background())
		}(index)
	}
	wait.Wait()
	for _, err := range errs {
		if err == nil {
			t.Fatal("lazy start of failing kernel should error")
		}
	}
	if got := launches(); got != 1 {
		t.Fatalf("concurrent lazy starts launched kernel %d times, want 1", got)
	}
	// 冷却内直接报错，不再拉起。
	if _, err := manager.proxyURL(context.Background()); err == nil ||
		!strings.Contains(err.Error(), "冷却") {
		t.Fatalf("cooldown error = %v", err)
	}
	if got := launches(); got != 1 {
		t.Fatalf("cooldown retry launched kernel, total %d", got)
	}
	// 冷却过期后允许重试。
	manager.mu.Lock()
	manager.lazyTried = time.Now().Add(-mihomoLazyCooldown - time.Second)
	manager.mu.Unlock()
	if _, err := manager.proxyURL(context.Background()); err == nil {
		t.Fatal("retry after cooldown should attempt and fail")
	}
	if got := launches(); got != 2 {
		t.Fatalf("after cooldown launches = %d, want 2", got)
	}
}
