package core

// JS 爬虫 WebSocket 宿主（net.ws 单次交换 / net.connect 持续连接，
// 与 Python base/spider.py、安卓 Rhino 同口径，参考 FongMi net 合约）：
// ws 成功 code=101、收到首个完整消息后关闭；connect 立即返回 socket，
// listener(socket, event) 收 open/message/close/error/retry 事件，
// message.content 文本为 string、二进制为 Uint8Array（shim 侧转换）。
// reconnect:true 时断线退避重连，retry 时停心跳、旧连接残包丢弃；
// 每次 open 重新发 initial 并由爬虫在 open 事件里重新订阅。
// 事件经 catvodRuntime.completions 回到 Promise 泵线程投递，
// goja 只被单线程触碰；无入口调用在跑时事件排队，下次调用泵出。

import (
	"context"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"net"
	"net/http"
	"net/url"
	"strings"
	"sync"
	"time"

	fhttp "github.com/bogdanfinn/fhttp"
	"github.com/bogdanfinn/websocket"
	"github.com/dop251/goja"
)

type catvodWSInitial struct {
	Text   string `json:"text"`
	Base64 string `json:"base64"`
}

type catvodWSOptions struct {
	Headers              map[string]string `json:"headers"`
	TimeoutMS            int64             `json:"timeoutMs"`
	HeartbeatMS          int64             `json:"heartbeatMs"`
	HeartbeatMessage     string            `json:"heartbeatMessage"`
	Reconnect            bool              `json:"reconnect"`
	ReconnectDelayMS     int64             `json:"reconnectDelayMs"`
	ReconnectMaxDelayMS  int64             `json:"reconnectMaxDelayMs"`
	ReconnectMaxAttempts int               `json:"reconnectMaxAttempts"`
	Protocols            []string          `json:"protocols"`
	Initial              []catvodWSInitial `json:"initial"`
}

type catvodWSSocket struct {
	id       int64
	url      string
	options  catvodWSOptions
	onEvent  goja.Callable
	instance *jsInstance
	provider *jsProvider

	mu     sync.Mutex
	conn   *websocket.Conn
	closed bool
	// writeMu 串行化 WriteMessage：send（JS 线程）与心跳
	// goroutine 并发写同一连接会帧交错/竞态。
	writeMu sync.Mutex
	// done 关闭时广播，emit/重连等待据此退出不阻塞。
	done     chan struct{}
	doneOnce sync.Once
}

func (p *jsProvider) catvodWSHostMembers(instance *jsInstance) map[string]any {
	return map[string]any{
		"__wsConnect": func(url string, optionsJSON string,
			onEvent goja.Callable) int64 {
			var options catvodWSOptions
			_ = json.Unmarshal([]byte(optionsJSON), &options)
			if instance.catvod == nil {
				instance.catvod = newCatvodRuntime()
			}
			runtime := instance.catvod
			runtime.wsMu.Lock()
			runtime.nextWS++
			socket := &catvodWSSocket{
				id: runtime.nextWS, url: url, options: options,
				onEvent: onEvent, instance: instance, provider: p,
				done: make(chan struct{}),
			}
			if runtime.wsSockets == nil {
				runtime.wsSockets = map[int64]*catvodWSSocket{}
			}
			runtime.wsSockets[socket.id] = socket
			runtime.wsMu.Unlock()
			safeGo("catvod-ws-run", socket.run)
			return socket.id
		},
		"__wsSend": func(id int64, text string, encoded string) bool {
			socket := instance.catvodWS(id)
			if socket == nil {
				return false
			}
			return socket.send(text, encoded)
		},
		"__wsClose": func(id int64) {
			if socket := instance.catvodWS(id); socket != nil {
				socket.close()
			}
		},
		"__wsActive": func() int {
			if instance.catvod == nil {
				return 0
			}
			instance.catvod.wsMu.Lock()
			defer instance.catvod.wsMu.Unlock()
			return len(instance.catvod.wsSockets)
		},
	}
}

func (instance *jsInstance) catvodWS(id int64) *catvodWSSocket {
	if instance.catvod == nil {
		return nil
	}
	instance.catvod.wsMu.Lock()
	defer instance.catvod.wsMu.Unlock()
	return instance.catvod.wsSockets[id]
}

func (socket *catvodWSSocket) emit(event map[string]any) {
	runtime := socket.instance.catvod
	if runtime == nil {
		return
	}
	event["id"] = socket.id
	completion := catvodCompletion{deliver: func() {
		_, _ = socket.onEvent(goja.Undefined(),
			socket.instance.vm.ToValue(event))
	}}
	// 非阻塞优先：队列有空位立即投递（close 事件也保得住）；
	// 满了等泵消费，但 socket 关闭或超时就丢弃，读循环
	// 不能被无人泵的事件队列永久堵死泄漏 goroutine。
	select {
	case runtime.completions <- completion:
		return
	default:
	}
	timer := time.NewTimer(5 * time.Second)
	defer timer.Stop()
	select {
	case runtime.completions <- completion:
	case <-socket.doneChan():
	case <-timer.C:
	}
}

