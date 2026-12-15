package core

import (
	"bytes"
	"context"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"regexp"
	"strconv"
	"strings"
	"time"
)

type nativePreloadKey struct{}

const (
	nativePreloadMediaLimit = 4 << 20
	// nativePrefetchRateLimit 首分片之后预取的平均速率上限。
	// 短剧码率通常 0.1-0.4MB/s，2MB/s 已是数倍提前量；
	// 不限速时预取会把链路/模块代理带宽吃满，当前集缓冲
	// 领先被拖垮后只能转圈。让路（waitPrefetchTurn）负责
	// 当前集取流时整段暂停，限速负责取流间隙不突发抢占。
	nativePrefetchRateLimit = 2 << 20
)

func (engine *nativeEngine) nativePreload(ctx context.Context, input nativeInput) (nativePlan, error) {
	ctx = context.WithValue(ctx, BackgroundCatalogKey{}, true)
	ctx = context.WithValue(ctx, nativePreloadKey{}, true)
	plan, err := engine.nativeResolve(ctx, input)
	if err != nil || plan.Local {
		return plan, err
	}
	if err := ctx.Err(); err != nil {
		engine.nativeReleasePlayback(plan.Session)
		return nativePlan{}, err
	}
	engine.mu.Lock()
	choice, exists := engine.playbacks[plan.Session]
	stream := engine.stream
	engine.mu.Unlock()
	if exists && stream != nil && choice.streamSession != "" {
		// 解析完成即返回 plan 入槽：此前同步等整段预取（最高
		// 16MB/15 秒预算）才返回，用户拖动切到目标集时
		// takeOrWait 要陪等预取收尾，明明地址与首分片已就绪
		// 还转圈。预取改后台跑，槽位先命中、切集直接播；
		// 后台预取仍全局单路、限速、给当前取流让路（分片
		// 之间与分片之内都让），会话释放即停。
		stream.startNativePrefetch(choice.streamSession, plan.URL, input.Quality, input.Distance)
	}
	return plan, nil
}

// prefetchBudget 单集预取预算：总量上限 + 最多取的媒体分片数
// + 最多覆盖的播放秒数（0=只受分片数限）。
type prefetchBudget struct {
	limit    int64
	segments int
	seconds  float64
}

// proxyStreamPrefetchDistance 外部解析地址（Python 爬虫等）
// 经流代理注册时的预取判定：只有预载目标（distance>=1）才
// 后台预取首段；当前集（distance<=0）播放器自己在拉流，不叠
// 同集预取双路拉流。距离封顶到窗口深度，防异常入参把远集
// 按近集深预取预算拉满。
func proxyStreamPrefetchDistance(distance int) (int, bool) {
	if distance < 1 {
		return 0, false
	}
	if distance > 6 {
		distance = 6
	}
	return distance, true
}

// prefetchBudgetForDistance 滚动窗口按距当前集的距离分预算：
// 下一集深预取保无缝衔接（既有口径 16MB/10 片/45 秒），
// 下下集只取开头几片，第 3-5 集与下一季首集只取起播所需
// 首段（播放列表/密钥/初始化段 + 首个媒体分片，单片上限
// 4MB），不整集拉满。满窗最坏驻留约 16+8+5+5+5=39MB，
// 加下一季首集 5MB 仍在 64MB 全局驻留预算内，当前集的
// 已播分片又最先被预算淘汰，不会把当前播放挤出内存。
// 窗口前移后远集变近集不补深预取：standby/队列预开或
// 切集后播放器自己往后缓冲，首段已够起播。
func prefetchBudgetForDistance(distance int) prefetchBudget {
	switch {
	case distance <= 1:
		return prefetchBudget{limit: 16 << 20, segments: 10, seconds: 45}
	case distance == 2:
		return prefetchBudget{limit: 8 << 20, segments: 3, seconds: 15}
	default:
		// 5MB = 首个媒体分片上限 4MB + 播放列表/密钥/初始化段余量。
		return prefetchBudget{limit: 5 << 20, segments: 1}
	}
}

