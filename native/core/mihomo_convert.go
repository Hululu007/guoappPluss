package core

// 多种订阅自动转换：Clash/mihomo YAML、Base64 或明文 URI
// 列表（ss/vmess/vless/trojan/hysteria2/tuic/socks/http）、
// sing-box JSON、Clash JSON，统一转成 mihomo 配置。
// 已是 Clash YAML 但缺 proxy-groups/rules 时补默认组与
// MATCH 规则，避免 mode: rule 下无规则全部直连、代理
// 设了却时灵时不灵。

import (
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"net"
	"net/url"
	"regexp"
	"sort"
	"strconv"
	"strings"
)

type mihomoProxy map[string]any

func convertMihomoSubscription(data []byte) ([]byte, error) {
	text := strings.TrimSpace(strings.TrimPrefix(string(data), "\ufeff"))
	if text == "" {
		return nil, errors.New("订阅内容为空")
	}
	// JSON：sing-box / Clash JSON。
	if strings.HasPrefix(text, "{") || strings.HasPrefix(text, "[") {
		if proxies, err := parseMihomoJSON(text); err == nil && len(proxies) > 0 {
			return buildMihomoYAML(proxies), nil
		}
	}
	// Clash YAML。
	if strings.Contains(text, "proxies:") || strings.Contains(text, "proxy-providers:") {
		return ensureMihomoGroupsRules(text), nil
	}
	// URI 列表（明文或整段 Base64）。
	if proxies := parseMihomoURIList(text); len(proxies) > 0 {
		return buildMihomoYAML(proxies), nil
	}
	if decoded, err := decodeMihomoBase64(text); err == nil {
		inner := strings.TrimSpace(string(decoded))
		if strings.Contains(inner, "proxies:") {
			return ensureMihomoGroupsRules(inner), nil
		}
		if proxies := parseMihomoURIList(inner); len(proxies) > 0 {
			return buildMihomoYAML(proxies), nil
		}
		if strings.HasPrefix(inner, "{") || strings.HasPrefix(inner, "[") {
			if proxies, err := parseMihomoJSON(inner); err == nil && len(proxies) > 0 {
				return buildMihomoYAML(proxies), nil
			}
		}
	}
	return nil, errors.New("无法识别的订阅格式：支持 Clash/mihomo YAML、Base64/明文节点链接（ss/vmess/vless/trojan/hysteria2/tuic）、sing-box JSON")
}

func decodeMihomoBase64(text string) ([]byte, error) {
	compact := strings.Join(strings.Fields(text), "")
	compact = strings.TrimRight(compact, "=")
	if pad := len(compact) % 4; pad != 0 {
		compact += strings.Repeat("=", 4-pad)
	}
	for _, enc := range []*base64.Encoding{base64.StdEncoding, base64.URLEncoding} {
		if data, err := enc.DecodeString(compact); err == nil {
			return data, nil
		}
	}
	return nil, errors.New("base64 decode failed")
}

var mihomoProxyNamePattern = regexp.MustCompile(`(?m)^\s*-\s*(?:\{\s*)?name:\s*"?([^"\n,}]+)"?`)

