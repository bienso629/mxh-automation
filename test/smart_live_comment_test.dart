import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:agent_mxh_auto/core/services/smart_autoclicker_service.dart';
import 'package:agent_mxh_auto/core/services/smart_live_comment_service.dart';

const String _facebookFeedPostXml = '''
<?xml version='1.0' encoding='UTF-8' standalone='yes' ?>
<hierarchy rotation="0">
  <node index="0" class="android.widget.FrameLayout" bounds="[0,0][1080,1920]">
    <node text="17:04" class="android.widget.TextView" bounds="[30,10][120,60]" />
    <node text="aFamily.vn" class="android.widget.TextView" clickable="true" bounds="[140,260][420,315]" />
    <node text="2h" class="android.widget.TextView" bounds="[140,320][210,360]" />
    <node text="Xót xa cảnh bé trai lớp 9 tử vong vì hóc xương cá, bác sĩ khuyến cáo phụ huynh tuyệt đối không dùng mẹo dân gian" class="android.widget.TextView" bounds="[36,380][1044,540]" />
    <node text="1.2K" class="android.widget.TextView" bounds="[40,1260][150,1300]" />
    <node text="345 bình luận" class="android.widget.TextView" bounds="[700,1260][1020,1300]" />
    <node text="Like" content-desc="Like" class="android.widget.Button" clickable="true" bounds="[30,1320][350,1410]" />
    <node text="Comment" content-desc="Comment" class="android.widget.Button" clickable="true" bounds="[360,1320][720,1410]" />
    <node text="Share" content-desc="Share" class="android.widget.Button" clickable="true" bounds="[730,1320][1050,1410]" />
  </node>
</hierarchy>
''';

const String _facebookSponsoredXml = '''
<?xml version='1.0' encoding='UTF-8' standalone='yes' ?>
<hierarchy rotation="0">
  <node index="0" class="android.widget.FrameLayout" bounds="[0,0][1080,1920]">
    <node text="Shop Thời Trang Sale 70%" class="android.widget.TextView" bounds="[140,260][600,315]" />
    <node text="Được tài trợ" class="android.widget.TextView" bounds="[140,320][320,360]" />
    <node text="Mua ngay áo khoác giảm giá cực sốc hôm nay miễn phí vận chuyển" class="android.widget.TextView" bounds="[36,380][1044,500]" />
    <node text="Comment" content-desc="Comment" class="android.widget.Button" clickable="true" bounds="[360,1320][720,1410]" />
  </node>
</hierarchy>
''';

const String _facebookStoriesOnlyXml = '''
<?xml version='1.0' encoding='UTF-8' standalone='yes' ?>
<hierarchy rotation="0">
  <node index="0" class="android.widget.FrameLayout" bounds="[0,0][1080,1920]">
    <node text="What's on your mind?" class="android.widget.TextView" bounds="[140,220][800,300]" />
    <node text="Create story" class="android.widget.TextView" bounds="[60,420][320,760]" />
  </node>
</hierarchy>
''';

const String _tiktokVerticalVideoXml = '''
<?xml version='1.0' encoding='UTF-8' standalone='yes' ?>
<hierarchy rotation="0">
  <node index="0" class="android.widget.FrameLayout" bounds="[0,0][1080,1920]">
    <node content-desc="Read or add comments. 842 comments" class="android.widget.ImageView" clickable="true" bounds="[940,1080][1060,1200]" />
    <node text="@bepnhagau" class="android.widget.TextView" bounds="[36,1440][420,1500]" />
    <node text="Cách làm sườn xào chua ngọt mềm mọng nước chỉ mất 15 phút chuẩn vị cơm nhà" class="android.widget.TextView" bounds="[36,1510][860,1660]" />
  </node>
</hierarchy>
''';

const String _commentSheetOpenEmptyXml = '''
<?xml version='1.0' encoding='UTF-8' standalone='yes' ?>
<hierarchy rotation="0">
  <node index="0" class="android.widget.FrameLayout" bounds="[0,0][1080,1920]">
    <node text="Comment as Minh Anh..." class="android.widget.EditText" editable="true" clickable="true" bounds="[40,1740][900,1850]" />
  </node>
</hierarchy>
''';

