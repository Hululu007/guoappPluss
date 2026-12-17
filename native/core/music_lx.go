package core

// 落雪音乐（LX Music）自定义音源兼容：脚本原文在 goja 里求值，
// 注入 lx_shim.js 提供 globalThis.lx（request/on/send/utils.crypto/buffer）。
// 与落雪本体分工一致：脚本只解析 musicUrl/lyric/pic，搜索与歌单在应用侧。
// 网络策略与 catvod 相同：任意公网域名、标准端口、禁内网（防 DNS 重绑定）。

import (
	"context"
	"crypto/aes"
	"crypto/cipher"
	"crypto/md5"
	"crypto/rand"
	"crypto/rsa"
	"crypto/sha256"
	"crypto/x509"
	_ "embed"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"encoding/pem"
	"errors"
	"fmt"
	"net/http"
	"net/url"
	"regexp"
	"strings"
	"sync"
	"time"

	"github.com/dop251/goja"
)

const (
	lxScriptBytes  = 2 << 20
	lxInstanceCap  = 8
	lxInitTimeout  = 20 * time.Second
	lxFetchLimit   = 8 << 20
	lxFetchTimeout = 30 * time.Second
)

//go:embed lx_shim.js
var lxShim string

type lxScriptInfo struct {
	Name        string `json:"name"`
	Description string `json:"description"`
	Version     string `json:"version"`
	Author      string `json:"author"`
	Homepage    string `json:"homepage"`
	RawScript   string `json:"rawScript,omitempty"`
}

var lxHeaderPattern = regexp.MustCompile(`(?m)^[ \t]*\*[ \t]*@(name|description|version|author|homepage)[ \t]+(.+?)[ \t]*$`)

// parseLxHeader 读取音源脚本头部注释里的元信息（落雪格式）。
func parseLxHeader(script string) lxScriptInfo {
	info := lxScriptInfo{Name: "未命名音源"}
	head := script
	if len(head) > 8192 {
		head = head[:8192]
	}
	for _, match := range lxHeaderPattern.FindAllStringSubmatch(head, -1) {
		switch match[1] {
		case "name":
			info.Name = match[2]
		case "description":
			info.Description = match[2]
		case "version":
			info.Version = match[2]
		case "author":
			info.Author = match[2]
		case "homepage":
			info.Homepage = match[2]
		}
	}
	return info
}

type lxInstance struct {
	id       string
	info     lxScriptInfo
	instance *jsInstance
	mu       sync.Mutex // 同一脚本串行调用，goja 单线程
	usedAt   time.Time
}

var lxInstances = struct {
	sync.Mutex
	byID map[string]*lxInstance
}{byID: map[string]*lxInstance{}}

func lxScriptID(script string) string {
	sum := sha256.Sum256([]byte(script))
	return hex.EncodeToString(sum[:16])
}

type lxInput struct {
	Script   string          `json:"script"`
	ScriptID string          `json:"scriptId"`
	Source   string          `json:"source"`
	Action   string          `json:"action"`
	Info     json.RawMessage `json:"info"`
}

