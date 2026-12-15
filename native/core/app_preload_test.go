package core

import (
	"bytes"
	"context"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync/atomic"
	"testing"
	"time"
)

// 其他会话正在取流时，预取只取播放列表+首分片（保起播），
// 后续分片必须让路等待，不能与当前播放抢带宽；取流结束
// 后再次预取应补齐剩余分片。
func TestPrefetchYieldsToActiveServe(t *testing.T) {
	segment := bytes.Repeat([]byte("s"), 64<<10)
	var segHits [4]atomic.Int32
	upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if strings.HasSuffix(r.URL.Path, ".m3u8") {
			w.Header().Set("Content-Type", "application/vnd.apple.mpegurl")
			fmt.Fprint(w, "#EXTM3U\n#EXT-X-TARGETDURATION:4\n"+
				"#EXTINF:4,\nseg1.ts\n#EXTINF:4,\nseg2.ts\n#EXTINF:4,\nseg3.ts\n#EXT-X-ENDLIST\n")
			return
		}
		for i := 1; i <= 3; i++ {
			if strings.HasSuffix(r.URL.Path, fmt.Sprintf("seg%d.ts", i)) {
				segHits[i].Add(1)
			}
		}
		w.Header().Set("Content-Type", "video/mp2t")
		http.ServeContent(w, r, "seg.ts", time.Unix(1700000000, 0), bytes.NewReader(segment))
	}))
	defer upstream.Close()

	engine := &nativeEngine{downloader: &Downloader{client: upstream.Client()}}
	stream, err := engine.streamServer()
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = stream.server.Close() })

	choice := nativePlaybackChoices(ProviderMedia{URL: upstream.URL + "/list.m3u8"}, 0)
	plan, err := engine.nativeOpenPlayback(context.Background(), choice)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { engine.nativeReleasePlayback(plan.Session) })
	engine.mu.Lock()
	token := engine.playbacks[plan.Session].streamSession
	engine.mu.Unlock()

	// 模拟当前集正在被播放器取流。
	stream.beginServe("current-episode")
	ctx, cancel := context.WithTimeout(context.Background(), 500*time.Millisecond)
	prefetched := stream.nativePrefetch(ctx, token, plan.URL, 0, prefetchBudgetForDistance(1))
	cancel()
	if segHits[1].Load() != 1 {
		t.Fatalf("首分片应无条件预取，hits=%d", segHits[1].Load())
	}
	if segHits[2].Load() != 0 || segHits[3].Load() != 0 {
		t.Fatalf("取流期间后续分片应让路，hits=%d/%d", segHits[2].Load(), segHits[3].Load())
	}
	if prefetched <= 0 {
		t.Fatalf("应至少预取到播放列表+首分片，bytes=%d", prefetched)
	}

	// 当前集取流结束（宽限期过后）再次预取应补齐。
	stream.endServe("current-episode")
	time.Sleep(300 * time.Millisecond)
	ctx, cancel = context.WithTimeout(context.Background(), 5*time.Second)
	stream.nativePrefetch(ctx, token, plan.URL, 0, prefetchBudgetForDistance(1))
	cancel()
	if segHits[2].Load() != 1 || segHits[3].Load() != 1 {
		t.Fatalf("让路结束后应补齐分片，hits=%d/%d", segHits[2].Load(), segHits[3].Load())
	}
}

