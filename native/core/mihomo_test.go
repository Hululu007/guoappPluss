package core

import (
	"bytes"
	"compress/gzip"
	"context"
	"io"
	"net/http"
	"net/url"
	"strings"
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
	engine.downloader.proxyRouter.mihomo = func() (*url.URL, error) { return url.Parse("http://127.0.0.1:31600") }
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