// nativeLxInit 加载（或复用）音源脚本并等待其 send(inited)，
// 返回脚本元信息与声明的平台能力（sources）。
func (engine *nativeEngine) nativeLxInit(ctx context.Context, raw json.RawMessage) (any, error) {
	var input lxInput
	if err := json.Unmarshal(raw, &input); err != nil || strings.TrimSpace(input.Script) == "" {
		return nil, errors.New("请提供音源脚本内容")
	}
	if len(input.Script) > lxScriptBytes {
		return nil, errors.New("音源脚本过大")
	}
	inst, err := engine.lxLoad(input.Script)
	if err != nil {
		return nil, err
	}
	inst.mu.Lock()
	defer inst.mu.Unlock()
	initCtx, cancel := context.WithTimeout(ctx, lxInitTimeout)
	defer cancel()
	inst.instance.ctx = initCtx
	var outcome struct {
		Inited      json.RawMessage `json:"inited"`
		UpdateAlert json.RawMessage `json:"updateAlert"`
	}
	if err := pumpAsync(initCtx, inst.instance, "__lxInit", &outcome); err != nil {
		engine.lxEvict(inst.id)
		return nil, fmt.Errorf("音源初始化失败：%w", err)
	}
	var inited struct {
		// 社区脚本（长青/非常刀/fish 等）send(inited) 常只带 sources，
		// 不带 status；落雪本体也以 sources 为准。status 缺省视为成功，
		// 只有显式 false 才判初始化失败。
		Status  *bool                      `json:"status"`
		Sources map[string]json.RawMessage `json:"sources"`
	}
	_ = json.Unmarshal(outcome.Inited, &inited)
	if inited.Status != nil && !*inited.Status {
		engine.lxEvict(inst.id)
		return nil, errors.New("音源初始化失败（脚本报告 status=false）")
	}
	if len(inited.Sources) == 0 {
		engine.lxEvict(inst.id)
		return nil, errors.New("音源初始化未声明可用平台（inited.sources 为空）")
	}
	info := inst.info
	info.RawScript = ""
	return map[string]any{
		"id": inst.id, "info": info, "sources": inited.Sources,
		"updateAlert": outcome.UpdateAlert,
	}, nil
}

// nativeLxRequest 调用音源脚本的 request 处理器（musicUrl/lyric/pic）。
func (engine *nativeEngine) nativeLxRequest(ctx context.Context, raw json.RawMessage) (any, error) {
	var input lxInput
	if err := json.Unmarshal(raw, &input); err != nil {
		return nil, errors.New("音源请求无效")
	}
	switch input.Action {
	case "musicUrl", "lyric", "pic":
	default:
		return nil, errors.New("不支持的音源动作 " + input.Action)
	}
	inst := engine.lxLookup(input.ScriptID)
	if inst == nil {
		if strings.TrimSpace(input.Script) == "" {
			return nil, errors.New("音源未加载，请重新导入")
		}
		loaded, err := engine.lxLoad(input.Script)
		if err != nil {
			return nil, err
		}
		inst = loaded
		// 新实例先等 inited 再处理请求，避免脚本未就绪。
		if _, err := engine.nativeLxInit(ctx, raw); err != nil {
			return nil, err
		}
		inst = engine.lxLookup(inst.id)
		if inst == nil {
			return nil, errors.New("音源未加载，请重新导入")
		}
	}
	info := input.Info
	if len(info) == 0 {
		info = json.RawMessage(`{}`)
	}
	inst.mu.Lock()
	defer inst.mu.Unlock()
	reqCtx, cancel := context.WithTimeout(ctx, lxFetchTimeout+15*time.Second)
	defer cancel()
	inst.instance.ctx = reqCtx
	var result json.RawMessage
	if err := pumpAsync(reqCtx, inst.instance, "__lxRequest", &result,
		input.Source, input.Action, info); err != nil {
		if inst.instance.broken {
			engine.lxEvict(inst.id)
		}
		return nil, err
	}
	if len(result) == 0 {
		result = json.RawMessage(`null`)
	}
	return map[string]any{"result": result}, nil
}

func (engine *nativeEngine) lxLookup(id string) *lxInstance {
	if id == "" {
		return nil
	}
	lxInstances.Lock()
	defer lxInstances.Unlock()
	inst := lxInstances.byID[id]
	if inst != nil {
		inst.usedAt = time.Now()
	}
	return inst
}

func (engine *nativeEngine) lxEvict(id string) {
	lxInstances.Lock()
	delete(lxInstances.byID, id)
	lxInstances.Unlock()
}