// 全局驻留预算：已播分片最先淘汰，其次其他会话旧分片，
// 刚预取会话的分片最后动；播放列表/密钥不淘汰。
func TestStreamDataBudgetEvictionOrder(t *testing.T) {
	now := time.Now()
	makeSession := func(assets map[string]nativeStreamAsset) *nativeStreamSession {
		ctx, cancel := context.WithCancel(context.Background())
		t.Cleanup(cancel)
		return &nativeStreamSession{assets: assets, ctx: ctx, cancel: cancel, lastUsed: now}
	}
	blob := func(size int) []byte { return make([]byte, size) }
	stream := &nativeStreamServer{sessions: map[string]*nativeStreamSession{
		"old": makeSession(map[string]nativeStreamAsset{
			"played":   {kind: "segment", data: blob(100), fetchedAt: now.Add(-time.Minute), served: true},
			"unplayed": {kind: "segment", data: blob(100), fetchedAt: now.Add(-2 * time.Minute)},
			"list":     {kind: "child_playlist", data: blob(50), fetchedAt: now.Add(-3 * time.Minute)},
			"key":      {kind: "key", data: blob(16), fetchedAt: now.Add(-3 * time.Minute)},
		}),
		"next": makeSession(map[string]nativeStreamAsset{
			"fresh": {kind: "segment", data: blob(100), fetchedAt: now},
		}),
	}}

	// 总量 366，预算 266：只淘汰已播分片。
	stream.enforceDataBudget(266, "next", "fresh")
	if len(stream.sessions["old"].assets["played"].data) != 0 {
		t.Fatal("已播分片应最先淘汰")
	}
	if len(stream.sessions["old"].assets["unplayed"].data) == 0 {
		t.Fatal("预算足够时不应淘汰未播分片")
	}

	// 预算 166：再淘汰其他会话的未播分片，保留刚预取的。
	stream.enforceDataBudget(166, "next", "fresh")
	if len(stream.sessions["old"].assets["unplayed"].data) != 0 {
		t.Fatal("其他会话旧分片应其次淘汰")
	}
	if len(stream.sessions["next"].assets["fresh"].data) == 0 {
		t.Fatal("刚预取分片不应被淘汰")
	}
	if len(stream.sessions["old"].assets["list"].data) == 0 ||
		len(stream.sessions["old"].assets["key"].data) == 0 {
		t.Fatal("播放列表/密钥不应淘汰")
	}
}

// 预取分片被播放器完整取走后立即释放驻留数据；再次请求
// 按 address 向上游重新取，内容不变。
func TestServeReleasesConsumedSegment(t *testing.T) {
	payload := bytes.Repeat([]byte("v"), 32<<10)
	var upstreamHits atomic.Int32
	upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		upstreamHits.Add(1)
		w.Header().Set("Content-Type", "video/mp2t")
		_, _ = w.Write(payload)
	}))
	defer upstream.Close()

	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	session := &nativeStreamSession{
		origin: "http://127.0.0.1:1", ctx: ctx, cancel: cancel,
		lastUsed: time.Now(),
		assets: map[string]nativeStreamAsset{
			"seg.ts": {
				kind: "segment", address: upstream.URL + "/seg.ts",
				data: append([]byte{}, payload...), contentType: "video/mp2t",
				total: int64(len(payload)), fetchedAt: time.Now(),
			},
		},
	}
	stream := &nativeStreamServer{
		downloader: &Downloader{client: upstream.Client()},
		sessions:   map[string]*nativeStreamSession{"tok": session},
	}

	serve := func() []byte {
		request := httptest.NewRequest(http.MethodGet, "http://127.0.0.1:1/tok/seg.ts", nil)
		recorder := httptest.NewRecorder()
		stream.nativeServe(recorder, request)
		body, _ := io.ReadAll(recorder.Result().Body)
		return body
	}

	if body := serve(); !bytes.Equal(body, payload) {
		t.Fatal("首次取流内容不对")
	}
	if len(session.assets["seg.ts"].data) != 0 {
		t.Fatal("完整取走后驻留数据应释放")
	}
	if upstreamHits.Load() != 0 {
		t.Fatal("首次取流应命中预取数据，不应打上游")
	}
	if body := serve(); !bytes.Equal(body, payload) {
		t.Fatal("释放后重取内容不对")
	}
	if upstreamHits.Load() != 1 {
		t.Fatalf("释放后重取应向上游取一次，hits=%d", upstreamHits.Load())
	}
}

