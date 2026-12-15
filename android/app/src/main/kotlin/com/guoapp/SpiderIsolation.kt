package com.guoapp

import java.util.concurrent.ArrayBlockingQueue
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger

/**
 * 爬虫执行隔离的纯逻辑件（无 Android 依赖，可独立测）：
 * 同站连续超时熔断 + 可废弃线程的有界工作池。
 *
 * 背景：坏脚本（死循环/长网络等待）此前占满固定 4 线程池的
 * 线程且永不释放，后续所有站排队等满 60 秒集体打不开。
 * 现在超时线程被废弃并补新线程（废弃线程活过来后自行退出，
 * 总线程数封顶防爆炸），队列有界快速失败，同站连续超时
 * 熔断后快速失败、冷却后放一个探针恢复。
 */

/**
 * 同站熔断状态机：连续 [threshold] 次超时后打开 [cooldownMs]，
 * 期间 tryAcquire 直接拒绝；冷却到期后只放一个探针
 * （half-open），探针成功关闭熔断，探针超时/失败重新打开。
 * 非超时失败不计数（站点快速报错不该被熔断），但探针失败
 * 说明站点仍不可用，重新打开。成功清零连续超时计数。
 */
class SpiderCircuitBreaker(
    private val threshold: Int = 3,
    private val cooldownMs: Long = 60_000L,
    private val clock: () -> Long = System::currentTimeMillis,
) {
    private class State {
        var consecutiveTimeouts = 0
        var openUntilMs = 0L
        var probeInFlight = false
    }

    private val states = HashMap<String, State>()

    /** 是否放行本次调用；熔断打开或探针已在飞时拒绝。 */
    @Synchronized
    fun tryAcquire(key: String): Boolean {
        val state = states[key] ?: return true
        val now = clock()
        if (state.openUntilMs > now) return false
        if (state.openUntilMs > 0L) {
            // 冷却到期：只放一个探针，其余仍快速失败。
            if (state.probeInFlight) return false
            state.probeInFlight = true
        }
        return true
    }

    @Synchronized
    fun recordSuccess(key: String) {
        states.remove(key)
    }

    @Synchronized
    fun recordTimeout(key: String) {
        val state = states.getOrPut(key) { State() }
        state.probeInFlight = false
        state.consecutiveTimeouts++
        if (state.consecutiveTimeouts >= threshold) {
            state.openUntilMs = clock() + cooldownMs
        }
    }

    /** 非超时失败：普通状态不计数；探针失败重新打开熔断。 */
    @Synchronized
    fun recordFailure(key: String) {
        val state = states[key] ?: return
        if (state.probeInFlight) {
            state.probeInFlight = false
            state.openUntilMs = clock() + cooldownMs
        }
    }

    /**
     * 已放行但未真正执行（队列满/排队过期）时释放探针名额，
     * 不计数、不改变熔断状态。
     */
    @Synchronized
    fun release(key: String) {
        states[key]?.probeInFlight = false
    }

    /** 熔断剩余冷却毫秒；未熔断返回 0（供错误文案/测试）。 */
    @Synchronized
    fun cooldownRemainingMs(key: String): Long {
        val state = states[key] ?: return 0L
        return (state.openUntilMs - clock()).coerceAtLeast(0L)
    }
}

/**
 * 有界队列 + 可废弃线程的工作池。
 *
 * - 队列满时 submit 返回 null（调用方快速失败，不无限排队）；
 * - abandon(handle)：任务还在队列则摘除；正在跑则标记其线程
 *   废弃、中断并补一条新线程，废弃线程任务结束后自行退出；
 * - 总存活线程（含废弃未退的）封顶 [maxThreads]，到顶不再补，
 *   废弃线程退出时若活跃线程不足再补，避免死循环脚本把
 *   线程数刷爆。
 */
