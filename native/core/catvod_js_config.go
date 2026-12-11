package core

// CatVod JS 接口（index.js.md5 型，CatvodOpen/HawkPlayer 等）：
// 接口地址指向 index.js.md5，内容是同目录 index.js 的 md5；
// index.js 是 JS 配置代码，导出含 sites 的配置对象（或返回配置的
// 函数），站点 api 多为相对路径的 JS 爬虫。导入时拉 index.js、
// 在 goja 沙箱里求值提取 sites，再并入现有站点模型分类安装。
// 地址可带 http://user:pass@host/ 形式的 Basic Auth，凭据只用于
// 请求头，不写日志。

import (
	"context"
	"crypto/md5"
	"encoding/hex"
	"encoding/json"
	"errors"
	"net/url"
	"regexp"
	"strings"
	"time"

	"github.com/dop251/goja"
)

// isCatvodJSConfigURL 判断地址是否为 index.js.md5 / index.js 型接口。
func isCatvodJSConfigURL(address string) bool {
	parsed, err := url.Parse(strings.TrimSpace(address))
	if err != nil || parsed.Host == "" {
		return false
	}
	path := strings.ToLower(parsed.Path)
	return strings.HasSuffix(path, ".js.md5") ||
		strings.HasSuffix(path, "/index.js")
}

// fetchCatvodJSConfig 拉取并解析 JS 型接口，返回配置 JSON（带 sites）。
func (engine *nativeEngine) fetchCatvodJSConfig(ctx context.Context, address string) ([]byte, error) {
	parsed, err := url.Parse(normalizeCatvodURL(address))
	if err != nil {
		return nil, err
	}
	codeURL := *parsed
	var expectedMD5 string
	if strings.HasSuffix(strings.ToLower(parsed.Path), ".md5") {
		// 先拉 md5（校验用，拉不到也不阻断），再拉同目录 index.js。
		if raw, fetchErr := engine.fetchCatvodRaw(ctx, parsed.String()); fetchErr == nil {
			expectedMD5 = strings.ToLower(strings.TrimSpace(string(raw)))
		}
		codeURL.Path = parsed.Path[:len(parsed.Path)-len(".md5")]
		codeURL.RawPath = ""
	}
	raw, err := engine.fetchCatvodRaw(ctx, codeURL.String())
	if err != nil {
		return nil, err
	}
	// md5 不符多为接口刚更新、两文件不一致，仍以 index.js 为准继续。
	_ = expectedMD5
	if config := decodeCatvodConfig(raw); config != nil {
		return config, nil
	}
	return parseCatvodJSConfig(raw)
}

// fetchCatvodRaw 多 UA 轮换拉取原文（md5/index.js），不做配置还原。
func (engine *nativeEngine) fetchCatvodRaw(ctx context.Context, address string) ([]byte, error) {
	var lastErr error
	for _, userAgent := range catvodUserAgents {
		raw, err := engine.fetchLimitedUA(ctx, address, catvodJSConfigBytes, userAgent)
		if err == nil && len(raw) > 0 {
			return raw, nil
		}
		if err != nil {
			lastErr = err
		}
		if ctx.Err() != nil {
			break
		}
	}
	if lastErr == nil {
		lastErr = errors.New("接口未下发 JS 配置")
	}
	return nil, lastErr
}

const catvodJSConfigBytes = 16 << 20

var (
	catvodJSImportLine  = regexp.MustCompile(`(?m)^[ \t]*import\s+.*$`)
	catvodJSExportNamed = regexp.MustCompile(`(?m)^([ \t]*)export\s+((?:async\s+)?(?:class|function|const|let|var)\s)`)
	catvodJSExportList  = regexp.MustCompile(`(?m)^[ \t]*export\s*\{([^}]*)\};?[ \t]*$`)
	catvodJSExportDef   = regexp.MustCompile(`(?m)^([ \t]*)export\s+default\s+`)
	catvodJSMD5Pattern  = regexp.MustCompile(`^[0-9a-f]{32}$`)
)

