package core

import (
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

// safeGo panic 必须被恢复（进程不崩）且落盘：crash/ pending 文件
// 带站点 name 与脱敏后的 message，诊断日志有 background_panic 事件。
func TestSafeGoRecoversAndPersistsPanic(t *testing.T) {
	directory := t.TempDir()
	previous := backgroundPanicSink.Load()
	t.Cleanup(func() { backgroundPanicSink.Store(previous) })
	downloader := &Downloader{diagnostics: newDiagnosticLog(directory)}
	registerBackgroundPanicSink(directory, downloader)

	done := make(chan struct{})
	safeGo("test-normal", func() { close(done) })
	select {
	case <-done:
	case <-time.After(5 * time.Second):
		t.Fatal("safeGo 正常任务未执行")
	}

	safeGo("test-panic", func() {
		panic("boom https://example.com/play?token=secret-value")
	})

	crashDir := filepath.Join(directory, "crash")
	deadline := time.Now().Add(5 * time.Second)
	var payload map[string]any
	for time.Now().Before(deadline) {
		entries, err := os.ReadDir(crashDir)
		if err == nil && len(entries) == 1 {
			data, readErr := os.ReadFile(filepath.Join(crashDir, entries[0].Name()))
			if readErr == nil && json.Unmarshal(data, &payload) == nil {
				break
			}
		}
		time.Sleep(10 * time.Millisecond)
	}
	if payload == nil {
		t.Fatal("safeGo panic 未落盘 crash 文件")
	}
	if payload["context"] != "test-panic" {
		t.Fatalf("crash context = %v，期望 test-panic", payload["context"])
	}
	message, _ := payload["message"].(string)
	if !strings.Contains(message, "boom") || strings.Contains(message, "secret-value") {
		t.Fatalf("crash message 未脱敏或丢失：%q", message)
	}
	if payload["source"] != "go-core" || payload["type"] != "panic" {
		t.Fatalf("crash 格式与 NativeRequest panic 不一致：%v", payload)
	}

	logData, err := os.ReadFile(filepath.Join(directory, "logs", "app.log"))
	if err != nil {
		t.Fatalf("诊断日志未落盘：%v", err)
	}
	if !strings.Contains(string(logData), "background_panic") ||
		!strings.Contains(string(logData), "test-panic") ||
		strings.Contains(string(logData), "secret-value") {
		t.Fatalf("诊断日志缺 background_panic 事件或未脱敏：%s", logData)
	}
}

// 无 sink（引擎尚未创建）时上报也不能 panic。
func TestReportBackgroundPanicWithoutSink(t *testing.T) {
	previous := backgroundPanicSink.Load()
	t.Cleanup(func() { backgroundPanicSink.Store(previous) })
	backgroundPanicSink.Store(nil)
	// nativeState.engine 若被其它测试设置，saveNativeCrash 会写进
	// 那个临时目录，无害；这里只断言不崩。
	reportBackgroundPanic("test-no-sink", "boom")
	runBackground("test-sync-panic", func() { panic("sync boom") })
}
