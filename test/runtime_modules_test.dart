import 'package:flutter_test/flutter_test.dart';
import 'package:duanju_app/runtime_modules.dart';

void main() {
  final catalog = <String, dynamic>{
    'schema': 1,
    'modules': [
      {
        'id': 'jar',
        'packageName': 'com.jiaguoliang.candy.runtime.jar',
        'compatibilityId': 'candy-jar-spider-v1',
        'versionCode': 100,
        'versionName': '1.0.0',
        'artifacts': [
          {
            'abi': 'universal',
            'minSdk': 24,
            'size': 1234567,
            'sha256': 'abc',
            'url': 'https://example.com/runtime-jar-1.0.0.apk',
          },
        ],
      },
      {
        'id': 'python',
        'packageName': 'com.jiaguoliang.candy.runtime.python',
        'compatibilityId': 'candy-python-v1',
        'versionCode': 100,
        'versionName': '1.0.0',
        'artifacts': [
          {
            'abi': 'arm64-v8a',
            'minSdk': 24,
            'size': 1,
            'sha256': 'def',
            'url': 'https://example.com/runtime-python.apk',
          },
        ],
      },
    ],
  };

  RuntimeCatalogModule? select({
    String compatibilityId = jarRuntimeCompatibilityId,
    List<String> abis = const ['arm64-v8a'],
    int sdk = 34,
  }) => selectRuntimeCatalogModule(
    catalog,
    moduleId: jarRuntimeModuleId,
    compatibilityId: compatibilityId,
    packageName: jarRuntimePackageName,
    supportedAbis: abis,
    sdkInt: sdk,
  );

  test('universal 包任意 ABI 可选', () {
    final module = select(abis: const ['armeabi-v7a']);
    expect(module?.versionName, '1.0.0');
    expect(module?.abi, 'universal');
  });

  test('compatibilityId 对不上当没发布', () {
    expect(select(compatibilityId: 'candy-jar-spider-v2'), isNull);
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
}
