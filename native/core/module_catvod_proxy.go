package core

// JS 爬虫本地代理分发（与 Python base/spider.py 同口径）：
// proxyUrl/getProxyUrl/js2Proxy 生成 127.0.0.1 随机端口地址，
// 请求分发回爬虫 proxy/proxy2/localProxy。市面 JS 爬虫靠它
// 生成播放/图片/弹幕内容（旧壳 9978），没有它大面积播放失败。
// 服务按模块（jsProvider）懒启动、进程内常驻；local=true 只绑回环，
// local=false 另起局域网监听（只绑私网 IPv4，投屏电视可达），
// 非回环请求必须带随机令牌且 siteKey 与本站一致才分发。

import (
	"bytes"
	"crypto/rand"
	"crypto/subtle"
	"encoding/base64"
	"encoding/hex"
	"fmt"
	"io"
	"net"
	"net/http"
	"strconv"
	"strings"
	"time"
)

// catvodProxyResult 是 shim __cvNormalizeProxy 归一化后的代理返回。
type catvodProxyResult struct {
	Status     int                 `json:"status"`
	Mime       string              `json:"mime"`
	Body       string              `json:"body"`
	BodyBase64 string              `json:"bodyBase64"`
	Headers    map[string][]string `json:"headers"`
}

// ensureCatvodProxyServer 懒启动本模块的本地代理服务，返回端口。
// shutdown 热替换/卸载时关闭旧 provider 的本地代理与局域网监听，
// 并关掉空闲实例上的全部 WebSocket，防旧爬虫继续运行/占端口。
// 正在执行调用的实例不在空闲池，调用结束回池时见 closed
// 标记直接关其 WS 不再入池（module_script.go call）。
func (p *jsProvider) shutdown() {
	p.proxyMu.Lock()
	p.closed = true
	servers := []*http.Server{p.proxyServer, p.proxyLanServer}
	p.proxyServer, p.proxyLanServer = nil, nil
	p.proxyPort, p.proxyLanBase, p.proxyToken = 0, "", ""
	p.proxyMu.Unlock()
	for _, server := range servers {
		if server != nil {
			_ = server.Close()
		}
	}
	for {
		select {
		case instance := <-p.idle:
			instance.closeCatvodSockets()
			<-p.slots
		default:
			return
		}
	}
}

func (instance *jsInstance) closeCatvodSockets() {
	if instance == nil || instance.catvod == nil {
		return
	}
	runtime := instance.catvod
	runtime.wsMu.Lock()
	sockets := make([]*catvodWSSocket, 0, len(runtime.wsSockets))
	for _, socket := range runtime.wsSockets {
		sockets = append(sockets, socket)
	}
	runtime.wsMu.Unlock()
	for _, socket := range sockets {
		socket.close()
	}
}

// probeCatvodListener 探活本地代理监听：挂起回收等场景下
// listener 失效但端口缓存还在，只返回缓存端口会让后续
// proxyUrl 恒连不上（与流代理 ensureLoopback 同口径）。
func probeCatvodListener(address string) bool {
	return probeHTTPListener(address, 300*time.Millisecond) == nil
}

func (p *jsProvider) ensureCatvodProxyServer() (int, error) {
	p.proxyMu.Lock()
	defer p.proxyMu.Unlock()
	if p.closed {
		return 0, fmt.Errorf("模块已更新，旧代理已关闭")
	}
	if p.proxyPort != 0 {
		if probeCatvodListener(net.JoinHostPort("127.0.0.1", strconv.Itoa(p.proxyPort))) {
			return p.proxyPort, nil
		}
		// 监听已失效：关旧服务重启自愈，新端口随下一次
		// proxyUrl 生成下发；旧地址已死不复用。
		if p.proxyServer != nil {
			_ = p.proxyServer.Close()
			p.proxyServer = nil
		}
		p.proxyPort = 0
	}
	listener, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		return 0, err
	}
	server := &http.Server{
		Handler:           http.HandlerFunc(p.serveCatvodProxy),
		ReadHeaderTimeout: 10 * time.Second,
	}
	p.proxyServer = server
	p.proxyPort = listener.Addr().(*net.TCPAddr).Port
	safeGo("catvod-proxy-serve", func() { _ = server.Serve(listener) })
	return p.proxyPort, nil
}