func ensureMihomoGroupsRules(text string) []byte {
	hasGroups := strings.Contains(text, "proxy-groups:")
	hasRules := regexp.MustCompile(`(?m)^rules:`).MatchString(text)
	if hasGroups && hasRules {
		return []byte(text)
	}
	var b strings.Builder
	b.WriteString(strings.TrimRight(text, "\n"))
	b.WriteString("\n")
	group := "节点选择"
	if !hasGroups {
		names := []string{}
		seen := map[string]bool{}
		// 只取 proxies 段的 name，避免误抓规则等。
		section := text
		if i := strings.Index(section, "proxies:"); i >= 0 {
			section = section[i:]
			for _, stop := range []string{"\nproxy-groups:", "\nrules:", "\ndns:"} {
				if j := strings.Index(section, stop); j >= 0 {
					section = section[:j]
				}
			}
		}
		for _, m := range mihomoProxyNamePattern.FindAllStringSubmatch(section, -1) {
			name := strings.TrimSpace(strings.Trim(m[1], `"'`))
			if name != "" && !seen[name] {
				seen[name] = true
				names = append(names, name)
			}
		}
		if len(names) == 0 {
			// proxy-providers 形态：用 use 引用全部 provider 名难解析，
			// 退回 DIRECT 组至少配置可加载，规则 MATCH 到该组。
			names = []string{"DIRECT"}
		}
		b.WriteString("proxy-groups:\n")
		b.WriteString("  - name: 节点选择\n    type: select\n    proxies:\n      - 自动选择\n")
		for _, name := range names {
			fmt.Fprintf(&b, "      - %s\n", yamlScalar(name))
		}
		b.WriteString("  - name: 自动选择\n    type: url-test\n    url: https://www.gstatic.com/generate_204\n    interval: 300\n    tolerance: 50\n    proxies:\n")
		for _, name := range names {
			fmt.Fprintf(&b, "      - %s\n", yamlScalar(name))
		}
	} else if m := regexp.MustCompile(`(?m)^proxy-groups:\s*\n\s*-\s*(?:\{\s*)?name:\s*"?([^"\n,}]+)"?`).FindStringSubmatch(text); m != nil {
		group = strings.TrimSpace(strings.Trim(m[1], `"'`))
	}
	if !hasRules {
		fmt.Fprintf(&b, "rules:\n  - MATCH,%s\n", group)
	}
	return []byte(b.String())
}

func yamlScalar(value string) string {
	data, _ := json.Marshal(value)
	return string(data)
}

func buildMihomoYAML(proxies []mihomoProxy) []byte {
	// 名称去重。
	seen := map[string]int{}
	names := make([]string, 0, len(proxies))
	for _, proxy := range proxies {
		name, _ := proxy["name"].(string)
		if name == "" {
			name = fmt.Sprint(proxy["type"], "-", proxy["server"])
		}
		seen[name]++
		if seen[name] > 1 {
			name = fmt.Sprintf("%s (%d)", name, seen[name])
		}
		proxy["name"] = name
		names = append(names, name)
	}
	var b strings.Builder
	b.WriteString("proxies:\n")
	keysOrder := []string{"name", "type", "server", "port", "udp", "cipher", "password", "uuid", "alterId", "tls", "servername", "sni", "skip-cert-verify", "network", "flow", "client-fingerprint", "alpn", "username", "plugin", "plugin-opts", "ws-opts", "grpc-opts", "reality-opts", "obfs", "obfs-password", "up", "down", "congestion-controller", "udp-relay-mode"}
	for _, proxy := range proxies {
		first := true
		write := func(key string, value any) {
			prefix := "    "
			if first {
				prefix = "  - "
				first = false
			}
			// 顶层键列固定在第 4 列（"  - name" 与 "    type" 对齐），
			// 嵌套 map/list 递归按列缩进，如 ws-opts.headers.Host。
			writeYAMLField(&b, prefix, 4, key, value)
		}
		done := map[string]bool{}
		for _, key := range keysOrder {
			if value, ok := proxy[key]; ok {
				write(key, value)
				done[key] = true
			}
		}
		rest := []string{}
		for key := range proxy {
			if !done[key] {
				rest = append(rest, key)
			}
		}
		sort.Strings(rest)
		for _, key := range rest {
			write(key, proxy[key])
		}
	}
	b.WriteString("proxy-groups:\n  - name: 节点选择\n    type: select\n    proxies:\n      - 自动选择\n")
	for _, name := range names {
		fmt.Fprintf(&b, "      - %s\n", yamlScalar(name))
	}
	b.WriteString("  - name: 自动选择\n    type: url-test\n    url: https://www.gstatic.com/generate_204\n    interval: 300\n    tolerance: 50\n    proxies:\n")
	for _, name := range names {
		fmt.Fprintf(&b, "      - %s\n", yamlScalar(name))
	}
	b.WriteString("rules:\n  - MATCH,节点选择\n")
	return []byte(b.String())
}

