import 'package:flutter_test/flutter_test.dart';
import 'package:duanju_app/models.dart';
import 'package:duanju_app/ranking_models.dart';

Drama drama(String id, {String heat = ''}) =>
    Drama(id: id, source: 'hongguo', title: '剧$id', heat: heat);

void main() {
  test('热度万亿换算', () {
    expect(heatValue(drama('1', heat: '7129万')), 71290000);
    expect(heatValue(drama('2', heat: '1.2亿')), 120000000);
    expect(heatValue(drama('3')), 0);
  });
}
