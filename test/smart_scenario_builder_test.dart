import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;
import 'package:agent_mxh_auto/core/services/database_service.dart';
import 'package:agent_mxh_auto/core/services/smart_autoclicker_service.dart';
import 'package:agent_mxh_auto/core/services/smart_scenario_builder_service.dart';
import 'package:agent_mxh_auto/models/clicker_knowledge_model.dart';

Uint8List _makeSyntheticScreenshotPng({
  int width = 1080,
  int height = 1920,
  int bgR = 255,
  int bgG = 255,
  int bgB = 255,
  required List<({int x1, int y1, int x2, int y2, int r, int g, int b})> rects,
}) {
  final canvas = img.Image(width: width, height: height);
  img.fill(canvas, color: img.ColorRgb8(bgR, bgG, bgB));
  for (final rect in rects) {
    img.fillRect(
      canvas,
      x1: rect.x1,
      y1: rect.y1,
      x2: rect.x2,
      y2: rect.y2,
      color: img.ColorRgb8(rect.r, rect.g, rect.b),
    );
  }
  return Uint8List.fromList(img.encodePng(canvas));
}

void main() {
  final testUserKey = 'smart_builder_${DateTime.now().millisecondsSinceEpoch}';
  final workDir = Directory(p.join(Directory.current.path, '.dart_tool', 'smart_builder_test'));

  setUpAll(() async {
    if (workDir.existsSync()) workDir.deleteSync(recursive: true);
    workDir.createSync(recursive: true);
    await DatabaseService().switchUser(testUserKey);
  });

  tearDownAll(() async {
    await DatabaseService().closeForLogout();
    try {
      final dbPath = p.join(DatabaseService.resolveDefaultDataDir(), 'chat_history_$testUserKey.db');
      final f = File(dbPath);
      if (f.existsSync()) f.deleteSync();
    } catch (_) {}
    try {
      if (workDir.existsSync()) workDir.deleteSync(recursive: true);
    } catch (_) {}
  });

  group('SmartScenarioBuilderService — Tự học giao diện & lưu kho tri thức/nhật ký', () {
    test('analyzeUiXml phân biệt nút Like chưa bấm, bỏ qua nút đã Like, bắt popup và nhận diện màn hình đăng nhập', () {
      const fbXml = '''
      <hierarchy rotation="0">
        <node text="" content-desc="Like button. Double tap to react" selected="true" bounds="[32,500][360,610]" />
        <node text="" content-desc="Like button. Double tap and hold to react" selected="false" bounds="[32,1200][360,1310]" />
        <node text="Comment" content-desc="Comment" selected="false" bounds="[360,1200][720,1310]" />
        <node text="Not now" content-desc="Not now" selected="false" bounds="[300,1400][780,1510]" />
      </hierarchy>
      ''';

      final fbRes = SmartScenarioBuilderService.analyzeUiXml(
        xmlContent: fbXml,
        platformId: 'facebook',
        screenWidth: 1080,
        screenHeight: 1920,
      );
      expect(fbRes.detectedLanguage, 'en');
      expect(fbRes.looksLikeLoginScreen, isFalse);
      final fbLikes = fbRes.candidates.where((c) => c.role == 'like').toList();
      expect(fbLikes.length, 1);
      expect(fbLikes.first.top, 1200); // Bỏ qua nút đã selected="true" ở top=500
      expect(fbRes.candidates.any((c) => c.role == 'dismiss_popup'), isTrue);

      const tiktokViXml = '''
      <hierarchy rotation="0">
        <node text="" content-desc="Thích video, 12K lượt thích" resource-id="com.zhiliaoapp.musically:id/digg" selected="false" bounds="[910,1020][1050,1150]" />
        <node text="" content-desc="Bình luận" selected="false" bounds="[910,1180][1050,1300]" />
      </hierarchy>
      ''';
      final ttRes = SmartScenarioBuilderService.analyzeUiXml(
        xmlContent: tiktokViXml,
        platformId: 'tiktok',
        screenWidth: 1080,
        screenHeight: 1920,
      );
      expect(ttRes.detectedLanguage, 'vi');
      expect(ttRes.candidates.first.role, 'like');
      expect(ttRes.candidates.first.left, 910);

      const loginXml = '''
      <hierarchy rotation="0">
        <node text="Đăng nhập" content-desc="Đăng nhập" bounds="[100,900][980,1020]" />
        <node text="Tạo tài khoản mới" content-desc="Tạo tài khoản mới" bounds="[100,1600][980,1720]" />
      </hierarchy>
      ''';
      final loginRes = SmartScenarioBuilderService.analyzeUiXml(
        xmlContent: loginXml,
        platformId: 'facebook',
        screenWidth: 1080,
        screenHeight: 1920,
      );
      expect(loginRes.looksLikeLoginScreen, isTrue);
    });

    test('tightCropButtonTemplate tự co sát biểu tượng trên cả nền sáng và nền tối', () {
      // Nền tối (TikTok / Dark Mode) với icon trắng ở giữa vùng [910,1020][1050,1150]
      final darkPng = _makeSyntheticScreenshotPng(
        width: 1080,
        height: 1920,
        bgR: 18,
        bgG: 18,
        bgB: 18,
        rects: [
          (x1: 945, y1: 1055, x2: 1015, y2: 1115, r: 245, g: 245, b: 245),
        ],
      );

      final cropped = SmartScenarioBuilderService.tightCropButtonTemplate(
        fullScreenshotPng: darkPng,
        left: 910,
        top: 1020,
        right: 1050,
        bottom: 1150,
        padding: 10,
      );
      expect(cropped, isNotNull);
      expect(cropped!.left, 935);
      expect(cropped.top, 1045);
      expect(cropped.right, 1026);
      expect(cropped.bottom, 1126);
      final decoded = img.decodePng(cropped.pngBytes);
      expect(decoded, isNotNull);
      expect(decoded!.width, cropped.right - cropped.left);
      expect(decoded.height, cropped.bottom - cropped.top);
    });

    test('learnAndBuildScenario tự học TikTok, biên dịch .zip v25 chuẩn, lưu kho tri thức & nhật ký SQLite', () async {
      final screenshotPng = _makeSyntheticScreenshotPng(
        width: 1080,
        height: 1920,
        bgR: 15,
        bgG: 15,
        bgB: 15,
        rects: [
          (x1: 940, y1: 1050, x2: 1020, y2: 1120, r: 240, g: 240, b: 240),
          (x1: 350, y1: 1420, x2: 700, y2: 1490, r: 200, g: 200, b: 200),
        ],
      );

      const tiktokXml = '''
      <hierarchy rotation="0">
        <node text="" content-desc="Like video" resource-id="com.zhiliaoapp.musically:id/digg" selected="false" bounds="[910,1020][1050,1150]" />
        <node text="Skip" content-desc="Skip" selected="false" bounds="[300,1400][760,1510]" />
        <node text="Comment" content-desc="Comment" selected="false" bounds="[910,1180][1050,1300]" />
      </hierarchy>
      ''';

      String lastStatusJson = '';
      String extractExtra(List<String> args, String key) {
        for (int i = 0; i < args.length - 1; i++) {
          if (args[i] == key) return args[i + 1];
        }
        return '';
      }

      final clickerService = SmartAutoClickerService(
        commandRunner: (exe, args) async {
          final joined = args.join(' ');
          if (joined.contains('pm list packages com.buzbuz.smartautoclicker')) {
            return ProcessResult(0, 0, 'package:com.buzbuz.smartautoclicker.debug\n', '');
          }
          if (joined.contains('dumpsys package com.buzbuz.smartautoclicker.debug')) {
            return ProcessResult(
              0,
              0,
              'com.buzbuz.smartautoclicker.debug/com.buzbuz.smartautoclicker.remote.RemoteControlReceiver\n',
              '',
            );
          }
          if (joined.contains('settings get secure enabled_accessibility_services')) {
            return ProcessResult(0, 0, 'null\n', '');
          }
          if (joined.contains(SmartAutoClickerService.actionImportBackup)) {
            final reqId = extractExtra(args, 'request_id');
            lastStatusJson = jsonEncode({
              'ok': true,
              'requestId': reqId,
              'action': 'IMPORT_BACKUP',
              'lastAction': 'IMPORT_BACKUP',
              'timestampMs': DateTime.now().millisecondsSinceEpoch,
              'packageName': 'com.buzbuz.smartautoclicker.debug',
              'accessibilityReady': true,
              'overlayPermissionGranted': true,
              'scenarioLoaded': false,
              'isDetecting': false,
              'successCount': 1,
              'failureCount': 0,
              'scenarios': [
                {'id': 5, 'name': 'TikTok Smart Like', 'type': 'smart', 'eventCount': 3},
              ],
            });
            return ProcessResult(0, 0, 'Broadcast completed: result=0\n', '');
          }
          if (joined.contains('shell cat /sdcard/Android/data/com.buzbuz.smartautoclicker.debug/files/remote_status.json')) {
            return ProcessResult(0, 0, lastStatusJson, '');
          }
          return ProcessResult(0, 0, '', '');
        },
      );

      final builder = SmartScenarioBuilderService(
        clickerService: clickerService,
        libraryRootOverride: p.join(workDir.path, 'clicker_lib'),
        rawAdbRunner: (exe, args, {bool binaryStdout = false}) async {
          final joined = args.join(' ');
          if (joined.contains('pm list packages')) {
            return ProcessResult(0, 0, 'package:com.zhiliaoapp.musically\n', '');
          }
          if (joined.contains('wm size')) {
            return ProcessResult(0, 0, 'Physical size: 1080x1920\n', '');
          }
          if (joined.contains('screencap -p')) {
            return ProcessResult(0, 0, screenshotPng, '');
          }
          if (joined.contains('uiautomator dump')) {
            return ProcessResult(0, 0, tiktokXml, '');
          }
          return ProcessResult(0, 0, '', '');
        },
      );

      final result = await builder.learnAndBuildScenario(
        serial: 'emulator-5554',
        platform: 'tiktok',
        personaKey: '127.0.0.1',
        personaName: 'Vịnh Xuân Quyền',
        adbExeOverride: 'adb',
        autoImportToDevice: true,
      );

      expect(result.success, isTrue, reason: result.message);
      expect(result.importedToDevice, isTrue);
      expect(result.knowledge, isNotNull);
      expect(result.knowledge!.platform, 'tiktok');
      expect(result.knowledge!.packageName, 'com.zhiliaoapp.musically');
      expect(result.knowledge!.elements.length, 3); // like + dismiss_popup + comment
      expect(result.knowledge!.elements.map((e) => e.role).toSet(), {'like', 'dismiss_popup', 'comment'});

      // Xác thực tệp .zip đầu ra đúng chuẩn Smart-AutoClicker v25
      final zipFile = File(result.knowledge!.scenarioZipPath);
      expect(zipFile.existsSync(), isTrue);
      final archive = ZipDecoder().decodeBytes(zipFile.readAsBytesSync());
      final jsonEntry = archive.files.firstWhere((f) => f.name == '1/1.json');
      final parsedJson = jsonDecode(utf8.decode(jsonEntry.content as List<int>)) as Map<String, dynamic>;
      expect(parsedJson['version'], 25);
      expect(parsedJson['screenWidth'], 1080);
      expect(parsedJson['screenHeight'], 1920);
      final scenarioObj = parsedJson['scenario'] as Map<String, dynamic>;
      final events = scenarioObj['events'] as List<dynamic>;
      expect(events.length, 3); // popup + like + timer scroll
      final counters = scenarioObj['counters'] as List<dynamic>;
      expect(counters, isNotEmpty);
      for (final c in counters.cast<Map<String, dynamic>>()) {
        expect(c.keys.toSet(), {'name', 'scenarioId', 'startingValue'});
      }

      // Xác thực đã tự lưu vào SQLite: kho tri thức + nhật ký hoạt động
      final savedKnowledge = await DatabaseService().findBestClickerKnowledge(
        platform: 'tiktok',
        screenResolution: '1080x1920',
      );
      expect(savedKnowledge, isNotNull);
      expect(savedKnowledge!.scenarioName, 'TikTok Smart Like');

      await DatabaseService().recordClickerKnowledgeUsage(
        scenarioName: 'TikTok Smart Like',
        platform: 'tiktok',
        success: true,
      );
      final afterUsage = await DatabaseService().findBestClickerKnowledge(platform: 'tiktok');
      expect(afterUsage!.usageCount, 1);
      expect(afterUsage.successCount, 1);

      final logs = await DatabaseService().getClickerActivityLogs(platform: 'tiktok');
      expect(logs, isNotEmpty);
      expect(logs.first.actionType, 'learn_ui');
      expect(logs.first.status, 'success');
      expect(logs.first.personaName, 'Vịnh Xuân Quyền');
    });

    test('AI phân tích UI tìm nút tương tác trên ứng dụng tùy chỉnh khi bộ luật cứng không nhận ra', () async {
      final screenshotPng = _makeSyntheticScreenshotPng(
        width: 1080,
        height: 1920,
        bgR: 250,
        bgG: 250,
        bgB: 250,
        rects: [
          (x1: 90, y1: 1220, x2: 200, y2: 1290, r: 45, g: 45, b: 45),
        ],
      );

      // Giao diện app lạ (không dùng nhãn "Like" hay "Thích" chuẩn)
      const customAppXml = '''
      <hierarchy rotation="0">
        <node text="Bản tin mới" content-desc="" resource-id="com.zing.zalo:id/header_title" clickable="false" selected="false" bounds="[40,120][500,200]" />
        <node text="Bày tỏ cảm xúc" content-desc="" resource-id="com.zing.zalo:id/btn_react_01" clickable="true" selected="false" bounds="[60,1200][240,1310]" />
        <node text="Nhắn tin" content-desc="" resource-id="com.zing.zalo:id/btn_msg" clickable="true" selected="false" bounds="[280,1200][480,1310]" />
      </hierarchy>
      ''';

      // Bộ heuristic cứng không nhận ra "Bày tỏ cảm xúc"
      final heuristicOnly = SmartScenarioBuilderService.analyzeUiXml(
        xmlContent: customAppXml,
        platformId: 'zalo',
        screenWidth: 1080,
        screenHeight: 1920,
      );
      expect(heuristicOnly.candidates.where((c) => c.role == 'like'), isEmpty);

      bool aiCalled = false;
      final builder = SmartScenarioBuilderService(
        libraryRootOverride: p.join(workDir.path, 'clicker_lib_ai'),
        aiUiClassifierOverride: ({
          required platformName,
          required packageName,
          required compactNodes,
        }) async {
          aiCalled = true;
          expect(packageName, 'com.zing.zalo');
          final idx = compactNodes.indexWhere((n) => n['r'] == 'btn_react_01');
          expect(idx, greaterThanOrEqualTo(0));
          return {
            'like_index': idx,
            'dismiss_index': null,
            'skip_ad_index': null,
            'looks_like_login': false,
            'language': 'vi',
            'reasoning': 'Nút btn_react_01 là nút thả cảm xúc chưa bấm.',
          };
        },
        rawAdbRunner: (exe, args, {bool binaryStdout = false}) async {
          final joined = args.join(' ');
          if (joined.contains('pm list packages')) {
            return ProcessResult(0, 0, 'package:com.zing.zalo\n', '');
          }
          if (joined.contains('wm size')) {
            return ProcessResult(0, 0, 'Physical size: 1080x1920\n', '');
          }
          if (joined.contains('screencap -p')) {
            return ProcessResult(0, 0, screenshotPng, '');
          }
          if (joined.contains('uiautomator dump')) {
            return ProcessResult(0, 0, customAppXml, '');
          }
          return ProcessResult(0, 0, '', '');
        },
      );

      final res = await builder.learnAndBuildScenario(
        serial: 'emulator-5554',
        platform: 'Mở app Zalo thả cảm xúc giúp tôi',
        explicitPackage: 'com.zing.zalo',
        adbExeOverride: 'adb',
        autoImportToDevice: false,
      );

      expect(aiCalled, isTrue);
      expect(res.success, isTrue, reason: res.message);
      expect(res.knowledge, isNotNull);
      expect(res.knowledge!.platform, 'zalo');
      expect(res.knowledge!.uiLanguage, 'vi');
      expect(res.knowledge!.elements.any((e) => e.role == 'like'), isTrue);
      expect(File(res.knowledge!.scenarioZipPath).existsSync(), isTrue);

      final logs = await DatabaseService().getClickerActivityLogs(platform: 'zalo');
      expect(logs, isNotEmpty);
      expect(logs.first.metadata?['usedAiClassifier'], isTrue);
    });

    test('learnFromAiDeviceSession rút trích trực tiếp app tiền cảnh không khởi động lại app và bỏ qua nếu đã học < 12h', () async {
      final screenshotPng = _makeSyntheticScreenshotPng(
        width: 1080,
        height: 1920,
        bgR: 255,
        bgG: 255,
        bgB: 255,
        rects: [
          (x1: 50, y1: 1180, x2: 140, y2: 1260, r: 30, g: 30, b: 30),
        ],
      );

      const igXml = '''
      <hierarchy rotation="0">
        <node text="" content-desc="Like" resource-id="com.instagram.android:id/row_feed_button_like" clickable="true" selected="false" bounds="[36,1160][156,1280]" />
        <node text="" content-desc="Comment" resource-id="com.instagram.android:id/row_feed_button_comment" clickable="true" selected="false" bounds="[164,1160][284,1280]" />
      </hierarchy>
      ''';

      final calledCmds = <String>[];
      String lastStatusJson = '';
      String extractExtra(List<String> args, String key) {
        for (int i = 0; i < args.length - 1; i++) {
          if (args[i] == key) return args[i + 1];
        }
        return '';
      }

      final mockClicker = SmartAutoClickerService(
        commandRunner: (exe, args) async {
          final joined = args.join(' ');
          if (joined.contains('pm list packages com.buzbuz.smartautoclicker')) {
            return ProcessResult(0, 0, 'package:com.buzbuz.smartautoclicker.debug\n', '');
          }
          if (joined.contains('dumpsys package com.buzbuz.smartautoclicker.debug')) {
            return ProcessResult(
              0,
              0,
              'com.buzbuz.smartautoclicker.debug/com.buzbuz.smartautoclicker.remote.RemoteControlReceiver\n',
              '',
            );
          }
          if (joined.contains('settings get secure enabled_accessibility_services')) {
            return ProcessResult(0, 0, 'null\n', '');
          }
          if (joined.contains(SmartAutoClickerService.actionImportBackup)) {
            final reqId = extractExtra(args, 'request_id');
            lastStatusJson = jsonEncode({
              'ok': true,
              'requestId': reqId,
              'action': 'IMPORT_BACKUP',
              'lastAction': 'IMPORT_BACKUP',
              'timestampMs': DateTime.now().millisecondsSinceEpoch,
              'packageName': 'com.buzbuz.smartautoclicker.debug',
              'accessibilityReady': true,
              'overlayPermissionGranted': true,
              'scenarioLoaded': false,
              'isDetecting': false,
              'scenarios': [
                {'id': 9, 'name': 'Instagram Smart Like', 'type': 'smart', 'eventCount': 2},
              ],
            });
            return ProcessResult(0, 0, 'Broadcast completed: result=0\n', '');
          }
          if (joined.contains('shell cat /sdcard/Android/data/com.buzbuz.smartautoclicker.debug/files/remote_status.json')) {
            return ProcessResult(0, 0, lastStatusJson, '');
          }
          return ProcessResult(0, 0, '', '');
        },
      );

      final builder = SmartScenarioBuilderService(
        clickerService: mockClicker,
        libraryRootOverride: p.join(workDir.path, 'clicker_lib_distill'),
        rawAdbRunner: (exe, args, {bool binaryStdout = false}) async {
          final joined = args.join(' ');
          calledCmds.add(joined);
          if (joined.contains('dumpsys window')) {
            return ProcessResult(
              0,
              0,
              '  mCurrentFocus=Window{9a8b u0 com.instagram.android/com.instagram.mainactivity.InstagramMainActivity}\n',
              '',
            );
          }
          if (joined.contains('pm list packages')) {
            return ProcessResult(0, 0, 'package:com.instagram.android\n', '');
          }
          if (joined.contains('wm size')) {
            return ProcessResult(0, 0, 'Physical size: 1080x1920\n', '');
          }
          if (joined.contains('screencap -p')) {
            return ProcessResult(0, 0, screenshotPng, '');
          }
          if (joined.contains('uiautomator dump')) {
            return ProcessResult(0, 0, igXml, '');
          }
          return ProcessResult(0, 0, '', '');
        },
      );

      final firstRun = await builder.learnFromAiDeviceSession(
        serial: 'emulator-5554',
        adbExeOverride: 'adb',
        hintUrlOrText: 'Thả tim bài mới nhất',
        personaKey: '10.0.0.5',
        personaName: 'Nhân vật IG',
      );

      expect(firstRun, isNotNull);
      expect(firstRun!.success, isTrue, reason: firstRun.message);
      expect(firstRun.knowledge!.platform, 'instagram');
      expect(firstRun.knowledge!.packageName, 'com.instagram.android');
      expect(firstRun.importedToDevice, isTrue);
      // Không được gọi monkey để khởi động lại app đang mở
      expect(calledCmds.any((c) => c.contains('monkey -p')), isFalse);

      final logs = await DatabaseService().getClickerActivityLogs(platform: 'instagram');
      expect(logs, isNotEmpty);
      expect(logs.first.actionType, 'ai_distill');
      expect(logs.first.status, 'success');

      // Gọi lại lần 2 trong vòng 12h -> phải bỏ qua không quét lại thừa
      calledCmds.clear();
      final secondRun = await builder.learnFromAiDeviceSession(
        serial: 'emulator-5554',
        adbExeOverride: 'adb',
        hintUrlOrText: 'Thả tim bài mới nhất',
      );
      expect(secondRun, isNull);
      expect(calledCmds.any((c) => c.contains('screencap')), isFalse);
    });

    test('Smart-AutoClicker đa hành động nhận diện Comment + Follow và biên dịch kịch bản xoay vòng bình luận mẫu 0 token', () {
      const fbFeedXml = '''
      <hierarchy rotation="0">
        <node text="Follow" content-desc="Follow" clickable="true" selected="false" bounds="[720,320][960,410]" />
        <node text="Following" content-desc="Following" clickable="true" selected="false" bounds="[720,440][960,520]" />
        <node text="Like" content-desc="Like button" clickable="true" selected="false" bounds="[40,1200][340,1300]" />
        <node text="Comment" content-desc="Comment" clickable="true" selected="false" bounds="[360,1200][680,1300]" />
      </hierarchy>
      ''';

      final analysis = SmartScenarioBuilderService.analyzeUiXml(
        xmlContent: fbFeedXml,
        platformId: 'facebook',
        screenWidth: 1080,
        screenHeight: 1920,
      );
      expect(analysis.candidates.any((c) => c.role == 'like'), isTrue);
      expect(analysis.candidates.any((c) => c.role == 'comment'), isTrue);
      final followCands = analysis.candidates.where((c) => c.role == 'subscribe').toList();
      expect(followCands.length, 1);
      expect(followCands.first.sampleText, 'Follow'); // Bỏ qua nút Following đã theo dõi

      expect(
        SmartScenarioBuilderService.buildScenarioNameForActions(
          SocialPlatformSpec.facebook,
          ['like', 'comment', 'scroll'],
        ),
        'Facebook Smart Like + Comment',
      );
      expect(
        SmartScenarioBuilderService.buildScenarioNameForActions(
          SocialPlatformSpec.tiktok,
          ['scroll'],
        ),
        'TikTok Smart Luot',
      );

      final fakePng = _makeSyntheticScreenshotPng(
        width: 120,
        height: 60,
        rects: [(x1: 20, y1: 15, x2: 90, y2: 45, r: 40, g: 40, b: 40)],
      );
      final commentSheetXml = '''
      <hierarchy rotation="0">
        <node class="android.widget.EditText" text="Comment as Yên AI" content-desc="" editable="true" bounds="[140,1100][880,1200]" />
        <node class="android.widget.ImageView" text="" content-desc="Send" clickable="true" bounds="[920,1105][1040,1195]" />
      </hierarchy>
      ''';
      final probed = SmartScenarioBuilderService.findCommentBoxAndSendInXml(
        xmlContent: commentSheetXml,
        screenWidth: 1080,
        screenHeight: 1920,
      );
      expect(probed.commentInput, isNotNull);
      expect(probed.commentInput!.left, 140);
      expect(probed.commentSend, isNotNull);
      expect(probed.commentSend!.left, 920);

      final elements = [
        LearnedUiElement(
          role: 'subscribe',
          label: 'Follow',
          left: 720,
          top: 320,
          right: 960,
          bottom: 410,
          detectionAreaLeft: 0,
          detectionAreaTop: 200,
          detectionAreaRight: 1080,
          detectionAreaBottom: 1800,
          templateFileName: 'Condition_101.png',
        ),
        LearnedUiElement(
          role: 'like',
          label: 'Like',
          left: 40,
          top: 1200,
          right: 340,
          bottom: 1300,
          detectionAreaLeft: 0,
          detectionAreaTop: 200,
          detectionAreaRight: 420,
          detectionAreaBottom: 1800,
          templateFileName: 'Condition_102.png',
        ),
        LearnedUiElement(
          role: 'comment',
          label: 'Comment',
          left: 360,
          top: 1200,
          right: 680,
          bottom: 1300,
          detectionAreaLeft: 0,
          detectionAreaTop: 200,
          detectionAreaRight: 1080,
          detectionAreaBottom: 1800,
          templateFileName: 'Condition_103.png',
        ),
        LearnedUiElement(
          role: 'comment_input',
          label: 'Ô nhập bình luận',
          left: 140,
          top: 1100,
          right: 880,
          bottom: 1200,
          detectionAreaLeft: 0,
          detectionAreaTop: 0,
          detectionAreaRight: 1080,
          detectionAreaBottom: 1920,
          templateFileName: '',
        ),
        LearnedUiElement(
          role: 'comment_send',
          label: 'Nút Gửi',
          left: 920,
          top: 1105,
          right: 1040,
          bottom: 1195,
          detectionAreaLeft: 0,
          detectionAreaTop: 0,
          detectionAreaRight: 1080,
          detectionAreaBottom: 1920,
          templateFileName: '',
        ),
      ];

      final zipBytes = SmartScenarioBuilderService.compileSmartScenarioZip(
        scenarioName: 'Facebook Smart Like + Comment + Follow',
        spec: SocialPlatformSpec.facebook,
        screenWidth: 1080,
        screenHeight: 1920,
        elements: elements,
        templatePngByFileName: {
          'Condition_101.png': fakePng,
          'Condition_102.png': fakePng,
          'Condition_103.png': fakePng,
        },
        enabledActions: const {'like', 'comment', 'subscribe', 'scroll', 'dismiss_popup'},
        sampleComments: const ['Hay quá bác ơi!', 'Cảm ơn đã chia sẻ nha!'],
      );

      final archive = ZipDecoder().decodeBytes(zipBytes);
      final payload = jsonDecode(
        utf8.decode(archive.files.firstWhere((f) => f.name == '1/1.json').content as List<int>),
      ) as Map<String, dynamic>;
      expect(payload['version'], 25);
      final events = (payload['scenario'] as Map<String, dynamic>)['events'] as List<dynamic>;
      // 1 follow + 1 like + 2 comment xoay vòng + 1 timer scroll = 5 events
      expect(events.length, 5);

      final commentEvents = events.where((e) => ((e['event'] as Map)['name'] as String).startsWith('Binh luan mau')).toList();
      expect(commentEvents.length, 2);
      expect((commentEvents[0]['event'] as Map)['enabledOnStart'], isTrue);
      expect((commentEvents[1]['event'] as Map)['enabledOnStart'], isFalse);
      final c0Actions = commentEvents[0]['actions'] as List;
      final clickIndices = <int>[];
      int textIdx = -1;
      for (int i = 0; i < c0Actions.length; i++) {
        final t = (c0Actions[i]['action'] as Map)['type'];
        if (t == 'CLICK') clickIndices.add(i);
        if (t == 'TEXT') textIdx = i;
      }
      // Phải có CLICK mở bình luận + CLICK focus ô EditText TRƯỚC TEXT, và CLICK nút Gửi SAU TEXT
      expect(clickIndices.where((idx) => idx < textIdx).length, 2);
      expect(clickIndices.where((idx) => idx > textIdx).length, 1);
      final text0 = (c0Actions[textIdx]['action'] as Map);
      final text1 = (commentEvents[1]['actions'] as List).firstWhere((a) => (a['action'] as Map)['type'] == 'TEXT')['action'] as Map;
      expect(text0['textValue'], 'Hay quá bác ơi!');
      expect(text1['textValue'], 'Cảm ơn đã chia sẻ nha!');
      expect(c0Actions.any((a) => (a['action'] as Map)['type'] == 'TOGGLE_EVENT'), isTrue);
    });

    test('nhận diện tab YouTube Shorts trên Trang chủ và bắt chuẩn nút Like/Comment/Subscribe tiếng Việt + Anh của YouTube Shorts', () {
      const ytHomeXml = '''
<hierarchy rotation="0">
  <node text="Home" content-desc="Home" bounds="[0,1760][216,1900]" />
  <node text="Shorts" content-desc="Shorts" bounds="[216,1760][432,1900]" />
  <node text="Subscriptions" content-desc="Subscriptions" bounds="[648,1760][864,1900]" />
</hierarchy>
''';
      final shortsTab = SmartScenarioBuilderService.findYoutubeShortsTabInXml(
        xmlContent: ytHomeXml,
        screenHeight: 1920,
      );
      expect(shortsTab, isNotNull);
      expect(shortsTab!.cx, 324);
      expect(shortsTab.cy, 1830);

      const ytShortsViXml = '''
<hierarchy rotation="0">
  <node text="" content-desc="Thích video này cùng với 1.234 người khác" resource-id="com.google.android.youtube:id/reel_like_button" selected="false" bounds="[930,920][1050,1040]" />
  <node text="" content-desc="Xem 412 bình luận" resource-id="com.google.android.youtube:id/reel_comment_button" bounds="[930,1120][1050,1240]" />
  <node text="Đăng ký" content-desc="Đăng ký kênh Bếp Nhà Gấu" bounds="[480,1520][690,1600]" />
</hierarchy>
''';
      final analysis = SmartScenarioBuilderService.analyzeUiXml(
        xmlContent: ytShortsViXml,
        platformId: 'youtube',
        screenWidth: 1080,
        screenHeight: 1920,
      );
      expect(analysis.candidates.any((c) => c.role == 'like'), isTrue);
      expect(analysis.candidates.any((c) => c.role == 'comment'), isTrue);
      expect(analysis.candidates.any((c) => c.role == 'subscribe'), isTrue);
    });

    test('findBlockingPopupButtonInXml phát hiện và tắt chuẩn popup thông báo YouTube/Android và không bấm nhầm feed thường', () {
      const ytNotifPopupXml = '''
<hierarchy rotation="0">
  <node package="com.google.android.permissioncontroller" text="Allow YouTube to send you notifications?" bounds="[120,760][960,900]" />
  <node package="com.google.android.permissioncontroller" resource-id="com.android.permissioncontroller:id/permission_allow_button" text="Allow" bounds="[170,1080][910,1200]" />
  <node package="com.google.android.permissioncontroller" resource-id="com.android.permissioncontroller:id/permission_deny_button" text="Don't allow" bounds="[170,1220][910,1340]" />
</hierarchy>
''';
      final popupBtn = SmartScenarioBuilderService.findBlockingPopupButtonInXml(
        xmlContent: ytNotifPopupXml,
        screenWidth: 1080,
        screenHeight: 1920,
      );
      expect(popupBtn, isNotNull);
      expect(popupBtn!.label, "Don't allow");
      expect(popupBtn.cx, 540);
      expect(popupBtn.cy, 1280);

      const normalFeedXml = '''
<hierarchy rotation="0">
  <node package="com.google.android.youtube" content-desc="Like this video" bounds="[930,920][1050,1040]" />
  <node package="com.google.android.youtube" content-desc="View 412 comments" bounds="[930,1120][1050,1240]" />
</hierarchy>
''';
      expect(
        SmartScenarioBuilderService.findBlockingPopupButtonInXml(
          xmlContent: normalFeedXml,
          screenWidth: 1080,
          screenHeight: 1920,
        ),
        isNull,
      );
    });

    test('biên dịch Dừng xem video và Xem hình trên Facebook có chuỗi mở ảnh, vuốt ngang, Back và dừng xem tự nhiên', () {
      expect(
        SmartScenarioBuilderService.buildScenarioNameForActions(
          SocialPlatformSpec.facebook,
          const ['scroll', 'like', 'watch_video', 'view_photo'],
        ),
        'Facebook Smart Like + Xem Video + Xem Hinh',
      );
      expect(
        SmartScenarioBuilderService.buildScenarioNameForActions(
          SocialPlatformSpec.tiktok,
          const ['scroll', 'watch_video'],
        ),
        'TikTok Smart Xem Video',
      );

      final fakePng = Uint8List.fromList([137, 80, 78, 71]);
      final likeOnly = [
        const LearnedUiElement(
          role: 'like',
          label: 'Like',
          left: 80,
          top: 1320,
          right: 220,
          bottom: 1410,
          detectionAreaLeft: 0,
          detectionAreaTop: 300,
          detectionAreaRight: 1080,
          detectionAreaBottom: 1700,
          templateFileName: 'Condition_101.png',
        ),
      ];

      final fbZip = SmartScenarioBuilderService.compileSmartScenarioZip(
        scenarioName: 'Facebook Smart Like + Xem Video + Xem Hinh',
        spec: SocialPlatformSpec.facebook,
        screenWidth: 1080,
        screenHeight: 1920,
        elements: likeOnly,
        templatePngByFileName: {'Condition_101.png': fakePng},
        enabledActions: const {'scroll', 'like', 'watch_video', 'view_photo'},
      );

      final archive = ZipDecoder().decodeBytes(fbZip);
      final payload = jsonDecode(
        utf8.decode(archive.files.firstWhere((f) => f.name == '1/1.json').content as List<int>),
      ) as Map<String, dynamic>;
      final events = (payload['scenario'] as Map<String, dynamic>)['events'] as List<dynamic>;
      // 1 Like event + 2 Trigger events xoay vòng (xem/cuộn <-> xem hình/cuộn) = 3 events
      expect(events.length, 3);

      final likeEvent = events.firstWhere((e) => (e['event'] as Map)['type'] == 'IMAGE_EVENT');
      final likeActions = likeEvent['actions'] as List<dynamic>;
      // Hành động đầu tiên phải là PAUSE dừng xem video trước khi bấm Like
      expect((likeActions.first['action'] as Map)['type'], 'PAUSE');
      expect((likeActions.first['action'] as Map)['pauseDuration'], greaterThanOrEqualTo(4000));
      // Có chạm mở hình ảnh, vuốt ngang xem ảnh kế, và SYSTEM BACK quay lại bảng tin
      expect(likeActions.any((a) => ((a['action'] as Map)['name'] as String).contains('Cham mo xem hinh')), isTrue);
      expect(likeActions.any((a) => ((a['action'] as Map)['name'] as String).contains('Vuot ngang xem anh')), isTrue);
      expect(
        likeActions.any((a) => (a['action'] as Map)['type'] == 'SYSTEM' && (a['action'] as Map)['systemActionType'] == 'BACK'),
        isTrue,
      );

      final triggerEvents = events.where((e) => (e['event'] as Map)['type'] == 'TRIGGER_EVENT').toList();
      expect(triggerEvents.length, 2);
      expect((triggerEvents[0]['event'] as Map)['enabledOnStart'], isTrue);
      expect((triggerEvents[1]['event'] as Map)['enabledOnStart'], isFalse);
      // Timer cuộn tăng lên đúng watchVideoDwellMs của Facebook (8500ms)
      expect((triggerEvents[0]['conditions'] as List).first['timerValueMs'], SocialPlatformSpec.facebook.watchVideoDwellMs);
      expect((triggerEvents[0]['actions'] as List).any((a) => (a['action'] as Map)['type'] == 'TOGGLE_EVENT'), isTrue);
      expect((triggerEvents[1]['actions'] as List).any((a) => (a['action'] as Map)['type'] == 'TOGGLE_EVENT'), isTrue);
    });

    test('biên dịch Dừng xem video + Xem hình trên TikTok dừng xem 11s và vuốt ngang carousel không bấm BACK', () {
      final tkZip = SmartScenarioBuilderService.compileSmartScenarioZip(
        scenarioName: 'TikTok Smart Xem Video + Xem Hinh',
        spec: SocialPlatformSpec.tiktok,
        screenWidth: 1080,
        screenHeight: 1920,
        elements: const [],
        templatePngByFileName: const {},
        enabledActions: const {'scroll', 'watch_video', 'view_photo'},
      );

      final archive = ZipDecoder().decodeBytes(tkZip);
      final payload = jsonDecode(
        utf8.decode(archive.files.firstWhere((f) => f.name == '1/1.json').content as List<int>),
      ) as Map<String, dynamic>;
      final events = (payload['scenario'] as Map<String, dynamic>)['events'] as List<dynamic>;
      expect(events.length, 2);
      expect((events[0]['conditions'] as List).first['timerValueMs'], SocialPlatformSpec.tiktok.watchVideoDwellMs);

      final photoEvActions = events[1]['actions'] as List<dynamic>;
      expect(photoEvActions.any((a) => ((a['action'] as Map)['name'] as String).contains('Vuot ngang xem anh carousel')), isTrue);
      // Trên TikTok tuyệt đối không bấm BACK trong chuỗi xem hình tránh thoát ứng dụng
      expect(
        photoEvActions.any((a) => (a['action'] as Map)['type'] == 'SYSTEM' && (a['action'] as Map)['systemActionType'] == 'BACK'),
        isFalse,
      );
    });

    test('phát hiện chuẩn Form quảng cáo Facebook (Lead Ad Form), hộp thoại Rời khỏi biểu mẫu và không bấm nhầm feed', () {
      // 1. Mô phỏng chính xác màn hình Lead Ad Form Facebook (ảnh chụp thực tế)
      const fbLeadAdFormXml = '''
<hierarchy rotation="0">
  <node package="com.facebook.katana" content-desc="Close" bounds="[846,195][942,291]" />
  <node package="com.facebook.katana" text="Hi Yên, Anh/chị quan tâm: Studio - 1PN - 2PN hay 3PN?" bounds="[80,620][990,780]" />
  <node package="com.facebook.katana" class="android.widget.EditText" editable="true" text="Nhập câu trả lời của bạn." bounds="[90,820][990,980]" />
  <node package="com.facebook.katana" text="Suggested answers" bounds="[90,1010][500,1070]" />
  <node package="com.facebook.katana" text="Generated by AI from Meta. Learn more." bounds="[90,1080][760,1130]" />
  <node package="com.facebook.katana" text="Studio" bounds="[90,1150][250,1230]" />
  <node package="com.facebook.katana" text="Tiếp tục" bounds="[60,1730][1020,1855]" />
</hierarchy>
''';
      final formHit = SmartScenarioBuilderService.detectBlockingOverlayOrAdFormInXml(
        xmlContent: fbLeadAdFormXml,
        screenWidth: 1080,
        screenHeight: 1920,
      );
      expect(formHit, isNotNull);
      expect(formHit!.isAdForm, isTrue);
      expect(formHit.pressBack, isFalse);
      expect(formHit.cx, 894);
      expect(formHit.cy, 243);

      // 2. Hộp thoại xác nhận sau khi bấm X trên Lead Form
      const fbLeaveConfirmXml = '''
<hierarchy rotation="0">
  <node package="com.facebook.katana" text="Bạn có muốn rời khỏi biểu mẫu này không?" bounds="[120,760][960,840]" />
  <node package="com.facebook.katana" text="Tiếp tục điền" bounds="[140,940][490,1040]" />
  <node package="com.facebook.katana" text="Rời khỏi" bounds="[550,940][920,1040]" />
</hierarchy>
''';
      final leaveHit = SmartScenarioBuilderService.detectBlockingOverlayOrAdFormInXml(
        xmlContent: fbLeaveConfirmXml,
        screenWidth: 1080,
        screenHeight: 1920,
      );
      expect(leaveHit, isNotNull);
      expect(leaveHit!.isAdForm, isTrue);
      expect(leaveHit.label, 'Rời khỏi');
      expect(leaveHit.cx, 735);
      expect(leaveHit.cy, 990);

      // 3. Lead Ad Form nhưng nút X không có nhãn text/desc -> tự fallback bấm BACK
      const fbLeadAdNoCloseLabelXml = '''
<hierarchy rotation="0">
  <node package="com.facebook.katana" class="android.widget.EditText" editable="true" text="Nhập câu trả lời của bạn." bounds="[90,820][990,980]" />
  <node package="com.facebook.katana" text="Suggested answers" bounds="[90,1010][500,1070]" />
  <node package="com.facebook.katana" text="Tiếp tục" bounds="[60,1730][1020,1855]" />
</hierarchy>
''';
      final backFallback = SmartScenarioBuilderService.detectBlockingOverlayOrAdFormInXml(
        xmlContent: fbLeadAdNoCloseLabelXml,
        screenWidth: 1080,
        screenHeight: 1920,
      );
      expect(backFallback, isNotNull);
      expect(backFallback!.isAdForm, isTrue);
      expect(backFallback.pressBack, isTrue);

      // 4. Bảng tin Facebook bình thường -> không can thiệp
      const normalFbFeedXml = '''
<hierarchy rotation="0">
  <node package="com.facebook.katana" text="Cảnh đẹp Đà Lạt sáng nay" bounds="[40,360][1040,460]" />
  <node package="com.facebook.katana" text="Like" content-desc="Like" bounds="[40,1320][320,1410]" />
  <node package="com.facebook.katana" text="Comment" content-desc="Comment" bounds="[360,1320][680,1410]" />
  <node package="com.facebook.katana" text="Share" content-desc="Share" bounds="[720,1320][1040,1410]" />
</hierarchy>
''';
      expect(
        SmartScenarioBuilderService.detectBlockingOverlayOrAdFormInXml(
          xmlContent: normalFbFeedXml,
          screenWidth: 1080,
          screenHeight: 1920,
        ),
        isNull,
      );
    });

    test('tự động bắt nút Close / dấu X trên BẤT KỲ phần mềm nào, không bấm nhầm Hide post hay khung đang bình luận', () {
      // 1. Quảng cáo trên ứng dụng bất kỳ chỉ có dấu ✕ ở góc trên phải
      const anyAppAdXml = '''
<hierarchy rotation="0">
  <node package="com.some.randomapp" text="Ưu đãi giảm 50% hôm nay" bounds="[80,500][1000,720]" />
  <node package="com.some.randomapp" text="✕" bounds="[940,110][1036,206]" />
  <node package="com.some.randomapp" text="Nhận ngay" bounds="[120,1500][960,1640]" />
</hierarchy>
''';
      final anyAdHit = SmartScenarioBuilderService.detectBlockingOverlayOrAdFormInXml(
        xmlContent: anyAppAdXml,
        screenWidth: 1080,
        screenHeight: 1920,
      );
      expect(anyAdHit, isNotNull);
      expect(anyAdHit!.cx, 988);
      expect(anyAdHit.cy, 158);

      // 2. Quảng cáo trên TikTok / app khác có resource-id close_btn không có text
      const resIdCloseAdXml = '''
<hierarchy rotation="0">
  <node package="com.ss.android.ugc.trill" resource-id="com.ss.android.ugc.trill:id/ad_close_btn" bounds="[950,90][1040,180]" />
  <node package="com.ss.android.ugc.trill" text="Mua ngay trên Shop" bounds="[100,1520][980,1640]" />
</hierarchy>
''';
      final resIdHit = SmartScenarioBuilderService.detectBlockingOverlayOrAdFormInXml(
        xmlContent: resIdCloseAdXml,
        screenWidth: 1080,
        screenHeight: 1920,
      );
      expect(resIdHit, isNotNull);
      expect(resIdHit!.cx, 995);
      expect(resIdHit.cy, 135);
      expect(resIdHit.isAdForm, isTrue);

      // 3. Bảng tin Facebook bình thường có nút "Hide post" / "Ẩn bài viết" -> KHÔNG bấm nhầm
      const fbFeedWithHidePostXml = '''
<hierarchy rotation="0">
  <node package="com.facebook.katana" content-desc="Hide post" bounds="[950,420][1040,510]" />
  <node package="com.facebook.katana" text="Like" content-desc="Like" bounds="[40,1320][320,1410]" />
  <node package="com.facebook.katana" text="Comment" content-desc="Comment" bounds="[360,1320][680,1410]" />
</hierarchy>
''';
      expect(
        SmartScenarioBuilderService.detectBlockingOverlayOrAdFormInXml(
          xmlContent: fbFeedWithHidePostXml,
          screenWidth: 1080,
          screenHeight: 1920,
        ),
        isNull,
      );

      // 4. Đang mở khung bình luận (có EditText "Viết bình luận") -> KHÔNG đóng nhầm khung bình luận
      const commentOpenXml = '''
<hierarchy rotation="0">
  <node package="com.facebook.katana" content-desc="Close" bounds="[940,140][1030,230]" />
  <node package="com.facebook.katana" class="android.widget.EditText" editable="true" text="Viết bình luận..." bounds="[40,1740][860,1850]" />
</hierarchy>
''';
      expect(
        SmartScenarioBuilderService.detectBlockingOverlayOrAdFormInXml(
          xmlContent: commentOpenXml,
          screenWidth: 1080,
          screenHeight: 1920,
        ),
        isNull,
      );

      // 5. Trình học UI cũng nhận diện được nút Close/X góc trên thành skip_ad để học mẫu ảnh native
      final analysis = SmartScenarioBuilderService.analyzeUiXml(
        xmlContent: anyAppAdXml,
        platformId: 'custom',
        screenWidth: 1080,
        screenHeight: 1920,
      );
      expect(analysis.candidates.any((c) => c.role == 'skip_ad'), isTrue);
    });

    test('learnAndMergeLiveScreen tự học bổ sung nút Close/X và làm mới giao diện mà không gọi uiautomator dump', () async {
      final shot = img.Image(width: 1080, height: 1920);
      img.fill(shot, color: img.ColorRgb8(248, 249, 250));
      // Vẽ nút Like cũ ở [80, 1320]..[220, 1410]
      img.fillRect(shot, x1: 95, y1: 1335, x2: 205, y2: 1395, color: img.ColorRgb8(24, 119, 242));
      // Vẽ nút X quảng cáo ở [920, 110]..[1010, 200]
      img.fillRect(shot, x1: 932, y1: 122, x2: 998, y2: 188, color: img.ColorRgb8(220, 38, 38));
      final pngBytes = Uint8List.fromList(img.encodePng(shot));

      // Tạo sẵn tri thức ban đầu chỉ có nút Like
      final initialZipPath = p.join(workDir.path, 'fb_initial_1080x1920.zip');
      final initialLikeCrop = SmartScenarioBuilderService.tightCropButtonTemplate(
        fullScreenshotPng: pngBytes,
        left: 80,
        top: 1320,
        right: 220,
        bottom: 1410,
      )!;
      final initialZipBytes = SmartScenarioBuilderService.compileSmartScenarioZip(
        scenarioName: 'Facebook Smart Like LiveTest',
        spec: SocialPlatformSpec.facebook,
        screenWidth: 1080,
        screenHeight: 1920,
        elements: [
          LearnedUiElement(
            role: 'like',
            label: 'Like cũ',
            left: initialLikeCrop.left,
            top: initialLikeCrop.top,
            right: initialLikeCrop.right,
            bottom: initialLikeCrop.bottom,
            detectionAreaLeft: 0,
            detectionAreaTop: 300,
            detectionAreaRight: 400,
            detectionAreaBottom: 1700,
            templateFileName: 'Condition_101.png',
          ),
        ],
        templatePngByFileName: {'Condition_101.png': initialLikeCrop.pngBytes},
      );
      File(initialZipPath).writeAsBytesSync(initialZipBytes);
      await DatabaseService().upsertClickerKnowledge(ClickerLearnedKnowledge(
        platform: 'facebook',
        packageName: 'com.facebook.katana',
        screenResolution: '1080x1920',
        uiLanguage: 'vi',
        scenarioName: 'Facebook Smart Like LiveTest',
        scenarioZipPath: initialZipPath,
        elements: [
          LearnedUiElement(
            role: 'like',
            label: 'Like cũ',
            left: initialLikeCrop.left,
            top: initialLikeCrop.top,
            right: initialLikeCrop.right,
            bottom: initialLikeCrop.bottom,
            detectionAreaLeft: 0,
            detectionAreaTop: 300,
            detectionAreaRight: 400,
            detectionAreaBottom: 1700,
            templateFileName: 'Condition_101.png',
          ),
        ],
      ));

      final adbCmds = <String>[];
      final builder = SmartScenarioBuilderService(
        libraryRootOverride: workDir.path,
        rawAdbRunner: (exe, args, {binaryStdout = false}) async {
          adbCmds.add(args.join(' '));
          if (args.contains('screencap')) {
            return ProcessResult(0, 0, pngBytes, '');
          }
          return ProcessResult(0, 0, '', '');
        },
      );

      // 1. Tự học bổ sung nút X quảng cáo mới
      final res1 = await builder.learnAndMergeLiveScreen(
        serial: 'emulator-5554',
        adbExe: 'adb',
        spec: SocialPlatformSpec.facebook,
        scenarioName: 'Facebook Smart Like LiveTest',
        xmlContent: '<hierarchy><node package="com.facebook.katana" content-desc="Close" bounds="[920,110][1010,200]" /></hierarchy>',
        screenWidth: 1080,
        screenHeight: 1920,
        enabledActions: const ['scroll', 'like', 'dismiss_popup'],
        explicitPopupCandidate: (
          left: 920,
          top: 110,
          right: 1010,
          bottom: 200,
          label: 'Close',
          role: 'skip_ad',
        ),
        recordHistory: true,
      );

      expect(res1.learned, isTrue, reason: res1.message);
      expect(res1.addedOrUpdatedCount, 1);
      expect(res1.knowledge?.elements.any((e) => e.role == 'like'), isTrue);
      expect(res1.knowledge?.elements.any((e) => e.role == 'skip_ad'), isTrue);
      // Tuyệt đối không dùng uiautomator dump
      expect(adbCmds.any((c) => c.contains('uiautomator')), isFalse);

      // Kiểm tra .zip vừa biên dịch lại chứa đủ cả mẫu ảnh Like cũ và mẫu ảnh Close/X mới
      final mergedArchive = ZipDecoder().decodeBytes(File(res1.scenarioZipPath!).readAsBytesSync());
      final pngEntries = mergedArchive.files.where((f) => f.name.endsWith('.png')).toList();
      expect(pngEntries.length, 2);

      // Kiểm tra nhật ký SQLite ghi nhận actionType = 'live_self_learn'
      final logs = await DatabaseService().getClickerActivityLogs(limit: 20, platform: 'facebook');
      expect(logs.any((l) => l.actionType == 'live_self_learn' && l.scenarioName == 'Facebook Smart Like LiveTest'), isTrue);

      // 2. Gọi lại với cùng tọa độ nút Close đã học -> nhận biết trùng, không học lặp
      final dupRes = await builder.learnAndMergeLiveScreen(
        serial: 'emulator-5554',
        adbExe: 'adb',
        spec: SocialPlatformSpec.facebook,
        scenarioName: 'Facebook Smart Like LiveTest',
        xmlContent: '<hierarchy><node package="com.facebook.katana" content-desc="Close" bounds="[920,110][1010,200]" /></hierarchy>',
        screenWidth: 1080,
        screenHeight: 1920,
        enabledActions: const ['scroll', 'like', 'dismiss_popup'],
        explicitPopupCandidate: (
          left: 920,
          top: 110,
          right: 1010,
          bottom: 200,
          label: 'Close',
          role: 'skip_ad',
        ),
        recordHistory: false,
      );
      expect(dupRes.learned, isFalse);
    });
  });
}