func yamlValue(value any) string {
	switch v := value.(type) {
	case string:
		return yamlScalar(v)
	case bool:
		return strconv.FormatBool(v)
	case int:
		return strconv.Itoa(v)
	case int64:
		return strconv.FormatInt(v, 10)
	case float64:
		return strconv.FormatFloat(v, 'f', -1, 64)
	case nil:
		return "null"
	default:
		return yamlScalar(fmt.Sprint(v))
	}
}

var yamlPlainKeyPattern = regexp.MustCompile(`^[A-Za-z0-9_-]+$`)

func yamlKey(key string) string {
	if yamlPlainKeyPattern.MatchString(key) {
		return key
	}
	return yamlScalar(key)
}

// writeYAMLField 递归序列化一个字段：嵌套 map（ws-opts.headers、
// plugin-opts 等）与 list 逐层缩进输出，绝不能把 map 用 %v 打成
// map[Host:...] 这种非法 YAML。prefix 是本行键之前的部分，
// keyColumn 是键所在列（0 起），子级在其基础上 +2。
func writeYAMLField(b *strings.Builder, prefix string, keyColumn int, key string, value any) {
	switch v := value.(type) {
	case map[string]any:
		if len(v) == 0 {
			fmt.Fprintf(b, "%s%s: {}\n", prefix, yamlKey(key))
			return
		}
		fmt.Fprintf(b, "%s%s:\n", prefix, yamlKey(key))
		childPrefix := strings.Repeat(" ", keyColumn+2)
		subKeys := make([]string, 0, len(v))
		for k := range v {
			subKeys = append(subKeys, k)
		}
		sort.Strings(subKeys)
		for _, k := range subKeys {
			writeYAMLField(b, childPrefix, keyColumn+2, k, v[k])
		}
	case []string:
		if len(v) == 0 {
			fmt.Fprintf(b, "%s%s: []\n", prefix, yamlKey(key))
			return
		}
		fmt.Fprintf(b, "%s%s:\n", prefix, yamlKey(key))
		for _, item := range v {
			fmt.Fprintf(b, "%s- %s\n", strings.Repeat(" ", keyColumn+2), yamlScalar(item))
		}
	case []any:
		if len(v) == 0 {
			fmt.Fprintf(b, "%s%s: []\n", prefix, yamlKey(key))
			return
		}
		fmt.Fprintf(b, "%s%s:\n", prefix, yamlKey(key))
		itemPrefix := strings.Repeat(" ", keyColumn+2) + "- "
		for _, item := range v {
			writeYAMLListItem(b, itemPrefix, keyColumn+4, item)
		}
	default:
		fmt.Fprintf(b, "%s%s: %s\n", prefix, yamlKey(key), yamlValue(value))
	}
}

// writeYAMLListItem 序列化 list 元素：标量直接写，map 以
// "- key: value" 起头、其余键与首键对齐，嵌套 list 再递归。
func writeYAMLListItem(b *strings.Builder, prefix string, keyColumn int, value any) {
	switch v := value.(type) {
	case map[string]any:
		if len(v) == 0 {
			fmt.Fprintf(b, "%s{}\n", prefix)
			return
		}
		subKeys := make([]string, 0, len(v))
		for k := range v {
			subKeys = append(subKeys, k)
		}
		sort.Strings(subKeys)
		for index, k := range subKeys {
			fieldPrefix := strings.Repeat(" ", keyColumn)
			if index == 0 {
				fieldPrefix = prefix
			}
			writeYAMLField(b, fieldPrefix, keyColumn, k, v[k])
		}
	case []any:
		if len(v) == 0 {
			fmt.Fprintf(b, "%s[]\n", prefix)
			return
		}
		fmt.Fprintf(b, "%s\n", strings.TrimRight(prefix, " "))
		itemPrefix := strings.Repeat(" ", keyColumn) + "- "
		for _, item := range v {
			writeYAMLListItem(b, itemPrefix, keyColumn+2, item)
		}
	case []string:
		if len(v) == 0 {
			fmt.Fprintf(b, "%s[]\n", prefix)
			return
		}
		fmt.Fprintf(b, "%s\n", strings.TrimRight(prefix, " "))
		for _, item := range v {
			fmt.Fprintf(b, "%s- %s\n", strings.Repeat(" ", keyColumn), yamlScalar(item))
		}
	default:
		fmt.Fprintf(b, "%s%s\n", prefix, yamlValue(value))
	}
}