// lxLoad 求值脚本并缓存实例；相同脚本（哈希一致）复用。
func (engine *nativeEngine) lxLoad(script string) (*lxInstance, error) {
	id := lxScriptID(script)
	if inst := engine.lxLookup(id); inst != nil {
		return inst, nil
	}
	info := parseLxHeader(script)
	vm := goja.New()
	vm.SetFieldNameMapper(goja.TagFieldNameMapper("json", true))
	instance := &jsInstance{vm: vm, ctx: context.Background(), catvod: newCatvodRuntime()}
	inst := &lxInstance{id: id, info: info, instance: instance, usedAt: time.Now()}
	host := engine.lxHostObject(inst, info, script)
	wrapped := "(function(host) {\n" + lxShim + "\n" + script +
		"\n;return globalThis.__lxExports;\n})"
	program, err := goja.Compile("lx/"+id, wrapped, true)
	if err != nil {
		return nil, fmt.Errorf("音源脚本语法错误：%w", err)
	}
	loadCtx, cancel := context.WithTimeout(context.Background(), lxInitTimeout)
	defer cancel()
	instance.ctx = loadCtx
	interrupted := make(chan struct{})
	stop := context.AfterFunc(loadCtx, safeCallback("lx-load-interrupt", func() {
		defer close(interrupted)
		vm.Interrupt(loadCtx.Err())
	}))
	wrapper, err := vm.RunProgram(program)
	var exports goja.Value
	if err == nil {
		if load, ok := goja.AssertFunction(wrapper); ok {
			exports, err = load(goja.Undefined(), host)
		} else {
			err = errors.New("音源脚本无法加载")
		}
	}
	if !stop() {
		<-interrupted
		vm.ClearInterrupt()
	}
	if err != nil {
		return nil, fmt.Errorf("音源脚本执行失败：%w", moduleError(loadCtx, err))
	}
	bind, err := vm.RunProgram(catvodAsyncInvoker)
	if err != nil {
		return nil, err
	}
	binder, _ := goja.AssertFunction(bind)
	bound, err := binder(goja.Undefined(), exports)
	if err != nil {
		return nil, err
	}
	instance.invokeAsync, _ = goja.AssertFunction(bound)
	lxInstances.Lock()
	if len(lxInstances.byID) >= lxInstanceCap {
		var oldest *lxInstance
		for _, candidate := range lxInstances.byID {
			if oldest == nil || candidate.usedAt.Before(oldest.usedAt) {
				oldest = candidate
			}
		}
		if oldest != nil {
			delete(lxInstances.byID, oldest.id)
		}
	}
	lxInstances.byID[id] = inst
	lxInstances.Unlock()
	return inst, nil
}

