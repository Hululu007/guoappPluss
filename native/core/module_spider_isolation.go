package core

import (
	"errors"
	"sync"
	"time"
)

// 爬虫执行隔离（JS/type4 共用 jsProvider 路径）：
// 此前 goja 已有 ctx 中断、实例池 4 个且超时实例废弃，但
// 等待实例的队列无界（坏站占满实例后后续调用全排队等满
// 60 秒）、同站反复超时每次都真等 60 秒。现补有界等待
// 快速失败 + 同模块连续超时熔断（冷却后单探针恢复），
// 与安卓/PC Python 同口径。

// errSpiderBusy 等待队列已满，快速失败而非排队等满超时。
var errSpiderBusy = errors.New("爬虫执行队列已满，请稍后重试")

// errSpiderCircuitOpen 同站连续超时熔断中，快速失败。
var errSpiderCircuitOpen = errors.New("该站点连续超时已暂时熔断，请稍后再试")

const (
	// moduleWaiterLimit 单模块等待实例的调用上限；超出快速
	// 失败。代理分片等并发面留足余量。
	moduleWaiterLimit = 64
	// moduleBreakerThreshold 连续超时熔断阈值。
	moduleBreakerThreshold = 3
	// moduleBreakerCooldown 熔断冷却，期满放一个探针。
	moduleBreakerCooldown = 60 * time.Second
)

// spiderCircuitBreaker 单站熔断状态机：连续超时打开、冷却后
// 单探针、探针成功关闭/失败重开、成功清零。now 可注入测试。
type spiderCircuitBreaker struct {
	mu                  sync.Mutex
	threshold           int
	cooldown            time.Duration
	now                 func() time.Time
	consecutiveTimeouts int
	openUntil           time.Time
	probeInFlight       bool
}

func newSpiderCircuitBreaker() *spiderCircuitBreaker {
	return &spiderCircuitBreaker{
		threshold: moduleBreakerThreshold,
		cooldown:  moduleBreakerCooldown,
		now:       time.Now,
	}
}

// tryAcquire 是否放行；熔断打开或探针已在飞时拒绝。
func (b *spiderCircuitBreaker) tryAcquire() bool {
	b.mu.Lock()
	defer b.mu.Unlock()
	now := b.now()
	if b.openUntil.After(now) {
		return false
	}
	if !b.openUntil.IsZero() {
		if b.probeInFlight {
			return false
		}
		b.probeInFlight = true
	}
	return true
}

func (b *spiderCircuitBreaker) recordSuccess() {
	b.mu.Lock()
	defer b.mu.Unlock()
	b.consecutiveTimeouts = 0
	b.openUntil = time.Time{}
	b.probeInFlight = false
}

func (b *spiderCircuitBreaker) recordTimeout() {
	b.mu.Lock()
	defer b.mu.Unlock()
	b.probeInFlight = false
	b.consecutiveTimeouts++
	if b.consecutiveTimeouts >= b.threshold {
		b.openUntil = b.now().Add(b.cooldown)
	}
}

// recordFailure 非超时失败不计数；探针失败重新打开。
func (b *spiderCircuitBreaker) recordFailure() {
	b.mu.Lock()
	defer b.mu.Unlock()
	if b.probeInFlight {
		b.probeInFlight = false
		b.openUntil = b.now().Add(b.cooldown)
	}
}

// release 已放行但未真正执行（队列满）时释放探针名额。
func (b *spiderCircuitBreaker) release() {
	b.mu.Lock()
	defer b.mu.Unlock()
	b.probeInFlight = false
}

// breaker 懒初始化熔断器（测试里零值 jsProvider 也可用）。
func (p *jsProvider) breaker() *spiderCircuitBreaker {
	p.guardMu.Lock()
	defer p.guardMu.Unlock()
	if p.circuitBreaker == nil {
		p.circuitBreaker = newSpiderCircuitBreaker()
	}
	return p.circuitBreaker
}

// enterWaiter 登记一个等待实例的调用；超上限返回 false。
func (p *jsProvider) enterWaiter() bool {
	p.guardMu.Lock()
	defer p.guardMu.Unlock()
	if p.waiters >= moduleWaiterLimit {
		return false
	}
	p.waiters++
	return true
}

func (p *jsProvider) leaveWaiter() {
	p.guardMu.Lock()
	defer p.guardMu.Unlock()
	if p.waiters > 0 {
		p.waiters--
	}
}