func parseMihomoURIList(text string) []mihomoProxy {
	var proxies []mihomoProxy
	for _, line := range strings.FieldsFunc(text, func(r rune) bool { return r == '\n' || r == '\r' }) {
		line = strings.TrimSpace(line)
		if line == "" || !strings.Contains(line, "://") {
			continue
		}
		if proxy, err := parseMihomoURI(line); err == nil {
			proxies = append(proxies, proxy)
		}
	}
	return proxies
}

func queryBool(q url.Values, keys ...string) bool {
	for _, key := range keys {
		v := strings.ToLower(q.Get(key))
		if v == "1" || v == "true" || v == "yes" {
			return true
		}
	}
	return false
}

func applyTransportOpts(proxy mihomoProxy, q url.Values) {
	network := strings.ToLower(q.Get("type"))
	if network == "" {
		network = strings.ToLower(q.Get("network"))
	}
	switch network {
	case "ws", "websocket":
		proxy["network"] = "ws"
		opts := map[string]any{}
		if path := q.Get("path"); path != "" {
			opts["path"] = path
		}
		if host := q.Get("host"); host != "" {
			opts["headers"] = map[string]any{"Host": host}
		}
		if len(opts) > 0 {
			proxy["ws-opts"] = opts
		}
	case "grpc":
		proxy["network"] = "grpc"
		if svc := q.Get("serviceName"); svc != "" {
			proxy["grpc-opts"] = map[string]any{"grpc-service-name": svc}
		}
	case "h2", "http":
		proxy["network"] = "h2"
		opts := map[string]any{}
		if path := q.Get("path"); path != "" {
			opts["path"] = path
		}
		if host := q.Get("host"); host != "" {
			opts["host"] = []string{host}
		}
		if len(opts) > 0 {
			proxy["h2-opts"] = opts
		}
	}
	if alpn := q.Get("alpn"); alpn != "" {
		proxy["alpn"] = strings.Split(alpn, ",")
	}
	if fp := q.Get("fp"); fp != "" {
		proxy["client-fingerprint"] = fp
	}
	if queryBool(q, "allowInsecure", "insecure", "allow-insecure") {
		proxy["skip-cert-verify"] = true
	}
}

