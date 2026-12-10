package com.github.catvod.utils;

import java.util.concurrent.Callable;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.Future;
import java.util.concurrent.ScheduledExecutorService;
import java.util.concurrent.TimeUnit;

/**
 * 后台任务池（自写兼容面）：csp_* jar 常引用 Task.execute/submit/
 * schedule 做并发请求与延时任务，宿主缺类即整站加载失败。
 * 全部 daemon 线程，不阻塞进程退出。
 */
public final class Task {

    private static final ExecutorService EXECUTOR =
            Executors.newCachedThreadPool(runnable -> {
                Thread thread = new Thread(runnable, "guoapp-spider-task");
                thread.setDaemon(true);
                return thread;
            });

    private static final ExecutorService SERIAL =
            Executors.newSingleThreadExecutor(runnable -> {
                Thread thread = new Thread(runnable, "guoapp-spider-serial");
                thread.setDaemon(true);
                return thread;
            });

    private static final ScheduledExecutorService SCHEDULER =
            Executors.newScheduledThreadPool(2, runnable -> {
                Thread thread = new Thread(runnable, "guoapp-spider-sched");
                thread.setDaemon(true);
                return thread;
            });

    private Task() {
    }

    public static ExecutorService executor() {
        return EXECUTOR;
    }

    public static ExecutorService largeExecutor() {
        return EXECUTOR;
    }

    public static ScheduledExecutorService scheduler() {
        return SCHEDULER;
    }

    public static <T> CompletableFuture<T> failedFuture(Throwable error) {
        CompletableFuture<T> future = new CompletableFuture<>();
        future.completeExceptionally(error);
        return future;
    }

    public static Future<?> submit(Runnable task) {
        return EXECUTOR.submit(task);
    }

    public static <T> Future<T> submit(Callable<T> task) {
        return EXECUTOR.submit(task);
    }

    public static Future<?> submitLarge(Runnable task) {
        return EXECUTOR.submit(task);
    }

    public static <T> Future<T> submitLarge(Callable<T> task) {
        return EXECUTOR.submit(task);
    }

    public static void execute(Runnable task) {
        EXECUTOR.execute(task);
    }

    public static void executeSerial(Runnable task) {
        SERIAL.execute(task);
    }

    public static void schedule(Runnable task, long delay, TimeUnit unit) {
        SCHEDULER.schedule(task, delay, unit);
    }
}
