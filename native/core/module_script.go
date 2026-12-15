package core

import (
	"context"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"maps"
	"net/http"
	"net/url"
	"reflect"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/dop251/goja"
)

const (
	moduleInstanceLimit = 4
	moduleCallTimeout   = 60 * time.Second
	moduleQuickTimeout  = 5 * time.Second
	moduleRedirectLimit = 512
)

var moduleInvoker = goja.MustCompile("module-invoker", `(function(exports) {
	return function(name, encoded) {
		var target = exports[name];
		if (typeof target !== "function") throw new Error("模块未导出函数 " + name);
		var result = target.apply(exports, JSON.parse(encoded));
		if (result instanceof Promise) throw new Error("模块函数 " + name + " 不能是异步函数");
		return JSON.stringify(result === undefined ? null : result);
	};
})`, true)

type jsProvider struct {
	module      *jsModule
	host        Host
	exclusive   chan struct{}
	slots       chan struct{}
	idle        chan *jsInstance
	cacheMu     sync.Mutex
	cache       map[string]moduleCacheEntry
	cacheLoaded bool
	// catvod 本地代理服务（懒启动，见 module_catvod_proxy.go）。
	proxyMu     sync.Mutex
	proxyServer *http.Server
	proxyPort   int
	// 局域网形态（proxyUrl local=false）：私网监听 + 随机令牌。
	proxyLanServer *http.Server
	proxyLanBase   string
	proxyToken     string
	// closed 热替换/卸载后置位：旧代理不再重启、旧实例 WS 全关。
	closed bool
	// 爬虫隔离：连续超时熔断 + 有界等待计数（guardMu 护）。
	guardMu        sync.Mutex
	circuitBreaker *spiderCircuitBreaker
	waiters        int
}

type jsInstance struct {
	vm          *goja.Runtime
	invoke      goja.Callable
	invokeAsync goja.Callable
	catvod      *catvodRuntime
	broken      bool
	ctx         context.Context
	exclusive   bool
}

type jsFetchRequest struct {
	Method          string            `json:"method"`
	URL             string            `json:"url"`
	Headers         map[string]string `json:"headers"`
	Body            goja.Value        `json:"body"`
	Binary          bool              `json:"binary"`
	TimeoutMS       int64             `json:"timeoutMs"`
	Limit           int64             `json:"limit"`
	FollowRedirects bool              `json:"followRedirects"`
	NoRedirect      bool              `json:"noRedirect"`
	AnyStatus       bool              `json:"anyStatus"`
	AcceptStatus    []int             `json:"acceptStatus"`
	Ticket          uint64            `json:"ticket"`
	Background      bool              `json:"background"`
	Direct          bool              `json:"direct"`
}

type jsFetchResponse struct {
	Status    int                 `json:"status"`
	Headers   map[string][]string `json:"headers"`
	Body      any                 `json:"body"`
	URL       string              `json:"url"`
	Blocked   bool                `json:"blocked"`
	Oversized bool                `json:"oversized"`
}

type jsDramaPage struct {
	Items   []Drama `json:"items"`
	HasMore bool    `json:"hasMore"`
	Warning string  `json:"warning"`
}

type jsDetail struct {
	Drama     Drama      `json:"drama"`
	Chapters  []Chapter  `json:"chapters"`
	PlayLines []PlayLine `json:"playLines"`
}

type jsTextRequest struct {
	URL       string   `json:"url"`
	Referer   string   `json:"referer"`
	UserAgent string   `json:"userAgent"`
	Cookie    string   `json:"cookie"`
	NoCache   bool     `json:"noCache"`
	Body      string   `json:"body"`
	Mirrors   []string `json:"mirrors"`
}

type jsTextResponse struct {
	Body string `json:"body"`
	URL  string `json:"url"`
}

type jsPlaylistRequest struct {
	URL         string         `json:"url"`
	Referer     string         `json:"referer"`
	Credentials *jsCredentials `json:"credentials"`
}

type jsPlaylist struct {
	Playlist   string `json:"playlist"`
	URL        string `json:"url"`
	DurationMS int64  `json:"durationMs"`
}

type jsURL struct {
	Scheme   string `json:"scheme"`
	Host     string `json:"host"`
	Hostname string `json:"hostname"`
	Port     string `json:"port"`
	Path     string `json:"path"`
	Query    string `json:"query"`
	Fragment string `json:"fragment"`
	UserInfo bool   `json:"userInfo"`
	Href     string `json:"href"`
}

type jsCredentials struct {
	Cookie    string `json:"cookie"`
	Origin    string `json:"origin"`
	Referer   string `json:"referer"`
	UserAgent string `json:"userAgent"`
	ExpiresMS int64  `json:"expiresMs"`
	// Headers 播放自定义头全量透传（Authorization/自定义 token 等），
	// catvod shim 把 playerContent 的 header 原样放这里，不再只留四项。
	Headers map[string]string `json:"headers"`

	OmitFetchMetadata bool `json:"omitFetchMetadata"`
}

