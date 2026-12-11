package core

import (
	"context"
	"errors"
	"net/http"
	"net/url"
	"strings"
	"time"
)

type MediaCredentials struct {
	Cookie    string
	Origin    string
	Referer   string
	UserAgent string
	Expires   time.Time
	// Headers 播放自定义头（Authorization/自定义 token 等），由站源
	// playerContent/type4 play 的 header 全量透传，见 sanitizeMediaHeaders。
	Headers map[string]string

	OmitFetchMetadata bool
}

// sanitizeMediaHeaders 归一播放头：规范化键名、去空值，只剔除逐跳头与
// 会破坏播放请求语义的头（Host/Content-Length/Range 等由播放器与
// 代理自己管理）；Authorization、Cookie、自定义 token 等原样保留。
func sanitizeMediaHeaders(raw map[string]string) map[string]string {
	if len(raw) == 0 {
		return nil
	}
	drop := map[string]bool{
		"host": true, "content-length": true, "connection": true,
		"transfer-encoding": true, "te": true, "trailer": true,
		"upgrade": true, "proxy-authorization": true,
		"proxy-connection": true, "range": true, "if-range": true,
	}
	out := map[string]string{}
	for name, value := range raw {
		name = strings.TrimSpace(name)
		value = strings.TrimSpace(value)
		if name == "" || value == "" || drop[strings.ToLower(name)] {
			continue
		}
		if strings.ContainsAny(name, " \t\r\n:") ||
			strings.ContainsAny(value, "\r\n") {
			continue
		}
		out[http.CanonicalHeaderKey(name)] = value
	}
	if len(out) == 0 {
		return nil
	}
	return out
}

type MediaCredentialsKey struct{}

func providerMediaContext(ctx context.Context, credentials *MediaCredentials) context.Context {
	return context.WithValue(ctx, MediaCredentialsKey{}, credentials)
}

func ProviderMediaOrigin(address *url.URL) string {
	if address == nil {
		return ""
	}
	scheme := strings.ToLower(address.Scheme)
	host := strings.ToLower(address.Host)
	if scheme == "https" && address.Port() == "443" || scheme == "http" && address.Port() == "80" {
		host = strings.TrimSuffix(host, ":"+address.Port())
	}
	return scheme + "://" + host
}

func (credentials *MediaCredentials) apply(request *http.Request) error {
	for name, value := range credentials.Headers {
		request.Header.Set(name, value)
	}
	request.Header.Del("Cookie")
	if credentials.OmitFetchMetadata {
		request.Header.Del("Sec-Fetch-Mode")
		request.Header.Del("Sec-Fetch-Dest")
	}
	if credentials.UserAgent != "" {
		request.Header.Set("User-Agent", credentials.UserAgent)
	}
	if credentials.Referer != "" {
		request.Header.Set("Referer", credentials.Referer)
		// 站源显式给了 Origin 头就以它为准，不能被
		// Referer 推导值覆盖。
		if _, explicit := credentials.Headers["Origin"]; !explicit {
			if address, err := url.Parse(credentials.Referer); err == nil {
				request.Header.Set("Origin", ProviderMediaOrigin(address))
			}
		}
	}
	if ProviderMediaOrigin(request.URL) == credentials.Origin {
		if !credentials.Expires.IsZero() && !time.Now().Before(credentials.Expires) {
			return errors.New("播放凭证已过期，请重新解析播放")
		}
		request.Header.Set("Cookie", credentials.Cookie)
	}
	return nil
}

// isSensitiveMediaHeader 跨站重定向时要剥掉的播放头：凭据类与
// 名字带 token/auth/key/secret 的自定义头。
func isSensitiveMediaHeader(name string) bool {
	lower := strings.ToLower(name)
	switch lower {
	case "authorization", "cookie", "proxy-authorization":
		return true
	}
	return strings.Contains(lower, "token") ||
		strings.Contains(lower, "auth") ||
		strings.Contains(lower, "secret") ||
		strings.HasSuffix(lower, "-key") || lower == "x-api-key"
}

func (credentials *MediaCredentials) client(client *http.Client) *http.Client {
	scoped := *client
	scoped.Jar = nil
	previousRedirect := client.CheckRedirect
	scoped.CheckRedirect = func(request *http.Request, via []*http.Request) error {
		if len(via) >= 10 {
			return errors.New("媒体重定向过多")
		}
		if previousRedirect != nil {
			if err := previousRedirect(request, via); err != nil {
				return err
			}
		}
		if err := credentials.apply(request); err != nil {
			return err
		}
		// 跨站重定向不带敏感播放头（与目录请求同一口径）；同站保留。
		stripSensitiveCrossHostHeaders(request, via)
		for name := range credentials.Headers {
			if len(via) > 0 && via[0].URL != nil &&
				!strings.EqualFold(request.URL.Host, via[0].URL.Host) &&
				isSensitiveMediaHeader(name) {
				request.Header.Del(name)
			}
		}
		return nil
	}
	return &scoped
}
