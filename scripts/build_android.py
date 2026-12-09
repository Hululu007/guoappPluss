import argparse
import os
import platform
import shutil
import subprocess
import sys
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
abi_args = [item for abi in options.abi or [] for item in ['--abi', abi]]
subprocess.run([sys.executable, str(root / 'scripts' / 'build_native.py'), '--platform', 'android', *abi_args],
               cwd=root, env=env, check=True)
subprocess.run([flutter, 'pub', 'get'], cwd=root, env=env, check=True)
targets = {'arm64-v8a': 'android-arm64', 'armeabi-v7a': 'android-arm', 'x86_64': 'android-x64'}
for device in options.device or ['mobile', 'tv']:
    # 电视端不需要模拟器包，只出两种真机架构。
    abis = [abi for abi in (options.abi or ['arm64-v8a', 'armeabi-v7a', 'x86_64'])
            if not (device == 'tv' and abi == 'x86_64')]
    build_args = [flutter, 'build', 'apk', '--release', '--split-per-abi', '--no-pub',
                  '--flavor', device, f'--dart-define=GUOAPP_FLAVOR={device}',
                  *app.flutter_arguments]
    build_args += ['--target-platform', ','.join(targets[abi] for abi in abis)]
    subprocess.run(build_args, cwd=root, env=env, check=True)
    subprocess.run([sys.executable, str(root / 'scripts' / 'package_release.py'),
                    '--platform', 'android', '--device', device,
                    *[item for abi in abis for item in ['--abi', abi]]],
                   cwd=root, env=env, check=True)