func (engine *nativeEngine) lxHostObject(inst *lxInstance, info lxScriptInfo, script string) *goja.Object {
	instance := inst.instance
	vm := instance.vm
	host := vm.NewObject()
	scriptInfo := info
	scriptInfo.RawScript = script
	members := map[string]any{
		"__lxScriptInfo": scriptInfo,
		"__lxLog": func(message string) {
			if engine.downloader != nil && engine.downloader.diagnostics != nil {
				_ = engine.downloader.diagnostics.write(diagnosticEvent{
					Time: time.Now(), Level: "info", Event: "lx-source",
					Source: inst.id, Message: Truncate(message, 1024),
				})
			}
		},
		"utf8Encode":   func(text string) goja.Value { return instance.bytesValue([]byte(text)) },
		"utf8Decode":   func(data goja.Value) string { return strings.ToValidUTF8(string(instance.bytesView(data)), "�") },
		"hexEncode":    func(data goja.Value) string { return hex.EncodeToString(instance.bytesView(data)) },
		"hexDecode": func(text string) (goja.Value, error) {
			data, err := hex.DecodeString(strings.TrimSpace(text))
			if err != nil {
				return nil, errors.New("十六进制内容无效")
			}
			return instance.bytesValue(data), nil
		},
		"base64Encode": func(data goja.Value) string {
			return base64.StdEncoding.EncodeToString(instance.bytesView(data))
		},
		"base64Decode": func(text string) (goja.Value, error) {
			text = strings.TrimSpace(text)
			data, err := base64.StdEncoding.Strict().DecodeString(text)
			if err != nil {
				data, err = base64.RawStdEncoding.Strict().DecodeString(text)
			}
			if err != nil {
				return nil, errors.New("Base64 内容无效")
			}
			return instance.bytesValue(data), nil
		},
		"parseUrl":   parseModuleURL,
		"resolveUrl": lxResolveURL,
		"__lxMd5": func(data goja.Value) string {
			sum := md5.Sum(instance.bytesView(data))
			return hex.EncodeToString(sum[:])
		},
		"__lxRandomBytes": func(size int) (goja.Value, error) {
			if size < 0 || size > 4096 {
				return nil, errors.New("随机字节数无效")
			}
			data := make([]byte, size)
			if _, err := rand.Read(data); err != nil {
				return nil, err
			}
			return instance.bytesValue(data), nil
		},
		"__lxAesEncrypt": func(data goja.Value, mode string, key, iv goja.Value) (goja.Value, error) {
			sealed, err := lxAesEncrypt(instance.bytesOf(data), mode,
				instance.bytesOf(key), instance.bytesOf(iv))
			if err != nil {
				return nil, err
			}
			return instance.bytesValue(sealed), nil
		},
		"__lxRsaEncrypt": func(data goja.Value, key string) (goja.Value, error) {
			sealed, err := lxRsaEncrypt(instance.bytesOf(data), key)
			if err != nil {
				return nil, err
			}
			return instance.bytesValue(sealed), nil
		},
		"__lxSetTimer": func(delayMS int64, interval bool, fire goja.Callable) int64 {
			runtime := instance.catvod
			if len(runtime.timers) >= catvodTimerLimit {
				panic(vm.NewTypeError("定时器数量超过上限"))
			}
			runtime.nextTimer++
			id := runtime.nextTimer
			timer := &catvodTimer{id: id, fire: fire,
				deadline: time.Now().Add(time.Duration(delayMS) * time.Millisecond)}
			if interval {
				timer.interval = time.Duration(delayMS) * time.Millisecond
			}
			runtime.timers[id] = timer
			return id
		},
		"__lxClearTimer": func(id int64) { delete(instance.catvod.timers, id) },
		"__lxFetch": func(request goja.Value, resolve goja.Callable) {
			engine.lxFetch(inst, request, resolve)
		},
	}
	for name, member := range members {
		_ = host.Set(name, member)
	}
	return host
}

func lxResolveURL(base, ref string) (string, error) {
	baseURL, err := url.Parse(base)
	if err != nil {
		return "", errors.New("地址无效")
	}
	refURL, err := url.Parse(ref)
	if err != nil {
		return "", errors.New("地址无效")
	}
	return baseURL.ResolveReference(refURL).String(), nil
}