func (socket *catvodWSSocket) doneChan() <-chan struct{} {
	socket.mu.Lock()
	defer socket.mu.Unlock()
	if socket.done == nil {
		socket.done = make(chan struct{})
		if socket.closed {
			close(socket.done)
		}
	}
	return socket.done
}

func (socket *catvodWSSocket) send(text string, encoded string) bool {
	socket.mu.Lock()
	conn := socket.conn
	closed := socket.closed
	socket.mu.Unlock()
	if conn == nil || closed {
		return false
	}
	if encoded != "" {
		data, err := base64.StdEncoding.DecodeString(encoded)
		if err != nil {
			return false
		}
		return socket.write(conn, websocket.BinaryMessage, data) == nil
	}
	return socket.write(conn, websocket.TextMessage, []byte(text)) == nil
}

// write 串行化写并设写超时，慢对端不能堵死 JS 线程/心跳。
func (socket *catvodWSSocket) write(conn *websocket.Conn, messageType int, data []byte) error {
	socket.writeMu.Lock()
	defer socket.writeMu.Unlock()
	_ = conn.SetWriteDeadline(time.Now().Add(10 * time.Second))
	return conn.WriteMessage(messageType, data)
}

func (socket *catvodWSSocket) close() {
	socket.mu.Lock()
	if socket.closed {
		socket.mu.Unlock()
		return
	}
	socket.closed = true
	conn := socket.conn
	if socket.done == nil {
		socket.done = make(chan struct{})
	}
	done := socket.done
	socket.mu.Unlock()
	socket.doneOnce.Do(func() { close(done) })
	if conn != nil {
		_ = conn.WriteControl(websocket.CloseMessage,
			websocket.FormatCloseMessage(websocket.CloseNormalClosure, ""),
			time.Now().Add(2*time.Second))
		_ = conn.Close()
	}
}

func (socket *catvodWSSocket) isClosed() bool {
	socket.mu.Lock()
	defer socket.mu.Unlock()
	return socket.closed
}

func (socket *catvodWSSocket) run() {
	options := socket.options
	delay := time.Duration(options.ReconnectDelayMS) * time.Millisecond
	if delay <= 0 {
		delay = time.Second
	}
	maxDelay := time.Duration(options.ReconnectMaxDelayMS) * time.Millisecond
	if maxDelay < delay {
		maxDelay = 30 * time.Second
	}
	attempt := 0
	for {
		attempt++
		code, reason, err := socket.session()
		if socket.isClosed() {
			socket.emit(map[string]any{
				"type": "close", "code": code, "reason": reason})
			break
		}
		if err != nil {
			socket.emit(map[string]any{
				"type": "error", "error": err.Error(), "code": code})
		}
		if !options.Reconnect ||
			(options.ReconnectMaxAttempts > 0 &&
				attempt > options.ReconnectMaxAttempts) {
			socket.emit(map[string]any{
				"type": "close", "code": code, "reason": reason})
			break
		}
		// retry：心跳已随 session 结束停止，旧连接残包随连接丢弃。
		socket.emit(map[string]any{
			"type": "retry", "attempt": attempt,
			"delayMs": delay.Milliseconds()})
		timer := time.NewTimer(delay)
		select {
		case <-timer.C:
		case <-socket.doneChan():
			timer.Stop()
		}
		if socket.isClosed() {
			socket.emit(map[string]any{"type": "close", "code": code})
			break
		}
		delay *= 2
		if delay > maxDelay {
			delay = maxDelay
		}
	}
	runtime := socket.instance.catvod
	if runtime != nil {
		runtime.wsMu.Lock()
		delete(runtime.wsSockets, socket.id)
		runtime.wsMu.Unlock()
	}
}

// validateCatvodWSURL 与 HTTP 爬虫请求同一公网策略：ws/wss 映射
// http/https 后走 catvodAddressFor（禁内网/环回/本地名/认证信息、
// 非标准端口只放行清单声明接口同源）。拨号层再用
// dialPublicSafeContext 验解析结果，防 DNS 重绑定到内网。
func validateCatvodWSURL(raw, declaredAPI string) error {
	address, err := url.Parse(strings.TrimSpace(raw))
	if err != nil || address.Host == "" {
		return errors.New("WebSocket 地址无效")
	}
	switch strings.ToLower(address.Scheme) {
	case "ws":
		address.Scheme = "http"
	case "wss":
		address.Scheme = "https"
	default:
		return fmt.Errorf("WebSocket 仅允许 ws/wss 地址，%s 已拒绝", raw)
	}
	_, err = catvodAddressFor(address.String(), declaredAPI)
	return err
}

// catvodWSValidate 可替换校验（仅包内测试放行本地回显服务用，
// 爬虫代码触碰不到）。
var catvodWSValidate = validateCatvodWSURL

