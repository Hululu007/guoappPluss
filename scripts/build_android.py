import argparse
import os
import platform
import shutil
import subprocess
import sys
import zipfile
from pathlib import Path

from app_build import app

root = Path(__file__).resolve().parents[1]
parser = argparse.ArgumentParser()
parser.add_argument('--abi', action='append', choices=['arm64-v8a', 'armeabi-v7a', 'x86_64'])
parser.add_argument('--device', action='append', choices=['mobile', 'tv'])
options = parser.parse_args()
env = os.environ.copy()
if platform.system() == 'Darwin':
    env['LANG'] = 'en_US.UTF-8'
    env['LC_ALL'] = 'en_US.UTF-8'
env.setdefault('GOPROXY', 'https://goproxy.cn,direct')
env.setdefault('GOSUMDB', 'off')
flutter = shutil.which('flutter')
if not flutter:
    raise SystemExit('请先将 Flutter SDK 的 bin 目录加入 PATH。')
# 原生核心里埋了更新包 slug（guoapp / guoapp-tv），靠环境变量
# GUOAPP_FLAVOR 在编译期注入。只编一次且不带 flavor 时，电视包
# 应用内更新会下到手机包覆盖自己，遥控形态随之丢失；故按
# device 分别编原生库，切换 device 时重编。
_native_flavor = None


def build_native(device, abis):
    global _native_flavor
    if _native_flavor == device:
        return
    native_env = dict(env, GUOAPP_FLAVOR=device)
    args = [item for abi in abis for item in ['--abi', abi]]
    subprocess.run([sys.executable, str(root / 'scripts' / 'build_native.py'),
                    '--platform', 'android', *args],
                   cwd=root, env=native_env, check=True)
    _native_flavor = device
subprocess.run([flutter, 'pub', 'get'], cwd=root, env=env, check=True)
targets = {'arm64-v8a': 'android-arm64', 'armeabi-v7a': 'android-arm', 'x86_64': 'android-x64'}
# Chaquopy 要求 ndk.abiFilters，而 Flutter 的 --split-per-abi 注入的
# splits abi filters 与之冲突（AGP 直接报错）。改为逐 ABI 构建：
# 每次构建前把目标写到 build/guoapp-abi-filters.txt（格式
# <flavor>:<abi>，Gradle 配置期校验并打印自证），Gradle 读它
# 把 abiFilters 收窄到单个 ABI；产物改回 split-per-abi 时代的命名
# app-{device}-{abi}-release.apk，package_release.py 与最终分包产物
# 命名（guoapp[-tv]-{version}-{abi}.apk）保持不变。
abi_filter_file = root / 'build' / 'guoapp-abi-filters.txt'
apk_folder = root / 'build' / 'app' / 'outputs' / 'flutter-apk'
try:
    for device in options.device or ['mobile', 'tv']:
        # 电视端不需要模拟器包，只出两种真机架构。
        abis = [abi for abi in (options.abi or ['arm64-v8a', 'armeabi-v7a', 'x86_64'])
                if not (device == 'tv' and abi == 'x86_64')]
        build_native(device, abis)
        for abi in abis:
            abi_filter_file.parent.mkdir(parents=True, exist_ok=True)
            abi_filter_file.write_text(f'{device}:{abi}', encoding='utf-8')
            generic = apk_folder / f'app-{device}-release.apk'
            staged = apk_folder / f'app-{device}-{abi}-release.apk'
            for stale in (generic, staged):
                if stale.exists():
                    stale.unlink()
            build_args = [flutter, 'build', 'apk', '--release', '--no-pub',
                          '--flavor', device, f'--dart-define=GUOAPP_FLAVOR={device}',
                          *app.flutter_arguments,
                          '--target-platform', targets[abi]]
            subprocess.run(build_args, cwd=root, env=env, check=True)
            if not generic.is_file():
                raise SystemExit('缺少 APK：' + str(generic))
            with zipfile.ZipFile(generic) as archive:
                packaged = {name.split('/')[1] for name in archive.namelist()
                            if name.startswith('lib/') and len(name.split('/')) > 2}
            foreign = packaged & (set(targets) - {abi})
            if foreign:
                raise SystemExit(f'{device} {abi} 包混入其他 ABI 原生库：'
                                 + ', '.join(sorted(foreign)))
            # 只查混入不查目标存在时，目标 ABI 原生库整包缺失（空 lib/
            # 或 abiFilters 收窄错位）也会静默通过，装到真机才崩。
            if abi not in packaged:
                raise SystemExit(f'{device} {abi} 包缺少目标 ABI 原生库'
                                 f'（包内 lib/ 下只有：'
                                 + (', '.join(sorted(packaged)) or '无') + '）')
            print(f'[guoapp] {device} {abi} 原生库校验通过', flush=True)
            shutil.copy2(generic, staged)
        subprocess.run([sys.executable, str(root / 'scripts' / 'package_release.py'),
                        '--platform', 'android', '--device', device,
                        *[item for abi in abis for item in ['--abi', abi]]],
                       cwd=root, env=env, check=True)
finally:
    # 不留残留，避免之后本地直接 flutter build/run 被收窄到单个 ABI。
    abi_filter_file.unlink(missing_ok=True)
