package core

import (
	"encoding/json"
	"path"
	"strings"
)

// 在线仓库索引（spiders_v2.json 形态，alist-tvbox 生态公开仓库）：
// [{"id":"...","file":"py/xxx.py","version":1,"valid":true}]
// file 相对索引地址，.py/.txt 多为 Python 爬虫（.txt 常为加密
// secspider 形态，客户端无密钥，安装时明确报错），.js 为 JS 爬虫。
// 转成标准 catvod sites 后走现有分类/安装链，不另造通道。
func parseSpiderRepoIndex(raw []byte) []byte {
	var entries []struct {
		ID      string          `json:"id"`
		File    string          `json:"file"`
		Version int             `json:"version"`
		Valid   *bool           `json:"valid"`
		Name    string          `json:"name"`
		Ext     json.RawMessage `json:"ext"`
	}
	if json.Unmarshal(raw, &entries) != nil || len(entries) == 0 {
		return nil
	}
	sites := []catvodSite{}
	for _, entry := range entries {
		file := strings.TrimSpace(entry.File)
		if file == "" || entry.Valid != nil && !*entry.Valid {
			continue
		}
		name := strings.TrimSpace(entry.Name)
		if name == "" {
			base := path.Base(file)
			name = strings.TrimSuffix(base, path.Ext(base))
		}
		key := strings.TrimSpace(entry.ID)
		if key == "" {
			key = name
		}
		sites = append(sites, catvodSite{
			Key: key, Name: name, Type: 3, API: file, Ext: entry.Ext,
		})
	}
	if len(sites) == 0 {
		return nil
	}
	converted, err := json.Marshal(catvodConfig{Sites: sites})
	if err != nil {
		return nil
	}
	return converted
}
