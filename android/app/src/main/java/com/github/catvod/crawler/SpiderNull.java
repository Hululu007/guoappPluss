package com.github.catvod.crawler;

/**
 * 空爬虫（自写兼容面）：未知 api 类型的占位，入口全返回空结果，
 * 与参考宿主对非 csp/py/js 站点的兜底行为一致。
 */
public class SpiderNull extends Spider {

    @Override
    public String homeContent(boolean filter) {
        return "{\"class\":[]}";
    }

    @Override
    public String homeVideoContent() {
        return "{\"list\":[]}";
    }

    @Override
    public String categoryContent(String tid, String pg, boolean filter,
                                  java.util.HashMap<String, String> extend) {
        return "{\"list\":[]}";
    }

    @Override
    public String detailContent(java.util.List<String> ids) {
        return "{\"list\":[]}";
    }

    @Override
    public String searchContent(String key, boolean quick, String pg) {
        return "{\"list\":[]}";
    }

    @Override
    public String playerContent(String flag, String id,
                                java.util.List<String> vipFlags) {
        return "{}";
    }
}
