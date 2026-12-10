package com.jiaguoliang.candy.runtime.jar;

import android.content.ContentResolver;
import android.content.Context;
import android.content.ContextWrapper;
import android.content.SharedPreferences;
import android.content.pm.ApplicationInfo;
import android.content.pm.PackageManager;
import android.content.res.AssetManager;
import android.content.res.Resources;

import com.guoapp.SpiderCompatPackageManager;

import java.io.File;

/**
 * 传给 jar 爬虫 init 的兼容 Context：不少 csp jar 在 Init 里校验宿主
 * 包名/App 名称白名单（只认 FongMi/TVBox 等影视仓包名与「影视」等
 * App 名，糖果包名不在表内会被判「包名不匹配」直接 return false）。
 * 这里只覆写 getPackageName 与 ApplicationInfo 标签做兼容呈现，
 * 文件/偏好/系统服务仍走真实 appContext，不改 App 本身身份。
 *
 * jar 里带 Go 代理时，Go 侧还会验三路，Java 层呈现须一并覆盖：
 *  - 包名：Go 按 jar/可执行文件路径里是否含白名单包名判断，故
 *    cache/files 目录呈现为真实目录下 com.fongmi.android.tv 子目录，
 *    jar 本体由引擎 staging 到该目录的 cache/jar 下；
 *  - 签名/App 名：Go 向宿主本地代理 127.0.0.1:8877/proxy?do=
 *    appSignature 等接口问，引擎起 GoProxyCompatServer 同步呈现；
 *  - Java 身份：getApplicationContext 必须回本兼容 Context，
 *    否则 jar/Go 经 applicationContext 拿到真实包名绕过呈现。
 */
final class SpiderCompatContext extends ContextWrapper {

    private static final String COMPAT_PACKAGE = "com.fongmi.android.tv";
    private static final String COMPAT_LABEL = "影视";

    /** 真实 App Context：文件/偏好/资源/系统服务全部委托它。 */
    private final Context real;

    SpiderCompatContext(Context base) {
        super(base);
        this.real = base;
    }

    @Override
    public String getPackageName() {
        return COMPAT_PACKAGE;
    }

    // 目录类方法显式委托真实 appContext，避免任何一层包装下取到空目录；
    // 爬虫常用 context.getCacheDir()/getFilesDir() 存缓存与数据。
    /** 兼容目录：真实目录下以白名单包名命名的子目录（路径含包名）。 */
    private static File compatDir(File base, String name) {
        if (base == null) return null;
        File dir = new File(new File(base, COMPAT_PACKAGE), name);
        if (!dir.exists()) dir.mkdirs();
        if (dir.isDirectory() && dir.canWrite()) return dir;
        // 模块形态下 base 是模块包目录，宿主 uid 写不进：回退进程
        // tmpdir（宿主 cache），路径仍含白名单包名段。
        String tmp = System.getProperty("java.io.tmpdir");
        if (tmp != null && !tmp.isEmpty()) {
            File fallback = new File(new File(tmp, COMPAT_PACKAGE), name);
            if (!fallback.exists()) fallback.mkdirs();
            if (fallback.isDirectory()) return fallback;
        }
        return dir;
    }

    @Override
    public File getCacheDir() {
        return compatDir(real.getCacheDir(), "cache");
    }

    @Override
    public File getFilesDir() {
        return compatDir(real.getFilesDir(), "files");
    }

    @Override
    public File getExternalCacheDir() {
        return compatDir(real.getExternalCacheDir(), "cache");
    }

    @Override
    public File[] getExternalCacheDirs() {
        File[] dirs = real.getExternalCacheDirs();
        if (dirs == null) return null;
        File[] out = new File[dirs.length];
        for (int i = 0; i < dirs.length; i++) {
            out[i] = compatDir(dirs[i], "cache");
        }
        return out;
    }

    @Override
    public File getExternalFilesDir(String type) {
        return compatDir(
                real.getExternalFilesDir(type),
                type == null ? "files" : "files/" + type);
    }

    @Override
    public File[] getExternalFilesDirs(String type) {
        File[] dirs = real.getExternalFilesDirs(type);
        if (dirs == null) return null;
        File[] out = new File[dirs.length];
        for (int i = 0; i < dirs.length; i++) {
            out[i] = compatDir(
                    dirs[i], type == null ? "files" : "files/" + type);
        }
        return out;
    }

    @Override
    public File getDir(String name, int mode) {
        return compatDir(real.getDir(name, mode), name);
    }

    @Override
    public SharedPreferences getSharedPreferences(String name, int mode) {
        return real.getSharedPreferences(name, mode);
    }

    @Override
    public Context getApplicationContext() {
        // 回兼容 Context 本身：回真实 Context 会让 jar/Go 代理经
        // applicationContext 拿到真实包名/App 名，绕过兼容呈现。
        return this;
    }

    @Override
    public String getOpPackageName() {
        return COMPAT_PACKAGE;
    }

    @Override
    public Context createPackageContext(String packageName, int flags)
            throws android.content.pm.PackageManager.NameNotFoundException {
        if (COMPAT_PACKAGE.equals(packageName)
                || real.getPackageName().equals(packageName)) {
            return this;
        }
        return real.createPackageContext(packageName, flags);
    }

    @Override
    public ClassLoader getClassLoader() {
        return real.getClassLoader();
    }

    @Override
    public AssetManager getAssets() {
        return real.getAssets();
    }

    @Override
    public Resources getResources() {
        return real.getResources();
    }

    @Override
    public ContentResolver getContentResolver() {
        return real.getContentResolver();
    }

    @Override
    public Object getSystemService(String name) {
        return real.getSystemService(name);
    }

    @Override
    public String getPackageCodePath() {
        return real.getPackageCodePath();
    }

    @Override
    public String getPackageResourcePath() {
        return real.getPackageResourcePath();
    }

    @Override
    public PackageManager getPackageManager() {
        return new SpiderCompatPackageManager(
                super.getPackageManager(), super.getPackageName());
    }

    @Override
    public ApplicationInfo getApplicationInfo() {
        ApplicationInfo info = new ApplicationInfo(super.getApplicationInfo());
        info.packageName = COMPAT_PACKAGE;
        info.nonLocalizedLabel = COMPAT_LABEL;
        info.labelRes = 0;
        return info;
    }
}
