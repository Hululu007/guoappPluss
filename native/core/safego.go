package core

import (
	"fmt"
	"os"
	"sync/atomic"
)

// 后台 goroutine 统一入口：裸 go 的 panic 会直接闪退整个进程
// （Go 运行时无法被 Dart 层捕获），且不留任何记录。safeGo 恢复
// panic 后落盘两份证据：crash/ 下的 pending-*.json（与
// NativeRequest panic 同格式，下次启动由 Dart 层静默上报）与
// 诊断日志 logs/app.log 的 background_panic 事件（诊断导出可见）。
//
// name 是定位键：panic 展开到 safeGo 的 defer 时，崩溃函数的栈帧
// 已退出，debug.Stack 只剩上报路径本身，靠 name 区分 32 处站点。
// 新增后台 goroutine 一律用 safeGo 并取唯一 name，不要再写裸 go。
//
// 注意完成信号：等待方靠 channel/WaitGroup 收尾的站点，panic 被
// 吞后若不补发完成信号会永久挂死（比闪退更难查）。这类站点在
// 闭包内先 defer 补发错误结果/释放等待，再 panic(r) 交回 safeGo
// 上报（见 network_dns、module_index、mihomo 镜像探测等处）。
type backgroundPanicSinkState struct {
	directory  string
	downloader *Downloader
}

// backgroundPanicSink 在引擎创建早期注册：初始化期 goroutine
// （排行/剧库缓存加载、封面扫描）panic 时 nativeState.engine
// 尚未赋值，只靠 engine 找落盘目录会丢记录。用 atomic 而非
// nativeState 锁：initialize 持锁调用 newNativeEngine，注册与
// 上报都不能再抢同一把锁。
var backgroundPanicSink atomic.Pointer[backgroundPanicSinkState]

func registerBackgroundPanicSink(directory string, downloader *Downloader) {
	backgroundPanicSink.Store(&backgroundPanicSinkState{directory: directory, downloader: downloader})
}

func safeGo(name string, fn func()) {
	go runBackground(name, fn)
}

// safeCallback 给 time.AfterFunc/context.AfterFunc 用：回调在
// 定时器 goroutine 里跑，panic 同样闪退，统一走 recover+落盘。
func safeCallback(name string, fn func()) func() {
	return func() { runBackground(name, fn) }
}

func runBackground(name string, fn func()) {
	defer func() {
		if recovered := recover(); recovered != nil {
			reportBackgroundPanic(name, recovered)
		}
	}()
	fn()
}

func reportBackgroundPanic(name string, recovered any) {
	// 上报路径本身绝不能再 panic 把进程带走。
	defer func() { _ = recover() }()
	message := redactErrorString(fmt.Sprint(recovered))
	saveNativeCrash(message, name)
	if sink := backgroundPanicSink.Load(); sink != nil && sink.downloader != nil {
		sink.downloader.recordDiagnostic(diagnosticEvent{
			Level:   "error",
			Event:   "background_panic",
			Message: name + ": " + message,
		})
	}
	fmt.Fprintf(os.Stderr, "后台任务 %s panic 已恢复：%s\n", name, message)
}