// catvodWSDial 拨号层公网守卫（同上，仅测试可替换）。
var catvodWSDial = dialPublicSafeContext

// session 跑一轮连接：握手、发 initial、心跳、读消息到断开。
// 返回关闭码/原因与错误（正常关闭 err 为 nil）。
func (socket *catvodWSSocket) session() (int, string, error) {
	options := socket.options
	declaredAPI := ""
	if socket.provider != nil && socket.provider.module != nil &&
		socket.provider.module.manifest.Catvod != nil {
		declaredAPI = socket.provider.module.manifest.Catvod.APIURL
	}
	if err := catvodWSValidate(socket.url, declaredAPI); err != nil {
		return 0, "", err
	}
	timeout := time.Duration(options.TimeoutMS) * time.Millisecond
	if timeout <= 0 {
		timeout = 15 * time.Second
	}
	baseDialer := &net.Dialer{Timeout: timeout}
	dialer := websocket.Dialer{
		HandshakeTimeout: timeout,
		Subprotocols:     options.Protocols,
		// 与模块 HTTP 请求同口径走模块代理/mihomo，不直连。
		Proxy: func(request *fhttp.Request) (*url.URL, error) {
			if socket.provider == nil {
				return nil, nil
			}
			downloader, ok := socket.provider.host.(*Downloader)
			if !ok || downloader.proxyRouter == nil {
				return nil, nil
			}
			source := ""
			if socket.provider.module != nil {
				source = socket.provider.module.manifest.ID
			}
			probe, err := http.NewRequestWithContext(
				withProxySource(request.Context(), source),
				http.MethodGet, socket.url, nil)
			if err != nil {
				return nil, err
			}
			return downloader.proxyRouter.proxy(probe)
		},
		// 拨号层公网校验：解析到内网/环回直接拒绝（防重绑定）。
		NetDialContext: catvodWSDial(baseDialer.DialContext),
	}
	header := fhttp.Header{}
	for key, value := range options.Headers {
		header.Set(key, value)
	}
	ctx, cancel := context.WithTimeout(
		withPublicNetworkOnly(context.Background()), timeout)
	conn, response, err := dialer.DialContext(ctx, socket.url, header)
	cancel()
	if err != nil {
		code := 0
		if response != nil {
			code = response.StatusCode
		}
		return code, "", err
	}
	// 读限：对端发超大帧不能把内存打爆（与 HTTP 抓取同量级）。
	conn.SetReadLimit(4 << 20)
	socket.mu.Lock()
	if socket.closed {
		socket.mu.Unlock()
		_ = conn.Close()
		return websocket.CloseNormalClosure, "", nil
	}
	socket.conn = conn
	socket.mu.Unlock()
	defer func() {
		socket.mu.Lock()
		if socket.conn == conn {
			socket.conn = nil
		}
		socket.mu.Unlock()
		_ = conn.Close()
	}()
	socket.emit(map[string]any{"type": "open", "code": 101})
	for _, initial := range options.Initial {
		if !socket.send(initial.Text, initial.Base64) {
			return 0, "", errors.New("WebSocket 初始消息发送失败")
		}
	}
	stopHeartbeat := socket.heartbeat(conn)
	defer stopHeartbeat()
	for {
		messageType, data, err := conn.ReadMessage()
		if err != nil {
			var closeErr *websocket.CloseError
			if errors.As(err, &closeErr) {
				return closeErr.Code, closeErr.Text, nil
			}
			if socket.isClosed() ||
				strings.Contains(err.Error(), "use of closed") {
				return websocket.CloseNormalClosure, "", nil
			}
			return 0, "", err
		}
		event := map[string]any{"type": "message"}
		if messageType == websocket.BinaryMessage {
			event["binary"] = true
			event["contentBase64"] =
				base64.StdEncoding.EncodeToString(data)
		} else {
			event["content"] = string(data)
		}
		socket.emit(event)
	}
}

// heartbeat 周期发协议 ping（或 options 指定的文本心跳），
// 返回停止函数；session 结束（含 retry 前）必须调用。
func (socket *catvodWSSocket) heartbeat(conn *websocket.Conn) func() {
	interval := time.Duration(socket.options.HeartbeatMS) * time.Millisecond
	if interval < 0 {
		return func() {}
	}
	if interval == 0 {
		interval = 30 * time.Second
	}
	done := make(chan struct{})
	safeGo("catvod-ws-heartbeat", func() {
		ticker := time.NewTicker(interval)
		defer ticker.Stop()
		for {
			select {
			case <-done:
				return
			case <-ticker.C:
				var err error
				if message := socket.options.HeartbeatMessage; message != "" {
					err = socket.write(conn,
						websocket.TextMessage, []byte(message))
				} else {
					err = conn.WriteControl(websocket.PingMessage, nil,
						time.Now().Add(5*time.Second))
				}
				if err != nil {
					_ = conn.Close()
					return
				}
			}
		}
	})
	return func() { close(done) }
}
