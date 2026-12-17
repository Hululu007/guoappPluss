import 'package:duanju_app/app_updater.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('Windows 升级助手：等进程退出、静默安装、自动重启', () {
    final script = windowsUpdateHelperScript();
    expect(script, contains('Wait-Process -Id \$WaitPid'));
    expect(script, contains('/VERYSILENT'));
    expect(script, contains('/SUPPRESSMSGBOXES'));
    expect(script, contains('Expand-Archive'));
    expect(script, contains("'userdata'"));
    expect(script, contains('Start-Process -FilePath \$Exe'));
  });
}