func parseMihomoURI(raw string) (mihomoProxy, error) {
	scheme, _, _ := strings.Cut(raw, "://")
	switch strings.ToLower(scheme) {
	case "vmess":
		return parseVmessURI(raw)
	case "ss":
		return parseSSURI(raw)
	}
	u, err := url.Parse(raw)
	if err != nil || u.Hostname() == "" {
		return nil, errors.New("invalid uri")
	}
	port, _ := strconv.Atoi(u.Port())
	if port == 0 {
		port = 443
	}
	name, _ := url.QueryUnescape(u.Fragment)
	q := u.Query()
	proxy := mihomoProxy{"name": name, "server": u.Hostname(), "port": port, "udp": true}
	user := ""
	if u.User != nil {
		user = u.User.Username()
	}
	password, _ := u.User.Password()
	switch strings.ToLower(scheme) {
	case "vless":
		proxy["type"] = "vless"
		proxy["uuid"] = user
		if flow := q.Get("flow"); flow != "" {
			proxy["flow"] = flow
		}
		security := strings.ToLower(q.Get("security"))
		if security == "tls" || security == "reality" {
			proxy["tls"] = true
			if sni := q.Get("sni"); sni != "" {
				proxy["servername"] = sni
			}
			if security == "reality" {
				opts := map[string]any{}
				if pbk := q.Get("pbk"); pbk != "" {
					opts["public-key"] = pbk
				}
				if sid := q.Get("sid"); sid != "" {
					opts["short-id"] = sid
				}
				proxy["reality-opts"] = opts
			}
		}
		applyTransportOpts(proxy, q)
	case "trojan":
		proxy["type"] = "trojan"
		proxy["password"] = user
		if sni := q.Get("sni"); sni != "" {
			proxy["sni"] = sni
		}
		applyTransportOpts(proxy, q)
	case "hysteria2", "hy2":
		proxy["type"] = "hysteria2"
		proxy["password"] = user
		if password != "" {
			proxy["password"] = user + ":" + password
		}
		if sni := q.Get("sni"); sni != "" {
			proxy["sni"] = sni
		}
		if obfs := q.Get("obfs"); obfs != "" {
			proxy["obfs"] = obfs
		}
		if v := q.Get("obfs-password"); v != "" {
			proxy["obfs-password"] = v
		}
		if v := q.Get("up"); v != "" {
			proxy["up"] = v
		}
		if v := q.Get("down"); v != "" {
			proxy["down"] = v
		}
		applyTransportOpts(proxy, q)
	case "tuic":
		proxy["type"] = "tuic"
		proxy["uuid"] = user
		proxy["password"] = password
		if sni := q.Get("sni"); sni != "" {
			proxy["sni"] = sni
		}
		if v := q.Get("congestion_control"); v != "" {
			proxy["congestion-controller"] = v
		}
		if v := q.Get("udp_relay_mode"); v != "" {
			proxy["udp-relay-mode"] = v
		}
		applyTransportOpts(proxy, q)
	case "socks", "socks5", "socks5h":
		proxy["type"] = "socks5"
		if user != "" {
			proxy["username"] = user
		}
		if password != "" {
			proxy["password"] = password
		}
	case "http", "https":
		proxy["type"] = "http"
		if strings.ToLower(scheme) == "https" {
			proxy["tls"] = true
		}
		if user != "" {
			proxy["username"] = user
		}
		if password != "" {
			proxy["password"] = password
		}
	default:
		return nil, errors.New("unsupported scheme")
	}
	if proxy["name"] == "" {
		proxy["name"] = fmt.Sprint(proxy["type"], "-", u.Hostname())
	}
	return proxy, nil
}

func parseSSURI(raw string) (mihomoProxy, error) {
	rest := strings.TrimPrefix(raw, "ss://")
	name := ""
	if i := strings.LastIndex(rest, "#"); i >= 0 {
		name, _ = url.QueryUnescape(rest[i+1:])
		rest = rest[:i]
	}
	query := url.Values{}
	if i := strings.Index(rest, "?"); i >= 0 {
		query, _ = url.ParseQuery(rest[i+1:])
		rest = rest[:i]
	}
	var method, password, hostport string
	if at := strings.LastIndex(rest, "@"); at >= 0 {
		userinfo, host := rest[:at], rest[at+1:]
		hostport = host
		if decoded, err := decodeMihomoBase64(userinfo); err == nil && strings.Contains(string(decoded), ":") {
			method, password, _ = strings.Cut(string(decoded), ":")
		} else if unescaped, err := url.QueryUnescape(userinfo); err == nil {
			method, password, _ = strings.Cut(unescaped, ":")
		}
	} else {
		decoded, err := decodeMihomoBase64(rest)
		if err != nil {
			return nil, err
		}
		// method:password@host:port
		text := string(decoded)
		at := strings.LastIndex(text, "@")
		if at < 0 {
			return nil, errors.New("invalid ss")
		}
		method, password, _ = strings.Cut(text[:at], ":")
		hostport = text[at+1:]
	}
	host, portText, err := net.SplitHostPort(hostport)
	if err != nil {
		return nil, err
	}
	port, _ := strconv.Atoi(portText)
	if method == "" || host == "" || port == 0 {
		return nil, errors.New("invalid ss")
	}
	if name == "" {
		name = "ss-" + host
	}
	proxy := mihomoProxy{"name": name, "type": "ss", "server": host, "port": port,
		"cipher": method, "password": password, "udp": true}
	if plugin := query.Get("plugin"); plugin != "" {
		parts := strings.Split(plugin, ";")
		proxy["plugin"] = parts[0]
		opts := map[string]any{}
		for _, part := range parts[1:] {
			k, v, _ := strings.Cut(part, "=")
			switch k {
			case "obfs":
				opts["mode"] = v
			case "obfs-host":
				opts["host"] = v
			case "tls":
				opts["tls"] = true
			case "host":
				opts["host"] = v
			case "path":
				opts["path"] = v
			}
		}
		if len(opts) > 0 {
			proxy["plugin-opts"] = opts
		}
	}
	return proxy, nil
}