// jsByteList 容忍 JS 侧字节的三种 JSON 形态：base64 文本
// （Go []byte 标准）、数字数组、Uint8Array 序列化出的
// {"0":n,...} 对象。任一形态解不出只丢密钥不整集失败。
type jsByteList []byte

func (list *jsByteList) UnmarshalJSON(raw []byte) error {
	trimmed := strings.TrimSpace(string(raw))
	if trimmed == "" || trimmed == "null" {
		*list = nil
		return nil
	}
	var encoded string
	if json.Unmarshal(raw, &encoded) == nil {
		decoded, err := base64.StdEncoding.DecodeString(encoded)
		if err != nil {
			decoded, err = base64.RawStdEncoding.DecodeString(encoded)
		}
		if err == nil {
			*list = decoded
		}
		return nil
	}
	var numbers []int
	if json.Unmarshal(raw, &numbers) == nil {
		bytes := make([]byte, len(numbers))
		for i, n := range numbers {
			bytes[i] = byte(n)
		}
		*list = bytes
		return nil
	}
	var object map[string]int
	if json.Unmarshal(raw, &object) == nil {
		bytes := make([]byte, len(object))
		for key, n := range object {
			index, err := strconv.Atoi(key)
			if err != nil || index < 0 || index >= len(bytes) {
				return nil
			}
			bytes[index] = byte(n)
		}
		*list = bytes
	}
	return nil
}

type jsMedia struct {
	Credentials *jsCredentials `json:"credentials"`
	URL         string         `json:"url"`
	Referer     string         `json:"referer"`
	Playlist    string         `json:"playlist"`
	HLSKey      jsByteList     `json:"hlsKey"`
	CENCKey     jsByteList     `json:"cencKey"`
	Quality     int            `json:"quality"`
	DurationMS  int64          `json:"durationMs"`
	Variants    []jsMedia      `json:"variants"`
	Parse       bool           `json:"parse"`
}

func (media jsMedia) providerMedia() ProviderMedia {
	converted := ProviderMedia{URL: media.URL, Referer: media.Referer, Playlist: media.Playlist, Quality: media.Quality,
		HLSKey: []byte(media.HLSKey), CENCKey: []byte(media.CENCKey), Duration: time.Duration(media.DurationMS) * time.Millisecond,
		Parse: media.Parse}
	if credentials := media.Credentials; credentials != nil {
		converted.Credentials = &MediaCredentials{Cookie: credentials.Cookie, Origin: credentials.Origin,
			Referer: credentials.Referer, UserAgent: credentials.UserAgent, OmitFetchMetadata: credentials.OmitFetchMetadata,
			Headers: sanitizeMediaHeaders(credentials.Headers)}
		// 只给了 headers 形态时回填专用字段，cookie 同源门控等
		// 既有逻辑才不会把头误删。
		headers := converted.Credentials.Headers
		if converted.Credentials.Cookie == "" {
			converted.Credentials.Cookie = headers["Cookie"]
		}
		if converted.Credentials.UserAgent == "" {
			converted.Credentials.UserAgent = headers["User-Agent"]
		}
		if converted.Credentials.Referer == "" {
			converted.Credentials.Referer = headers["Referer"]
		}
		// Origin 是 cookie 同源门控的媒体源，不能拿 Origin 头
		// （站点源）回填，否则 cookie 永远过不了门控被删。
		// 只给了 cookie 没给源时按播放地址补。
		if converted.Credentials.Origin == "" && converted.Credentials.Cookie != "" {
			if address, err := url.Parse(media.URL); err == nil && address.Host != "" {
				converted.Credentials.Origin = ProviderMediaOrigin(address)
			}
		}
		if credentials.ExpiresMS > 0 {
			converted.Credentials.Expires = time.UnixMilli(credentials.ExpiresMS)
		}
	}
	for _, variant := range media.Variants {
		converted.Variants = append(converted.Variants, variant.providerMedia())
	}
	return converted
}

func moduleMedia(media ProviderMedia) jsMedia {
	converted := jsMedia{URL: media.URL, Referer: media.Referer, Playlist: media.Playlist, Quality: media.Quality,
		HLSKey: media.HLSKey, CENCKey: media.CENCKey, DurationMS: media.Duration.Milliseconds(),
		Parse: media.Parse}
	if credentials := media.Credentials; credentials != nil {
		converted.Credentials = &jsCredentials{Cookie: credentials.Cookie, Origin: credentials.Origin,
			Referer: credentials.Referer, UserAgent: credentials.UserAgent, OmitFetchMetadata: credentials.OmitFetchMetadata,
			Headers: sanitizeMediaHeaders(credentials.Headers)}
		if !credentials.Expires.IsZero() {
			converted.Credentials.ExpiresMS = credentials.Expires.UnixMilli()
		}
	}
	for _, variant := range media.Variants {
		converted.Variants = append(converted.Variants, moduleMedia(variant))
	}
	return converted
}

