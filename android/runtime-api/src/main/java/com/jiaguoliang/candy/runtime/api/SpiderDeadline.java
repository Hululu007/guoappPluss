package com.jiaguoliang.candy.runtime.api;

/**
 * 单次爬虫调用的截止时间（线程局部）。
 *
 * 宿主桥在工作线程执行调用前 set、执行后 clear；引擎在
 * 指令级观察（Rhino）、Promise pump、锁等待等可检查点读
 * expired() 主动放弃，而不是等宿主超时后线程被废弃。
 * 未 set 时视为无截止（代理分发等自带超时的路径自行 set）。
 */
public final class SpiderDeadline {

    private static final ThreadLocal<Long> DEADLINE_MS = new ThreadLocal<>();

    private SpiderDeadline() {
    }

    public static void set(long deadlineEpochMs) {
        DEADLINE_MS.set(deadlineEpochMs);
    }

    public static void clear() {
        DEADLINE_MS.remove();
    }

    /** 截止时刻（epoch ms）；未设置返回 0。 */
    public static long deadlineMs() {
        Long value = DEADLINE_MS.get();
        return value == null ? 0L : value;
    }

    public static boolean expired() {
        long deadline = deadlineMs();
        return deadline > 0L && System.currentTimeMillis() >= deadline;
    }

    /** 剩余毫秒；未设置返回 Long.MAX_VALUE，已过期返回 <=0。 */
    public static long remainingMs() {
        long deadline = deadlineMs();
        if (deadline <= 0L) return Long.MAX_VALUE;
        return deadline - System.currentTimeMillis();
    }
}
