package core

import (
	"testing"
	"time"
)

func TestSpiderCircuitBreakerOpensAndRecovers(t *testing.T) {
	now := time.Unix(1_700_000_000, 0)
	breaker := newSpiderCircuitBreaker()
	breaker.now = func() time.Time { return now }

	// 未达阈值不熔断；成功清零。
	breaker.recordTimeout()
	breaker.recordTimeout()
	if !breaker.tryAcquire() {
		t.Fatal("below threshold must stay closed")
	}
	breaker.recordSuccess()
	breaker.recordTimeout()
	breaker.recordTimeout()
	if !breaker.tryAcquire() {
		t.Fatal("success must reset consecutive timeouts")
	}

	// 第三次连续超时打开熔断，冷却内快速拒绝。
	breaker.recordTimeout()
	if breaker.tryAcquire() {
		t.Fatal("open breaker must reject")
	}
	now = now.Add(moduleBreakerCooldown - time.Second)
	if breaker.tryAcquire() {
		t.Fatal("breaker must stay open during cooldown")
	}

	// 冷却到期只放一个探针；探针失败重新打开。
	now = now.Add(2 * time.Second)
	if !breaker.tryAcquire() {
		t.Fatal("half-open must allow one probe")
	}
	if breaker.tryAcquire() {
		t.Fatal("second concurrent probe must be rejected")
	}
	breaker.recordFailure()
	if breaker.tryAcquire() {
		t.Fatal("failed probe must reopen breaker")
	}

	// 探针成功关闭熔断并清零。
	now = now.Add(moduleBreakerCooldown + time.Second)
	if !breaker.tryAcquire() {
		t.Fatal("half-open must allow probe after second cooldown")
	}
	breaker.recordSuccess()
	if !breaker.tryAcquire() {
		t.Fatal("successful probe must close breaker")
	}
	breaker.recordTimeout()
	breaker.recordTimeout()
	if !breaker.tryAcquire() {
		t.Fatal("counter must reset after recovery")
	}
}

func TestSpiderCircuitBreakerReleaseFreesProbe(t *testing.T) {
	now := time.Unix(1_700_000_000, 0)
	breaker := newSpiderCircuitBreaker()
	breaker.now = func() time.Time { return now }
	for i := 0; i < moduleBreakerThreshold; i++ {
		breaker.recordTimeout()
	}
	now = now.Add(moduleBreakerCooldown + time.Second)
	if !breaker.tryAcquire() {
		t.Fatal("probe must be allowed")
	}
	// 探针未真正执行（队列满）释放名额后可再放探针，
	// 且不延长冷却。
	breaker.release()
	if !breaker.tryAcquire() {
		t.Fatal("released probe slot must be reusable")
	}
}

func TestJsProviderWaiterBound(t *testing.T) {
	provider := &jsProvider{}
	for i := 0; i < moduleWaiterLimit; i++ {
		if !provider.enterWaiter() {
			t.Fatalf("waiter %d must be admitted", i)
		}
	}
	if provider.enterWaiter() {
		t.Fatal("waiter beyond limit must fast-fail")
	}
	provider.leaveWaiter()
	if !provider.enterWaiter() {
		t.Fatal("freed waiter slot must be reusable")
	}
}