func (module *jsModule) provider(host Host) Provider {
	p := &jsProvider{module: module, host: host, exclusive: make(chan struct{}, 1), cache: map[string]moduleCacheEntry{},
		slots: make(chan struct{}, moduleInstanceLimit), idle: make(chan *jsInstance, moduleInstanceLimit)}
	module.active.Store(p)
	return p
}

func (module *jsModule) validCategory(category string) bool {
	p := module.active.Load()
	if p == nil {
		return false
	}
	ctx, cancel := context.WithTimeout(context.Background(), moduleQuickTimeout)
	defer cancel()
	var valid bool
	return p.call(ctx, "validCategory", &valid, category) == nil && valid
}

func (p *jsProvider) Descriptor() SourceDescriptor { return p.module.descriptor() }

func (p *jsProvider) ProvidesCapability(capability reflect.Type) bool {
	// 线路是 detail 的通用透传，不需要模块声明能力。
	return capability == reflect.TypeFor[LineDetailer]() ||
		p.module.capabilities[capability]
}

func (p *jsProvider) Categories(ctx context.Context, force bool) ([]Category, error) {
	var raw json.RawMessage
	if err := p.call(ctx, "categories", &raw, force); err != nil {
		return nil, err
	}
	var categories []Category
	if json.Unmarshal(raw, &categories) == nil {
		return categories, nil
	}
	var partial struct {
		Items      []Category `json:"items"`
		Incomplete bool       `json:"incomplete"`
	}
	if err := json.Unmarshal(raw, &partial); err != nil {
		return nil, err
	}
	if partial.Incomplete {
		return partial.Items, ErrCategoriesIncomplete
	}
	return partial.Items, nil
}

func (p *jsProvider) CatalogPage(ctx context.Context, page int, category string) ([]Drama, bool, error) {
	var result jsDramaPage
	if err := p.call(ctx, "catalogPage", &result, page, category); err != nil {
		return nil, false, err
	}
	if result.Warning != "" {
		return result.Items, result.HasMore, errors.New(result.Warning)
	}
	return result.Items, result.HasMore, nil
}

func (p *jsProvider) Search(ctx context.Context, page int, query string) ([]Drama, bool, error) {
	items, more, _, err := p.SearchWithWarning(ctx, page, query)
	return items, more, err
}

func (p *jsProvider) SearchWithWarning(ctx context.Context, page int, query string) ([]Drama, bool, string, error) {
	var result jsDramaPage
	err := p.call(ctx, "search", &result, page, query)
	return result.Items, result.HasMore, result.Warning, err
}

func (p *jsProvider) Detail(ctx context.Context, sourceID string) (Drama, []Chapter, error) {
	drama, lines, err := p.DetailLines(ctx, sourceID)
	if err != nil || len(lines) == 0 {
		return drama, nil, err
	}
	return drama, lines[0].Chapters, nil
}

// DetailLines 返回全部播放线路；模块只给 chapters 时合成单线路。
func (p *jsProvider) DetailLines(ctx context.Context, sourceID string) (Drama, []PlayLine, error) {
	var result jsDetail
	if err := p.call(ctx, "detail", &result, sourceID); err != nil {
		return result.Drama, nil, err
	}
	lines := NormalizePlayLines(result.PlayLines)
	if len(lines) == 0 && len(result.Chapters) > 0 {
		lines = []PlayLine{{ID: "default", Chapters: result.Chapters}}
	}
	return result.Drama, lines, nil
}

// NormalizePlayLines 清洗线路：丢空线路、补 id/名称、去重。
func NormalizePlayLines(lines []PlayLine) []PlayLine {
	seen := map[string]bool{}
	out := make([]PlayLine, 0, len(lines))
	for _, line := range lines {
		if len(line.Chapters) == 0 {
			continue
		}
		if line.ID == "" {
			line.ID = line.Name
		}
		if line.ID == "" {
			line.ID = "line"
		}
		base := line.ID
		for i := 2; seen[line.ID]; i++ {
			line.ID = base + "-" + strconv.Itoa(i)
		}
		seen[line.ID] = true
		if line.Name == "" {
			line.Name = line.ID
		}
		out = append(out, line)
	}
	return out
}

func (p *jsProvider) Account(ctx context.Context, command string, payload json.RawMessage) (any, error) {
	var result any
	return result, p.call(ctx, "account", &result, command, payload)
}

func (p *jsProvider) ResolveMedia(ctx context.Context, task Task) (ProviderMedia, error) {
	var media jsMedia
	if err := p.call(ctx, "resolveMedia", &media, task); err != nil {
		return ProviderMedia{}, err
	}
	return media.providerMedia(), nil
}

