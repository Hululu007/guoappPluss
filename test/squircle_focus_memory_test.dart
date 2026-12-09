import 'package:duanju_app/ui/v3/focus_memory.dart';
import 'package:duanju_app/ui/v3/squircle.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('squircle path stays in rect and hugs corner tighter than circle', () {
    const rect = Rect.fromLTWH(0, 0, 100, 150);
    final path = squirclePath(rect, 14);
    expect(path.getBounds(), rect);
    // 对角线方向：超椭圆比普通圆角更贴角落，(3,3) 应在路径内，
    // 普通 r=14 圆角在该点在路径外。
    expect(path.contains(const Offset(3, 3)), isTrue);
    expect(path.contains(const Offset(0.5, 0.5)), isFalse);
    // 直角退化与超大半径夹取不抛错。
    expect(squirclePath(rect, 0).getBounds(), rect);
    expect(squirclePath(rect, 999).getBounds(), rect);
  });

  test('focus memory records row item and offset', () {
    TvFocusMemory.record('热门', 'drama-1');
    TvFocusMemory.recordOffset('热门', 320);
    expect(TvFocusMemory.recall('热门'), 'drama-1');
    expect(TvFocusMemory.offsetOf('热门'), 320);
    expect(TvFocusMemory.offsetOf('不存在'), 0);
    // 同一卡片节点池复用，还焦才找得到。
    expect(
      identical(
        TvFocusMemory.nodeFor('热门', 'drama-1'),
        TvFocusMemory.nodeFor('热门', 'drama-1'),
      ),
      isTrue,
    );
    // 未挂载的节点还焦失败，调用方走默认落点。
    expect(TvFocusMemory.restore('热门'), isFalse);
  });
}
