package com.jiaguoliang.candy.runtime.jar;

import android.content.pm.ApplicationInfo;
import android.content.pm.PackageInfo;
import android.content.pm.PackageManager;
import android.content.Intent;
import android.content.pm.PermissionInfo;
import android.content.pm.ResolveInfo;

import java.util.List;

/**
 * 传给 csp jar 的兼容 PackageManager（自写）：jar 校验宿主时用兼容包名
 * com.fongmi.android.tv 查 ApplicationInfo/PackageInfo，本机未装该包会抛
 * NameNotFoundException 被判校验失败。这里把兼容包名的查询映射回糖果自身
 * 并改标签为「影视」，其余全部委托真实 PackageManager。签名返回糖果真实
 * 签名（jar 的签名校验是黑名单：debug/apktool/MT 等二次打包 DN，正式
 * 签名不在表内）。
 *
 * jar 里的 Go 代理同样验包名/签名/App 名：包名走 jar 路径（引擎
 * staging 到含白名单包名的目录），签名/App 名走宿主本地代理接口
 * （引擎 GoProxyCompatServer 呈现）；Java 侧凡能绕回真实身份的
 * 查询（VersionedPackage、已装列表、uid 反查、签名比对等）这里
 * 一并映射到兼容呈现，避免两路口径不一致被判伪造。
 */
class SpiderCompatPackageManager extends PackageManager {

    static final String COMPAT_PACKAGE = "com.fongmi.android.tv";
    static final String COMPAT_LABEL = "影视";

    private final PackageManager delegate;
    private final String realPackage;

    SpiderCompatPackageManager(PackageManager delegate, String realPackage) {
        this.delegate = delegate;
        this.realPackage = realPackage;
    }

    private String map(String packageName) {
        return COMPAT_PACKAGE.equals(packageName) ? realPackage : packageName;
    }

    @Override
    public ApplicationInfo getApplicationInfo(String packageName, int flags)
            throws NameNotFoundException {
        ApplicationInfo info =
                delegate.getApplicationInfo(map(packageName), flags);
        if (COMPAT_PACKAGE.equals(packageName)
                || realPackage.equals(packageName)) {
            return compatInfo(info);
        }
        return new ApplicationInfo(info);
    }

    private ApplicationInfo compatInfo(ApplicationInfo info) {
        ApplicationInfo copy = new ApplicationInfo(info);
        copy.packageName = COMPAT_PACKAGE;
        copy.nonLocalizedLabel = COMPAT_LABEL;
        copy.labelRes = 0;
        return copy;
    }

    private PackageInfo compatInfo(PackageInfo info) {
        info.packageName = COMPAT_PACKAGE;
        if (info.applicationInfo != null) {
            info.applicationInfo = compatInfo(info.applicationInfo);
        }
        return info;
    }

    @Override
    public PackageInfo getPackageInfo(String packageName, int flags)
            throws NameNotFoundException {
        PackageInfo info = delegate.getPackageInfo(map(packageName), flags);
        if (COMPAT_PACKAGE.equals(packageName)
                || realPackage.equals(packageName)) {
            return compatInfo(info);
        }
        return info;
    }

    @Override
    public CharSequence getApplicationLabel(ApplicationInfo info) {
        if (info != null && (COMPAT_PACKAGE.equals(info.packageName)
                || realPackage.equals(info.packageName))) {
            return COMPAT_LABEL;
        }
        return delegate.getApplicationLabel(info);
    }