func (p *jsProvider) call(ctx context.Context, function string, result any, arguments ...any) (err error) {
	// 熔断按模块（站点）计；proxy 分片流量不参与：已解析出
	// 的播放不能被目录面熔断连坐，proxy 超时也不熔断目录。
	breaker := p.breaker()
	guarded := function != "proxy"
	if guarded && !breaker.tryAcquire() {
		return errSpiderCircuitOpen
	}
	started := time.Now()
	parent := ctx
	defer func() {
		if !guarded {
			return
		}
		switch {
		case err == nil:
			breaker.recordSuccess()
		case errors.Is(err, errSpiderBusy):
			breaker.release()
		case errors.Is(err, context.DeadlineExceeded) &&
			parent.Err() == nil &&
			time.Since(started) >= moduleCallTimeout-2*time.Second:
			// 真等满单次上限才记超时账；调用方短 deadline
			// （能力探测 5 秒等）不连坐熔断。
			breaker.recordTimeout()
		default:
			breaker.recordFailure()
		}
	}()
	ctx, cancel := context.WithTimeout(withProxySource(ctx, p.module.manifest.ID), moduleCallTimeout)
	defer cancel()
	var encoded []byte
	encoded, err = json.Marshal(arguments)
	if err != nil {
		return err
	}
	var instance *jsInstance
	instance, err = p.acquire(ctx)
	if err != nil {
		return err
	}
	defer func() {
		p.proxyMu.Lock()
		closed := p.closed
		p.proxyMu.Unlock()
		if instance.broken || closed {
			if closed {
				instance.closeCatvodSockets()
			}
			<-p.slots
			return
		}
		p.idle <- instance
	}()
	instance.ctx = ctx
	if p.module.isCatvod() {
		return p.callAsync(ctx, instance, function, result, arguments...)
	}
	interrupted := make(chan struct{})
	stop := context.AfterFunc(ctx, safeCallback("js-interrupt", func() {
		defer close(interrupted)
		instance.vm.Interrupt(ctx.Err())
	}))
	var value goja.Value
	value, err = instance.invoke(goja.Undefined(), instance.vm.ToValue(function), instance.vm.ToValue(string(encoded)))
	if !stop() {
		<-interrupted
		instance.vm.ClearInterrupt()
	}
	if err != nil {
		if ctx.Err() != nil {
			// 中断发生在执行中途，实例状态不可信，废弃不回池
			// （此前回池复用，下一调用可能踩半成品状态）。
			instance.broken = true
		}
		return moduleError(ctx, err)
	}
	return json.Unmarshal([]byte(value.String()), result)
}

func moduleError(ctx context.Context, err error) error {
	var interrupted *goja.InterruptedError
	if errors.As(err, &interrupted) && ctx.Err() != nil {
		return ctx.Err()
	}
	var exception *goja.Exception
	if !errors.As(err, &exception) {
		return err
	}
	if cause := exception.Unwrap(); cause != nil {
		return cause
	}
	if thrown, ok := exception.Value().(*goja.Object); ok {
		if message := thrown.Get("message"); message != nil && !goja.IsUndefined(message) {
			if login := thrown.Get("loginRequired"); login != nil && login.ToBoolean() {
				return SourceLoginError(message.String())
			}
			if unavailable := thrown.Get("sourceUnavailable"); unavailable != nil && unavailable.ToBoolean() {
				return SourceUnavailableError(message.String())
			}
			return errors.New(message.String())
		}
	}
	return errors.New(exception.Value().String())
}

func (p *jsProvider) acquire(ctx context.Context) (*jsInstance, error) {
	p.proxyMu.Lock()
	closed := p.closed
	p.proxyMu.Unlock()
	if closed {
		return nil, errors.New("模块已更新，请重试")
	}
	select {
	case instance := <-p.idle:
		return instance, nil
	default:
	}
	// 等待队列有界：坏站占满实例时后续调用快速失败，
	// 不无限排队等满 60 秒。
	if !p.enterWaiter() {
		return nil, errSpiderBusy
	}
	defer p.leaveWaiter()
	select {
	case instance := <-p.idle:
		return instance, nil
	case p.slots <- struct{}{}:
		instance, err := p.newInstance()
		if err != nil {
			<-p.slots
		}
		return instance, err
	case <-ctx.Done():
		return nil, ctx.Err()
	}
}

