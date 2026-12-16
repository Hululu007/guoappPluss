package core

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"time"
)

type nativeDownloadAsset struct {
	address string
	name    string
	data    []byte
	key     bool
}

type nativeDownloadBundle struct {
	assets    []nativeDownloadAsset
	playlists map[string][]byte
	quality   int
}

type nativeDownloadFileState struct {
	// URL 存稳定身份（剥离签名 query 后），不是原始签名地址：
	// 签名过期刷新后身份不变，断点/分片才能复用。
	URL       string `json:"url"`
	Validator string `json:"validator"`
	Total     int64  `json:"total"`
	Complete  bool   `json:"complete"`
}

// stableDownloadIdentity 下载内容的稳定身份：scheme+host+path
// +非签名 query。CDN 签名参数（token/sign/expires/X-Amz-* 等）
// 每次解析都会变，含进指纹/文件名/续传元数据会导致已下
// 分片整目录清零；剥离后签名刷新仍是同一身份。内容区分
// 参数（id 等）保留，复用时另有大小/校验器校验兜底。
func stableDownloadIdentity(raw string) string {
	parsed, err := url.Parse(raw)
	if err != nil || parsed.Host == "" {
		return raw
	}
	query := parsed.Query()
	for key := range query {
		if isDownloadSignatureParam(key) {
			delete(query, key)
		}
	}
	identity := strings.ToLower(parsed.Scheme) + "://" +
		strings.ToLower(parsed.Host) + parsed.EscapedPath()
	if encoded := query.Encode(); encoded != "" {
		identity += "?" + encoded
	}
	return identity
}

func isDownloadSignatureParam(key string) bool {
	lower := strings.ToLower(key)
	for _, prefix := range []string{
		"x-amz-", "x-goog-", "x-oss-", "x-cos-", "q-sign-", "x-cdn-",
	} {
		if strings.HasPrefix(lower, prefix) {
			return true
		}
	}
	if strings.Contains(lower, "signature") ||
		strings.Contains(lower, "secret") ||
		strings.Contains(lower, "token") {
		return true
	}
	switch lower {
	case "sign", "sig", "auth", "auth_key", "authkey", "expires",
		"expire", "expiry", "exp", "deadline", "policy", "credential",
		"credentials", "key-pair-id", "session", "ticket", "nonce",
		"hash", "checksum", "password", "secure", "verify",
		"verification", "hmac", "awsaccesskeyid", "q-ak",
		"q-key-time", "q-header-list", "q-url-param-list",
		"t", "ts", "timestamp", "time", "wstime", "date",
		"rand", "random", "uid", "k", "s", "e":
		return true
	}
	return false
}