// catvodLanIPv4 选一个私网 IPv4（局域网监听绑定与 URL 生成共用）。
func catvodLanIPv4() (net.IP, error) {
	addresses, err := net.InterfaceAddrs()
	if err != nil {
		return nil, err
	}
	for _, address := range addresses {
		network, ok := address.(*net.IPNet)
		if !ok {
			continue
		}
		ip := network.IP.To4()
		if ip == nil || ip.IsLoopback() || ip.IsLinkLocalUnicast() {
			continue
		}
		if ip.IsPrivate() {
			return ip, nil
		}
	}
	return nil, fmt.Errorf("无可用局域网地址")
}

func isLoopbackRemote(remote string) bool {
	host, _, err := net.SplitHostPort(remote)
	if err != nil {
		host = remote
	}
	ip := net.ParseIP(host)
	return ip != nil && ip.IsLoopback()
}

func catvodIsPrivateRemote(remote string) bool {
	host, _, err := net.SplitHostPort(remote)
	if err != nil {
		host = remote
	}
	ip := net.ParseIP(host)
	return ip != nil && (ip.IsLoopback() || ip.IsPrivate())
}

// catvodProxyBase 返回 proxyUrl 基址：local=true 回环无令牌；
// false 懒启动局域网监听（只绑私网 IP），基址带随机令牌参数名
// 由 shim 拼入 query，服务端校验令牌+siteKey 后才分发。
func (p *jsProvider) catvodProxyBase(local bool) (string, string, error) {
	if local {
		port, err := p.ensureCatvodProxyServer()
		if err != nil {
			return "", "", err
		}
		return fmt.Sprintf("http://127.0.0.1:%d/proxy", port), "", nil
	}
	p.proxyMu.Lock()
	defer p.proxyMu.Unlock()
	if p.closed {
		return "", "", fmt.Errorf("模块已更新，旧代理已关闭")
	}
	if p.proxyLanBase != "" {
		if parsed, parseErr := parseCatvodLanBase(p.proxyLanBase); parseErr == nil &&
			probeCatvodListener(parsed) {
			return p.proxyLanBase, p.proxyToken, nil
		}
		// 局域网监听失效（挂起回收/切网 IP 变化）：关旧服务
		// 按当前私网 IP 重启，令牌保留（已下发地址端口已变
		// 本就失效，新基址随下一次 proxyUrl 生成下发）。
		if p.proxyLanServer != nil {
			_ = p.proxyLanServer.Close()
			p.proxyLanServer = nil
		}
		p.proxyLanBase = ""
	}
	ip, err := catvodLanIPv4()
	if err != nil {
		return "", "", err
	}
	listener, err := net.Listen("tcp4", net.JoinHostPort(ip.String(), "0"))
	if err != nil {
		return "", "", err
	}
	if p.proxyToken == "" {
		raw := make([]byte, 16)
		if _, err := rand.Read(raw); err != nil {
			_ = listener.Close()
			return "", "", err
		}
		p.proxyToken = hex.EncodeToString(raw)
	}
	server := &http.Server{
		Handler:           http.HandlerFunc(p.serveCatvodProxy),
		ReadHeaderTimeout: 10 * time.Second,
	}
	p.proxyLanServer = server
	p.proxyLanBase = fmt.Sprintf("http://%s:%d/proxy",
		ip.String(), listener.Addr().(*net.TCPAddr).Port)
	safeGo("catvod-proxy-lan-serve", func() { _ = server.Serve(listener) })
	return p.proxyLanBase, p.proxyToken, nil
}

// parseCatvodLanBase 从局域网基址 http://ip:port/proxy 取
// host:port 供探活。
func parseCatvodLanBase(base string) (string, error) {
	trimmed := strings.TrimPrefix(base, "http://")
	hostPort, _, found := strings.Cut(trimmed, "/")
	if !found || hostPort == "" {
		return "", fmt.Errorf("invalid lan base")
	}
	if _, _, err := net.SplitHostPort(hostPort); err != nil {
		return "", err
	}
	return hostPort, nil
}