// lxFetch 是 lx.request 的宿主实现：goroutine 发请求，完成回调回泵执行。
func (engine *nativeEngine) lxFetch(inst *lxInstance, request goja.Value, resolve goja.Callable) {
	instance := inst.instance
	runtime := instance.catvod
	ctx := instance.ctx
	object := request.ToObject(instance.vm)
	method := strings.ToUpper(object.Get("method").String())
	address := object.Get("url").String()
	timeoutMS := object.Get("timeoutMs").ToInteger()
	headers := map[string]string{}
	if raw := object.Get("headers"); raw != nil && !goja.IsUndefined(raw) && !goja.IsNull(raw) {
		_ = instance.decode(raw, &headers)
	}
	var body []byte
	if raw := object.Get("body"); raw != nil && !goja.IsUndefined(raw) && !goja.IsNull(raw) {
		body = instance.bytesOf(raw)
	}
	select {
	case runtime.semaphore <- struct{}{}:
	case <-ctx.Done():
		return
	}
	safeGo("lx-fetch", func() {
		defer func() { <-runtime.semaphore }()
		defer func() {
			if recovered := recover(); recovered != nil {
				select {
				case runtime.completions <- catvodCompletion{deliver: func() {
					_, _ = resolve(goja.Undefined(), instance.vm.ToValue(map[string]any{
						"error": fmt.Sprintf("音源请求异常：%v", recovered),
					}))
				}}:
				default:
				}
				panic(recovered)
			}
		}()
		payload := map[string]any{}
		var responseBody []byte
		if _, err := catvodAddress(address); err != nil {
			payload["error"] = err.Error()
		} else {
			timeout := time.Duration(timeoutMS) * time.Millisecond
			if timeout <= 0 || timeout > lxFetchTimeout {
				timeout = lxFetchTimeout
			}
			response, err := engine.downloader.Fetch(ctx, HTTPRequest{
				Label: "落雪音源", Method: method, URL: address, Header: headers,
				Body: body, Timeout: timeout, Limit: lxFetchLimit,
				FollowRedirects: true, AnyStatus: true, PublicNetworkOnly: true,
				ValidateRedirect: func(next *http.Request, _ []*http.Request) error {
					_, err := catvodAddress(next.URL.String())
					return err
				},
			})
			if err != nil {
				payload["error"] = err.Error()
			} else {
				responseBody = response.Body
				flat := map[string]string{}
				for name, values := range response.Header {
					flat[strings.ToLower(name)] = strings.Join(values, ", ")
				}
				payload["status"] = response.Status
				payload["statusMessage"] = http.StatusText(response.Status)
				payload["headers"] = flat
			}
		}
		runtime.completions <- catvodCompletion{deliver: func() {
			payload["body"] = instance.bytesValue(responseBody)
			_, _ = resolve(goja.Undefined(), instance.vm.ToValue(payload))
		}}
	})
}

// lxAesEncrypt 对齐落雪 utils.crypto.aesEncrypt：mode 如 aes-128-ecb/cbc，
// PKCS7 填充（Node crypto 默认）。
func lxAesEncrypt(data []byte, mode string, key, iv []byte) ([]byte, error) {
	parts := strings.Split(strings.ToLower(mode), "-")
	if len(parts) != 3 || parts[0] != "aes" {
		return nil, fmt.Errorf("不支持的加密模式 %s", mode)
	}
	block, err := aes.NewCipher(key)
	if err != nil {
		return nil, errors.New("AES 密钥长度无效")
	}
	padded := pkcs7Pad(data, aes.BlockSize)
	sealed := make([]byte, len(padded))
	switch parts[2] {
	case "ecb":
		for offset := 0; offset < len(padded); offset += aes.BlockSize {
			block.Encrypt(sealed[offset:], padded[offset:])
		}
	case "cbc":
		if len(iv) != aes.BlockSize {
			return nil, errors.New("AES 向量长度无效")
		}
		cipher.NewCBCEncrypter(block, iv).CryptBlocks(sealed, padded)
	default:
		return nil, fmt.Errorf("不支持的加密模式 %s", mode)
	}
	return sealed, nil
}

func pkcs7Pad(data []byte, blockSize int) []byte {
	padding := blockSize - len(data)%blockSize
	out := make([]byte, len(data)+padding)
	copy(out, data)
	for index := len(data); index < len(out); index++ {
		out[index] = byte(padding)
	}
	return out
}

// lxRsaEncrypt 对齐落雪 utils.crypto.rsaEncrypt：RSA PKCS#1 v1.5 公钥加密。
func lxRsaEncrypt(data []byte, keyPEM string) ([]byte, error) {
	block, _ := pem.Decode([]byte(keyPEM))
	if block == nil {
		return nil, errors.New("RSA 公钥无效")
	}
	var public *rsa.PublicKey
	if parsed, err := x509.ParsePKIXPublicKey(block.Bytes); err == nil {
		public, _ = parsed.(*rsa.PublicKey)
	} else if parsed, err := x509.ParsePKCS1PublicKey(block.Bytes); err == nil {
		public = parsed
	}
	if public == nil {
		return nil, errors.New("RSA 公钥无效")
	}
	return rsa.EncryptPKCS1v15(rand.Reader, public, data)
}