    @Override public void addPackageToPreferred(String a0) { delegate.addPackageToPreferred(a0); }
    @Override public boolean addPermission(android.content.pm.PermissionInfo a0) { return delegate.addPermission(a0); }
    @Override public boolean addPermissionAsync(android.content.pm.PermissionInfo a0) { return delegate.addPermissionAsync(a0); }
    @Override public void addPreferredActivity(android.content.IntentFilter a0, int a1, android.content.ComponentName[] a2, android.content.ComponentName a3) { delegate.addPreferredActivity(a0, a1, a2, a3); }
    @Override public boolean canRequestPackageInstalls() { return delegate.canRequestPackageInstalls(); }
    @Override public String[] canonicalToCurrentPackageNames(String[] a0) { return delegate.canonicalToCurrentPackageNames(a0); }
    @Override public int checkPermission(String a0, String a1) { return delegate.checkPermission(a0, a1); }
    @Override public int checkSignatures(int a0, int a1) { return delegate.checkSignatures(a0, a1); }
    @Override public int checkSignatures(String a0, String a1) { return delegate.checkSignatures(map(a0), map(a1)); }
    @Override public void clearInstantAppCookie() { delegate.clearInstantAppCookie(); }
    @Override public void clearPackagePreferredActivities(String a0) { delegate.clearPackagePreferredActivities(a0); }
    @Override public String[] currentToCanonicalPackageNames(String[] a0) { return delegate.currentToCanonicalPackageNames(a0); }
    @Override public void extendVerificationTimeout(int a0, int a1, long a2) { delegate.extendVerificationTimeout(a0, a1, a2); }
    @Override public android.graphics.drawable.Drawable getActivityBanner(android.content.ComponentName a0) throws NameNotFoundException { return delegate.getActivityBanner(a0); }
    @Override public android.graphics.drawable.Drawable getActivityBanner(android.content.Intent a0) throws NameNotFoundException { return delegate.getActivityBanner(a0); }
    @Override public android.graphics.drawable.Drawable getActivityIcon(android.content.ComponentName a0) throws NameNotFoundException { return delegate.getActivityIcon(a0); }
    @Override public android.graphics.drawable.Drawable getActivityIcon(android.content.Intent a0) throws NameNotFoundException { return delegate.getActivityIcon(a0); }
    @Override public android.content.pm.ActivityInfo getActivityInfo(android.content.ComponentName a0, int a1) throws NameNotFoundException { return delegate.getActivityInfo(a0, a1); }
    @Override public android.graphics.drawable.Drawable getActivityLogo(android.content.ComponentName a0) throws NameNotFoundException { return delegate.getActivityLogo(a0); }
    @Override public android.graphics.drawable.Drawable getActivityLogo(android.content.Intent a0) throws NameNotFoundException { return delegate.getActivityLogo(a0); }
    @Override public android.graphics.drawable.Drawable getApplicationBanner(android.content.pm.ApplicationInfo a0) { return delegate.getApplicationBanner(a0); }
    @Override public android.graphics.drawable.Drawable getApplicationBanner(String a0) throws NameNotFoundException { return delegate.getApplicationBanner(map(a0)); }
    @Override public int getApplicationEnabledSetting(String a0) { return delegate.getApplicationEnabledSetting(map(a0)); }
    @Override public android.graphics.drawable.Drawable getApplicationIcon(android.content.pm.ApplicationInfo a0) { return delegate.getApplicationIcon(a0); }
    @Override public android.graphics.drawable.Drawable getApplicationIcon(String a0) throws NameNotFoundException { return delegate.getApplicationIcon(map(a0)); }
    @Override public android.graphics.drawable.Drawable getApplicationLogo(android.content.pm.ApplicationInfo a0) { return delegate.getApplicationLogo(a0); }
    @Override public android.graphics.drawable.Drawable getApplicationLogo(String a0) throws NameNotFoundException { return delegate.getApplicationLogo(map(a0)); }
    @Override public android.content.pm.ChangedPackages getChangedPackages(int a0) { return delegate.getChangedPackages(a0); }
    @Override public int getComponentEnabledSetting(android.content.ComponentName a0) { return delegate.getComponentEnabledSetting(a0); }
    @Override public android.graphics.drawable.Drawable getDefaultActivityIcon() { return delegate.getDefaultActivityIcon(); }
    @Override public android.graphics.drawable.Drawable getDrawable(String a0, int a1, android.content.pm.ApplicationInfo a2) { return delegate.getDrawable(a0, a1, a2); }
    @Override public String getInstallerPackageName(String a0) { return delegate.getInstallerPackageName(map(a0)); }
    @Override public byte[] getInstantAppCookie() { return delegate.getInstantAppCookie(); }
    @Override public int getInstantAppCookieMaxBytes() { return delegate.getInstantAppCookieMaxBytes(); }
    @Override public android.content.pm.InstrumentationInfo getInstrumentationInfo(android.content.ComponentName a0, int a1) throws NameNotFoundException { return delegate.getInstrumentationInfo(a0, a1); }
    @Override public android.content.Intent getLaunchIntentForPackage(String a0) { return delegate.getLaunchIntentForPackage(map(a0)); }
    @Override public android.content.Intent getLeanbackLaunchIntentForPackage(String a0) { return delegate.getLeanbackLaunchIntentForPackage(map(a0)); }
    @Override public String getNameForUid(int a0) {
        String name = delegate.getNameForUid(a0);
        return realPackage.equals(name) ? COMPAT_PACKAGE : name;
    }
    @Override public int[] getPackageGids(String a0) throws NameNotFoundException { return delegate.getPackageGids(map(a0)); }
    @Override public int[] getPackageGids(String a0, int a1) throws NameNotFoundException { return delegate.getPackageGids(map(a0), a1); }
    @Override public android.content.pm.PackageInstaller getPackageInstaller() { return delegate.getPackageInstaller(); }
    @Override public int getPackageUid(String a0, int a1) throws NameNotFoundException { return delegate.getPackageUid(map(a0), a1); }
    @Override public String[] getPackagesForUid(int a0) {
        String[] names = delegate.getPackagesForUid(a0);
        if (names != null) {
            for (int i = 0; i < names.length; i++) {
                if (realPackage.equals(names[i])) names[i] = COMPAT_PACKAGE;
            }
        }
        return names;
    }
    @Override public android.content.pm.PermissionGroupInfo getPermissionGroupInfo(String a0, int a1) throws NameNotFoundException { return delegate.getPermissionGroupInfo(a0, a1); }
    @Override public android.content.pm.PermissionInfo getPermissionInfo(String a0, int a1) throws NameNotFoundException { return delegate.getPermissionInfo(a0, a1); }
    @Override public int getPreferredActivities(List<android.content.IntentFilter> a0, List<android.content.ComponentName> a1, String a2) { return delegate.getPreferredActivities(a0, a1, a2); }
    @Override public android.content.pm.ProviderInfo getProviderInfo(android.content.ComponentName a0, int a1) throws NameNotFoundException { return delegate.getProviderInfo(a0, a1); }
    @Override public android.content.pm.ActivityInfo getReceiverInfo(android.content.ComponentName a0, int a1) throws NameNotFoundException { return delegate.getReceiverInfo(a0, a1); }
    @Override public android.content.res.Resources getResourcesForActivity(android.content.ComponentName a0) throws NameNotFoundException { return delegate.getResourcesForActivity(a0); }
    @Override public android.content.res.Resources getResourcesForApplication(android.content.pm.ApplicationInfo a0) throws NameNotFoundException { return delegate.getResourcesForApplication(a0); }
    @Override public android.content.res.Resources getResourcesForApplication(String a0) throws NameNotFoundException { return delegate.getResourcesForApplication(map(a0)); }
    @Override public android.content.pm.ServiceInfo getServiceInfo(android.content.ComponentName a0, int a1) throws NameNotFoundException { return delegate.getServiceInfo(a0, a1); }
    @Override public android.content.pm.FeatureInfo[] getSystemAvailableFeatures() { return delegate.getSystemAvailableFeatures(); }
    @Override public String[] getSystemSharedLibraryNames() { return delegate.getSystemSharedLibraryNames(); }
    @Override public CharSequence getText(String a0, int a1, android.content.pm.ApplicationInfo a2) { return delegate.getText(a0, a1, a2); }
    @Override public android.graphics.drawable.Drawable getUserBadgedDrawableForDensity(android.graphics.drawable.Drawable a0, android.os.UserHandle a1, android.graphics.Rect a2, int a3) { return delegate.getUserBadgedDrawableForDensity(a0, a1, a2, a3); }
    @Override public android.graphics.drawable.Drawable getUserBadgedIcon(android.graphics.drawable.Drawable a0, android.os.UserHandle a1) { return delegate.getUserBadgedIcon(a0, a1); }
    @Override public CharSequence getUserBadgedLabel(CharSequence a0, android.os.UserHandle a1) { return delegate.getUserBadgedLabel(a0, a1); }
    @Override public android.content.res.XmlResourceParser getXml(String a0, int a1, android.content.pm.ApplicationInfo a2) { return delegate.getXml(a0, a1, a2); }
    @Override public boolean hasSystemFeature(String a0) { return delegate.hasSystemFeature(a0); }
    @Override public boolean hasSystemFeature(String a0, int a1) { return delegate.hasSystemFeature(a0, a1); }
    @Override public boolean isInstantApp() { return delegate.isInstantApp(); }
    @Override public boolean isInstantApp(String a0) { return delegate.isInstantApp(map(a0)); }
    @Override public boolean isPermissionRevokedByPolicy(String a0, String a1) { return delegate.isPermissionRevokedByPolicy(a0, a1); }
    @Override public boolean isSafeMode() { return delegate.isSafeMode(); }
    @Override public void removePackageFromPreferred(String a0) { delegate.removePackageFromPreferred(a0); }
    @Override public void removePermission(String a0) { delegate.removePermission(a0); }
    @Override public android.content.pm.ResolveInfo resolveActivity(android.content.Intent a0, int a1) { return delegate.resolveActivity(a0, a1); }
    @Override public android.content.pm.ProviderInfo resolveContentProvider(String a0, int a1) { return delegate.resolveContentProvider(a0, a1); }
    @Override public android.content.pm.ResolveInfo resolveService(android.content.Intent a0, int a1) { return delegate.resolveService(a0, a1); }
    @Override public void setApplicationCategoryHint(String a0, int a1) { delegate.setApplicationCategoryHint(map(a0), a1); }
    @Override public void setApplicationEnabledSetting(String a0, int a1, int a2) { delegate.setApplicationEnabledSetting(map(a0), a1, a2); }
    @Override public void setComponentEnabledSetting(android.content.ComponentName a0, int a1, int a2) { delegate.setComponentEnabledSetting(a0, a1, a2); }
    @Override public void setInstallerPackageName(String a0, String a1) { delegate.setInstallerPackageName(map(a0), a1); }
    @Override public void updateInstantAppCookie(byte[] a0) { delegate.updateInstantAppCookie(a0); }
    @Override public void verifyPendingInstall(int a0, int a1) { delegate.verifyPendingInstall(a0, a1); }
    @Override public android.content.pm.PackageInfo getPackageInfo(android.content.pm.VersionedPackage a0, int a1) throws NameNotFoundException {
        String name = a0 == null ? null : a0.getPackageName();
        android.content.pm.VersionedPackage mapped =
                COMPAT_PACKAGE.equals(name)
                        ? new android.content.pm.VersionedPackage(
                                realPackage, a0.getLongVersionCode())
                        : a0;
        PackageInfo info = delegate.getPackageInfo(mapped, a1);
        if (COMPAT_PACKAGE.equals(name) || realPackage.equals(name)) {
            return compatInfo(info);
        }
        return info;
    }
    @Override public List<PermissionInfo> queryPermissionsByGroup(String a0, int a1)
            throws NameNotFoundException { return delegate.queryPermissionsByGroup(a0, a1); }
    @Override public List<ResolveInfo> queryIntentServices(Intent a0, int a1) {
        return delegate.queryIntentServices(a0, a1);
    }
    @Override public List<android.content.pm.PermissionGroupInfo> getAllPermissionGroups(int a0) { return delegate.getAllPermissionGroups(a0); }
    @Override public List<ApplicationInfo> getInstalledApplications(int a0) {
        List<ApplicationInfo> list = delegate.getInstalledApplications(a0);
        for (int i = 0; i < list.size(); i++) {
            if (realPackage.equals(list.get(i).packageName)) {
                list.set(i, compatInfo(list.get(i)));
            }
        }
        return list;
    }
    @Override public List<PackageInfo> getInstalledPackages(int a0) {
        List<PackageInfo> list = delegate.getInstalledPackages(a0);
        for (PackageInfo info : list) {
            if (realPackage.equals(info.packageName)) compatInfo(info);
        }
        return list;
    }
    @Override public List<PackageInfo> getPackagesHoldingPermissions(String[] a0, int a1) { return delegate.getPackagesHoldingPermissions(a0, a1); }
    @Override public List<PackageInfo> getPreferredPackages(int a0) { return delegate.getPreferredPackages(a0); }
    @Override public List<android.content.pm.SharedLibraryInfo> getSharedLibraries(int a0) { return delegate.getSharedLibraries(a0); }
    @Override public List<ResolveInfo> queryBroadcastReceivers(Intent a0, int a1) { return delegate.queryBroadcastReceivers(a0, a1); }
    @Override public List<android.content.pm.ProviderInfo> queryContentProviders(String a0, int a1, int a2) { return delegate.queryContentProviders(a0, a1, a2); }
    @Override public List<android.content.pm.InstrumentationInfo> queryInstrumentation(String a0, int a1) { return delegate.queryInstrumentation(a0, a1); }
    @Override public List<ResolveInfo> queryIntentActivities(Intent a0, int a1) { return delegate.queryIntentActivities(a0, a1); }
    @Override public List<ResolveInfo> queryIntentActivityOptions(android.content.ComponentName a0, Intent[] a1, Intent a2, int a3) { return delegate.queryIntentActivityOptions(a0, a1, a2, a3); }
    @Override public List<ResolveInfo> queryIntentContentProviders(Intent a0, int a1) { return delegate.queryIntentContentProviders(a0, a1); }
}
