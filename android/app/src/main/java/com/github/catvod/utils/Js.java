package com.github.catvod.utils;

import com.github.catvod.crawler.SpiderDebug;

import java.util.concurrent.CompletableFuture;

/**
 * 爬虫内嵌 JS 求值入口（自写兼容面）：新版 csp_* jar 按基类
 * {@code Spider.js} 字段引用。糖果宿主没有 QuickJS 引擎
 * （JS 爬虫走 Go 核心/JS 模块），这里只保证类与方法面存在，
 * eval 返回空串并打日志，不让整站因缺类加载失败；真正依赖
 * js.eval 算签名的站点仍需 QuickJS 模块，属已知缺口。
 */
public class Js implements AutoCloseable {

    public String eval(String source) throws Exception {
        return eval(source, null);
    }

    public String eval(String source, String options) throws Exception {
        SpiderDebug.log("Spider.js.eval unsupported in host (no QuickJS)");
        return "";
    }

    public CompletableFuture<String> evalAsync(String source, String options) {
        try {
            return CompletableFuture.completedFuture(eval(source, options));
        } catch (Exception e) {
            CompletableFuture<String> future = new CompletableFuture<>();
            future.completeExceptionally(e);
            return future;
        }
    }

    @Override
    public void close() {
    }
}
