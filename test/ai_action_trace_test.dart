import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;
import 'package:agent_mxh_auto/core/services/ai_action_trace_service.dart';
import 'package:agent_mxh_auto/core/services/database_service.dart';
import 'package:agent_mxh_auto/core/services/smart_autoclicker_service.dart';

Uint8List _makeSyntheticScreen({
  int width = 1080,
  int height = 1920,
  int bgR = 245,
  int bgG = 245,
  int bgB = 245,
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
  final testUserKey = 'ai_trace_${DateTime.now().millisecondsSinceEpoch}';
  final workDir = Directory(p.join(Directory.current.path, '.dart_tool', 'ai_trace_test'));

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

  group('AiActionTraceService — Ghi vệt hành động AI & biên dịch kịch bản đa bước v25', () {
    test('parseAdbCommandToActions tách chính xác tap, swipe, text (ADB/B64), keyevent, sleep và lệnh nối chuỗi', () {
      final chained = AiActionTraceService.parseAdbCommandToActions(
        'adb -s emulator-5554 shell input tap 540 1200 && sleep 1.5 && input touchscreen swipe 540 1500 540 400 420 && input keyevent 4',
      );
      expect(chained.actions.length, 4);
      expect(chained.actions[0].actionType, RecordedTraceActionType.tap);
      expect(chained.actions[0].x, 540);
      expect(chained.actions[0].y, 1200);
      expect(chained.actions[1].actionType, RecordedTraceActionType.pause);
      expect(chained.actions[1].durationMs, 1500);
      expect(chained.actions[2].actionType, RecordedTraceActionType.swipe);
      expect(chained.actions[2].y2, 400);
      expect(chained.actions[2].durationMs, 420);
      expect(chained.actions[3].actionType, RecordedTraceActionType.systemBack);

      final b64Msg = base64Encode(utf8.encode('Điểm danh xong'));
      final textAndEnter = AiActionTraceService.parseAdbCommandToActions(
        'shell am broadcast -a ADB_INPUT_B64 --es msg $b64Msg && input keyevent 66',
      );
      expect(textAndEnter.actions.length, 1);
      expect(textAndEnter.actions.first.actionType, RecordedTraceActionType.text);
      expect(textAndEnter.actions.first.textValue, 'Điểm danh xong');
      expect(textAndEnter.actions.first.validateInput, isTrue);

      final launch = AiActionTraceService.parseAdbCommandToActions(
        'shell monkey -p com.shopee.vn -c android.intent.category.LAUNCHER 1',
      );
      expect(launch.hasInteractiveActions, isFalse);
      expect(launch.launchedPackage, 'com.shopee.vn');

      // Bỏ qua lệnh chỉ đọc & điều khiển Smart-AutoClicker
      final ignored = AiActionTraceService.parseAdbCommandToActions(
        'shell am broadcast -n com.buzbuz.smartautoclicker.debug/.remote.RemoteControlReceiver -a com.buzbuz.smartautoclicker.remote.GET_STATUS',
      );
      expect(ignored.hasInteractiveActions, isFalse);
    });

    test('findMatchingXmlNodeAtPoint lấy node con khít nhất & cropVisualPatchAroundPoint hỗ trợ cả app game không có XML', () {
      const xml = '''
      <hierarchy rotation="0">
        <node text="" content-desc="" clickable="false" bounds="[0,1000][1080,1700]">
          <node text="Điểm danh ngay" content-desc="" resource-id="com.shopee.vn:id/btn_checkin" clickable="true" bounds="[320,1360][760,1470]" />
        </node>
      </hierarchy>
      ''';

      final matched = AiActionTraceService.findMatchingXmlNodeAtPoint(
        xmlContent: xml,
        x: 540,
        y: 1410,
        screenWidth: 1080,
        screenHeight: 1920,
      );
      expect(matched, isNotNull);
      expect(matched!.label, 'Điểm danh ngay');
      expect(matched.left, 320);
      expect(matched.top, 1360);

      // Màn hình game Canvas/OpenGL không có XML: có nút cam ở (540, 1400), còn góc trên trái (150, 200) là nền trống đơn sắc
      final gameScreen = _makeSyntheticScreen(
        bgR: 20,
        bgG: 24,
        bgB: 32,
        rects: [
          (x1: 500, y1: 1370, x2: 580, y2: 1430, r: 240, g: 120, b: 30),
        ],
      );

      final visualButton = AiActionTraceService.cropVisualPatchAroundPoint(
        fullScreenshotPng: gameScreen,
        x: 540,
        y: 1400,
      );
      expect(visualButton, isNotNull);
      expect(visualButton!.pngBytes.length, greaterThan(100));

      // Vùng nền đơn sắc không có chi tiết -> từ chối tạo ảnh mẫu để tránh khớp nhầm toàn màn hình
      final blankArea = AiActionTraceService.cropVisualPatchAroundPoint(
        fullScreenshotPng: gameScreen,
        x: 150,
        y: 200,
      );
      expect(blankArea, isNull);
    });

    test('finalizeAndLearnFromTrace biên dịch quy trình 3 tầng đa bước (TOGGLE_EVENT + GESTURE + TEXT + SYSTEM), lưu SQLite và nạp Smart-AutoClicker', () async {
      final screen1 = _makeSyntheticScreen(
        bgR: 250,
        bgG: 250,
        bgB: 250,
        rects: [(x1: 380, y1: 1380, x2: 700, y2: 1450, r: 238, g: 77, b: 45)],
      );
      final screen2 = _makeSyntheticScreen(
        bgR: 25,
        bgG: 25,
        bgB: 35,
        rects: [(x1: 490, y1: 1060, x2: 590, y2: 1140, r: 255, g: 210, b: 0)],
      );
      final screen3 = _makeSyntheticScreen(
        bgR: 240,
        bgG: 240,
        bgB: 245,
        rects: [(x1: 420, y1: 1620, x2: 660, y2: 1700, r: 16, g: 185, b: 129)],
      );

      const xml1 = '''
      <hierarchy rotation="0">
        <node text="Điểm danh" content-desc="" resource-id="com.shopee.vn:id/btn_checkin" clickable="true" bounds="[350,1350][730,1480]" />
      </hierarchy>
      ''';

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
                {'id': 21, 'name': 'Shopee - Diem danh (3 buoc)', 'type': 'smart', 'eventCount': 3},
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

      final traceService = AiActionTraceService(
        clickerService: mockClicker,
        libraryRootOverride: p.join(workDir.path, 'trace_lib'),
      );
      final session = AiActionTraceSession();
      final t0 = DateTime(2026, 12, 6, 15, 30, 0);

      // Bước 1: Tap nút "Điểm danh" (có XML)
      session.cacheUiXml('emulator-5554', xml1);
      traceService.commitParsedActionsToSession(
        session: session,
        serial: 'emulator-5554',
        parsed: AiActionTraceService.parseAdbCommandToActions('shell input tap 540 1415'),
        snapshot: PreActionSnapshot(
          screenshotPng: screen1,
          foregroundPackage: 'com.shopee.vn',
          cachedUiXml: xml1,
        ),
      );

      // Tap trùng thử lại ngay sát thời điểm trên cùng vị trí -> phải bị khử trùng lặp
      session.addStep(RecordedTraceStep(
        serial: 'emulator-5554',
        packageName: 'com.shopee.vn',
        actionType: RecordedTraceActionType.tap,
        timestamp: session.stepsFor('emulator-5554').last.timestamp.add(const Duration(milliseconds: 400)),
        x: 545,
        y: 1418,
        beforeScreenshotPng: screen1,
      ));

      // Bước 2: Tap nút "Nhận xu" trên Canvas không có XML + Vuốt + Nhập chữ + Enter + Back
      session.addStep(RecordedTraceStep(
        serial: 'emulator-5554',
        packageName: 'com.shopee.vn',
        actionType: RecordedTraceActionType.tap,
        timestamp: t0.add(const Duration(seconds: 3)),
        x: 540,
        y: 1100,
        label: 'Nhan xu',
        beforeScreenshotPng: screen2,
      ));
      session.addStep(RecordedTraceStep(
        serial: 'emulator-5554',
        packageName: 'com.shopee.vn',
        actionType: RecordedTraceActionType.swipe,
        timestamp: t0.add(const Duration(seconds: 5)),
        x: 540,
        y: 1500,
        x2: 540,
        y2: 550,
        durationMs: 380,
      ));
      session.addStep(RecordedTraceStep(
        serial: 'emulator-5554',
        packageName: 'com.shopee.vn',
        actionType: RecordedTraceActionType.text,
        timestamp: t0.add(const Duration(seconds: 6)),
        textValue: 'Hoan thanh',
        validateInput: true,
      ));
      session.addStep(RecordedTraceStep(
        serial: 'emulator-5554',
        packageName: 'com.shopee.vn',
        actionType: RecordedTraceActionType.systemBack,
        timestamp: t0.add(const Duration(seconds: 7)),
      ));

      // Bước 3: Tap nút "Xác nhận" ở màn hình cuối
      session.addStep(RecordedTraceStep(
        serial: 'emulator-5554',
        packageName: 'com.shopee.vn',
        actionType: RecordedTraceActionType.tap,
        timestamp: t0.add(const Duration(seconds: 9)),
        x: 540,
        y: 1660,
        label: 'Xac nhan',
        beforeScreenshotPng: screen3,
      ));

      final result = await traceService.finalizeAndLearnFromTrace(
        session: session,
        serial: 'emulator-5554',
        adbExeOverride: 'adb',
        hintUrlOrText: 'Mở Shopee điểm danh nhận xu mỗi ngày',
        personaKey: '10.0.0.8',
        personaName: 'Shopee Farmer',
        autoImportToDevice: true,
      );

      expect(result, isNotNull);
      expect(result!.success, isTrue, reason: result.message);
      expect(result.importedToDevice, isTrue);
      expect(result.stageCount, 3);
      expect(result.knowledge, isNotNull);
      expect(result.knowledge!.platform, 'shopee');
      expect(result.knowledge!.packageName, 'com.shopee.vn');
      expect(result.knowledge!.scenarioName, 'Shopee - Diem danh (3 buoc)');
      expect(result.knowledge!.elements.length, 3);
      expect(result.knowledge!.elements.map((e) => e.role).toList(), ['step_1', 'step_2', 'step_3']);

      // Kiểm tra chi tiết cấu trúc FSM v25 trong file .zip đầu ra
      final zipFile = File(result.knowledge!.scenarioZipPath);
      expect(zipFile.existsSync(), isTrue);
      final archive = ZipDecoder().decodeBytes(zipFile.readAsBytesSync());
      expect(archive.files.any((f) => f.name == '1/Condition_101.png'), isTrue);
      expect(archive.files.any((f) => f.name == '1/Condition_102.png'), isTrue);
      expect(archive.files.any((f) => f.name == '1/Condition_103.png'), isTrue);

      final jsonEntry = archive.files.firstWhere((f) => f.name == '1/1.json');
      final payload = jsonDecode(utf8.decode(jsonEntry.content as List<int>)) as Map<String, dynamic>;
      expect(payload['version'], 25);
      final events = (payload['scenario'] as Map<String, dynamic>)['events'] as List<dynamic>;
      expect(events.length, 3);
      final counters = (payload['scenario'] as Map<String, dynamic>)['counters'] as List<dynamic>;
      expect(counters, isNotEmpty);
      for (final c in counters.cast<Map<String, dynamic>>()) {
        expect(c.keys.toSet(), {'name', 'scenarioId', 'startingValue'});
      }

      // Tầng 1 bật sẵn, tắt chính nó (10) và bật tầng 2 (11)
      final ev0 = events[0] as Map<String, dynamic>;
      expect((ev0['event'] as Map)['enabledOnStart'], isTrue);
      final ev0Toggle = (ev0['actions'] as List).firstWhere((a) => (a['action'] as Map)['type'] == 'TOGGLE_EVENT');
      expect((ev0Toggle['action'] as Map)['toggleAll'], isFalse);
      final ev0Toggles = ev0Toggle['eventsToggle'] as List;
      expect(ev0Toggles.any((t) => t['type'] == 'DISABLE' && t['toggleEventId'] == 10), isTrue);
      expect(ev0Toggles.any((t) => t['type'] == 'ENABLE' && t['toggleEventId'] == 11), isTrue);

      // Tầng 2 ban đầu tắt, chứa đủ CLICK + GESTURE + TEXT + SYSTEM BACK + TOGGLE (11 -> 12)
      final ev1 = events[1] as Map<String, dynamic>;
      expect((ev1['event'] as Map)['enabledOnStart'], isFalse);
      final ev1ActionTypes = (ev1['actions'] as List).map((a) => (a['action'] as Map)['type']).toList();
      expect(ev1ActionTypes, containsAll(['CLICK', 'GESTURE', 'TEXT', 'SYSTEM', 'TOGGLE_EVENT']));
      final textAct = (ev1['actions'] as List).firstWhere((a) => (a['action'] as Map)['type'] == 'TEXT')['action'] as Map;
      expect(textAct['textValue'], 'Hoan thanh');
      expect(textAct['textValidateInput'], isTrue);
      final sysAct = (ev1['actions'] as List).firstWhere((a) => (a['action'] as Map)['type'] == 'SYSTEM')['action'] as Map;
      expect(sysAct['systemActionType'], 'BACK');

      // Tầng 3 ban đầu tắt, cộng bộ đếm workflow_cycles và quay vòng bật lại tầng 1 (12 -> 10)
      final ev2 = events[2] as Map<String, dynamic>;
      expect((ev2['event'] as Map)['enabledOnStart'], isFalse);
      final ev2Actions = ev2['actions'] as List;
      expect(ev2Actions.any((a) => (a['action'] as Map)['type'] == 'CHANGE_COUNTER'), isTrue);
      final ev2Toggles = ev2Actions.firstWhere((a) => (a['action'] as Map)['type'] == 'TOGGLE_EVENT')['eventsToggle'] as List;
      expect(ev2Toggles.any((t) => t['type'] == 'DISABLE' && t['toggleEventId'] == 12), isTrue);
      expect(ev2Toggles.any((t) => t['type'] == 'ENABLE' && t['toggleEventId'] == 10), isTrue);

      // Kiểm tra SQLite đã lưu cả kho tri thức và nhật ký actionType = ai_trace_learn
      final savedKnowledge = await DatabaseService().findBestClickerKnowledge(platform: 'shopee');
      expect(savedKnowledge, isNotNull);
      expect(savedKnowledge!.scenarioName, 'Shopee - Diem danh (3 buoc)');

      final logs = await DatabaseService().getClickerActivityLogs(platform: 'shopee');
      expect(logs, isNotEmpty);
      expect(logs.first.actionType, 'ai_trace_learn');
      expect(logs.first.status, 'success');
      expect(logs.first.metadata?['stageCount'], 3);
    });
  });
}