func TestPrefetchRateDelay(t *testing.T) {
	if delay := prefetchRateDelay(0, 0); delay != 0 {
		t.Fatalf("零字节不应等待：%v", delay)
	}
	// 2MB 以 2MB/s 上限应耗时 1 秒：已耗时 250ms 还需等 750ms。
	if delay := prefetchRateDelay(2<<20, 250*time.Millisecond); delay != 750*time.Millisecond {
		t.Fatalf("限速等待不对：%v", delay)
	}
	if delay := prefetchRateDelay(2<<20, 2*time.Second); delay != 0 {
		t.Fatalf("已低于速率上限不应等待：%v", delay)
	}
}

// 全局预取并发上限 1：第二路必须等第一路释放，
// ctx 取消可中断等待。
func TestAcquirePrefetchSerializes(t *testing.T) {
	stream := &nativeStreamServer{sessions: map[string]*nativeStreamSession{}}
	release, ok := stream.acquirePrefetch(context.Background())
	if !ok {
		t.Fatal("首路预取应取得槽位")
	}
	ctx, cancel := context.WithTimeout(context.Background(), 100*time.Millisecond)
	if _, ok := stream.acquirePrefetch(ctx); ok {
		t.Fatal("第二路预取不应并发取得槽位")
	}
	cancel()
	release()
	release, ok = stream.acquirePrefetch(context.Background())
	if !ok {
		t.Fatal("释放后应能再次取得槽位")
	}
	release()
}

// plan 先返回、预取后台跑：上游分片慢时 startNativePrefetch
// 不能阻塞调用方（切集陪等预取收尾就是拖动切集转圈），
// 且后台最终应把分片取进会话资产。
func TestStartNativePrefetchDoesNotBlock(t *testing.T) {
	segment := bytes.Repeat([]byte("s"), 64<<10)
	var segHits atomic.Int32
	upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if strings.HasSuffix(r.URL.Path, ".m3u8") {
			w.Header().Set("Content-Type", "application/vnd.apple.mpegurl")
			fmt.Fprint(w, "#EXTM3U\n#EXT-X-TARGETDURATION:4\n#EXTINF:4,\nseg1.ts\n#EXT-X-ENDLIST\n")
			return
		}
		segHits.Add(1)
		time.Sleep(400 * time.Millisecond)
		w.Header().Set("Content-Type", "video/mp2t")
		http.ServeContent(w, r, "seg.ts", time.Unix(1700000000, 0), bytes.NewReader(segment))
	}))
	defer upstream.Close()

	engine := &nativeEngine{downloader: &Downloader{client: upstream.Client()}}
	stream, err := engine.streamServer()
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = stream.server.Close() })
	choice := nativePlaybackChoices(ProviderMedia{URL: upstream.URL + "/list.m3u8"}, 0)
	plan, err := engine.nativeOpenPlayback(context.Background(), choice)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { engine.nativeReleasePlayback(plan.Session) })
	engine.mu.Lock()
	token := engine.playbacks[plan.Session].streamSession
	engine.mu.Unlock()

	start := time.Now()
	stream.startNativePrefetch(token, plan.URL, 0, 1)
	if elapsed := time.Since(start); elapsed > 200*time.Millisecond {
		t.Fatalf("后台预取不应阻塞 plan 返回，耗时 %v", elapsed)
	}
	deadline := time.Now().Add(5 * time.Second)
	for segHits.Load() == 0 && time.Now().Before(deadline) {
		time.Sleep(20 * time.Millisecond)
	}
	if segHits.Load() == 0 {
		t.Fatal("后台预取最终应取到首分片")
	}
}

