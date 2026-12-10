package com.github.catvod.utils;

/**
 * 站点级本地存储（自写兼容面）：新版 csp_* jar 编译时按基类
 * {@code Spider.local} 字段引用，宿主没有这个类/字段就是
 * NoClassDefFoundError。按 siteKey 隔离，落在 Prefers 同一份
 * SharedPreferences，key 前缀 local_&lt;siteKey&gt;_。
 */
public class Local {

    private final String prefix;

    public Local(String siteKey) {
        this.prefix = "local_" + (siteKey == null ? "" : siteKey) + "_";
    }

    public String get(String key) {
        return Prefers.getString(prefix + key, "");
    }

    public void set(String key, String value) {
        if (value == null) {
            delete(key);
        } else {
            Prefers.put(prefix + key, value);
        }
    }

    public void delete(String key) {
        Prefers.remove(prefix + key);
    }

    /** 清掉本站全部 local 数据（只删本前缀，不动其它站点）。 */
    public void clear() {
        Prefers.removePrefix(prefix);
    }
}
