import 'package:flutter_test/flutter_test.dart';
import 'package:duanju_app/runtime_modules.dart';

void main() {
  final catalog = <String, dynamic>{
    'schema': 1,
    'modules': [
      {
        'id': 'js',
        'packageName': 'com.jiaguoliang.candy.runtime.js',
        'compatibilityId': 'candy-js-spider-v1',
        'versionCode': 100,
        'versionName': '1.0.0',
        'artifacts': [
          {
            'abi': 'universal',
            'minSdk': 24,
            'size': 1234567,
            'sha256': '${'a' * 64}',
            'url': 'https://github.com/jiaguoliang2022/guoapp/releases/download/runtime/runtime-js-1.0.0.apk',
            'mirrors': [
              'https://gh-proxy.com/https://github.com/jiaguoliang2022/guoapp/releases/download/runtime/runtime-js-1.0.0.apk',
            ],
          },
        ],
      },
      {
        'id': 'python',
        'packageName': 'com.jiaguoliang.candy.runtime.python',
        'compatibilityId': 'candy-python-spider-v1',
        'versionCode': 100,
        'versionName': '1.0.0',
        'artifacts': [
          {
            'abi': 'arm64-v8a',
            'minSdk': 24,
            'size': 1,
            'sha256': '${'b' * 64}',
            'url': 'https://example.com/runtime-python.apk',
          },
        ],
      },
    ],
  };

  RuntimeCatalogModule? select({
    String compatibilityId = jsRuntimeCompatibilityId,
    List<String> abis = const ['arm64-v8a'],
    int sdk = 34,
  }) => selectRuntimeCatalogModule(
    catalog,
    moduleId: jsRuntimeModuleId,
    compatibilityId: compatibilityId,
    packageName: jsRuntimePackageName,
    supportedAbis: abis,
    sdkInt: sdk,
  );

  test('universal 包任意 ABI 可选', () {
    final module = select(abis: const ['armeabi-v7a']);
    expect(module?.versionName, '1.0.0');
    expect(module?.abi, 'universal');
  });

  test('compatibilityId 对不上当没发布', () {
    expect(select(compatibilityId: 'candy-js-spider-v2'), isNull);
  });

  test('minSdk 高于本机不选', () {
    expect(select(sdk: 23), isNull);
  });

  test('python 按 ABI 选包', () {
    final module = selectRuntimeCatalogModule(
      catalog,
      moduleId: pythonRuntimeModuleId,
      compatibilityId: pythonRuntimeCompatibilityId,
      packageName: pythonRuntimePackageName,
      supportedAbis: const ['arm64-v8a', 'armeabi-v7a'],
      sdkInt: 34,
    );
    expect(module?.abi, 'arm64-v8a');
    final none = selectRuntimeCatalogModule(
      catalog,
      moduleId: pythonRuntimeModuleId,
      compatibilityId: pythonRuntimeCompatibilityId,
      packageName: pythonRuntimePackageName,
      supportedAbis: const ['x86_64'],
      sdkInt: 34,
    );
    expect(none, isNull);
  });

  test('下载线路加速源在前直连兜底且去重', () {
    final module = select();
    final routes = module!.downloadRoutes;
    // catalog 自带 mirrors 第一，其余派生加速源随后，直连最后。
    expect(routes.first, startsWith('https://gh-proxy.com/'));
    expect(routes[1], startsWith('https://ghproxy.imciel.com/'));
    expect(routes.last, module.url);
    expect(routes.toSet().length, routes.length);
    // 非 GitHub 地址不派生加速源。
    expect(runtimeDownloadRoutes('https://example.com/a.apk'), [
      'https://example.com/a.apk',
    ]);
  });
}
