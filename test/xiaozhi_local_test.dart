import 'package:duanju_app/xiaozhi/xiaozhi_agent.dart';
import 'package:duanju_app/xiaozhi/xiaozhi_local.dart';
import 'package:duanju_app/xiaozhi/xiaozhi_persona.dart';
import 'package:duanju_app/xiaozhi/xiaozhi_search.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('compact 16字压缩', () {
    test('短句原样', () {
      expect(XiaozhiAgent.compact('下一集'), '下一集');
    });
    test('带题材推荐句发题材词', () {
      expect(XiaozhiAgent.compact('推荐一部玄幻的'), '玄幻');
    });
    test('长句提取关键词且不超过16字', () {
      final wire = XiaozhiAgent.compact('帮我推荐一部不要霸总的甜宠短剧吧，我想看甜一点的');
      expect(wire.length, lessThanOrEqualTo(16));
      expect(wire, isNotEmpty);
    });
  });

  group('episodeNumber 集数解析', () {
    test('阿拉伯数字', () {
      expect(XiaozhiLocal.episodeNumber('播放第5集'), 5);
    });
    test('中文数字', () {
      expect(XiaozhiLocal.episodeNumber('刚才那部第五集'), 5);
      expect(XiaozhiLocal.episodeNumber('第一百零五集'), 105);
      expect(XiaozhiLocal.episodeNumber('第十二集'), 12);
    });
    test('无集数返回空', () {
      expect(XiaozhiLocal.episodeNumber('换一部'), isNull);
    });
  });

  group('同音容错', () {
    test('题材和指令同音错字纠正', () {
      expect(XiaozhiSearch.fixHomophones('推见一部甜冲的'), '推荐一部甜宠的');
      expect(XiaozhiSearch.fixHomophones('赞停'), '暂停');
      expect(XiaozhiSearch.fixHomophones('来点蒙宝休仙'), '来点萌宝修仙');
      expect(XiaozhiSearch.fixHomophones('正常句子不动'), '正常句子不动');
    });
    test('compact 先纠同音再提取', () {
      expect(XiaozhiAgent.compact('推见一部悬幻的'), '玄幻');
    });
    test('口语转标签方向正确', () {
      expect(XiaozhiSearch.normalizeKeyword('虐一点的'), '虐恋');
      expect(XiaozhiSearch.normalizeKeyword('不要虐'), '甜宠');
      expect(XiaozhiSearch.normalizeKeyword('霸总'), '总裁');
      expect(XiaozhiSearch.normalizeKeyword('甜冲'), '甜宠');
    });
    test('口语网络词转标签', () {
      expect(XiaozhiSearch.normalizeKeyword('想磕糖'), '甜宠');
      expect(XiaozhiSearch.normalizeKeyword('不要刀我'), '甜宠');
      expect(XiaozhiSearch.normalizeKeyword('发刀的'), '虐恋');
      expect(XiaozhiSearch.normalizeKeyword('带劲的'), '爽剧');
      expect(XiaozhiAgent.compact('整一部带劲的'), '带劲');
    });
    test('确认回话扩充例子都认', () {
      for (final word in [
        'OK',
        'ok',
        '欧克',
        '好的',
        '好',
        '好嘞',
        '可以',
        '阔以',
        '行',
        '行吧',
        '好吧',
        '嗯',
        '嗯嗯',
        '对',
        '是的',
        '没问题',
        '成',
        '中',
        '要得',
        '就这个',
        '就它了',
        '就这部',
        '来吧',
        '播吧',
        '打开吧',
        '听你的',
        '你看着办',
        '好的就这个',
        '好就这部',
        '可以播吧',
        '好好好',
        '对对对',
        '好的。',
        '可以！',
      ]) {
        expect(XiaozhiLocal.isConfirmation(word), isTrue, reason: word);
      }
    });
    test('不是确认的不误认', () {
      for (final word in [
        '可以吗',
        '好看',
        '随便',
        '谢谢',
        '不错',
        '哦',
        '知道了',
        '嗯？',
        '不要',
        '换一个',
        '推荐一部甜宠',
        '',
      ]) {
        expect(XiaozhiLocal.isConfirmation(word), isFalse, reason: word);
      }
    });
    test('否定回话都认且不与确认混', () {
      for (final word in [
        '不要',
        '不行',
        '不好',
        '不是这个',
        '没兴趣',
        '不想看',
        '再看看',
        '换一批',
        '算了',
        '算了吧',
      ]) {
        expect(XiaozhiLocal.isRejection(word), isTrue, reason: word);
        expect(XiaozhiLocal.isConfirmation(word), isFalse, reason: word);
      }
      expect(XiaozhiLocal.isRejection('好的'), isFalse);
    });
    test('提示词带版本号和容错规则', () {
      expect(XiaozhiPersona.prompt, contains(XiaozhiPersona.version));
      expect(XiaozhiPersona.prompt, contains('打错字和口语容错'));
      expect(XiaozhiPersona.prompt, contains('确认与否定'));
      expect(XiaozhiPersona.prompt, contains('两个朋友在聊天'));
      expect(XiaozhiPersona.prompt, contains('严禁客服腔'));
      expect(XiaozhiPersona.prompt, contains('朋友聊天例子'));
      expect(XiaozhiPersona.prompt, contains('真帮忙，不表演帮忙'));
      expect(XiaozhiPersona.prompt, contains('有自己的判断和偏好'));
      expect(XiaozhiPersona.prompt, contains('先自己想办法再开口问'));
      expect(XiaozhiPersona.prompt, contains('不要虐→甜宠'));
      expect(XiaozhiPersona.prompt, contains('发刀→虐恋'));
      // 已删语音输入：提示词不再假设用户说话/回复被念出来。
      expect(XiaozhiPersona.prompt, isNot(contains('听错和口语容错')));
      expect(XiaozhiPersona.prompt, isNot(contains('语音念出来')));
    });
  });
}
