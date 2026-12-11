package core

import (
	"context"
	"fmt"
	"net/url"
	"regexp"
	"strings"
)

// 网页嗅探解析（FongMi parse=1）：playerContent 返回播放网页而非
// 直链时，拉页面 HTML/JS 静态提取媒体直链，iframe 递归两层。
// 安卓 Python 站在 Dart 层另有 WebView 真加载嗅探兜底；
// JS/type4 站全平台走这里。

var (
	sniffURLPattern   = regexp.MustCompile(`https?://[^\s"'<>\\]+`)
	sniffFramePattern = regexp.MustCompile(`(?i)<(?:iframe|frame)\b[^>]*\bsrc\s*=\s*["']([^"']+)["']`)
	sniffMediaExt     = regexp.MustCompile(`(?i)\.(m3u8|mp4|mkv|flv|mov|webm|m4v|avi)$`)
	sniffNonMediaExt  = regexp.MustCompile(`(?i)\.(ts|jpg|jpeg|png|gif|webp|svg|ico|css|js|json|woff2?|ttf)$`)
)

// isSniffMediaURL 是否可直接播放的媒体直链。
func isSniffMediaURL(raw string) bool {
	parsed, err := url.Parse(strings.TrimSpace(raw))
	if err != nil || parsed.Host == "" ||
		(parsed.Scheme != "http" && parsed.Scheme != "https") {
		return false
	}
	if sniffNonMediaExt.MatchString(parsed.Path) {
		return false
	}
	if sniffMediaExt.MatchString(parsed.Path) {
		return true
	}
	lower := strings.ToLower(raw)
	return strings.Contains(lower, "video/tos/") ||
		strings.Contains(lower, "videoplayback") ||
		strings.Contains(lower, "mime=video") ||
		strings.Contains(lower, "mime_type=video")
}

// extractSniffMediaURL 从页面文本提取媒体直链，m3u8 优先。
func extractSniffMediaURL(html string) string {
	text := strings.NewReplacer(`\/`, "/", "&amp;", "&", `\u0026`, "&").
		Replace(html)
	fallback := ""
	for _, candidate := range sniffURLPattern.FindAllString(text, -1) {
		candidate = strings.TrimRight(candidate, `"'<>\`)
		if !isSniffMediaURL(candidate) {
			continue
		}
		if strings.Contains(strings.ToLower(candidate), ".m3u8") {
			return candidate
		}
		if fallback == "" {
			fallback = candidate
		}
	}
	return fallback
}

// extractSniffFrameURLs 页面里的 iframe/frame 地址（按页面地址补全）。
func extractSniffFrameURLs(html, pageURL string) []string {
	base, err := url.Parse(pageURL)
	if err != nil {
		return nil
	}
	var urls []string
	for _, match := range sniffFramePattern.FindAllStringSubmatch(
		strings.ReplaceAll(html, "&amp;", "&"), -1) {
		value := strings.TrimSpace(match[1])
		if value == "" || strings.HasPrefix(value, "javascript:") {
			continue
		}
		resolved, err := base.Parse(value)
		if err != nil || resolved.Host == "" ||
			(resolved.Scheme != "http" && resolved.Scheme != "https") {
			continue
		}
		urls = append(urls, resolved.String())
	}
	return urls
}

// sniffWebMedia 对 Parse 标记的媒体做网页嗅探，成功后换成直链并清标记。
func (d *Downloader) sniffWebMedia(ctx context.Context, media ProviderMedia) (ProviderMedia, error) {
	if !media.Parse || isSniffMediaURL(media.URL) {
		media.Parse = false
		return media, nil
	}
	pageURL := media.URL
	if media.Credentials != nil {
		ctx = providerMediaContext(ctx, media.Credentials)
		if media.Credentials.Cookie != "" {
			ctx = context.WithValue(ctx, providerTextCookieKey{}, media.Credentials.Cookie)
		}
		if media.Credentials.UserAgent != "" {
			ctx = context.WithValue(ctx, providerTextUserAgentKey{}, media.Credentials.UserAgent)
		}
	}
	referer := media.Referer
	if referer == "" && media.Credentials != nil {
		referer = media.Credentials.Referer
	}
	if referer == "" {
		referer = pageURL
	}
	type queued struct {
		address string
		depth   int
	}
	queue := []queued{{pageURL, 0}}
	seen := map[string]bool{}
	pages := 0
	for len(queue) > 0 && pages < 6 {
		item := queue[0]
		queue = queue[1:]
		if seen[item.address] {
			continue
		}
		seen[item.address] = true
		pages++
		html, err := d.fetchProviderRequest(ctx, item.address, referer, nil)
		if err != nil || html == "" {
			continue
		}
		if found := extractSniffMediaURL(html); found != "" {
			media.URL = found
			media.Parse = false
			if media.Referer == "" {
				media.Referer = pageURL
			}
			return media, nil
		}
		if item.depth < 2 {
			for _, frame := range extractSniffFrameURLs(html, item.address) {
				queue = append(queue, queued{frame, item.depth + 1})
			}
		}
	}
	return ProviderMedia{}, fmt.Errorf("网页嗅探未找到播放地址，请重试或换线路")
}
