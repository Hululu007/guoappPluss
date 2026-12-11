package core

import (
	"encoding/json"
	"net/url"
	"testing"
)

func TestParseSpiderRepoIndex(t *testing.T) {
	raw := []byte(`[
		{"id":"a1","file":"py/音乐.txt","version":25,"valid":true},
		{"id":"b2","file":"py/SeedHub.py","version":1,"valid":true},
		{"id":"c3","file":"js/x.js","version":1,"valid":false}
	]`)
	converted := parseCatvodConfigJSON(raw)
	if converted == nil {
		t.Fatal("spiders_v2 索引未转换")
	}
	var config catvodConfig
	if json.Unmarshal(converted, &config) != nil || len(config.Sites) != 2 {
		t.Fatalf("站点数不对: %s", converted)
	}
	base, _ := url.Parse("https://raw.githubusercontent.com/har01d5/tvbox/master/spiders_v2.json")
	for i := range config.Sites {
		classifyCatvodSiteFor(&config.Sites[i], base, "android")
		if !config.Sites[i].Supported {
			t.Fatalf("%s 应可装: %s", config.Sites[i].Name, config.Sites[i].Reason)
		}
	}
	if config.Sites[0].Name != "音乐" {
		t.Fatalf("名称应取文件名: %s", config.Sites[0].Name)
	}
}
