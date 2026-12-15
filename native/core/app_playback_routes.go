package core

import (
	"context"
	"crypto/rand"
	"encoding/hex"
	"errors"
	"sort"
	"time"
)

type nativePlaybackChoice struct {
	source          string
	danmakuID       string
	danmakuFile     string
	danmakuCached   *nativeOfflineDanmaku
	danmakuModTime  int64
	danmakuFileSize int64
	danmakuSource   string
	danmakuSeries   string
	danmakuVideo    string
	media           []ProviderMedia
	index           int
	qualities       []int
	streamSession   string
	created         time.Time
}

// pickPreferredQuality 清晰度共用选择（播放线路、HLS 预载、
// 下载选档同一口径）：选不高于偏好的最高档；全部高于偏好时
// 选最低档（不因无精确档就跳到最高档浪费流量/存储）；
// 偏好<=0 表示不限，选最高档。available 无正数档位返回 0。
func pickPreferredQuality(preferred int, available []int) int {
	best, lowest := 0, 0
	for _, quality := range available {
		if quality <= 0 {
			continue
		}
		if lowest == 0 || quality < lowest {
			lowest = quality
		}
		if quality > best && (preferred <= 0 || quality <= preferred) {
			best = quality
		}
	}
	if best > 0 {
		return best
	}
	return lowest
}

func nativePlaybackChoices(media ProviderMedia, quality int) nativePlaybackChoice {
	choice := nativePlaybackChoice{qualities: []int{}}
	seen := map[string]bool{}
	qualities := map[int]bool{}
	for _, option := range append([]ProviderMedia{media}, media.Variants...) {
		if !IsProviderHTTPMediaURL(option.URL) {
			continue
		}
		identity := option.URL + "\x00" + option.Referer + "\x00" + hex.EncodeToString(option.CENCKey) + "\x00" + hex.EncodeToString(option.HLSKey)
		if seen[identity] {
			continue
		}
		seen[identity] = true
		option.Variants = nil
		choice.media = append(choice.media, option)
		if option.Quality > 0 {
			qualities[option.Quality] = true
		}
	}
	sort.SliceStable(choice.media, func(i, j int) bool { return choice.media[i].Quality > choice.media[j].Quality })
	for value := range qualities {
		choice.qualities = append(choice.qualities, value)
	}
	sort.Sort(sort.Reverse(sort.IntSlice(choice.qualities)))
	if quality > 0 {
		// 无精确档时选不高于偏好的最高档，全高于选最低档，
		// 不再保留全部线路让首选落到最高档。
		if chosen := pickPreferredQuality(quality, choice.qualities); chosen > 0 {
			filtered := make([]ProviderMedia, 0, len(choice.media))
			for _, option := range choice.media {
				if option.Quality == chosen {
					filtered = append(filtered, option)
				}
			}
			if len(filtered) > 0 {
				choice.media = filtered
			}
		}
	}
	return choice
}

func (engine *nativeEngine) streamServer() (*nativeStreamServer, error) {
	engine.mu.Lock()
	defer engine.mu.Unlock()
	if engine.stream == nil {
		stream, err := newNativeStreamServer(engine.downloader)
		if err != nil {
			return nil, err
		}
		engine.stream = stream
	}
	return engine.stream, nil
}