class AbandonableWorkerPool(
    private val workerCount: Int = 4,
    queueCapacity: Int = 64,
    private val maxThreads: Int = 12,
    private val threadNamePrefix: String = "guoapp-spider",
) {
    class Handle internal constructor(val task: () -> Unit) {
        @Volatile
        internal var worker: Worker? = null

        @Volatile
        var finished = false

        /** abandon 时任务已被取走但线程未登记：工作线程开跑前自查。 */
        @Volatile
        var abandonRequested = false
    }

    internal class Worker(val thread: Thread) {
        @Volatile
        var abandoned = false
    }

    private val queue = ArrayBlockingQueue<Handle>(queueCapacity)
    private val lock = Object()
    private val threadIds = AtomicInteger()
    private var liveThreads = 0
    private var activeWorkers = 0
    private var shutdown = false
    // 必须声明在 init 之前：Kotlin 属性与 init 块按文本顺序初始化，
    // init 里 spawnLocked 就要 liveThreadSet.add，声明在 init 之后
    // 时它还是 null，构造即 NPE 闪退（2.5.58 冒烟实证）。
    private val liveThreadSet = HashSet<Thread>()

    init {
        repeat(workerCount) { spawnLocked() }
    }

    /** 入队成功返回 Handle；队列满或已关闭返回 null。 */
    fun submit(task: () -> Unit): Handle? {
        val handle = Handle(task)
        synchronized(lock) {
            if (shutdown) return null
        }
        return if (queue.offer(handle)) handle else null
    }

    /**
     * 废弃一个任务：排队中直接摘除；运行中中断其线程并补新
     * 线程接替。任务已结束时无操作。返回是否真的废弃了
     * 运行中线程。
     */
    fun abandon(handle: Handle): Boolean {
        if (queue.remove(handle)) {
            handle.finished = true
            return false
        }
        val worker: Worker
        synchronized(lock) {
            if (handle.finished) return false
            handle.abandonRequested = true
            val current = handle.worker ?: return false
            if (current.abandoned) return false
            current.abandoned = true
            activeWorkers--
            worker = current
            if (!shutdown && liveThreads < maxThreads) spawnLocked()
        }
        worker.thread.interrupt()
        return true
    }

    fun shutdownNow() {
        val threads: List<Thread>
        synchronized(lock) {
            shutdown = true
            threads = liveThreadSet.toList()
        }
        queue.clear()
        threads.forEach { it.interrupt() }
    }

    /** 调用方须持有 lock（init 阶段单线程除外）。 */
    private fun spawnLocked() {
        lateinit var worker: Worker
        val thread = Thread({
            try {
                workerLoop(worker)
            } finally {
                synchronized(lock) {
                    liveThreads--
                    liveThreadSet.remove(Thread.currentThread())
                    if (!worker.abandoned) activeWorkers--
                    // 废弃线程退出后若活跃不足且未到顶，补回。
                    if (!shutdown && activeWorkers < workerCount &&
                        liveThreads < maxThreads
                    ) {
                        spawnLocked()
                    }
                }
            }
        }, "$threadNamePrefix-${threadIds.incrementAndGet()}")
        thread.isDaemon = true
        worker = Worker(thread)
        synchronized(lock) {
            liveThreads++
            activeWorkers++
            liveThreadSet.add(thread)
        }
        thread.start()
    }

    private fun workerLoop(worker: Worker) {
        while (!worker.abandoned) {
            val handle = try {
                queue.poll(500, TimeUnit.MILLISECONDS)
            } catch (_: InterruptedException) {
                if (worker.abandoned) return
                continue
            }
            if (handle == null) {
                synchronized(lock) { if (shutdown) return }
                continue
            }
            // 摘除竞态：abandon 已把排队任务标 finished 的不跑；
            // abandon 抢在登记前到达的，本线程自废弃并补新线程。
            synchronized(lock) {
                handle.worker = worker
                if (handle.abandonRequested && !handle.finished) {
                    handle.finished = true
                    handle.worker = null
                    if (!worker.abandoned) {
                        worker.abandoned = true
                        activeWorkers--
                        if (!shutdown && liveThreads < maxThreads) {
                            spawnLocked()
                        }
                    }
                    return
                }
            }
            if (handle.finished) {
                handle.worker = null
                continue
            }
            try {
                handle.task()
            } catch (_: Throwable) {
                // 任务自身收敛异常；池子只保线程存活。
            } finally {
                handle.finished = true
                handle.worker = null
                // 清掉任务遗留的中断标志，避免误伤下一任务的
                // 可中断等待；废弃线程靠 abandoned 标志退出。
                Thread.interrupted()
            }
        }
    }
}