func (p *jsProvider) newInstance() (*jsInstance, error) {
	program, err := p.module.compiledProgram()
	if err != nil {
		return nil, err
	}
	vm := goja.New()
	vm.SetFieldNameMapper(goja.TagFieldNameMapper("json", true))
	instance := &jsInstance{vm: vm, ctx: context.Background()}
	module, exports := vm.NewObject(), vm.NewObject()
	if err := module.Set("exports", exports); err != nil {
		return nil, err
	}
	// 顶层代码执行加中断超时（参照 music_lx lxLoad）：模块
	// 顶层 while(true) 此前无任何中断，acquire 永久卡死、
	// 槽位泄漏。host fetch 用 instance.ctx，一并限时。
	loadCtx, cancel := context.WithTimeout(
		withProxySource(context.Background(), p.module.manifest.ID),
		moduleCallTimeout)
	defer cancel()
	instance.ctx = loadCtx
	interrupted := make(chan struct{})
	stop := context.AfterFunc(loadCtx, safeCallback("js-load-interrupt", func() {
		defer close(interrupted)
		vm.Interrupt(loadCtx.Err())
	}))
	wrapper, err := vm.RunProgram(program)
	if err == nil {
		load, _ := goja.AssertFunction(wrapper)
		if load == nil {
			err = errors.New("模块无法加载")
		} else {
			_, err = load(goja.Undefined(), module, exports, p.hostObject(instance))
		}
	}
	if !stop() {
		<-interrupted
		vm.ClearInterrupt()
	}
	if err != nil {
		return nil, moduleError(loadCtx, err)
	}
	instance.ctx = context.Background()
	invoker, err := vm.RunProgram(moduleInvoker)
	if err != nil {
		return nil, err
	}
	bind, _ := goja.AssertFunction(invoker)
	bound, err := bind(goja.Undefined(), module.Get("exports"))
	if err != nil {
		return nil, moduleError(instance.ctx, err)
	}
	instance.invoke, _ = goja.AssertFunction(bound)
	if p.module.isCatvod() {
		asyncInvoker, err := vm.RunProgram(catvodAsyncInvoker)
		if err != nil {
			return nil, err
		}
		bindAsync, _ := goja.AssertFunction(asyncInvoker)
		boundAsync, err := bindAsync(goja.Undefined(), module.Get("exports"))
		if err != nil {
			return nil, moduleError(instance.ctx, err)
		}
		instance.invokeAsync, _ = goja.AssertFunction(boundAsync)
		ctx, cancel := context.WithTimeout(
			withProxySource(context.Background(), p.module.manifest.ID),
			moduleCallTimeout)
		defer cancel()
		instance.ctx = ctx
		var ignored any
		if err := p.callAsync(ctx, instance, "__init", &ignored); err != nil {
			return nil, err
		}
	}
	return instance, nil
}