func parseVmessURI(raw string) (mihomoProxy, error) {
	decoded, err := decodeMihomoBase64(strings.TrimPrefix(raw, "vmess://"))
	if err != nil {
		return nil, err
	}
	var v map[string]any
	if err := json.Unmarshal(decoded, &v); err != nil {
		return nil, err
	}
	str := func(key string) string {
		switch value := v[key].(type) {
		case string:
			return value
		case float64:
			return strconv.FormatFloat(value, 'f', -1, 64)
		}
		return ""
	}
	port, _ := strconv.Atoi(str("port"))
	alterID, _ := strconv.Atoi(str("aid"))
	if str("add") == "" || port == 0 || str("id") == "" {
		return nil, errors.New("invalid vmess")
	}
	name := str("ps")
	if name == "" {
		name = "vmess-" + str("add")
	}
	cipher := str("scy")
	if cipher == "" {
		cipher = "auto"
	}
	proxy := mihomoProxy{"name": name, "type": "vmess", "server": str("add"), "port": port,
		"uuid": str("id"), "alterId": alterID, "cipher": cipher, "udp": true}
	if str("tls") == "tls" {
		proxy["tls"] = true
		sni := str("sni")
		if sni == "" {
			sni = str("host")
		}
		if sni != "" {
			proxy["servername"] = sni
		}
	}
	q := url.Values{}
	q.Set("type", str("net"))
	q.Set("host", str("host"))
	q.Set("path", str("path"))
	q.Set("serviceName", str("path"))
	q.Set("alpn", str("alpn"))
	q.Set("fp", str("fp"))
	applyTransportOpts(proxy, q)
	return proxy, nil
}

// sing-box JSON（outbounds）/ Clash JSON（proxies 数组）。
func parseMihomoJSON(text string) ([]mihomoProxy, error) {
	var root any
	if err := json.Unmarshal([]byte(text), &root); err != nil {
		return nil, err
	}
	var rows []any
	switch value := root.(type) {
	case []any:
		rows = value
	case map[string]any:
		for _, key := range []string{"outbounds", "proxies", "servers"} {
			if list, ok := value[key].([]any); ok {
				rows = list
				break
			}
		}
	}
	var proxies []mihomoProxy
	for _, row := range rows {
		obj, ok := row.(map[string]any)
		if !ok {
			continue
		}
		if proxy := convertJSONProxy(obj); proxy != nil {
			proxies = append(proxies, proxy)
		}
	}
	return proxies, nil
}