// startNativePrefetch 后台预取：不阻塞 plan 返回。全局只允许
// 一路预取（主播放/预开/预览多会话同时预取会叠加抢带宽），
// 滚动窗口 5 集的预取在此串行排队，近集先排（Dart 侧逐集
// 解析入槽后才启动下一集的预取）；排队等待不占预取预算，
// 预算 15 秒。会话已释放（槽位过期/切走/窗口外回收）的
// 排队项直接跳过，不占串行槽位拖慢新窗口的近集；预取中
// 会话释放（session.ctx 取消）即停，不留后台流量。
func (stream *nativeStreamServer) startNativePrefetch(token, entry string, quality, distance int) {
	safeGo("native-prefetch", func() {
		if !stream.hasSession(token) {
			return
		}
		ctx := context.Background()
		release, ok := stream.acquirePrefetch(ctx)
		if !ok {
			return
		}
		defer release()
		if !stream.hasSession(token) {
			return
		}
		warming, cancel := context.WithTimeout(ctx, 15*time.Second)
		defer cancel()
		stream.nativePrefetch(warming, token, entry, quality, prefetchBudgetForDistance(distance))
	})
}

func (stream *nativeStreamServer) hasSession(token string) bool {
	stream.mu.Lock()
	defer stream.mu.Unlock()
	_, exists := stream.sessions[token]
	return exists
}

func (stream *nativeStreamServer) nativePrefetch(ctx context.Context, token, entry string, quality int, budget prefetchBudget) int64 {
	stream.mu.Lock()
	session := stream.sessions[token]
	stream.mu.Unlock()
	if session == nil {
		return 0
	}
	ctx, cancel := context.WithCancel(providerMediaContext(withProxySource(ctx, session.source), session.credentials))
	defer cancel()
	stop := context.AfterFunc(session.ctx, cancel)
	defer stop()
	remaining, requests := budget.limit, 0
	visited := map[string]bool{}
	// 首个媒体分片无条件全速取（切集起播靠它，不能让路到
	// 转圈）；之后的分片给当前播放让路并限速，提前量让位
	// 于当前集缓冲健康。播放列表/密钥/初始化段体积小，
	// 同样无条件取。
	mediaFetched := 0
	var throttledBytes int64
	var throttleStart time.Time
	throttle := func(read int64) bool {
		// 分片之内也让路：此前只在分片之间等 turn，一片最高
		// 4MB、限速 2MB/s，当前集 seek 后重新缓冲时这片仍
		// 持续抢带宽约 2 秒。现在每 256KB 块之间先等当前
		// 会话取流结束（250ms 宽限同口径），seek 恢复优先；
		// 等待时间不计入限速（throttleStart 顺延由 delay
		// 计算自然吸收：等得越久 delay 越小）。
		if !stream.waitPrefetchTurn(ctx, token) {
			return false
		}
		if throttleStart.IsZero() {
			throttleStart = time.Now()
		}
		throttledBytes += read
		delay := prefetchRateDelay(throttledBytes, time.Since(throttleStart))
		if delay <= 0 {
			return ctx.Err() == nil
		}
		timer := time.NewTimer(delay)
		defer timer.Stop()
		select {
		case <-ctx.Done():
			return false
		case <-timer.C:
			return true
		}
	}
	var warm func(string, int) bool
	warm = func(local string, depth int) bool {
		if ctx.Err() != nil || remaining <= 0 || requests >= 24 || depth > 2 || visited[local] {
			return false
		}
		visited[local] = true
		parsed, err := url.Parse(local)
		if err != nil || !strings.HasPrefix(local, session.origin+"/"+token+"/") {
			return false
		}
		id := strings.TrimPrefix(parsed.Path, "/"+token+"/")
		session.mu.Lock()
		asset, exists := session.assets[id]
		session.mu.Unlock()
		if !exists {
			return false
		}
		playlist := strings.Contains(asset.contentType, "mpegurl")
		if len(asset.data) == 0 {
			media := asset.kind == "segment" || asset.kind == "media"
			throttled := media && mediaFetched >= 1
			if throttled && !stream.waitPrefetchTurn(ctx, token) {
				return false
			}
			requests++
			request, err := http.NewRequestWithContext(ctx, http.MethodGet, asset.address, nil)
			if err != nil {
				return false
			}
			request.Header.Set("Referer", session.referer)
			fetchLimit := remaining
			if !playlist {
				fetchLimit = min(remaining, nativePreloadMediaLimit)
				request.Header.Set("Range", fmt.Sprintf("bytes=0-%d", fetchLimit-1))
			}
			response, err := stream.downloader.doMediaRequest(request)
			if err != nil {
				return false
			}
			body, readErr := readPrefetchBody(response.Body, fetchLimit+1, throttled, throttle)
			response.Body.Close()
			if readErr == nil && media {
				mediaFetched++
			}
			if readErr != nil || len(body) == 0 || int64(len(body)) > fetchLimit ||
				(response.StatusCode != http.StatusOK && response.StatusCode != http.StatusPartialContent) {
				return false
			}
			if response.Request != nil && response.Request.URL != nil {
				asset.address = response.Request.URL.String()
			}
			asset.contentType = response.Header.Get("Content-Type")
			asset.etag, asset.modified = response.Header.Get("ETag"), response.Header.Get("Last-Modified")
			playlist = playlist || strings.Contains(strings.ToLower(asset.contentType), "mpegurl") || bytes.HasPrefix(bytes.TrimSpace(body), []byte("#EXTM3U"))
			asset.data = body
			asset.fetchedAt = time.Now()
			asset.total = int64(len(body))
			if response.StatusCode == http.StatusPartialContent {
				start, end, total, valid := nativeContentRange(response.Header.Get("Content-Range"))
				if !valid || start != 0 || end+1 != int64(len(body)) {
					return false
				}
				asset.total = total
			}
			if len(session.cencKey) == 0 && asset.total > int64(len(body)) && asset.modified == "" && (asset.etag == "" || strings.HasPrefix(asset.etag, "W/")) {
				return false
			}
			if playlist {
				asset.contentType = "application/vnd.apple.mpegurl"
			}
			remaining -= int64(len(body))
			session.mu.Lock()
			session.assets[id] = asset
			session.mu.Unlock()
			// 每存一片就把全局驻留压回预算：优先回收已播完的
			// 旧集分片，刚取的这片受保护不被自己挤掉。
			stream.enforceDataBudget(nativeStreamDataBudget, token, id)
		}
		if !playlist {
			if len(session.cencKey) > 0 && len(asset.data) > 0 {
				_, _ = stream.cencLayout(ctx, session, asset)
			}
			return true
		}
		lines, _, master := nativeHLSSelect(strings.Split(string(asset.data), "\n"), quality)
		rewritten, err := stream.nativeRewrite(token, session, strings.Join(lines, "\n"), asset.address)
		if err != nil {
			return false
		}
		segments := 0
		seconds := 0.0
		for _, raw := range strings.Split(rewritten, "\n") {
			line := strings.TrimSpace(raw)
			if strings.HasPrefix(line, "#EXT-X-BYTERANGE:") {
				break
			}
			if strings.HasPrefix(line, "#EXTINF:") {
				value := strings.SplitN(strings.TrimPrefix(line, "#EXTINF:"), ",", 2)[0]
				duration, _ := strconv.ParseFloat(value, 64)
				seconds += duration
			}
			if strings.HasPrefix(line, "#EXT-X-KEY:") || strings.HasPrefix(line, "#EXT-X-MAP:") {
				for _, match := range nativePlaylistURI.FindAllStringSubmatch(line, -1) {
					if !strings.HasPrefix(match[1], "data:") && !warm(match[1], depth+1) {
						return false
					}
				}
			}
			if line == "" || strings.HasPrefix(line, "#") {
				continue
			}
			if !warm(line, depth+1) {
				break
			}
			segments++
			if master || segments >= budget.segments ||
				(budget.seconds > 0 && seconds >= budget.seconds) {
				break
			}
		}
		return true
	}
	warm(entry, 0)
	return budget.limit - remaining
}