func (p *jsProvider) hostObject(instance *jsInstance) *goja.Object {
	id := p.module.manifest.ID
	host := instance.vm.NewObject()
	members := map[string]any{
		"source":    id,
		"dramaId":   func(sourceID string) string { return ProviderDramaID(id, sourceID) },
		"chapterId": func(sourceID, key string) string { return ProviderChapterID(id, sourceID, key) },
		"fetch": func(request jsFetchRequest) jsFetchResponse {
			var body []byte
			if request.Body != nil && !goja.IsUndefined(request.Body) && !goja.IsNull(request.Body) {
				body = instance.bytesOf(request.Body)
			}
			response, err := p.fetch(instance.ctx, request, body)
			result := jsFetchResponse{Status: response.Status, URL: response.URL, Blocked: response.Blocked, Oversized: response.Oversized}
			if !request.Binary || err != nil {
				result.Body = string(response.Body)
			}
			if err != nil {
				instance.failResponse(err, result)
			}
			result.Headers = response.Header
			if request.Binary {
				result.Body = instance.bytesValue(response.Body)
			}
			return result
		},
		"fetchText": func(request jsTextRequest) jsTextResponse {
			response, err := p.fetchText(instance.ctx, request)
			if err != nil {
				instance.fail(err, false)
			}
			return response
		},
		"parseUrl":      parseModuleURL,
		"preferredSite": func() string { return p.host.PreferredSite(id) },
		"resolveRedirects": func(urls goja.Value) goja.Value {
			var list []string
			if err := instance.decode(urls, &list); err != nil {
				instance.fail(err, false)
			}
			if len(list) > moduleRedirectLimit {
				instance.fail(fmt.Errorf("重定向解析数量超过上限 %d", moduleRedirectLimit), false)
			}
			publicOnlyFlags := make([]bool, len(list))
			for index, raw := range list {
				publicOnly, err := p.allowedAddress(raw)
				if err != nil {
					instance.fail(err, false)
				}
				publicOnlyFlags[index] = publicOnly
			}
			resolved := make([]string, len(list))
			copy(resolved, list)
			if len(list) == 0 {
				return instance.vm.ToValue(resolved)
			}
			var wait sync.WaitGroup
			limit := make(chan struct{}, 8)
			for index := range list {
				select {
				case limit <- struct{}{}:
				case <-instance.ctx.Done():
					wait.Wait()
					instance.fail(instance.ctx.Err(), false)
				}
				wait.Add(1)
				safeGo("js-resolve-redirect", func() {
					defer wait.Done()
					defer func() { <-limit }()
					reqCtx := instance.ctx
					if publicOnlyFlags[index] {
						reqCtx = withPublicNetworkOnly(reqCtx)
					}
					if final, err := p.host.ResolveRedirect(reqCtx, list[index]); err == nil && final != "" {
						resolved[index] = final
						if p.isDiscoverySource(list[index]) {
							p.recordDiscoveredURL(list[index], final)
						}
					}
				})
			}
			wait.Wait()
			return instance.vm.ToValue(resolved)
		},
		"fetchPlaylist": func(request jsPlaylistRequest) (jsPlaylist, error) {
			return p.fetchPlaylist(instance.ctx, request)
		},
		"exclusive": func(call goja.FunctionCall) goja.Value {
			critical, ok := goja.AssertFunction(call.Argument(0))
			if !ok {
				panic(instance.vm.NewTypeError("exclusive 需要一个函数"))
			}
			if instance.exclusive {
				panic(instance.vm.NewTypeError("exclusive 不可重入"))
			}
			select {
			case p.exclusive <- struct{}{}:
			case <-instance.ctx.Done():
				panic(instance.vm.NewGoError(instance.ctx.Err()))
			}
			instance.exclusive = true
			defer func() {
				instance.exclusive = false
				<-p.exclusive
			}()
			value, err := critical(goja.Undefined())
			if err != nil {
				panic(err)
			}
			return value
		},
		"prepareWebMedia": func(media jsMedia, sourceName string) (jsMedia, error) {
			prepared, err := p.host.PrepareWebMedia(instance.ctx, media.providerMedia(), sourceName)
			return moduleMedia(prepared), err
		},
		"loadState": func(name string) (string, error) {
			data, err := p.host.LoadState(moduleStatePrefix + id + "-" + name)
			return string(data), err
		},
		"saveState": func(name, value string) error {
			return p.host.SaveState(moduleStatePrefix+id+"-"+name, []byte(value))
		},
		"log": func(message string) {
			if downloader, ok := p.host.(*Downloader); ok {
				downloader.recordDiagnostic(diagnosticEvent{Time: time.Now(), Level: "info", Event: "module", Source: id, Message: message})
			}
		},
	}
	maps.Copy(members, p.hostUtilities(instance))
	if p.module.isCatvod() {
		maps.Copy(members, p.catvodHostMembers(instance))
	}
	if p.module.manifest.API >= 2 {
		members["setDynamicHosts"] = func(value goja.Value) goja.Value {
			var hosts []string
			if err := instance.decode(value, &hosts); err != nil {
				instance.fail(err, false)
			}
			updated, err := p.setDynamicHosts(hosts)
			if err != nil {
				instance.fail(err, false)
			}
			if updated == nil {
				updated = []string{}
			}
			return instance.vm.ToValue(updated)
		}
		members["dynamicHosts"] = func() goja.Value {
			hosts := p.module.dynamicHostsSnapshot()
			if hosts == nil {
				hosts = []string{}
			}
			return instance.vm.ToValue(hosts)
		}
		members["discoveredHosts"] = func() goja.Value {
			hosts := p.module.discoveredHostsSnapshot()
			if hosts == nil {
				hosts = []string{}
			}
			return instance.vm.ToValue(hosts)
		}
	}
	for name, member := range members {
		_ = host.Set(name, member)
	}
	return host
}

func (instance *jsInstance) fail(err error, oversized bool) {
	instance.failResponse(err, jsFetchResponse{Oversized: oversized})
}

func (instance *jsInstance) failResponse(err error, response jsFetchResponse) {
	failure := instance.vm.NewGoError(err)
	var backoff *RequestBackoff
	_ = failure.Set("backoff", errors.As(err, &backoff))
	_ = failure.Set("oversized", response.Oversized)
	_ = failure.Set("status", response.Status)
	_ = failure.Set("body", response.Body)
	_ = failure.Set("blocked", response.Blocked)
	panic(failure)
}

func moduleBody(body string) []byte {
	if body == "" {
		return nil
	}
	return []byte(body)
}

func parseModuleURL(raw string) (jsURL, error) {
	address, err := url.Parse(raw)
	if err != nil {
		return jsURL{}, errors.New("地址无效")
	}
	return jsURL{Scheme: address.Scheme, Host: address.Host, Hostname: address.Hostname(), Port: address.Port(),
		Path: address.Path, Query: address.RawQuery, Fragment: address.Fragment, UserInfo: address.User != nil, Href: address.String()}, nil
}