func (manager *nativeDownloads) transferMedia(ctx context.Context, job nativeDownloadJob, media ProviderMedia) (nativeDownloadResult, error) {
	ctx = providerMediaContext(ctx, media.Credentials)
	bundle := nativeDownloadBundle{quality: media.Quality, playlists: map[string][]byte{}}
	parsed, err := url.Parse(media.URL)
	if err != nil || !IsProviderHTTPMediaURL(media.URL) {
		return nativeDownloadResult{}, errors.New("下载地址无效")
	}
	// 下载前校验实际档位：直链标档或 HLS 主列表实测低于所选档
	// 直接换线路，不下完才发现降档、不静默接受。
	if !strings.HasSuffix(strings.ToLower(parsed.Path), ".m3u8") && media.Playlist == "" &&
		qualityDowngraded(job.Quality, media.Quality) {
		return nativeDownloadResult{}, &qualityMismatchError{actual: media.Quality}
	}
	hls := media.Playlist != "" || strings.HasSuffix(strings.ToLower(parsed.Path), ".m3u8")
	entry := "media.mp4"
	if hls {
		bundle, err = manager.downloadBundle(ctx, media, job.Quality)
		if err != nil {
			return nativeDownloadResult{}, err
		}
		if qualityDowngraded(job.Quality, bundle.quality) {
			return nativeDownloadResult{}, &qualityMismatchError{actual: bundle.quality}
		}
		entry = "index.m3u8"
	} else {
		bundle.assets = []nativeDownloadAsset{{address: media.URL, name: entry}}
	}
	directory := manager.jobDirectory(job)
	hasher := sha256.New()
	var sep [1]byte
	_, _ = io.WriteString(hasher, entry)
	_, _ = hasher.Write(sep[:])
	_, _ = io.WriteString(hasher, stableDownloadIdentity(media.URL))
	_, _ = hasher.Write(sep[:])
	_, _ = io.WriteString(hasher, hex.EncodeToString(media.CENCKey))
	_, _ = hasher.Write(sep[:])
	_, _ = io.WriteString(hasher, strconv.Itoa(bundle.quality))
	if hls {
		for _, asset := range bundle.assets {
			_, _ = hasher.Write(sep[:])
			_, _ = io.WriteString(hasher, stableDownloadIdentity(asset.address))
			_, _ = hasher.Write(sep[:])
			_, _ = hasher.Write(asset.data)
		}
		encoded, _ := json.Marshal(bundle.playlists)
		_, _ = hasher.Write(sep[:])
		_, _ = hasher.Write(encoded)
	}
	var fingerprint [sha256.Size]byte
	hasher.Sum(fingerprint[:0])
	fingerprintHex := hex.EncodeToString(fingerprint[:])
	marker := filepath.Join(directory, ".bundle")
	previous, _ := os.ReadFile(marker)
	if len(previous) > 0 && string(previous) != fingerprintHex {
		if err := os.RemoveAll(directory); err != nil {
			return nativeDownloadResult{}, errors.New("无法替换旧的下载文件")
		}
	}
	if err := os.MkdirAll(directory, 0700); err != nil {
		return nativeDownloadResult{}, errors.New("无法创建下载文件，请检查存储空间")
	}
	if err := nativeDownloadWrite(marker, []byte(fingerprintHex)); err != nil {
		return nativeDownloadResult{}, err
	}
	var completedBytes int64
	if hls && len(bundle.assets) > 1 {
		totalAssets := len(bundle.assets)
		workers := min(4, totalAssets)
		workCtx, cancelWork := context.WithCancel(ctx)
		defer cancelWork()
		tasks := make(chan int, totalAssets)
		for index := range bundle.assets {
			tasks <- index
		}
		close(tasks)
		var (
			doneCount    atomic.Int64
			doneBytes    atomic.Int64
			lastReportNs atomic.Int64
			firstErrMu   sync.Mutex
			firstErr     error
			wg           sync.WaitGroup
		)
		setErr := func(e error) {
			firstErrMu.Lock()
			if firstErr == nil {
				firstErr = e
				cancelWork()
			}
			firstErrMu.Unlock()
		}
		for range workers {
			wg.Add(1)
			safeGo("download-segment-worker", func() {
				defer wg.Done()
				// panic 不转 firstErr 会被当成分片下完、整包假成功。
				defer func() {
					if recovered := recover(); recovered != nil {
						setErr(fmt.Errorf("下载分片异常：%v", recovered))
						panic(recovered)
					}
				}()
				for index := range tasks {
					if workCtx.Err() != nil {
						return
					}
					asset := bundle.assets[index]
					target := filepath.Join(directory, asset.name)
					var size int64
					var assetErr error
					if asset.data != nil {
						assetErr = writeNativeCacheFile(target, asset.data)
						size = int64(len(asset.data))
					} else {
						size, assetErr = manager.downloadSegment(workCtx, asset.address, media.Referer, target, asset.key)
					}
					if assetErr != nil {
						setErr(assetErr)
						return
					}
					curBytes := doneBytes.Add(size)
					curCount := doneCount.Add(1)
					now := time.Now().UnixNano()
					prev := lastReportNs.Load()
					if curCount == int64(totalAssets) || (now-prev >= int64(150*time.Millisecond) && lastReportNs.CompareAndSwap(prev, now)) {
						manager.progress(job.ID, curBytes, 0, float64(curCount)/float64(totalAssets))
					}
				}
			})
		}
		wg.Wait()
		if firstErr != nil {
			return nativeDownloadResult{}, firstErr
		}
		completedBytes = doneBytes.Load()
	} else {
		var lastReport time.Time
		for index, asset := range bundle.assets {
			if err := ctx.Err(); err != nil {
				return nativeDownloadResult{}, err
			}
			target := filepath.Join(directory, asset.name)
			var size int64
			if asset.data != nil {
				err = nativeDownloadWrite(target, asset.data)
				size = int64(len(asset.data))
			} else {
				size, err = manager.downloadFile(ctx, asset.address, media.Referer, target, asset.key, func(received, total int64) {
					now := time.Now()
					if received < total && !lastReport.IsZero() && now.Sub(lastReport) < 150*time.Millisecond {
						return
					}
					lastReport = now
					progress := 0.0
					if total > 0 {
						progress = min(1, float64(received)/float64(total))
					}
					if hls {
						progress = (float64(index) + progress) / float64(len(bundle.assets))
					}
					overallTotal := int64(0)
					if !hls {
						overallTotal = total
					}
					manager.progress(job.ID, completedBytes+received, overallTotal, progress)
				})
			}
			if err != nil {
				return nativeDownloadResult{}, err
			}
			completedBytes += size
			manager.progress(job.ID, completedBytes, 0, float64(index+1)/float64(len(bundle.assets)))
		}
	}
	if err := ctx.Err(); err != nil {
		return nativeDownloadResult{}, err
	}
	for name, body := range bundle.playlists {
		if err := nativeDownloadWrite(filepath.Join(directory, name), body); err != nil {
			return nativeDownloadResult{}, err
		}
	}
	manager.progress(job.ID, completedBytes, completedBytes, 1)
	return nativeDownloadResult{file: entry, key: hex.EncodeToString(media.CENCKey), quality: bundle.quality}, nil
}