// prefetchRateDelay 已限速读取 bytes 字节、耗时 elapsed 时，
// 还应等待多久才不超平均速率上限。纯函数便于单测。
func prefetchRateDelay(bytes int64, elapsed time.Duration) time.Duration {
	if bytes <= 0 {
		return 0
	}
	target := time.Duration(float64(bytes) / float64(nativePrefetchRateLimit) * float64(time.Second))
	if target <= elapsed {
		return 0
	}
	return target - elapsed
}

// readPrefetchBody 分块读取预取响应：限速分片在块之间按
// 平均速率等待，不把整片以链路全速突发拉完。最后一块
// 读完不再等待，避免预算到期把已完整取到的分片丢弃。
func readPrefetchBody(body io.Reader, limit int64, throttled bool, throttle func(int64) bool) ([]byte, error) {
	var data []byte
	counted := 0
	chunk := make([]byte, 256<<10)
	for int64(len(data)) < limit {
		if throttled && len(data) > counted {
			if !throttle(int64(len(data) - counted)) {
				return nil, context.Canceled
			}
			counted = len(data)
		}
		want := min(int64(len(chunk)), limit-int64(len(data)))
		read, err := body.Read(chunk[:want])
		if read > 0 {
			data = append(data, chunk[:read]...)
		}
		if err == io.EOF {
			return data, nil
		}
		if err != nil {
			return nil, err
		}
		if read == 0 {
			return data, nil
		}
	}
	return data, nil
}

var nativeContentRangePattern = regexp.MustCompile(`^bytes ([0-9]+)-([0-9]+)/([0-9]+)$`)