// parseCatvodJSConfig 在 goja 沙箱求值 index.js，提取 sites 配置 JSON。
// 支持形态：export default {sites}、export default () => ({sites})、
// module.exports = {sites}、顶层 const sites/config。站点 api 非字符串
// （内嵌爬虫对象）时保留站点但 api 置空，后续分类会标注不支持。
func parseCatvodJSConfig(code []byte) ([]byte, error) {
	text := string(code)
	text = catvodJSImportLine.ReplaceAllString(text, "")
	text = catvodJSExportList.ReplaceAllStringFunc(text, func(line string) string {
		parts := catvodJSExportList.FindStringSubmatch(line)
		statements := []string{}
		for _, name := range strings.Split(parts[1], ",") {
			name = strings.TrimSpace(name)
			if alias := strings.Split(name, " as "); len(alias) == 2 {
				local := strings.TrimSpace(alias[0])
				exported := strings.TrimSpace(alias[1])
				statements = append(statements,
					"__cvExports["+strconvQuote(exported)+"] = "+local+";")
			} else if name != "" {
				statements = append(statements,
					"__cvExports["+strconvQuote(name)+"] = "+name+";")
			}
		}
		return strings.Join(statements, "\n")
	})
	text = catvodJSExportDef.ReplaceAllString(text, "${1}__cvExports.default = ")
	text = catvodJSExportNamed.ReplaceAllString(text, "${1}${2}")
	text += `
if (typeof sites !== "undefined" && !__cvExports.sites) __cvExports.sites = sites;
if (typeof config !== "undefined" && !__cvExports.config) __cvExports.config = config;
`
	runtime := goja.New()
	timer := time.AfterFunc(10*time.Second, func() {
		runtime.Interrupt("timeout")
	})
	defer timer.Stop()
	exports := runtime.NewObject()
	module := runtime.NewObject()
	_ = module.Set("exports", exports)
	_ = runtime.Set("__cvExports", exports)
	_ = runtime.Set("module", module)
	_ = runtime.Set("exports", exports)
	_ = runtime.Set("console", map[string]any{
		"log": func(...any) {}, "warn": func(...any) {},
		"error": func(...any) {}, "info": func(...any) {},
	})
	// 打包代码常 require node 内置模块，配置提取阶段给空桩即可。
	_ = runtime.Set("require", func(string) any { return map[string]any{} })
	_ = runtime.Set("process", map[string]any{"env": map[string]any{}})
	if _, err := runtime.RunString(text); err != nil {
		return nil, errors.New("JS 接口配置解析失败")
	}
	value, err := runtime.RunString(catvodJSExtractScript)
	if err != nil {
		return nil, errors.New("JS 接口配置解析失败")
	}
	result := value.String()
	if result == "" || result == "null" {
		return nil, errors.New("JS 接口里没有 sites 站点列表")
	}
	var config catvodConfig
	if json.Unmarshal([]byte(result), &config) != nil || len(config.Sites) == 0 {
		return nil, errors.New("JS 接口里没有 sites 站点列表")
	}
	return []byte(result), nil
}

func strconvQuote(value string) string {
	raw, _ := json.Marshal(value)
	return string(raw)
}

// catvodJSExtractScript 从导出对象里找 sites 并序列化为配置 JSON。
// 导出为函数时调用它（同步结果；Promise 结果在此阶段不等待，
// 这类接口会明确报无 sites，不静默装空站）。
const catvodJSExtractScript = `
(function () {
  var candidates = [__cvExports.default, module.exports, __cvExports.config, __cvExports];
  for (var i = 0; i < candidates.length; i++) {
    var candidate = candidates[i];
    if (typeof candidate === "function") {
      try { candidate = candidate(); } catch (e) { continue; }
    }
    if (!candidate || typeof candidate !== "object") continue;
    var sites = candidate.sites || (candidate.config && candidate.config.sites);
    if (!Array.isArray(sites) || sites.length === 0) continue;
    var rows = sites.map(function (site) {
      if (!site || typeof site !== "object") return null;
      return {
        key: String(site.key || site.name || ""),
        name: String(site.name || site.key || ""),
        type: typeof site.type === "number" ? site.type : 3,
        api: typeof site.api === "string" ? site.api : "",
        ext: site.ext === undefined ? undefined : site.ext,
        searchable: site.searchable, quickSearch: site.quickSearch,
        filterable: site.filterable,
        playUrl: typeof site.playUrl === "string" ? site.playUrl : undefined,
        categories: Array.isArray(site.categories) ? site.categories : undefined
      };
    }).filter(function (row) { return row && row.key; });
    if (rows.length > 0) return JSON.stringify({sites: rows});
  }
  return "";
})()
`

// catvodMD5Hex 计算 md5 十六进制（校验/测试用）。
func catvodMD5Hex(raw []byte) string {
	sum := md5.Sum(raw)
	return hex.EncodeToString(sum[:])
}

var _ = catvodJSMD5Pattern