// allowedAddress 校验模块请求地址；返回的 bool 表示该请求
// 须走 PublicNetworkOnly 公网守卫（静态/动态/catvod 一律 true）。
func (p *jsProvider) allowedAddress(raw string) (bool, error) {
	if p.module.isCatvod() {
		declared := ""
		if p.module.manifest.Catvod != nil {
			declared = p.module.manifest.Catvod.APIURL
		}
		return catvodAddressFor(raw, declared)
	}
	address, err := url.Parse(raw)
	if err != nil || address.Scheme != "https" && address.Scheme != "http" || address.Hostname() == "" {
		return false, errors.New("请求地址无效")
	}
	if allowed, _ := p.module.allowsURL(address); allowed {
		// 静态声明 host 与动态 host 同样走公网守卫：声明域名
		// 解析到内网（DNS 重绑定/局域网劫持）时拨号层拒绝。
		return true, nil
	}
	if p.module.allowsDynamicHost(address.Hostname()) {
		if address.User != nil {
			return false, errors.New("动态域名请求不能包含认证信息")
		}
		if p.module.manifest.DynamicHosts.httpsOnly() && !strings.EqualFold(address.Scheme, "https") {
			return false, fmt.Errorf("动态域名 %s 仅允许 HTTPS 访问", address.Hostname())
		}
		if !isStandardPort(strings.ToLower(address.Scheme), address.Port()) {
			return false, fmt.Errorf("动态域名 %s 不支持非标准端口", address.Hostname())
		}
	}
	return false, fmt.Errorf("模块清单未声明访问 %s", address.Hostname())
}

func (p *jsProvider) isDiscoverySource(rawURL string) bool {
	cfg := p.module.manifest.DynamicHosts
	return cfg != nil && cfg.Mode == dynamicHostModeDiscovered && sourceMatchesURL(cfg.Sources, rawURL)
}

func (p *jsProvider) recordDiscoveredURL(baseURL, rawRef string) {
	cfg := p.module.manifest.DynamicHosts
	if cfg == nil || cfg.Mode != dynamicHostModeDiscovered {
		return
	}
	if host := extractDiscoveredHostFromURL(baseURL, rawRef, cfg.httpsOnly()); host != "" {
		p.module.recordDiscoveredHosts(host)
	}
}

func (p *jsProvider) recordDiscoveredResponse(requestURL string, response HTTPResponse, binary bool) {
	cfg := p.module.manifest.DynamicHosts
	if cfg == nil || cfg.Mode != dynamicHostModeDiscovered {
		return
	}
	base := response.URL
	if base == "" {
		base = requestURL
	}
	headers := http.Header(response.Header)
	for _, location := range headers.Values("Location") {
		p.recordDiscoveredURL(base, location)
	}
	p.recordDiscoveredURL("", response.URL)
	if !binary && len(response.Body) > 0 {
		p.module.recordDiscoveredHosts(extractDiscoveredHosts(response.Body, headers.Get("Content-Type"), cfg.httpsOnly())...)
	}
}

func (p *jsProvider) setDynamicHosts(rawHosts []string) ([]string, error) {
	var persist func([]string) error
	downloader, hasDownloader := p.host.(*Downloader)
	if hasDownloader {
		persist = func(hosts []string) error {
			return downloader.saveModuleDynamicHosts(p.module, hosts)
		}
	}
	updated, err := p.module.setDynamicHosts(rawHosts, persist)
	if err != nil {
		return nil, err
	}
	if hasDownloader {
		if preferred := downloader.PreferredSite(p.module.manifest.ID); preferred != "" {
			if _, allowedErr := p.allowedAddress(preferred); allowedErr != nil {
				downloader.RememberSite(p.module.manifest.ID, "")
			}
		}
	}
	return updated, nil
}

func (p *jsProvider) redirectValidator() func(*http.Request, []*http.Request) error {
	return func(next *http.Request, via []*http.Request) error {
		if next == nil || next.URL == nil {
			return errors.New("重定向目标地址无效")
		}
		startURL := ""
		if len(via) > 0 && via[0].URL != nil {
			startURL = via[0].URL.String()
		}
		if p.isDiscoverySource(startURL) {
			if len(via) >= dynamicRedirectHopLimit {
				return errors.New("导航源重定向次数过多")
			}
			cfg := p.module.manifest.DynamicHosts
			if allowed, _ := p.module.allowsURL(next.URL); allowed {
				p.recordDiscoveredURL("", next.URL.String())
				*next = *next.WithContext(withPublicNetworkOnly(next.Context()))
				return nil
			}
			host := extractDiscoveredHostFromURL("", next.URL.String(), cfg.httpsOnly())
			if host == "" {
				return fmt.Errorf("导航源重定向目标不允许：%s", next.URL.Hostname())
			}
			p.module.recordDiscoveredHosts(host)
			*next = *next.WithContext(withPublicNetworkOnly(next.Context()))
			return nil
		}
		publicOnly, err := p.allowedAddress(next.URL.String())
		if err != nil {
			return err
		}
		if publicOnly {
			*next = *next.WithContext(withPublicNetworkOnly(next.Context()))
		}
		return nil
	}
}