String _commentSheetTypedXml(String typed) => '''
<?xml version='1.0' encoding='UTF-8' standalone='yes' ?>
<hierarchy rotation="0">
  <node index="0" class="android.widget.FrameLayout" bounds="[0,0][1080,1920]">
    <node text="$typed" class="android.widget.EditText" editable="true" clickable="true" bounds="[40,1140][900,1250]" />
    <node content-desc="Send" class="android.widget.ImageView" clickable="true" bounds="[930,1140][1050,1250]" />
  </node>
</hierarchy>
''';

void main() {
  group('SmartLiveCommentService XML extraction & sanitization', () {
    test('trích xuất đúng bài viết Facebook + tọa độ nút Comment và lọc sạch UI chrome', () {
      final ctx = SmartLiveCommentService.extractVisiblePostContextFromXml(
        xmlContent: _facebookFeedPostXml,
        platformId: 'facebook',
        screenWidth: 1080,
        screenHeight: 1920,
      );

      expect(ctx.isEligiblePost, isTrue);
      expect(ctx.postSummary, contains('aFamily.vn'));
      expect(ctx.postSummary, contains('hóc xương cá'));
      expect(ctx.postSummary, isNot(contains('1.2K')));
      expect(ctx.postSummary, isNot(contains('345 bình luận')));
      expect(ctx.commentButton, isNotNull);
      expect(ctx.commentButton!.left, 360);
      expect(ctx.commentButton!.top, 1320);
      expect(ctx.fingerprint, isNotEmpty);
    });

    test('tự động bỏ qua bài Quảng cáo / Được tài trợ (Sponsored)', () {
      final ctx = SmartLiveCommentService.extractVisiblePostContextFromXml(
        xmlContent: _facebookSponsoredXml,
        platformId: 'facebook',
        screenWidth: 1080,
        screenHeight: 1920,
      );

      expect(ctx.isEligiblePost, isFalse);
      expect(ctx.skipReason, contains('Sponsored'));
    });

    test('bỏ qua màn hình Stories / Menu khi không có nút Comment', () {
      final ctx = SmartLiveCommentService.extractVisiblePostContextFromXml(
        xmlContent: _facebookStoriesOnlyXml,
        platformId: 'facebook',
        screenWidth: 1080,
        screenHeight: 1920,
      );

      expect(ctx.isEligiblePost, isFalse);
      expect(ctx.commentButton, isNull);
    });

    test('đọc được caption video TikTok dọc nằm dưới nút Comment bên phải', () {
      final ctx = SmartLiveCommentService.extractVisiblePostContextFromXml(
        xmlContent: _tiktokVerticalVideoXml,
        platformId: 'tiktok',
        screenWidth: 1080,
        screenHeight: 1920,
      );

      expect(ctx.isEligiblePost, isTrue);
      expect(ctx.postSummary, contains('@bepnhagau'));
      expect(ctx.postSummary, contains('sườn xào chua ngọt'));
      expect(ctx.commentButton, isNotNull);
      expect(ctx.commentButton!.left, 940);
    });

    test('sanitizeAiCommentOutput xử lý sạch dấu ngoặc, tiền tố, emoji và SKIP', () {
      expect(
        SmartLiveCommentService.sanitizeAiCommentOutput('Bình luận: "Thương bé quá, nhà có trẻ nhỏ ăn cá phải lọc thật kỹ thôi 😢"'),
        'Thương bé quá, nhà có trẻ nhỏ ăn cá phải lọc thật kỹ thôi',
      );
      expect(SmartLiveCommentService.sanitizeAiCommentOutput('SKIP'), isNull);
      expect(SmartLiveCommentService.sanitizeAiCommentOutput('SKIP: bài quảng cáo'), isNull);
      expect(SmartLiveCommentService.sanitizeAiCommentOutput('BỎ QUA'), isNull);
    });
  });

  group('SmartLiveCommentService live ADB execution', () {
    test('đọc bài thật -> gọi AI -> bấm Comment -> focus EditText -> gõ UTF-8 -> bấm Send -> quay về feed', () async {
      final executedArgs = <String>[];
      int dumpStage = 0;
      const aiGenerated = 'Thương quá, nhà có con nhỏ ăn cá phải gỡ xương thật kỹ mới yên tâm được';

      Future<ProcessResult> fakeAdb(String exe, List<String> args) async {
        final joined = args.join(' ');
        executedArgs.add(joined);
        if (joined.contains('wm size')) {
          return ProcessResult(0, 0, 'Physical size: 1080x1920\n', '');
        }
        if (joined.contains('cat /sdcard/mxh_live_comment_ui.xml')) {
          dumpStage++;
          if (dumpStage == 1) {
            return ProcessResult(0, 0, _facebookFeedPostXml, '');
          }
          if (dumpStage == 2) {
            return ProcessResult(0, 0, _commentSheetOpenEmptyXml, '');
          }
          if (dumpStage == 3) {
            return ProcessResult(0, 0, _commentSheetTypedXml(aiGenerated), '');
          }
          // Lần dump thứ 4 sau BACK: đã quay về feed (không còn EditText) -> không bấm BACK lần 2
          return ProcessResult(0, 0, _facebookFeedPostXml, '');
        }
        if (joined.contains('ime list -s')) {
          return ProcessResult(0, 0, 'com.android.adbkeyboard/.AdbIME\ncom.google.android.inputmethod.latin/com.android.inputmethod.latin.LatinIME\n', '');
        }
        if (joined.contains('default_input_method')) {
          return ProcessResult(0, 0, 'com.google.android.inputmethod.latin/com.android.inputmethod.latin.LatinIME\n', '');
        }
        return ProcessResult(0, 0, '', '');
      }

      String? receivedPostContext;
      String? receivedPersona;
      int aiCallCount = 0;

      final service = SmartLiveCommentService(
        commandRunner: fakeAdb,
        commentGeneratorOverride: ({
          required String platformId,
          required String postContext,
          String? personaDescription,
          String? styleHint,
          required List<String> previousComments,
        }) async {
          aiCallCount++;
          receivedPostContext = postContext;
          receivedPersona = personaDescription;
          return aiGenerated;
        },
      );

      final seenFingerprints = <String>{};
      final previousComments = <String>[];

      final res = await service.executeLiveContextualCommentOnDevice(
        adbExe: 'adb',
        serial: 'emulator-5554',
        platformId: 'facebook',
        personaDescription: 'Minh Anh (26 tuổi, Nữ, yêu bếp núc)',
        seenPostFingerprints: seenFingerprints,
        previousComments: previousComments,
        recordHistory: false,
        stepDelay: const Duration(milliseconds: 5),
      );

      expect(res.commented, isTrue);
      expect(res.commentText, aiGenerated);
      expect(res.typingMethod, 'adb_keyboard_b64');
      expect(receivedPostContext, contains('hóc xương cá'));
      expect(receivedPersona, contains('Minh Anh'));
      expect(previousComments, [aiGenerated]);
      expect(seenFingerprints, isNotEmpty);

      // Kiểm tra đúng tọa độ bấm Comment (540, 1365), EditText (470, 1795), broadcast UTF-8 base64, bấm Send (990, 1195), và đúng 1 lần BACK
      expect(executedArgs.any((c) => c.contains('input tap 540 1365')), isTrue);
      expect(executedArgs.any((c) => c.contains('input tap 470 1795')), isTrue);
      final expectedB64 = base64Encode(utf8.encode(aiGenerated));
      expect(executedArgs.any((c) => c.contains('ADB_INPUT_B64 --es msg $expectedB64')), isTrue);
      expect(executedArgs.any((c) => c.contains('input tap 990 1195')), isTrue);
      expect(executedArgs.where((c) => c.contains('input keyevent 4')).length, 1);

      // Gọi lại trên CÙNG bài viết -> bỏ qua ngay, không gọi AI lần 2
      dumpStage = 0;
      final duplicateRes = await service.executeLiveContextualCommentOnDevice(
        adbExe: 'adb',
        serial: 'emulator-5554',
        platformId: 'facebook',
        seenPostFingerprints: seenFingerprints,
        previousComments: previousComments,
        recordHistory: false,
        stepDelay: const Duration(milliseconds: 5),
      );
      expect(duplicateRes.commented, isFalse);
      expect(duplicateRes.skipped, isTrue);
      expect(aiCallCount, 1);
    });

    test('AI trả về SKIP -> bỏ qua gọn gàng, không mở khung bình luận', () async {
      final executedArgs = <String>[];
      Future<ProcessResult> fakeAdb(String exe, List<String> args) async {
        final joined = args.join(' ');
        executedArgs.add(joined);
        if (joined.contains('wm size')) {
          return ProcessResult(0, 0, 'Physical size: 1080x1920\n', '');
        }
        if (joined.contains('cat /sdcard/mxh_live_comment_ui.xml')) {
          return ProcessResult(0, 0, _facebookFeedPostXml, '');
        }
        return ProcessResult(0, 0, '', '');
      }

      final service = SmartLiveCommentService(
        commandRunner: fakeAdb,
        commentGeneratorOverride: ({
          required String platformId,
          required String postContext,
          String? personaDescription,
          String? styleHint,
          required List<String> previousComments,
        }) async =>
            'SKIP',
      );

      final res = await service.executeLiveContextualCommentOnDevice(
        adbExe: 'adb',
        serial: 'emulator-5554',
        platformId: 'facebook',
        seenPostFingerprints: <String>{},
        previousComments: <String>[],
        recordHistory: false,
        stepDelay: const Duration(milliseconds: 5),
      );

      expect(res.commented, isFalse);
      expect(res.skipped, isTrue);
      expect(executedArgs.any((c) => c.contains('input tap')), isFalse);
    });

    test('hủy gửi an toàn nếu ô EditText vẫn giữ placeholder sau clipboard paste', () async {
      final executedArgs = <String>[];
      int dumpStage = 0;

      Future<ProcessResult> fakeAdb(String exe, List<String> args) async {
        final joined = args.join(' ');
        executedArgs.add(joined);
        if (joined.contains('wm size')) {
          return ProcessResult(0, 0, 'Physical size: 1080x1920\n', '');
        }
        if (joined.contains('cat /sdcard/mxh_live_comment_ui.xml')) {
          dumpStage++;
          if (dumpStage == 1) return ProcessResult(0, 0, _facebookFeedPostXml, '');
          if (dumpStage == 2) return ProcessResult(0, 0, _commentSheetOpenEmptyXml, '');
          if (dumpStage == 3) return ProcessResult(0, 0, _commentSheetOpenEmptyXml, '');
          return ProcessResult(0, 0, _facebookFeedPostXml, '');
        }
        if (joined.contains('ime list -s')) {
          return ProcessResult(0, 0, 'com.google.android.inputmethod.latin/.LatinIME\n', '');
        }
        return ProcessResult(0, 0, '', '');
      }

      final service = SmartLiveCommentService(
        commandRunner: fakeAdb,
        commentGeneratorOverride: ({
          required String platformId,
          required String postContext,
          String? personaDescription,
          String? styleHint,
          required List<String> previousComments,
        }) async =>
            'Cảm ơn thông tin cảnh báo rất hữu ích cho phụ huynh',
      );

      final res = await service.executeLiveContextualCommentOnDevice(
        adbExe: 'adb',
        serial: 'emulator-5554',
        platformId: 'facebook',
        seenPostFingerprints: <String>{},
        previousComments: <String>[],
        recordHistory: false,
        stepDelay: const Duration(milliseconds: 5),
      );

      expect(res.commented, isFalse);
      expect(res.skipOrErrorReason, contains('chưa nhận được chữ tiếng Việt'));
      // Tuyệt đối không bấm Send hay Enter khi ô vẫn trống
      expect(executedArgs.any((c) => c.contains('input keyevent 66')), isFalse);
      expect(executedArgs.any((c) => c.contains('input tap 990 1195')), isFalse);
      // Vẫn đóng sheet an toàn bằng BACK
      expect(executedArgs.any((c) => c.contains('input keyevent 4')), isTrue);
    });

    test('hủy an toàn nếu bấm nút Comment nhưng khung EditText không mở ra (không chạm mù và không báo thành công giả)', () async {
      final executedArgs = <String>[];

      Future<ProcessResult> fakeAdb(String exe, List<String> args) async {
        final joined = args.join(' ');
        executedArgs.add(joined);
        if (joined.contains('wm size')) {
          return ProcessResult(0, 0, 'Physical size: 1080x1920\n', '');
        }
        // Luôn trả về màn hình feed (khung bình luận không mở)
        if (joined.contains('cat /sdcard/mxh_live_comment_ui.xml')) {
          return ProcessResult(0, 0, _facebookFeedPostXml, '');
        }
        return ProcessResult(0, 0, '', '');
      }

      final service = SmartLiveCommentService(
        commandRunner: fakeAdb,
        commentGeneratorOverride: ({
          required String platformId,
          required String postContext,
          String? personaDescription,
          String? styleHint,
          required List<String> previousComments,
        }) async =>
            'Thương quá, gia đình có trẻ nhỏ ăn cá cần chú ý gỡ kỹ xương',
      );

      final res = await service.executeLiveContextualCommentOnDevice(
        adbExe: 'adb',
        serial: 'emulator-5554',
        platformId: 'facebook',
        seenPostFingerprints: <String>{},
        previousComments: <String>[],
        recordHistory: false,
        stepDelay: const Duration(milliseconds: 5),
      );

      expect(res.commented, isFalse);
      expect(res.skipped, isTrue);
      expect(res.skipOrErrorReason, contains('Không mở được khung nhập bình luận'));
      // Tuyệt đối không chạm mù tọa độ đáy (454, 1786) và không bấm BACK khi khung chưa mở
      expect(executedArgs.any((c) => c.contains('input tap 454 1786')), isFalse);
      expect(executedArgs.any((c) => c.contains('input keyevent 4')), isFalse);
      expect(executedArgs.any((c) => c.contains('ADB_INPUT_B64')), isFalse);
    });
  });

  group('SmartAutoClickerService Hybrid Live AI Comment orchestration', () {
    test('tạm dừng Smart-AutoClicker -> AI đọc bài & bình luận ngữ cảnh -> tiếp tục chạy -> dừng gọn', () async {
      final events = <String>[];
      String lastReqId = '';
      String lastAction = 'GET_STATUS';
      String? startedScenarioName;
      int dumpStage = 0;
      const aiReply = 'Đọc mà thấy xót xa quá, gia đình có trẻ nhỏ cần đặc biệt cẩn thận khi ăn cá';

      Future<ProcessResult> fakeAdb(String exe, List<String> args) async {
        final joined = args.join(' ');

        if (joined.contains('pm list packages')) {
          return ProcessResult(0, 0, 'package:com.buzbuz.smartautoclicker\n', '');
        }
        if (joined.contains('dumpsys package')) {
          return ProcessResult(0, 0, 'RemoteControlReceiver com.buzbuz.smartautoclicker.remote.LIST_SCENARIOS', '');
        }
        if (joined.contains('settings get secure enabled_accessibility_services')) {
          return ProcessResult(0, 0, 'com.buzbuz.smartautoclicker/com.buzbuz.smartautoclicker.SmartAutoClickerService\n', '');
        }

        final reqIdx = args.indexOf('request_id');
        if (reqIdx != -1 && reqIdx + 1 < args.length) {
          lastReqId = args[reqIdx + 1];
        }

        if (joined.contains(SmartAutoClickerService.actionListScenarios)) {
          lastAction = 'LIST_SCENARIOS';
          events.add('LIST_SCENARIOS');
          return ProcessResult(0, 0, '', '');
        }
        if (joined.contains(SmartAutoClickerService.actionGetStatus)) {
          lastAction = 'GET_STATUS';
          return ProcessResult(0, 0, '', '');
        }
        if (joined.contains('RemoteControlLauncherActivity')) {
          lastAction = 'START_SCENARIO';
          final nameIdx = args.indexOf('scenario_name');
          if (nameIdx != -1 && nameIdx + 1 < args.length) {
            startedScenarioName = args[nameIdx + 1].replaceAll("'", '');
          }
          events.add('START_SCENARIO');
          return ProcessResult(0, 0, '', '');
        }
        if (joined.contains(SmartAutoClickerService.actionPauseScenario)) {
          lastAction = 'PAUSE_SCENARIO';
          events.add('PAUSE_SCENARIO');
          return ProcessResult(0, 0, '', '');
        }
        if (joined.contains(SmartAutoClickerService.actionResumeScenario)) {
          lastAction = 'RESUME_SCENARIO';
          events.add('RESUME_SCENARIO');
          return ProcessResult(0, 0, '', '');
        }
        if (joined.contains(SmartAutoClickerService.actionStopScenario)) {
          lastAction = 'STOP_SCENARIO';
          events.add('STOP_SCENARIO');
          return ProcessResult(0, 0, '', '');
        }
        if (joined.contains('cat /sdcard/Android/data/com.buzbuz.smartautoclicker/files/remote_status.json')) {
          final statusJson = jsonEncode({
            'ok': true,
            'requestId': lastReqId,
            'action': lastAction,
            'lastAction': lastAction,
            'timestampMs': DateTime.now().millisecondsSinceEpoch,
            'packageName': 'com.buzbuz.smartautoclicker',
            'accessibilityReady': true,
            'overlayPermissionGranted': true,
            'scenarioLoaded': lastAction != 'STOP_SCENARIO',
            'isDetecting': lastAction == 'START_SCENARIO' || lastAction == 'RESUME_SCENARIO' || lastAction == 'GET_STATUS',
            'activeScenarioId': 1,
            'activeScenarioName': startedScenarioName ?? 'Facebook Smart Like',
            'activeScenarioType': 'smart',
            'scenarios': [
              {'id': 1, 'name': 'Facebook Smart Like', 'type': 'smart', 'eventCount': 3},
            ],
          });
          return ProcessResult(0, 0, statusJson, '');
        }
        if (joined.contains('wm size')) {
          return ProcessResult(0, 0, 'Physical size: 1080x1920\n', '');
        }
        if (joined.contains('cat /sdcard/mxh_live_comment_ui.xml')) {
          dumpStage++;
          if (dumpStage == 1) return ProcessResult(0, 0, _facebookFeedPostXml, '');
          if (dumpStage == 2) return ProcessResult(0, 0, _commentSheetOpenEmptyXml, '');
          if (dumpStage == 3) return ProcessResult(0, 0, _commentSheetTypedXml(aiReply), '');
          return ProcessResult(0, 0, _facebookFeedPostXml, '');
        }
        if (joined.contains('ime list -s')) {
          return ProcessResult(0, 0, 'com.android.adbkeyboard/.AdbIME\n', '');
        }
        if (joined.contains('ADB_INPUT_B64')) {
          events.add('AI_TYPED_COMMENT');
          return ProcessResult(0, 0, '', '');
        }
        return ProcessResult(0, 0, '', '');
      }

      final liveCommentService = SmartLiveCommentService(
        commandRunner: fakeAdb,
        commentGeneratorOverride: ({
          required String platformId,
          required String postContext,
          String? personaDescription,
          String? styleHint,
          required List<String> previousComments,
        }) async =>
            aiReply,
      );

      final clickerService = SmartAutoClickerService(commandRunner: fakeAdb);

      final result = await clickerService.runScheduledScenario(
        serial: 'emulator-5554',
        adbExeOverride: 'adb',
        scenarioName: 'Facebook Smart Like + Comment',
        requestedActions: const ['scroll', 'like', 'comment', 'dismiss_popup'],
        commentStyle: 'ai_contextual',
        personaName: 'Minh Anh',
        personaDescription: 'Minh Anh (26 tuổi, Nữ)',
        durationSeconds: 1,
        autoLearnIfMissing: false,
        recordHistory: false,
        pollInterval: const Duration(milliseconds: 50),
        liveCommentInitialDelay: const Duration(milliseconds: 20),
        liveCommentInterval: const Duration(seconds: 30),
        liveCommentServiceOverride: liveCommentService,
        isCancelled: () => false,
      );

      expect(result.completed, isTrue);
      // Chế độ Hybrid tự ánh xạ kịch bản cơ học sang 'Facebook Smart Like' để không đụng độ câu mẫu cũ
      expect(startedScenarioName, 'Facebook Smart Like');
      expect(result.evidence, contains('AI đã đọc và bình luận ngữ cảnh 1 bài viết'));

      // Kiểm chứng đúng thứ tự chuỗi sự kiện: START -> PAUSE -> AI_TYPED_COMMENT -> RESUME -> STOP
      final startIdx = events.indexOf('START_SCENARIO');
      final pauseIdx = events.indexOf('PAUSE_SCENARIO');
      final typedIdx = events.indexOf('AI_TYPED_COMMENT');
      final resumeIdx = events.indexOf('RESUME_SCENARIO');
      final stopIdx = events.indexOf('STOP_SCENARIO');

      expect(startIdx, greaterThanOrEqualTo(0));
      expect(pauseIdx, greaterThan(startIdx));
      expect(typedIdx, greaterThan(pauseIdx));
      expect(resumeIdx, greaterThan(typedIdx));
      expect(stopIdx, greaterThan(resumeIdx));
    });

    test('ưu tiên cầu nối native DUMP_UI_TREE + SET_FOCUSED_TEXT (tuyệt đối không gọi uiautomator dump)', () async {
      final allCmds = <String>[];
      String lastReqId = '';
      String lastAction = 'GET_STATUS';
      int dumpStage = 0;
      const aiReply = 'Chia buồn cùng gia đình, trẻ nhỏ ăn cá nhớ gỡ kỹ xương';

      Future<ProcessResult> fakeAdb(String exe, List<String> args) async {
        final joined = args.join(' ');
        allCmds.add(joined);

        if (joined.contains('pm list packages')) {
          return ProcessResult(0, 0, 'package:com.buzbuz.smartautoclicker.debug\n', '');
        }
        if (joined.contains('dumpsys package')) {
          return ProcessResult(
            0,
            0,
            'RemoteControlReceiver com.buzbuz.smartautoclicker.remote.LIST_SCENARIOS '
            'com.buzbuz.smartautoclicker.remote.DUMP_UI_TREE '
            'com.buzbuz.smartautoclicker.remote.SET_FOCUSED_TEXT',
            '',
          );
        }
        if (joined.contains('settings get secure enabled_accessibility_services')) {
          return ProcessResult(0, 0, 'com.buzbuz.smartautoclicker.debug/com.buzbuz.smartautoclicker.SmartAutoClickerService\n', '');
        }

        final reqIdx = args.indexOf('request_id');
        if (reqIdx != -1 && reqIdx + 1 < args.length) {
          lastReqId = args[reqIdx + 1];
        }

        if (joined.contains(SmartAutoClickerService.actionListScenarios)) {
          lastAction = 'LIST_SCENARIOS';
          return ProcessResult(0, 0, '', '');
        }
        if (joined.contains(SmartAutoClickerService.actionGetStatus)) {
          lastAction = 'GET_STATUS';
          return ProcessResult(0, 0, '', '');
        }
        if (joined.contains('RemoteControlLauncherActivity')) {
          lastAction = 'START_SCENARIO';
          return ProcessResult(0, 0, '', '');
        }
        if (joined.contains(SmartAutoClickerService.actionPauseScenario)) {
          lastAction = 'PAUSE_SCENARIO';
          return ProcessResult(0, 0, '', '');
        }
        if (joined.contains(SmartAutoClickerService.actionResumeScenario)) {
          lastAction = 'RESUME_SCENARIO';
          return ProcessResult(0, 0, '', '');
        }
        if (joined.contains(SmartAutoClickerService.actionStopScenario)) {
          lastAction = 'STOP_SCENARIO';
          return ProcessResult(0, 0, '', '');
        }
        if (joined.contains(SmartAutoClickerService.actionDumpUiTree)) {
          lastAction = 'DUMP_UI_TREE';
          return ProcessResult(0, 0, '', '');
        }
        if (joined.contains(SmartAutoClickerService.actionSetFocusedText)) {
          lastAction = 'SET_FOCUSED_TEXT';
          return ProcessResult(0, 0, '', '');
        }
        if (joined.contains('cat /sdcard/Android/data/com.buzbuz.smartautoclicker.debug/files/remote_status.json')) {
          final statusJson = jsonEncode({
            'ok': true,
            'requestId': lastReqId,
            'action': lastAction,
            'lastAction': lastAction,
            'timestampMs': DateTime.now().millisecondsSinceEpoch,
            'packageName': 'com.buzbuz.smartautoclicker.debug',
            'accessibilityReady': true,
            'overlayPermissionGranted': true,
            'scenarioLoaded': lastAction != 'STOP_SCENARIO',
            'isDetecting': lastAction != 'PAUSE_SCENARIO' && lastAction != 'STOP_SCENARIO',
            'activeScenarioId': 1,
            'activeScenarioName': 'Facebook Smart Like',
            'activeScenarioType': 'smart',
            'scenarios': [
              {'id': 1, 'name': 'Facebook Smart Like', 'type': 'smart', 'eventCount': 3},
            ],
          });
          return ProcessResult(0, 0, statusJson, '');
        }
        if (joined.contains('cat /sdcard/Android/data/com.buzbuz.smartautoclicker.debug/files/remote_ui_dump.xml')) {
          dumpStage++;
          if (dumpStage == 1) return ProcessResult(0, 0, _facebookFeedPostXml, '');
          if (dumpStage == 2) return ProcessResult(0, 0, _commentSheetOpenEmptyXml, '');
          if (dumpStage == 3) return ProcessResult(0, 0, _commentSheetTypedXml(aiReply), '');
          return ProcessResult(0, 0, _facebookFeedPostXml, '');
        }
        if (joined.contains('wm size')) {
          return ProcessResult(0, 0, 'Physical size: 1080x1920\n', '');
        }
        return ProcessResult(0, 0, '', '');
      }

      final liveCommentService = SmartLiveCommentService(
        commandRunner: fakeAdb,
        commentGeneratorOverride: ({
          required String platformId,
          required String postContext,
          String? personaDescription,
          String? styleHint,
          required List<String> previousComments,
        }) async =>
            aiReply,
      );

      final clickerService = SmartAutoClickerService(commandRunner: fakeAdb);
      final result = await clickerService.runScheduledScenario(
        serial: 'emulator-5554',
        adbExeOverride: 'adb',
        scenarioName: 'Facebook Smart Like + Comment',
        requestedActions: const ['scroll', 'like', 'comment'],
        commentStyle: 'ai_contextual',
        durationSeconds: 1,
        autoLearnIfMissing: false,
        recordHistory: false,
        pollInterval: const Duration(milliseconds: 50),
        liveCommentInitialDelay: const Duration(milliseconds: 20),
        liveCommentInterval: const Duration(seconds: 30),
        liveCommentServiceOverride: liveCommentService,
        isCancelled: () => false,
      );

      expect(result.completed, isTrue);
      expect(result.evidence, contains('AI đã đọc và bình luận ngữ cảnh 1 bài viết'));
      // Bắt buộc ẩn menu nổi Smart-AutoClicker khi chạy chế độ Lai AI để tránh chạm nhầm nút Cấu hình / Play nổi
      expect(allCmds.any((c) => c.contains('RemoteControlLauncherActivity') && c.contains('--ez hide_menu true')), isTrue);
      // Tuyệt đối không gọi uiautomator dump (tránh ngắt AccessibilityService!)
      expect(allCmds.any((c) => c.contains('uiautomator dump')), isFalse);
      // Dùng đúng DUMP_UI_TREE và SET_FOCUSED_TEXT với UTF-8 base64
      expect(allCmds.any((c) => c.contains(SmartAutoClickerService.actionDumpUiTree)), isTrue);
      final expectedB64 = base64Encode(utf8.encode(aiReply));
      expect(
        allCmds.any((c) => c.contains(SmartAutoClickerService.actionSetFocusedText) && c.contains(expectedB64)),
        isTrue,
      );
    });

    test('startScenario không bao giờ gọi uiautomator dump oan khi không có hộp thoại MediaProjection', () async {
      final cmds = <String>[];
      String lastReqId = '';
      int statusPolls = 0;

      final clickerService = SmartAutoClickerService(
        commandRunner: (exe, args) async {
          final joined = args.join(' ');
          cmds.add(joined);
          final reqIdx = args.indexOf('request_id');
          if (reqIdx != -1 && reqIdx + 1 < args.length) {
            lastReqId = args[reqIdx + 1];
          }
          if (joined.contains('dumpsys window displays')) {
            return ProcessResult(0, 0, 'mCurrentFocus=Window{123 com.facebook.katana/MainActivity}\n', '');
          }
          if (joined.contains('cat /sdcard/Android/data/com.buzbuz.smartautoclicker.debug/files/remote_status.json')) {
            statusPolls++;
            // Trả về sau ~4.9s để chắc chắn đi qua mốc kiểm tra MediaProjection (4.0s)
            if (statusPolls >= 14) {
              return ProcessResult(
                0,
                0,
                jsonEncode({
                  'ok': true,
                  'requestId': lastReqId,
                  'action': 'START_SCENARIO',
                  'lastAction': 'START_SCENARIO',
                  'packageName': 'com.buzbuz.smartautoclicker.debug',
                  'accessibilityReady': true,
                  'overlayPermissionGranted': true,
                  'scenarioLoaded': true,
                  'isDetecting': true,
                }),
                '',
              );
            }
            return ProcessResult(0, 0, '', '');
          }
          return ProcessResult(0, 0, '', '');
        },
      );

      final st = await clickerService.startScenario(
        adbExe: 'adb',
        serial: 'emulator-5554',
        packageName: 'com.buzbuz.smartautoclicker.debug',
        scenarioName: 'Facebook Smart Like',
        scenarioType: 'smart',
        hideMenu: true,
        durationSeconds: 120,
      );

      expect(st?.ok, isTrue);
      expect(cmds.any((c) => c.contains('dumpsys window displays')), isTrue);
      expect(cmds.any((c) => c.contains('uiautomator dump')), isFalse);
    });
  });
}
