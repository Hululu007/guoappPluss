package core

import (
	"context"
	"encoding/json"
	"strings"
	"testing"
)

const lxTestScript = `/**
 * @name 测试音源
 * @description 单元测试用
 * @version 1.2.3
 * @author tester
 */
const { EVENT_NAMES, request, on, send, utils, currentScriptInfo } = globalThis.lx
on(EVENT_NAMES.request, ({ action, source, info }) => {
  if (action === 'musicUrl') {
    const hash = utils.crypto.md5(info.musicInfo.name)
    const key = utils.buffer.from('0123456789abcdef')
    const sealed = utils.crypto.aesEncrypt(utils.buffer.from('hello'), 'aes-128-ecb', key)
    const round = utils.buffer.bufToString(utils.buffer.from('aGVsbG8=', 'base64'))
    return Promise.resolve('https://example.com/' + source + '/' + info.type + '/' +
      hash + '/' + utils.buffer.bufToString(sealed, 'hex').length + '/' + round + '/' +
      currentScriptInfo.name)
  }
  if (action === 'lyric') return Promise.resolve({ lyric: '[00:01.00]你好' })
  if (action === 'pic') {
    return new Promise((resolve, reject) => {
      request('http://127.0.0.1:9/x', {}, (err) => {
        if (err) resolve('blocked:' + err.message)
        else reject(new Error('内网请求未被拒绝'))
      })
    })
  }
  return Promise.reject(new Error('unknown action'))
})
send(EVENT_NAMES.inited, {
  status: true,
  sources: {
    wy: { name: '网易云', type: 'music', actions: ['musicUrl', 'lyric', 'pic'],
      qualitys: ['128k', '320k', 'flac'] },
  },
})
`

func TestLxInitAndRequest(t *testing.T) {
	engine := &nativeEngine{downloader: &Downloader{}}
	payload, _ := json.Marshal(map[string]any{"script": lxTestScript})
	result, err := engine.nativeLxInit(context.Background(), payload)
	if err != nil {
		t.Fatal(err)
	}
	encoded, _ := json.Marshal(result)
	var init struct {
		ID   string `json:"id"`
		Info struct {
			Name    string `json:"name"`
			Version string `json:"version"`
		} `json:"info"`
		Sources map[string]json.RawMessage `json:"sources"`
	}
	if err := json.Unmarshal(encoded, &init); err != nil {
		t.Fatal(err)
	}
	if init.Info.Name != "测试音源" || init.Info.Version != "1.2.3" ||
		init.Sources["wy"] == nil || init.ID == "" {
		t.Fatalf("init result unexpected: %s", encoded)
	}
	request, _ := json.Marshal(map[string]any{
		"scriptId": init.ID, "source": "wy", "action": "musicUrl",
		"info": map[string]any{"type": "320k",
			"musicInfo": map[string]any{"name": "歌", "singer": "歌手"}},
	})
	outcome, err := engine.nativeLxRequest(context.Background(), request)
	if err != nil {
		t.Fatal(err)
	}
	text, _ := json.Marshal(outcome)
	if !strings.Contains(string(text), "https://example.com/wy/320k/") ||
		!strings.Contains(string(text), "/hello/") {
		t.Fatalf("musicUrl unexpected: %s", text)
	}
	lyric, _ := json.Marshal(map[string]any{
		"scriptId": init.ID, "source": "wy", "action": "lyric",
		"info": map[string]any{"musicInfo": map[string]any{"name": "歌"}},
	})
	if outcome, err = engine.nativeLxRequest(context.Background(), lyric); err != nil {
		t.Fatal(err)
	}
	text, _ = json.Marshal(outcome)
	if !strings.Contains(string(text), "你好") {
		t.Fatalf("lyric unexpected: %s", text)
	}
	pic, _ := json.Marshal(map[string]any{
		"scriptId": init.ID, "source": "wy", "action": "pic",
		"info": map[string]any{"musicInfo": map[string]any{"name": "歌"}},
	})
	if outcome, err = engine.nativeLxRequest(context.Background(), pic); err != nil {
		t.Fatal(err)
	}
	text, _ = json.Marshal(outcome)
	if !strings.Contains(string(text), "blocked:") {
		t.Fatalf("private network not blocked: %s", text)
	}
}

func TestLxRejectsScriptWithoutSources(t *testing.T) {
	engine := &nativeEngine{downloader: &Downloader{}}
	payload, _ := json.Marshal(map[string]any{
		"script": "globalThis.lx.send('inited', {status: true, sources: {}})",
	})
	if _, err := engine.nativeLxInit(context.Background(), payload); err == nil {
		t.Fatal("expected error for empty sources")
	}
}

// 长青等社区音源 send(inited) 只带 openDevTools+sources、不带 status，
// 必须能导入（Jordan 实机报 inited.sources 为空即此因）。
func TestLxInitWithoutStatus(t *testing.T) {
	engine := &nativeEngine{downloader: &Downloader{}}
	payload, _ := json.Marshal(map[string]any{
		"script": "globalThis.lx.on('request', () => Promise.resolve('https://example.com/x.mp3'));" +
			"globalThis.lx.send('inited', {openDevTools: false, sources: {" +
			"kg: {name: 'kg音乐', type: 'music', actions: ['musicUrl'], qualitys: ['128k', '320k', 'flac']}," +
			"wy: {name: 'wy音乐', type: 'music', actions: ['musicUrl'], qualitys: ['128k']}}})",
	})
	result, err := engine.nativeLxInit(context.Background(), payload)
	if err != nil {
		t.Fatal(err)
	}
	encoded, _ := json.Marshal(result)
	if !strings.Contains(string(encoded), `"kg"`) ||
		!strings.Contains(string(encoded), `"wy"`) {
		t.Fatalf("sources missing: %s", encoded)
	}
}

func TestLxRejectsExplicitFalseStatus(t *testing.T) {
	engine := &nativeEngine{downloader: &Downloader{}}
	payload, _ := json.Marshal(map[string]any{
		"script": "globalThis.lx.send('inited', {status: false, sources: {wy: {actions: ['musicUrl']}}})",
	})
	if _, err := engine.nativeLxInit(context.Background(), payload); err == nil {
		t.Fatal("expected error for status=false")
	}
}