func (engine *nativeEngine) nativeOpenPlayback(ctx context.Context, choice nativePlaybackChoice) (nativePlan, error) {
	if err := ctx.Err(); err != nil {
		return nativePlan{}, err
	}
	if choice.index < 0 || choice.index >= len(choice.media) {
		return nativePlan{}, errors.New("该集没有其他可用的播放线路")
	}
	media := choice.media[choice.index]
	if !IsProviderHTTPMediaURL(media.URL) {
		return nativePlan{}, errors.New("站源未返回有效的播放地址")
	}
	tokenBytes := make([]byte, 24)
	if _, err := rand.Read(tokenBytes); err != nil {
		return nativePlan{}, errors.New("无法初始化播放会话")
	}
	planHeaders := map[string]string{"User-Agent": UserAgent, "Referer": media.Referer}
	if media.Credentials != nil {
		// 播放头全量进计划（Authorization/自定义 token 等），
		// 站源给的 UA/Referer 覆盖默认值；流代理侧另经 credentials 注入。
		for name, value := range media.Credentials.Headers {
			planHeaders[name] = value
		}
		if media.Credentials.UserAgent != "" {
			planHeaders["User-Agent"] = media.Credentials.UserAgent
		}
		if media.Credentials.Referer != "" {
			planHeaders["Referer"] = media.Credentials.Referer
		}
	}
	plan := nativePlan{
		DanmakuID: choice.danmakuVideo,
		URL:       media.URL, Headers: planHeaders,
		Key: hex.EncodeToString(media.CENCKey), Quality: media.Quality, Qualities: choice.qualities,
		RouteIndex: choice.index, RouteCount: len(choice.media), Session: hex.EncodeToString(tokenBytes),
	}
	if media.Credentials != nil && !media.Credentials.Expires.IsZero() {
		if !time.Now().Before(media.Credentials.Expires) {
			return nativePlan{}, errors.New("播放凭证已过期，请重新解析播放")
		}
		plan.ExpiresAt = media.Credentials.Expires.UnixMilli()
	}
	stream, err := engine.streamServer()
	if err != nil {
		return nativePlan{}, err
	}
	if err := stream.ensureLoopback(ctx); err != nil {
		return nativePlan{}, err
	}
	plan.URL, choice.streamSession = stream.nativeOpen(choice.source, media)
	if len(media.CENCKey) > 0 {
		plan.DecryptedURL = plan.URL + "?decrypt=1"
	}
	choice.created = time.Now()
	engine.registerPlayback(plan.Session, choice, stream)
	if err := ctx.Err(); err != nil {
		engine.nativeReleasePlayback(plan.Session)
		return nativePlan{}, err
	}
	if len(media.CENCKey) > 0 && ctx.Value(nativePreloadKey{}) == nil {
		safeGo("cenc-warm", func() { stream.warmCENC(choice.streamSession) })
	}
	return plan, nil
}

func (engine *nativeEngine) registerPlayback(session string, choice nativePlaybackChoice, stream *nativeStreamServer) {
	engine.mu.Lock()
	activeStream := stream
	if activeStream == nil {
		activeStream = engine.stream
	}
	if engine.playbacks == nil {
		engine.playbacks = map[string]nativePlaybackChoice{}
	}
	// 淘汰口径按流会话最近取流时间（无取流记录时按创建
	// 时间），且绝不淘汰正在取流的会话：旧版按创建时间淘汰
	// 最旧者，连播时当前集恰恰创建最早，会话累积到上限后
	// 先被误杀的就是正在播的这一集，直接断流卡顿。
	lastActive := func(old nativePlaybackChoice) time.Time {
		if activeStream != nil && old.streamSession != "" {
			if used, ok := activeStream.sessionLastUsed(old.streamSession); ok && used.After(old.created) {
				return used
			}
		}
		return old.created
	}
	serving := func(old nativePlaybackChoice) bool {
		return activeStream != nil && old.streamSession != "" &&
			activeStream.sessionServing(old.streamSession)
	}
	var expired []string
	for token, old := range engine.playbacks {
		if time.Since(lastActive(old)) > 12*time.Hour && !serving(old) {
			expired = append(expired, old.streamSession)
			delete(engine.playbacks, token)
		}
	}
	if len(engine.playbacks) >= 16 {
		oldest := ""
		var oldestAt time.Time
		for token, old := range engine.playbacks {
			if serving(old) {
				continue
			}
			if at := lastActive(old); oldest == "" || at.Before(oldestAt) {
				oldest, oldestAt = token, at
			}
		}
		if oldest != "" {
			expired = append(expired, engine.playbacks[oldest].streamSession)
			delete(engine.playbacks, oldest)
		}
	}
	engine.playbacks[session] = choice
	engine.mu.Unlock()
	if activeStream != nil {
		for _, token := range expired {
			if token != "" {
				activeStream.nativeRelease(token)
			}
		}
	}
}