func (p *jsProvider) serveCatvodProxy(
	writer http.ResponseWriter, request *http.Request) {
	// 与流代理同口径：handler panic 落盘留证并回 502，
	// 不靠 net/http 兜底杀连接且无任何记录。
	defer func() {
		if recovered := recover(); recovered != nil {
			saveNativeCrash(recovered, "catvod-proxy-serve")
			http.Error(writer, "模块代理异常，请重试", http.StatusBadGateway)
		}
	}()
	// 本地探活短路：不进爬虫 dispatch（GET / 会等 JS 响应，
	// 探活误判死亡反复重启）。仅回环可探。
	if request.URL.Path == "/__health__" && isLoopbackRemote(request.RemoteAddr) {
		writer.WriteHeader(http.StatusNoContent)
		return
	}
	// 非回环（局域网投屏）请求：只接受私网来源 + 令牌 + 本站
	// siteKey，三者缺一拒绝，防局域网内其他设备滥用爬虫代理。
	if !isLoopbackRemote(request.RemoteAddr) {
		query := request.URL.Query()
		p.proxyMu.Lock()
		token := p.proxyToken
		p.proxyMu.Unlock()
		siteKey := ""
		if p.module.manifest.Catvod != nil {
			siteKey = p.module.manifest.Catvod.SiteKey
		}
		if !catvodIsPrivateRemote(request.RemoteAddr) || token == "" ||
			subtle.ConstantTimeCompare(
				[]byte(query.Get("__cvToken")), []byte(token)) != 1 ||
			(siteKey != "" && query.Get("siteKey") != siteKey) {
			http.Error(writer, "forbidden", http.StatusForbidden)
			return
		}
	}
	// 参数合并顺序与 FongMi/Python 一致：query 先、headers 后覆盖
	// （Range/User-Agent 等透传给爬虫，爬虫可据此向源站转发）。
	params := map[string]string{}
	for key, values := range request.URL.Query() {
		if len(values) > 0 {
			params[key] = values[len(values)-1]
		}
	}
	if request.Method == http.MethodPost {
		// 表单体并入 params；原始体给 body 键（JSON/文本形态爬虫自取）。
		body, _ := io.ReadAll(io.LimitReader(request.Body, 4<<20))
		if strings.HasPrefix(request.Header.Get("Content-Type"),
			"application/x-www-form-urlencoded") {
			request.Body = io.NopCloser(bytes.NewReader(body))
			if request.ParseForm() == nil {
				for key, values := range request.PostForm {
					if len(values) > 0 {
						params[key] = values[len(values)-1]
					}
				}
			}
		} else if len(body) > 0 {
			params["body"] = string(body)
		}
	}
	for key, values := range request.Header {
		if len(values) > 0 {
			params[key] = strings.Join(values, ", ")
		}
	}
	delete(params, "__cvToken")
	if params["do"] == "" {
		params["do"] = "js"
	}
	if params["siteKey"] == "" && p.module.manifest.Catvod != nil {
		params["siteKey"] = p.module.manifest.Catvod.SiteKey
	}
	var result catvodProxyResult
	if err := p.call(request.Context(), "proxy", &result, params); err != nil {
		http.Error(writer, "spider proxy failed: "+err.Error(),
			http.StatusBadGateway)
		return
	}
	body := []byte(result.Body)
	if result.BodyBase64 != "" {
		decoded, err := base64.StdEncoding.DecodeString(result.BodyBase64)
		if err != nil {
			http.Error(writer, "spider proxy body invalid",
				http.StatusBadGateway)
			return
		}
		body = decoded
	}
	status := result.Status
	if status < 100 || status > 599 {
		status = http.StatusOK
	}
	mime := strings.TrimSpace(result.Mime)
	if mime == "" {
		mime = "application/octet-stream"
	}
	header := writer.Header()
	header.Set("Content-Type", mime)
	hasContentRange := false
	for key, values := range result.Headers {
		lower := strings.ToLower(key)
		// 长度/分块由本服务管理，不转送爬虫的同名头。
		if lower == "content-length" || lower == "transfer-encoding" ||
			lower == "content-type" {
			continue
		}
		if lower == "content-range" {
			hasContentRange = true
		}
		for _, value := range values {
			header.Add(key, value)
		}
	}
	// 爬虫回整段 body 且播放器带 Range：本地切分回 206，
	// 爬虫已处理 Range（206/Content-Range）时原样透传。
	if status == http.StatusOK && !hasContentRange &&
		request.Header.Get("Range") != "" && len(body) > 0 {
		http.ServeContent(writer, request, "", time.Time{},
			bytes.NewReader(body))
		return
	}
	header.Set("Content-Length", strconv.Itoa(len(body)))
	writer.WriteHeader(status)
	if request.Method != http.MethodHead {
		_, _ = writer.Write(body)
	}
}

// catvodProxyURL 供测试与宿主拼地址（shim 侧自行拼 query）。
func (p *jsProvider) catvodProxyURL() (string, error) {
	port, err := p.ensureCatvodProxyServer()
	if err != nil {
		return "", err
	}
	return fmt.Sprintf("http://127.0.0.1:%d/proxy", port), nil
}