func convertJSONProxy(obj map[string]any) mihomoProxy {
	str := func(keys ...string) string {
		for _, key := range keys {
			if v, ok := obj[key].(string); ok && v != "" {
				return v
			}
		}
		return ""
	}
	num := func(keys ...string) int {
		for _, key := range keys {
			if v, ok := obj[key].(float64); ok {
				return int(v)
			}
		}
		return 0
	}
	typ := strings.ToLower(str("type"))
	server := str("server", "add", "address")
	port := num("server_port", "port")
	name := str("tag", "name", "ps", "remarks")
	// Clash JSON 已是 clash 字段形态：原样透传全部字段，
	// 含 ws-opts.headers 等嵌套 map/list（序列化层递归输出）。
	if _, clash := obj["cipher"]; clash || typ == "ss" && str("password") != "" && server != "" {
		proxy := mihomoProxy{}
		for key, value := range obj {
			switch value.(type) {
			case string, float64, bool, map[string]any, []any:
				proxy[key] = value
			}
		}
		if proxy["name"] == nil {
			proxy["name"] = name
		}
		return proxy
	}
	if server == "" || port == 0 {
		return nil
	}
	if name == "" {
		name = typ + "-" + server
	}
	proxy := mihomoProxy{"name": name, "server": server, "port": port, "udp": true}
	tlsObj, _ := obj["tls"].(map[string]any)
	tlsEnabled := false
	sni := ""
	if tlsObj != nil {
		tlsEnabled, _ = tlsObj["enabled"].(bool)
		sni, _ = tlsObj["server_name"].(string)
		if insecure, _ := tlsObj["insecure"].(bool); insecure {
			proxy["skip-cert-verify"] = true
		}
		if alpn, ok := tlsObj["alpn"].([]any); ok {
			list := []string{}
			for _, item := range alpn {
				if s, ok := item.(string); ok {
					list = append(list, s)
				}
			}
			if len(list) > 0 {
				proxy["alpn"] = list
			}
		}
		if reality, ok := tlsObj["reality"].(map[string]any); ok {
			opts := map[string]any{}
			if v, ok := reality["public_key"].(string); ok {
				opts["public-key"] = v
			}
			if v, ok := reality["short_id"].(string); ok {
				opts["short-id"] = v
			}
			proxy["reality-opts"] = opts
			tlsEnabled = true
		}
		if utls, ok := tlsObj["utls"].(map[string]any); ok {
			if v, ok := utls["fingerprint"].(string); ok {
				proxy["client-fingerprint"] = v
			}
		}
	}
	switch typ {
	case "shadowsocks", "ss":
		proxy["type"] = "ss"
		proxy["cipher"] = str("method", "cipher")
		proxy["password"] = str("password")
	case "vmess":
		proxy["type"] = "vmess"
		proxy["uuid"] = str("uuid", "id")
		proxy["alterId"] = num("alter_id", "alterId")
		cipher := str("security", "cipher")
		if cipher == "" {
			cipher = "auto"
		}
		proxy["cipher"] = cipher
	case "vless":
		proxy["type"] = "vless"
		proxy["uuid"] = str("uuid", "id")
		if flow := str("flow"); flow != "" {
			proxy["flow"] = flow
		}
	case "trojan":
		proxy["type"] = "trojan"
		proxy["password"] = str("password")
	case "hysteria2", "hy2":
		proxy["type"] = "hysteria2"
		proxy["password"] = str("password")
		if v := str("obfs"); v != "" {
			proxy["obfs"] = v
		}
		if obfs, ok := obj["obfs"].(map[string]any); ok {
			if v, ok := obfs["type"].(string); ok {
				proxy["obfs"] = v
			}
			if v, ok := obfs["password"].(string); ok {
				proxy["obfs-password"] = v
			}
		}
	case "tuic":
		proxy["type"] = "tuic"
		proxy["uuid"] = str("uuid")
		proxy["password"] = str("password")
		if v := str("congestion_control"); v != "" {
			proxy["congestion-controller"] = v
		}
	case "socks", "socks5":
		proxy["type"] = "socks5"
		proxy["username"] = str("username")
		proxy["password"] = str("password")
	case "http":
		proxy["type"] = "http"
		proxy["username"] = str("username")
		proxy["password"] = str("password")
	default:
		return nil
	}
	if tlsEnabled {
		proxy["tls"] = true
		if sni != "" {
			if proxy["type"] == "trojan" || proxy["type"] == "hysteria2" || proxy["type"] == "tuic" {
				proxy["sni"] = sni
			} else {
				proxy["servername"] = sni
			}
		}
	}
	if transport, ok := obj["transport"].(map[string]any); ok {
		q := url.Values{}
		if v, ok := transport["type"].(string); ok {
			q.Set("type", v)
		}
		if v, ok := transport["path"].(string); ok {
			q.Set("path", v)
		}
		if v, ok := transport["service_name"].(string); ok {
			q.Set("serviceName", v)
		}
		if headers, ok := transport["headers"].(map[string]any); ok {
			if v, ok := headers["Host"].(string); ok {
				q.Set("host", v)
			}
		}
		applyTransportOpts(proxy, q)
	}
	return proxy
}
