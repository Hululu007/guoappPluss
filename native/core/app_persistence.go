package core

import (
	"errors"
	"strings"
	"time"
)

const nativeCatalogMaxBytes = 32 << 20

const nativeCatalogMaxItems = 5000

var errNativeCatalogLimit = errors.New("剧库超过本地保存上限（32 MiB），新内容尚未保存，已暂停继续加载")

type nativePersistenceError struct {
	label string
	cause error
}

func (err *nativePersistenceError) Error() string {
	if errors.Is(err.cause, errNativeCatalogLimit) {
		return err.cause.Error()
	}
	return err.label + "尚未保存，最新结果仅在本次运行中保留；请检查剩余空间和存储权限后重试保存"
}

func (err *nativePersistenceError) Unwrap() error { return err.cause }

func nativeSaveError(label string, err error) error {
	if err == nil {
		return nil
	}
	return &nativePersistenceError{label: label, cause: err}
}

func joinNativeWarnings(warnings ...string) string {
	seen := map[string]bool{}
	var values []string
	for _, warning := range warnings {
		if warning != "" && !seen[warning] {
			seen[warning] = true
			values = append(values, warning)
		}
	}
	return strings.Join(values, "；")
}

// catalogSaveBackoff 保存连续失败的重试间隔：5s 起翻倍，封顶 5 分钟。
// 磁盘满/权限坏时每次目录请求都全量 marshal 重写只会更卡，
// 退避期间直接跳过重试、照常拉新数据，内存结果不受影响。
func catalogSaveBackoff(failures int) time.Duration {
	delay := 5 * time.Second
	for i := 1; i < failures && delay < 5*time.Minute; i++ {
		delay *= 2
	}
	return min(delay, 5*time.Minute)
}

// noteCatalogSaveResultLocked 记录一次落盘成败并更新退避窗口。
// 调用方须持有 engine.mu。
func (engine *nativeEngine) noteCatalogSaveResultLocked(err error) {
	if err == nil {
		engine.catalogSaveFailures = 0
		engine.catalogSaveRetryAt = time.Time{}
		return
	}
	engine.catalogSaveFailures++
	engine.catalogSaveRetryAt = time.Now().Add(catalogSaveBackoff(engine.catalogSaveFailures))
}

func (engine *nativeEngine) retryCatalogSave() (bool, error) {
	engine.mu.Lock()
	if engine.catalogSaveError == nil || time.Now().Before(engine.catalogSaveRetryAt) {
		engine.mu.Unlock()
		return false, nil
	}
	snapshot := engine.snapshotCatalogDiskLocked()
	engine.mu.Unlock()
	return true, engine.writeCatalogSnapshot(snapshot)
}