func (manager *nativeDownloads) downloadSegment(ctx context.Context, address, referer, target string, key bool) (int64, error) {
	// 分片复用按稳定身份+长度校验：sidecar 记录完成时的身份
	// 与总长，文件大小对不上（截断/串内容）就重下，不只看
	// 文件存在且非空。签名刷新身份不变，可直接复用。
	if data, err := os.ReadFile(target + ".json"); err == nil {
		var state nativeDownloadFileState
		if json.Unmarshal(data, &state) == nil && state.Complete &&
			state.URL == stableDownloadIdentity(address) && state.Total > 0 {
			if info, err := os.Stat(target); err == nil &&
				info.Mode().IsRegular() && info.Size() == state.Total &&
				(!key || info.Size() == 16) {
				return info.Size(), nil
			}
		}
	}
	if !IsProviderHTTPMediaURL(address) {
		return 0, errors.New("媒体下载地址无效")
	}
	requestCtx, cancel := context.WithCancel(ctx)
	defer cancel()
	inactivity := time.AfterFunc(30*time.Second, cancel)
	defer inactivity.Stop()
	request, err := http.NewRequestWithContext(requestCtx, http.MethodGet, address, nil)
	if err != nil {
		return 0, err
	}
	request.Header.Set("User-Agent", UserAgent)
	request.Header.Set("Referer", referer)
	request.Header.Set("Accept-Encoding", "identity")
	client := *manager.engine.downloader.client
	client.Timeout = 0
	response, err := manager.engine.downloader.doMediaRequestWithClient(request, &client)
	if err != nil {
		if ctx.Err() != nil {
			return 0, ctx.Err()
		}
		if requestCtx.Err() != nil {
			return 0, errors.New("下载连接 30 秒没有响应，请检查网络后继续")
		}
		var transport *url.Error
		if errors.As(err, &transport) {
			return 0, fmt.Errorf("下载连接失败：%w", transport.Err)
		}
		return 0, err
	}
	defer response.Body.Close()
	if response.StatusCode != http.StatusOK && response.StatusCode != http.StatusPartialContent {
		return 0, nativeDownloadError(response.StatusCode)
	}
	if encoding := response.Header.Get("Content-Encoding"); encoding != "" && encoding != "identity" {
		return 0, errors.New("服务器返回了压缩媒体响应，无法安全续传")
	}
	contentType := strings.ToLower(response.Header.Get("Content-Type"))
	if !key && (strings.Contains(contentType, "text/html") || strings.Contains(contentType, "application/json")) {
		return 0, fmt.Errorf("下载地址返回的类型是 %s，不是视频，请刷新下载地址后重试", Truncate(contentType, 64))
	}
	total := response.ContentLength
	if key && total > 64 {
		return 0, errors.New("视频密钥格式无效")
	}
	partPath := target + ".part"
	file, err := os.OpenFile(partPath, os.O_CREATE|os.O_WRONLY|os.O_TRUNC, 0600)
	if err != nil {
		return 0, errors.New("无法写入下载文件，请检查存储空间")
	}
	buf := getStreamCopyBuffer()
	defer putStreamCopyBuffer(buf)
	buffer := buf[:]
	var received int64
	for {
		n, readErr := response.Body.Read(buffer)
		if n > 0 {
			if key && received+int64(n) > 64 {
				err = errors.New("视频密钥过大")
				break
			}
			written, writeErr := file.Write(buffer[:n])
			received += int64(written)
			if writeErr != nil || written != n {
				err = errors.New("写入下载文件失败，请检查剩余空间")
				break
			}
			inactivity.Reset(30 * time.Second)
		}
		if readErr != nil {
			if readErr != io.EOF {
				err = errors.New("媒体文件未接收完整，点击继续下载")
			}
			break
		}
	}
	if err == nil {
		err = requestCtx.Err()
	}
	if err == nil && (received == 0 || (total >= 0 && received != total)) {
		err = errors.New("媒体文件未接收完整，点击继续下载")
	}
	if err == nil && key && received != 16 {
		err = errors.New("视频密钥长度无效")
	}
	closeErr := file.Close()
	if err != nil {
		_ = os.Remove(partPath)
		return received, err
	}
	if closeErr != nil {
		_ = os.Remove(partPath)
		return received, closeErr
	}
	if err = os.Rename(partPath, target); err != nil {
		_ = os.Remove(partPath)
		return received, err
	}
	encoded, _ := json.Marshal(nativeDownloadFileState{
		URL: stableDownloadIdentity(address), Total: received, Complete: true})
	if err = nativeDownloadWrite(target+".json", encoded); err != nil {
		return received, err
	}
	return received, nil
}