func (p *jsProvider) fetchPlaylist(ctx context.Context, request jsPlaylistRequest) (jsPlaylist, error) {
	// 播放列表原文回传 JS，与 fetch 同级校验：媒体 CDN 域名
	// 不在清单白名单内，放宽为公网+标准端口+无认证信息，
	// 但内网/回环/本地后缀一律拒绝，堵 SSRF。
	if _, err := catvodAddressFor(request.URL, ""); err != nil {
		return jsPlaylist{}, err
	}
	ctx = withPublicNetworkOnly(withRedirectValidator(ctx, func(next *http.Request, via []*http.Request) error {
		if next == nil || next.URL == nil {
			return errors.New("重定向目标地址无效")
		}
		_, err := catvodAddressFor(next.URL.String(), "")
		return err
	}))
	media := jsMedia{Credentials: request.Credentials}.providerMedia()
	playlist, address, err := p.host.FetchPlaylist(ctx, request.URL, request.Referer, media.Credentials)
	return jsPlaylist{Playlist: playlist, URL: address, DurationMS: M3u8Duration(playlist).Milliseconds()}, err
}

func (p *jsProvider) fetchText(ctx context.Context, request jsTextRequest) (jsTextResponse, error) {
	publicOnly, err := p.allowedAddress(request.URL)
	if err != nil {
		return jsTextResponse{}, err
	}
	discoverySource := p.isDiscoverySource(request.URL)
	usePublicOnly := publicOnly
	var mirrors []string
	for _, mirror := range request.Mirrors {
		mirrorDynamic, mirrorErr := p.allowedAddress(mirror)
		if mirrorErr != nil {
			continue
		}
		if discoverySource && !p.isDiscoverySource(mirror) {
			continue
		}
		if mirrorDynamic {
			usePublicOnly = true
		}
		mirrors = append(mirrors, mirror)
	}
	reqCtx := withRedirectValidator(ctx, p.redirectValidator())
	if usePublicOnly {
		reqCtx = withPublicNetworkOnly(reqCtx)
	}
	response, err := p.host.FetchText(reqCtx, TextRequest{URL: request.URL, Referer: request.Referer, UserAgent: request.UserAgent,
		Cookie: request.Cookie, NoCache: request.NoCache, Body: moduleBody(request.Body), Mirrors: mirrors})
	if err == nil && discoverySource {
		p.recordDiscoveredURL("", response.URL)
		if response.Body != "" {
			p.module.recordDiscoveredHosts(extractDiscoveredHosts([]byte(response.Body), "", p.module.manifest.DynamicHosts.httpsOnly())...)
		}
	}
	return jsTextResponse{Body: response.Body, URL: response.URL}, err
}

func (p *jsProvider) fetch(ctx context.Context, request jsFetchRequest, body []byte) (HTTPResponse, error) {
	publicOnly, err := p.allowedAddress(request.URL)
	if err != nil {
		if releaser, ok := p.host.(interface{ ReleaseReservation(uint64) }); ok && request.Ticket != 0 {
			releaser.ReleaseReservation(request.Ticket)
		}
		return HTTPResponse{}, err
	}
	if request.Background {
		ctx = context.WithValue(ctx, BackgroundCatalogKey{}, true)
	}
	// redirect:false（noRedirect）对所有模块生效：catvod 清单写死 API 1，
	// 若按 API>=2 门控，JS 爬虫取 302 Location 提直链永远拿不到。
	// 不跟随重定向本身不放宽任何地址校验，Location 交爬虫自行处理。
	noRedirect := request.NoRedirect
	discoverySource := p.isDiscoverySource(request.URL)
	// host.fetch 的 limit 钳制到 20MB，模块不能声明无限大
	// 把响应全量读进内存（宿主 Fetch 层还会再钳制一遍）。
	limit := request.Limit
	if limit > ProviderMaxBodyBytes {
		limit = ProviderMaxBodyBytes
	}
	response, err := p.host.Fetch(ctx, HTTPRequest{
		Label: p.module.manifest.Name, Method: request.Method, URL: request.URL, Header: request.Headers,
		Body: body, Timeout: time.Duration(request.TimeoutMS) * time.Millisecond, Limit: limit,
		FollowRedirects: request.FollowRedirects, NoRedirect: noRedirect, AnyStatus: request.AnyStatus,
		AcceptJSONStatus: request.AcceptStatus, Ticket: request.Ticket, Direct: request.Direct,
		PublicNetworkOnly: publicOnly, ValidateRedirect: p.redirectValidator(),
	})
	if discoverySource {
		p.recordDiscoveredResponse(request.URL, response, request.Binary)
	}
	return response, err
}
