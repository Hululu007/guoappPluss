package com.jiaguoliang.candy.runtime.api;

/**
 * 运行时模块规格常量（照 FongMi catalog 形态自建）：
 * catalog 清单 schema 1，模块为独立签名 APK，宿主按
 * id + packageName + compatibilityId + ABI + minSdk 选包，
 * 下载后校验 size/sha256、包名、与宿主一致的签名、runtime.json。
 * compatibilityId 是兼容闸门：引擎接口一变就升号，
 * 旧宿主自动忽略新模块，不会装上用不了的版本。
 */
public final class RuntimeModuleSpec {

    private RuntimeModuleSpec() {
    }

    /** catalog 清单地址的 Manifest meta-data 名（Gradle 可覆盖）。 */
    public static final String CATALOG_META_DATA =
            "com.jiaguoliang.candy.runtime.catalog";

    /** 默认清单：GitHub Release 的 runtime tag 下，与 FongMi 同形态。 */
    public static final String DEFAULT_CATALOG_URL =
            "https://github.com/jiaguoliang2022/guoapp/releases/download/runtime/catalog.json";

    // ---- jar（Java 爬虫引擎）模块：FongMi 仓库没有，自己制造 ----
    public static final String JAR_MODULE_ID = "jar";
    public static final String JAR_PACKAGE_NAME =
            "com.jiaguoliang.candy.runtime.jar";
    public static final String JAR_COMPATIBILITY_ID = "candy-jar-spider-v1";
    public static final String JAR_ENTRY_CLASS =
            "com.jiaguoliang.candy.runtime.jar.RuntimeEntry";

    /**
     * jar 引擎是纯 Java/dex、无 native 库，一个 universal 包通吃所有 ABI；
     * catalog artifact 的 abi 写 "universal"，宿主选包时视为匹配本机。
     * Python 带 .so，按 ABI 出包（arm64-v8a / armeabi-v7a / x86_64）。
     */
    public static final String ABI_UNIVERSAL = "universal";

    // ---- Python（.py 爬虫引擎，新旧版脚本同一引擎）模块 ----
    public static final String PYTHON_MODULE_ID = "python";
    public static final String PYTHON_PACKAGE_NAME =
            "com.jiaguoliang.candy.runtime.python";
    public static final String PYTHON_COMPATIBILITY_ID =
            "candy-python-spider-v1";
    public static final String PYTHON_ENTRY_CLASS =
            "com.jiaguoliang.candy.runtime.python.RuntimeEntry";

    // ---- JS（catvod .js 爬虫引擎）模块 ----
    public static final String JS_MODULE_ID = "js";
    public static final String JS_PACKAGE_NAME =
            "com.jiaguoliang.candy.runtime.js";
    public static final String JS_COMPATIBILITY_ID = "candy-js-spider-v1";
    public static final String JS_ENTRY_CLASS =
            "com.jiaguoliang.candy.runtime.js.RuntimeEntry";

    /**
     * 可信模块签名 meta-data（逗号分隔的签名证书 SHA-256 hex）：
     * 默认只认与宿主一致的签名。通用模块给其他宿主（如上游小果）用时，
     * 对方宿主把模块发布者签名写进自己的 Manifest 本项即可加载同一批
     * 模块包，不必自己重签；不写则维持同签名要求。
     */
    public static final String TRUSTED_SIGNERS_META_DATA =
            "com.jiaguoliang.candy.runtime.trustedSigners";
}