func nativeDownloadValidator(header http.Header) string {
	if value := header.Get("ETag"); value != "" && !strings.HasPrefix(value, "W/") {
		return value
	}
	if value := header.Get("Last-Modified"); value != "" {
		if _, err := http.ParseTime(value); err == nil {
			return value
		}
	}
	return ""
}

func nativeDownloadRange(value string) (int64, int64, int64, bool) {
	var start, end, total int64
	if count, err := fmt.Sscanf(value, "bytes %d-%d/%d", &start, &end, &total); err != nil || count != 3 {
		return 0, 0, 0, false
	}
	return start, end, total, start >= 0 && end >= start && total > end
}

func (manager *nativeDownloads) downloadFile(ctx context.Context, address, referer, target string, key bool, progress func(int64, int64)) (int64, error) {
	var metadata nativeDownloadFileState
	if data, err := os.ReadFile(target + ".json"); err == nil {
		_ = json.Unmarshal(data, &metadata)
	}
	if metadata.URL != stableDownloadIdentity(address) {
		metadata = nativeDownloadFileState{}
	}
	if metadata.Complete {
		if info, err := os.Stat(target); err == nil && info.Size() == metadata.Total && info.Size() > 0 && (!key || info.Size() == 16) {
			progress(info.Size(), info.Size())
			return info.Size(), nil
		}
	}
	partial := target + ".part"
	offset := int64(0)
	if metadata.Validator != "" && !key {
		if info, err := os.Stat(partial); err == nil && info.Size() > 0 && (metadata.Total <= 0 || info.Size() <= metadata.Total) {
			offset = info.Size()
		}
	}
	for attempt := 0; attempt < 2; attempt++ {
		size, restart, err := manager.downloadFileAttempt(ctx, address, referer, target, key, offset, metadata, progress)
		if !restart {
			return size, err
		}
		offset, metadata = 0, nativeDownloadFileState{}
	}
	return 0, errors.New("服务器无法恢复下载，请重试")
}