func (engine *nativeEngine) attachLocalDecryptedStream(ctx context.Context, plan nativePlan) nativePlan {
	if !plan.Local || plan.Key == "" || plan.URL == "" {
		return plan
	}
	key, err := hex.DecodeString(plan.Key)
	if err != nil || len(key) == 0 {
		return plan
	}
	stream, err := engine.streamServer()
	if err != nil {
		return plan
	}
	if err := stream.ensureLoopback(ctx); err != nil {
		return plan
	}
	decryptedURL, streamSession := stream.nativeOpenLocalCENC(plan.URL, key)
	plan.DecryptedURL = decryptedURL
	plan.Session = streamSession
	engine.registerPlayback(plan.Session, nativePlaybackChoice{
		streamSession: streamSession,
		created:       time.Now(),
	}, stream)
	return plan
}

func (engine *nativeEngine) attachLocalPlayback(ctx context.Context, plan nativePlan, dramaID string, index int) nativePlan {
	plan = engine.attachLocalDecryptedStream(ctx, plan)
	if !plan.Local || engine.downloads == nil {
		return plan
	}
	record, file, ok := engine.downloads.recordSnapshot(dramaID, index)
	if !ok {
		return plan
	}
	cached, modTime, fileSize, hasOffline := readOfflineDanmakuWithMeta(file)
	var danmakuSource, danmakuSeries, danmakuVideo string
	if engine.downloader != nil {
		if p, found := engine.downloader.provider(record.Drama.Source); found {
			if dm, supported := providerAs[DanmakuProvider](p); supported {
				task := Task{
					DramaID:    record.Drama.ID,
					DramaTitle: record.Drama.Title,
					Chapter:    record.Chapter,
					Index:      record.Index,
				}
				if series, video, valid := dm.DanmakuIDs(task); valid {
					danmakuSource, danmakuSeries, danmakuVideo = p.Descriptor().ID, series, video
				}
			}
		}
	}
	danmakuID := danmakuVideo
	if danmakuID == "" && hasOffline {
		danmakuID = cached.EpisodeID
	}
	if danmakuID == "" {
		return plan
	}
	localFile := ""
	var danmakuCached *nativeOfflineDanmaku
	if hasOffline {
		localFile = file
		copyCached := cached
		danmakuCached = &copyCached
	}
	if plan.Session != "" {
		engine.mu.Lock()
		if choice, exists := engine.playbacks[plan.Session]; exists {
			choice.source = record.Drama.Source
			choice.danmakuID = danmakuID
			choice.danmakuFile = localFile
			choice.danmakuCached = danmakuCached
			choice.danmakuModTime = modTime
			choice.danmakuFileSize = fileSize
			choice.danmakuSource = danmakuSource
			choice.danmakuSeries = danmakuSeries
			choice.danmakuVideo = danmakuVideo
			engine.playbacks[plan.Session] = choice
		}
		engine.mu.Unlock()
	} else {
		tokenBytes := make([]byte, 24)
		if _, err := rand.Read(tokenBytes); err != nil {
			return plan
		}
		plan.Session = hex.EncodeToString(tokenBytes)
		engine.registerPlayback(plan.Session, nativePlaybackChoice{
			source:          record.Drama.Source,
			danmakuID:       danmakuID,
			danmakuFile:     localFile,
			danmakuCached:   danmakuCached,
			danmakuModTime:  modTime,
			danmakuFileSize: fileSize,
			danmakuSource:   danmakuSource,
			danmakuSeries:   danmakuSeries,
			danmakuVideo:    danmakuVideo,
			created:         time.Now(),
		}, nil)
	}
	plan.DanmakuID = danmakuID
	plan.DanmakuLocal = hasOffline
	return plan
}

func (engine *nativeEngine) nativeNextPlayback(ctx context.Context, session string) (nativePlan, error) {
	engine.mu.Lock()
	choice, exists := engine.playbacks[session]
	engine.mu.Unlock()
	if !exists {
		return nativePlan{}, errors.New("播放线路已失效，请重新解析播放")
	}
	choice.index++
	return engine.nativeOpenPlayback(ctx, choice)
}

func (engine *nativeEngine) nativeReleasePlayback(session string) {
	engine.mu.Lock()
	choice, exists := engine.playbacks[session]
	delete(engine.playbacks, session)
	stream := engine.stream
	engine.mu.Unlock()
	if exists && stream != nil && choice.streamSession != "" {
		stream.nativeRelease(choice.streamSession)
	}
}