// 滚动窗口距离预算：下一集深预取、下下集中等、第 3-5 集
// 只取首段；满窗 + 下一季首集最坏驻留在 64MB 全局预算内。
func TestPrefetchBudgetForDistance(t *testing.T) {
	if got := prefetchBudgetForDistance(1); got.limit != 16<<20 || got.segments != 10 {
		t.Fatalf("下一集应深预取：%+v", got)
	}
	if got := prefetchBudgetForDistance(2); got.limit != 8<<20 || got.segments != 3 {
		t.Fatalf("下下集应中等预取：%+v", got)
	}
	for _, distance := range []int{3, 4, 5, 6} {
		if got := prefetchBudgetForDistance(distance); got.segments != 1 || got.limit != 5<<20 {
			t.Fatalf("距离 %d 只应取首段：%+v", distance, got)
		}
	}
	var window int64
	for distance := 1; distance <= 6; distance++ {
		window += prefetchBudgetForDistance(distance).limit
	}
	if window > nativeStreamDataBudget {
		t.Fatalf("满窗+季首集预算 %d 超过全局驻留预算 %d", window, nativeStreamDataBudget)
	}
}

// 远集（距离>=3）预取只取播放列表+首个媒体分片，
// 后续分片不取，不整集拉满与当前播放抢带宽/驻留。
func TestPrefetchFarEpisodeOnlyFirstSegment(t *testing.T) {
	segment := bytes.Repeat([]byte("s"), 64<<10)
	var segHits [4]atomic.Int32
	upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if strings.HasSuffix(r.URL.Path, ".m3u8") {
			w.Header().Set("Content-Type", "application/vnd.apple.mpegurl")
			fmt.Fprint(w, "#EXTM3U\n#EXT-X-TARGETDURATION:4\n"+
				"#EXTINF:4,\nseg1.ts\n#EXTINF:4,\nseg2.ts\n#EXTINF:4,\nseg3.ts\n#EXT-X-ENDLIST\n")
			return
		}
		for i := 1; i <= 3; i++ {
			if strings.HasSuffix(r.URL.Path, fmt.Sprintf("seg%d.ts", i)) {
				segHits[i].Add(1)
			}
		}
		w.Header().Set("Content-Type", "video/mp2t")
		http.ServeContent(w, r, "seg.ts", time.Unix(1700000000, 0), bytes.NewReader(segment))
	}))
	defer upstream.Close()

	engine := &nativeEngine{downloader: &Downloader{client: upstream.Client()}}
	stream, err := engine.streamServer()
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = stream.server.Close() })
	choice := nativePlaybackChoices(ProviderMedia{URL: upstream.URL + "/list.m3u8"}, 0)
	plan, err := engine.nativeOpenPlayback(context.Background(), choice)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { engine.nativeReleasePlayback(plan.Session) })
	engine.mu.Lock()
	token := engine.playbacks[plan.Session].streamSession
	engine.mu.Unlock()

	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	stream.nativePrefetch(ctx, token, plan.URL, 0, prefetchBudgetForDistance(4))
	cancel()
	if segHits[1].Load() != 1 {
		t.Fatalf("远集首分片应预取，hits=%d", segHits[1].Load())
	}
	if segHits[2].Load() != 0 || segHits[3].Load() != 0 {
		t.Fatalf("远集不应取后续分片，hits=%d/%d", segHits[2].Load(), segHits[3].Load())
	}
}

func TestProxyStreamPrefetchDistance(t *testing.T) {
	// 当前集 resolve（distance<=0）不叠同集预取双路拉流；
	// 预载目标按距离预取，异常大距离封顶窗口深度。
	for _, tc := range []struct {
		in       int
		distance int
		ok       bool
	}{
		{-1, 0, false},
		{0, 0, false},
		{1, 1, true},
		{5, 5, true},
		{6, 6, true},
		{99, 6, true},
	} {
		distance, ok := proxyStreamPrefetchDistance(tc.in)
		if distance != tc.distance || ok != tc.ok {
			t.Fatalf("distance=%d: got (%d,%v), want (%d,%v)",
				tc.in, distance, ok, tc.distance, tc.ok)
		}
	}
}