func (manager *nativeDownloads) downloadFileAttempt(ctx context.Context, address, referer, target string, key bool, offset int64, old nativeDownloadFileState, progress func(int64, int64)) (int64, bool, error) {
	if !IsProviderHTTPMediaURL(address) {
		return 0, false, errors.New("媒体下载地址无效")
	}
	requestCtx, cancel := context.WithCancel(ctx)
	defer cancel()
	inactivity := time.AfterFunc(30*time.Second, cancel)
	defer inactivity.Stop()
	request, err := http.NewRequestWithContext(requestCtx, http.MethodGet, address, nil)
	if err != nil {
		return 0, false, err
	}
	request.Header.Set("User-Agent", UserAgent)
	request.Header.Set("Referer", referer)
	request.Header.Set("Accept-Encoding", "identity")
	if offset > 0 {
		request.Header.Set("Range", fmt.Sprintf("bytes=%d-", offset))
		request.Header.Set("If-Range", old.Validator)
	}
	client := *manager.engine.downloader.client
	client.Timeout = 0
	response, err := manager.engine.downloader.doMediaRequestWithClient(request, &client)
	if err != nil {
		if ctx.Err() != nil {
			return 0, false, ctx.Err()
		}
		if requestCtx.Err() != nil {
			manager.engine.downloader.resetClientConnections(&client)
			return 0, false, errors.New("下载连接 30 秒没有响应，请检查网络后继续")
		}
		var transport *url.Error
		if errors.As(err, &transport) {
			return 0, false, fmt.Errorf("下载连接失败：%w", transport.Err)
		}
		return 0, false, err
	}
	defer response.Body.Close()
	if offset > 0 && (response.StatusCode == http.StatusRequestedRangeNotSatisfiable || response.StatusCode == http.StatusPreconditionFailed) {
		return 0, true, nil
	}
	if response.StatusCode != http.StatusOK && response.StatusCode != http.StatusPartialContent {
		return 0, false, nativeDownloadError(response.StatusCode)
	}
	if response.StatusCode == http.StatusOK {
		offset = 0
	}
	if encoding := response.Header.Get("Content-Encoding"); encoding != "" && encoding != "identity" {
		return 0, false, errors.New("服务器返回了压缩媒体响应，无法安全续传")
	}
	contentType := strings.ToLower(response.Header.Get("Content-Type"))
	if !key && (strings.Contains(contentType, "text/html") || strings.Contains(contentType, "application/json")) {
		return 0, false, fmt.Errorf("下载地址返回的类型是 %s，不是视频，请刷新下载地址后重试", Truncate(contentType, 64))
	}
	total := response.ContentLength
	validator := nativeDownloadValidator(response.Header)
	if response.StatusCode == http.StatusPartialContent {
		start, end, full, valid := nativeDownloadRange(response.Header.Get("Content-Range"))
		if !valid || start != offset || (response.ContentLength >= 0 && response.ContentLength != end-start+1) {
			return 0, false, errors.New("服务器返回的续传范围不正确，已停止下载")
		}
		if offset > 0 && ((validator != "" && validator != old.Validator) || (old.Total > 0 && old.Total != full)) {
			return 0, true, nil
		}
		total = full
	}
	if key && (total > 64 || offset > 0) {
		return 0, false, errors.New("视频密钥格式无效")
	}
	metadata := nativeDownloadFileState{URL: stableDownloadIdentity(address), Validator: validator, Total: total}
	encoded, _ := json.Marshal(metadata)
	if err := nativeDownloadWrite(target+".json", encoded); err != nil {
		return 0, false, err
	}
	flags := os.O_CREATE | os.O_WRONLY
	if offset == 0 {
		flags |= os.O_TRUNC
	} else {
		flags |= os.O_APPEND
	}
	file, err := os.OpenFile(target+".part", flags, 0600)
	if err != nil {
		return 0, false, errors.New("无法写入下载文件，请检查存储空间")
	}
	received := offset
	buf := getStreamCopyBuffer()
	defer putStreamCopyBuffer(buf)
	buffer := buf[:]
	for {
		n, readErr := response.Body.Read(buffer)
		if n > 0 {
			if key && received+int64(n) > 64 {
				err = errors.New("视频密钥过大")
				break
			}
			written, writeErr := file.Write(buffer[:n])
			received += int64(written)
			if writeErr != nil || written != n {
				err = errors.New("写入下载文件失败，请检查剩余空间")
				break
			}
			inactivity.Reset(30 * time.Second)
			progress(received, total)
		}
		if readErr != nil {
			if readErr != io.EOF {
				if ctx.Err() == nil {
					manager.engine.downloader.resetClientConnections(&client)
				}
				err = errors.New("媒体文件未接收完整，点击继续下载")
			}
			break
		}
	}
	if err == nil {
		err = requestCtx.Err()
	}
	if err == nil && (received == 0 || (total >= 0 && received != total)) {
		err = errors.New("媒体文件未接收完整，点击继续下载")
	}
	if err == nil && key && received != 16 {
		err = errors.New("视频密钥长度无效")
	}
	if err == nil {
		err = file.Sync()
	}
	closeErr := file.Close()
	if err != nil {
		return received, false, err
	}
	if closeErr != nil {
		return received, false, closeErr
	}
	if err = os.Rename(target+".part", target); err != nil {
		return received, false, err
	}
	metadata.Complete, metadata.Total = true, received
	encoded, _ = json.Marshal(metadata)
	if err = nativeDownloadWrite(target+".json", encoded); err != nil {
		return received, false, err
	}
	return received, false, nil
}

func (manager *nativeDownloads) downloadPlaylist(ctx context.Context, address, referer string) (string, string, error) {
	return manager.engine.downloader.fetchMediaPlaylist(ctx, address, referer)
}