func nativeContentRange(value string) (int64, int64, int64, bool) {
	match := nativeContentRangePattern.FindStringSubmatch(value)
	if match == nil {
		return 0, 0, 0, false
	}
	start, first := strconv.ParseInt(match[1], 10, 64)
	end, second := strconv.ParseInt(match[2], 10, 64)
	total, third := strconv.ParseInt(match[3], 10, 64)
	return start, end, total, first == nil && second == nil && third == nil && start >= 0 && end >= start && total > end
}

func (stream *nativeStreamServer) nativeServePrefix(ctx context.Context, writer http.ResponseWriter, request *http.Request, session *nativeStreamSession, asset nativeStreamAsset) bool {
	start, end := int64(0), asset.total-1
	ranged := request.Header.Get("Range") != ""
	if ranged {
		value := request.Header.Get("Range")
		if !strings.HasPrefix(value, "bytes=") || strings.Contains(value, ",") {
			return false
		}
		parts := strings.SplitN(strings.TrimPrefix(value, "bytes="), "-", 2)
		if len(parts) != 2 {
			return false
		}
		var err error
		start, err = strconv.ParseInt(parts[0], 10, 64)
		if err != nil || start < 0 || start >= int64(len(asset.data)) {
			return false
		}
		if parts[1] != "" {
			end, err = strconv.ParseInt(parts[1], 10, 64)
			if err != nil || end < start {
				return false
			}
			end = min(end, asset.total-1)
		}
	}
	validator := asset.etag
	if validator == "" || strings.HasPrefix(validator, "W/") {
		validator = asset.modified
	}
	if value := request.Header.Get("If-Range"); value != "" && value != validator {
		return false
	}
	var response *http.Response
	if end >= int64(len(asset.data)) && request.Method != http.MethodHead {
		upstream, err := http.NewRequestWithContext(ctx, http.MethodGet, asset.address, nil)
		if err != nil || validator == "" {
			return false
		}
		upstream.Header.Set("Referer", session.referer)
		upstream.Header.Set("Range", fmt.Sprintf("bytes=%d-%d", len(asset.data), end))
		upstream.Header.Set("If-Range", validator)
		response, err = stream.nativeRequest(upstream)
		if err != nil {
			return false
		}
		defer response.Body.Close()
		a, b, total, valid := nativeContentRange(response.Header.Get("Content-Range"))
		if response.StatusCode != http.StatusPartialContent || !valid || a != int64(len(asset.data)) || b != end || total != asset.total {
			session.invalidate(asset.address)
			return false
		}
		if validator == asset.etag && response.Header.Get("ETag") != validator ||
			validator == asset.modified && response.Header.Get("Last-Modified") != validator {
			session.invalidate(asset.address)
			return false
		}
	}
	writer.Header().Set("Content-Type", asset.contentType)
	writer.Header().Set("Accept-Ranges", "bytes")
	writer.Header().Set("Content-Length", strconv.FormatInt(end-start+1, 10))
	if asset.etag != "" {
		writer.Header().Set("ETag", asset.etag)
	}
	if asset.modified != "" {
		writer.Header().Set("Last-Modified", asset.modified)
	}
	if ranged {
		writer.Header().Set("Content-Range", fmt.Sprintf("bytes %d-%d/%d", start, end, asset.total))
		writer.WriteHeader(http.StatusPartialContent)
	}
	if request.Method == http.MethodHead {
		return true
	}
	_, err := writer.Write(asset.data[start:min(end+1, int64(len(asset.data)))])
	if err == nil && response != nil {
		buf := getStreamCopyBuffer()
		defer putStreamCopyBuffer(buf)
		_, err = io.CopyBuffer(streamWriterOnly{writer}, io.LimitReader(response.Body, end-int64(len(asset.data))+1), buf[:])
	}
	// 前缀已被完整播过：标记已消费，内存预算淘汰时最先
	// 回收（不立即清，CENC 解密/回跳还能复用前缀）。
	if err == nil && start == 0 && end >= asset.total-1 {
		session.markServed(asset.address)
	}
	return true
}

func (session *nativeStreamSession) markServed(address string) {
	session.mu.Lock()
	defer session.mu.Unlock()
	for id, asset := range session.assets {
		if asset.address == address && len(asset.data) > 0 {
			asset.served = true
			session.assets[id] = asset
		}
	}
}

func (session *nativeStreamSession) invalidate(address string) {
	session.mu.Lock()
	defer session.mu.Unlock()
	for id, asset := range session.assets {
		if asset.address == address {
			asset.data, asset.total, asset.etag, asset.modified = nil, 0, "", ""
			session.assets[id] = asset
		}
	}
}
