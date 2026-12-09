import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;
import 'package:agent_mxh_auto/core/services/database_service.dart';
import 'package:agent_mxh_auto/core/services/ldplayer_adb_discovery.dart';
import 'package:agent_mxh_auto/core/services/smart_autoclicker_service.dart';
import 'package:agent_mxh_auto/core/services/smart_scenario_builder_service.dart';
import 'package:agent_mxh_auto/models/persona_profile_model.dart';
import 'package:agent_mxh_auto/models/schedule_task_model.dart';
import 'package:agent_mxh_auto/providers/schedule_provider.dart';

void main() {
  final testUserKey = 'smart_clicker_int_${DateTime.now().millisecondsSinceEpoch}';
  final workDir = Directory(p.join(Directory.current.path, '.dart_tool', 'smart_clicker_test'));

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

  group('Smart-AutoClicker ADB Remote Bridge & Schedule Integration', () {
    test('mergeAccessibilityServices giữ nguyên dịch vụ cũ và không trùng lặp', () {
      const target = 'com.buzbuz.smartautoclicker.debug/com.buzbuz.smartautoclicker.SmartAutoClickerService';

      expect(SmartAutoClickerService.mergeAccessibilityServices('', target), target);
      expect(SmartAutoClickerService.mergeAccessibilityServices('null\n', target), target);
      expect(
        SmartAutoClickerService.mergeAccessibilityServices('com.other/svc.A', target),
        'com.other/svc.A:$target',
      );
      expect(
        SmartAutoClickerService.mergeAccessibilityServices('com.other/svc.A:$target', target),
        'com.other/svc.A:$target',
      );
      expect(
        SmartAutoClickerService.removeAccessibilityService('com.other/svc.A:$target', target),
        'com.other/svc.A',
      );
      expect(
        SmartAutoClickerService.removeAccessibilityService(target, target),
        '',
      );
    });

    test('waitForAccessibilityReady tự tắt-bật rebind AccessibilityService khi lần kiểm tra đầu chưa kết nối', () async {
      final cmds = <String>[];
      String lastStatusJson = '';
      bool rebound = false;

      String extractExtra(List<String> args, String key) {
        for (int i = 0; i < args.length - 1; i++) {
          if (args[i] == key) return args[i + 1];
        }
        return '';
      }

      final service = SmartAutoClickerService(
        commandRunner: (exe, args) async {
          final joined = args.join(' ');
          cmds.add(joined);
          if (joined.contains('settings get secure enabled_accessibility_services')) {
            return ProcessResult(
              0,
              0,
              'com.other/svc.A:com.buzbuz.smartautoclicker.debug/com.buzbuz.smartautoclicker.SmartAutoClickerService\n',
              '',
            );
          }
          if (joined.contains('settings put secure enabled_accessibility_services com.other/svc.A') &&
              !joined.contains('SmartAutoClickerService')) {
            // Đã gỡ tạm component của Smart-AutoClicker để kích hoạt ContentObserver
            rebound = true;
            return ProcessResult(0, 0, '', '');
          }
          if (joined.contains(SmartAutoClickerService.actionGetStatus)) {
            final reqId = extractExtra(args, 'request_id');
            lastStatusJson = jsonEncode({
              'ok': true,
              'requestId': reqId,
              'action': 'GET_STATUS',
              'lastAction': 'IDLE',
              'timestampMs': DateTime.now().millisecondsSinceEpoch,
              'packageName': 'com.buzbuz.smartautoclicker.debug',
              'accessibilityReady': rebound,
              'overlayPermissionGranted': true,
              'scenarioLoaded': false,
              'isDetecting': false,
            });
            return ProcessResult(0, 0, 'Broadcast completed: result=0\n', '');
          }
          if (joined.contains('shell cat /sdcard/Android/data/com.buzbuz.smartautoclicker.debug/files/remote_status.json')) {
            return ProcessResult(0, 0, lastStatusJson, '');
          }
          return ProcessResult(0, 0, '', '');
        },
      );

      final ready = await service.waitForAccessibilityReady(
        adbExe: 'adb',
        serial: 'emulator-5554',
        packageName: SmartAutoClickerService.debugPackageName,
        timeout: const Duration(seconds: 5),
        pollDelay: const Duration(milliseconds: 50),
        rebindPause: const Duration(milliseconds: 30),
      );

      expect(ready, isNotNull);
      expect(ready!.accessibilityReady, isTrue);
      expect(cmds.any((c) => c.contains('ACCESS_RESTRICTED_SETTINGS allow')), isTrue);
      expect(cmds.any((c) => c.endsWith('settings put secure enabled_accessibility_services com.other/svc.A')), isTrue);
      expect(
        cmds.any((c) => c.contains('com.other/svc.A:com.buzbuz.smartautoclicker.debug/com.buzbuz.smartautoclicker.SmartAutoClickerService')),
        isTrue,
      );
    });

    test('detectInstalledPackage ưu tiên bản có Remote Bridge khi cài song song release cũ và debug mới', () async {
      final service = SmartAutoClickerService(
        commandRunner: (exe, args) async {
          final joined = args.join(' ');
          if (joined.contains('pm list packages com.buzbuz.smartautoclicker')) {
            return ProcessResult(
              0,
              0,
              'package:com.buzbuz.smartautoclicker\npackage:com.buzbuz.smartautoclicker.debug\n',
              '',
            );
          }
          if (joined.contains('dumpsys package com.buzbuz.smartautoclicker.debug')) {
            return ProcessResult(
              0,
              0,
              'com.buzbuz.smartautoclicker.debug/com.buzbuz.smartautoclicker.remote.RemoteControlReceiver\n',
              '',
            );
          }
          if (joined.contains('dumpsys package com.buzbuz.smartautoclicker')) {
            return ProcessResult(0, 0, 'Activity Resolver Table:\n  android.intent.action.MAIN\n', '');
          }
          return ProcessResult(0, 0, '', '');
        },
      );

      final picked = await service.detectInstalledPackage(adbExe: 'adb', serial: 'emulator-5554');
      expect(picked, SmartAutoClickerService.debugPackageName);
    });

    test('shellQuote bọc an toàn tên kịch bản có dấu cách và ký tự đặc biệt cho adb shell', () {
      expect(SmartAutoClickerService.shellQuote('Facebook Smart Like'), "'Facebook Smart Like'");
      expect(SmartAutoClickerService.shellQuote("Kịch bản O'Brien"), "'Kịch bản O'\\''Brien'");
      expect(SmartAutoClickerService.shellQuote('fb_like_1'), 'fb_like_1');
    });

    test('ScheduleTaskModel lưu/đọc đầy đủ trường Smart-AutoClicker và tương thích bản ghi cũ', () {
      final legacy = ScheduleTaskModel.fromMap({
        'id': 7,
        'title': 'Like cũ',
        'task_type': 'like',
        'target_url': 'https://tiktok.com',
        'persona_ips': '10.0.0.1',
        'scheduled_time': '2026-12-06T12:00:00.000',
      });
      expect(legacy.isSmartClicker, isFalse);
      expect(legacy.clickerScenarioType, 'auto');
      expect(legacy.clickerDurationSeconds, 120);
      expect(legacy.clickerHideMenu, isFalse);

      final clicker = ScheduleTaskModel(
        id: 8,
        title: 'Nuôi nick sáng',
        taskType: 'smart_clicker',
        executionMode: 'device',
        targetUrl: 'https://www.tiktok.com',
        clickerScenarioName: 'TikTok Feed Farm',
        clickerScenarioType: 'smart',
        clickerBackupPath: '/tmp/farm.zip',
        clickerDurationSeconds: 300,
        clickerBroadcastAction: 'com.mxh.START_FARM',
        clickerHideMenu: true,
        personaIps: const ['10.0.0.2'],
        scheduledTime: DateTime(2026, 12, 6, 14, 30),
      );
      final roundTrip = ScheduleTaskModel.fromMap(clicker.toMap());
      expect(roundTrip.isSmartClicker, isTrue);
      expect(roundTrip.clickerScenarioName, 'TikTok Feed Farm');
      expect(roundTrip.clickerScenarioType, 'smart');
      expect(roundTrip.clickerBackupPath, '/tmp/farm.zip');
      expect(roundTrip.clickerDurationSeconds, 300);
      expect(roundTrip.clickerBroadcastAction, 'com.mxh.START_FARM');
      expect(roundTrip.clickerHideMenu, isTrue);
    });

    test('SmartAutoClickerService chạy trọn gói: cấp quyền, nạp .zip, mở URL, chạy kịch bản và tự dừng', () async {
      final zipFile = File(p.join(workDir.path, 'tiktok_farm.zip'))..writeAsStringSync('fake-zip-bytes');

      final recordedCmds = <String>[];
      String lastStatusJson = '';
      int statusPollCount = 0;

      String extractExtra(List<String> args, String key) {
        for (int i = 0; i < args.length - 1; i++) {
          if (args[i] == key) return args[i + 1];
        }
        return '';
      }

      final service = SmartAutoClickerService(
        commandRunner: (exe, args) async {
          final joined = args.join(' ');
          recordedCmds.add(joined);

          if (joined.contains('pm list packages com.buzbuz.smartautoclicker')) {
            return ProcessResult(0, 0, 'package:com.buzbuz.smartautoclicker.debug\n', '');
          }
          if (joined.contains('dumpsys package com.buzbuz.smartautoclicker.debug')) {
            // Mô phỏng đúng output thật của Android `dumpsys package`: chỉ hiện RemoteControlReceiver có intent-filter
            return ProcessResult(
              0,
              0,
              'c2bd2 com.buzbuz.smartautoclicker.debug/com.buzbuz.smartautoclicker.remote.RemoteControlReceiver filter f4d4a3\n'
              '  Action: "com.buzbuz.smartautoclicker.remote.LIST_SCENARIOS"\n',
              '',
            );
          }
          if (joined.contains('settings get secure enabled_accessibility_services')) {
            return ProcessResult(0, 0, 'com.example/com.example.OtherSvc\n', '');
          }
          if (joined.contains(SmartAutoClickerService.actionGetStatus)) {
            final reqId = extractExtra(args, 'request_id');
            statusPollCount++;
            final autoStopped = statusPollCount >= 3;
            lastStatusJson = jsonEncode({
              'ok': true,
              'requestId': reqId,
              'action': 'GET_STATUS',
              'lastAction': autoStopped ? 'AUTO_STOPPED' : 'START_SCENARIO',
              'timestampMs': DateTime.now().millisecondsSinceEpoch,
              'packageName': 'com.buzbuz.smartautoclicker.debug',
              'accessibilityReady': true,
              'overlayPermissionGranted': true,
              'scenarioLoaded': !autoStopped,
              'isDetecting': !autoStopped,
              'activeScenarioId': autoStopped ? null : 42,
              'activeScenarioName': autoStopped ? null : 'TikTok Feed Farm',
              'activeScenarioType': autoStopped ? null : 'smart',
            });
            return ProcessResult(0, 0, 'Broadcast completed: result=0\n', '');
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
                {'id': 42, 'name': 'TikTok Feed Farm', 'type': 'smart', 'eventCount': 5},
              ],
            });
            return ProcessResult(0, 0, 'Broadcast completed: result=0\n', '');
          }
          if (joined.contains('RemoteControlLauncherActivity')) {
            final reqId = extractExtra(args, 'request_id');
            lastStatusJson = jsonEncode({
              'ok': true,
              'requestId': reqId,
              'action': 'START_SCENARIO',
              'lastAction': 'START_SCENARIO',
              'timestampMs': DateTime.now().millisecondsSinceEpoch,
              'packageName': 'com.buzbuz.smartautoclicker.debug',
              'accessibilityReady': true,
              'overlayPermissionGranted': true,
              'scenarioLoaded': true,
              'isDetecting': true,
              'activeScenarioId': 42,
              'activeScenarioName': 'TikTok Feed Farm',
              'activeScenarioType': 'smart',
            });
            return ProcessResult(0, 0, 'Starting: Intent\n', '');
          }
          if (joined.contains(SmartAutoClickerService.actionStopScenario)) {
            final reqId = extractExtra(args, 'request_id');
            lastStatusJson = jsonEncode({
              'ok': true,
              'requestId': reqId,
              'action': 'STOP_SCENARIO',
              'lastAction': 'STOP_SCENARIO',
              'timestampMs': DateTime.now().millisecondsSinceEpoch,
              'packageName': 'com.buzbuz.smartautoclicker.debug',
              'accessibilityReady': true,
              'overlayPermissionGranted': true,
              'scenarioLoaded': false,
              'isDetecting': false,
            });
            return ProcessResult(0, 0, 'Broadcast completed: result=0\n', '');
          }
          if (joined.contains('shell cat /sdcard/Android/data/com.buzbuz.smartautoclicker.debug/files/remote_status.json')) {
            return ProcessResult(0, 0, lastStatusJson, '');
          }
          return ProcessResult(0, 0, '', '');
        },
      );

      final result = await service.runScheduledScenario(
        serial: 'emulator-5554',
        adbExeOverride: 'adb',
        backupZipPath: zipFile.path,
        scenarioType: 'smart',
        targetUrl: 'https://www.tiktok.com',
        broadcastAction: 'com.mxh.TRIGGER_FEED',
        durationSeconds: 30,
        hideMenu: true,
        pollInterval: const Duration(milliseconds: 50),
        isCancelled: () => false,
      );

      expect(result.completed, isTrue, reason: result.failureReason);
      expect(result.cancelled, isFalse);
      expect(result.evidence, contains('TikTok Feed Farm'));
      expect(recordedCmds.any((c) => c.contains('appops set com.buzbuz.smartautoclicker.debug PROJECT_MEDIA allow')), isTrue);
      expect(recordedCmds.any((c) => c.contains('com.example/com.example.OtherSvc:com.buzbuz.smartautoclicker.debug/com.buzbuz.smartautoclicker.SmartAutoClickerService')), isTrue);
      expect(recordedCmds.any((c) => c.contains('push ${zipFile.path}')), isTrue);
      expect(recordedCmds.any((c) => c.contains('am start -a android.intent.action.VIEW -d https://www.tiktok.com')), isTrue);
      expect(recordedCmds.any((c) => c.contains('am broadcast -a com.mxh.TRIGGER_FEED')), isTrue);
      expect(recordedCmds.any((c) => c.contains(SmartAutoClickerService.actionStopScenario)), isTrue);
      // Quy tắc bắt buộc: chạy Smart-AutoClicker TRƯỚC rồi mới mở ứng dụng/link mục tiêu SAU!
      final startClickerIdx = recordedCmds.indexWhere((c) => c.contains('RemoteControlLauncherActivity'));
      final openAppIdx = recordedCmds.indexWhere((c) => c.contains('am start -a android.intent.action.VIEW -d https://www.tiktok.com'));
      expect(startClickerIdx, greaterThanOrEqualTo(0));
      expect(openAppIdx, greaterThan(startClickerIdx));
      // Cấp sẵn quyền thông báo cho ứng dụng đích để không bị popup chặn
      expect(recordedCmds.any((c) => c.contains('POST_NOTIFICATIONS')), isTrue);
    });

    test('ScheduleProvider lưu DB và thực thi tác vụ smart_clicker qua hàng đợi khóa thiết bị', () async {
      final provider = ScheduleProvider(autoStart: false)
        ..serverResolverOverride = (() async => null)
        ..personasLoaderOverride = (() async => {
              '192.168.1.99': PersonaProfile(
                ip: '192.168.1.99',
                name: 'Diễn viên Android 1',
                age: 24,
                gender: 'Nữ',
                bio: 'Test',
                avatarPrompt: '',
                useExternalDevice: true,
                externalDeviceAddress: '192.168.1.200:5555',
              ),
            });

      final created = await provider.createTask(
        title: 'AutoClicker nuôi nick trưa',
        taskType: 'smart_clicker',
        executionMode: 'browser', // Phải tự ép về 'device'
        targetUrl: '',
        clickerScenarioName: 'Nuoi Nick FB',
        clickerScenarioType: 'smart',
        clickerDurationSeconds: 180,
        clickerHideMenu: true,
        personaIps: const ['192.168.1.99'],
        scheduledTime: DateTime.now().subtract(const Duration(minutes: 1)),
      );
      expect(created, isTrue);

      await provider.loadTasks(recoverInterrupted: false);
      final persisted = provider.tasks.firstWhere((t) => t.title == 'AutoClicker nuôi nick trưa');
      expect(persisted.executionMode, 'device');
      expect(persisted.clickerScenarioName, 'Nuoi Nick FB');
      expect(persisted.clickerDurationSeconds, 180);
      expect(persisted.clickerHideMenu, isTrue);

      String? ranScenario;
      provider.smartClickerTaskRunnerOverride = ({
        required persona,
        required task,
        required adbSerial,
        required adbPath,
        required onStatus,
        required isCancelled,
      }) async {
        ranScenario = task.clickerScenarioName;
        onStatus('Đang chạy kịch bản ${task.clickerScenarioName}...');
        return const SmartAutoClickerRunResult(
          completed: true,
          evidence: 'Đã chạy xong Nuoi Nick FB trong 180s',
        );
      };

      final executed = await provider.executeTaskNow(persisted);
      expect(ranScenario, 'Nuoi Nick FB');
      expect(executed?.status, 'completed');
      expect(executed?.completedIps, contains('192.168.1.99'));
      expect(executed?.resultNote, contains('Nuoi Nick FB'));
    });

    test('PersonaProfile lưu/đọc cấu hình tự động chạy Smart-AutoClicker trên AVD qua SQLite', () async {
      final db = DatabaseService();
      final persona = PersonaProfile(
        ip: '127.0.0.1',
        name: 'Vịnh Xuân Quyền',
        age: 25,
        gender: 'Nam',
        bio: 'Test AVD auto clicker',
        avatarPrompt: '',
        avdName: 'Pixel_10_Pro_persona_127_0_0_1',
        autoRunSmartClicker: true,
        clickerScenarioName: 'Facebook Smart Like',
        clickerBackupPath: 'assets/clicker_scenarios/fb_smart_like.zip',
        clickerTargetAppOrUrl: 'com.facebook.katana',
        clickerHideMenu: true,
      );

      final saved = await db.upsertPersonaProfile(persona);
      expect(saved, isTrue);

      final loadedMap = await db.getPersonaProfiles();
      final loaded = loadedMap['127.0.0.1'];
      expect(loaded, isNotNull);
      expect(loaded!.autoRunSmartClicker, isTrue);
      expect(loaded.clickerScenarioName, 'Facebook Smart Like');
      expect(loaded.clickerBackupPath, 'assets/clicker_scenarios/fb_smart_like.zip');
      expect(loaded.clickerTargetAppOrUrl, 'com.facebook.katana');
      expect(loaded.clickerHideMenu, isTrue);
    });

    test('provisionAndAutoStartOnDevice tự cấp quyền, nạp fb_smart_like.zip, xác nhận chạy trước rồi mới mở Facebook', () async {
      final cmds = <String>[];
      String lastStatusJson = '';
      bool imported = false;
      bool scenarioRunning = false;

      String extractExtra(List<String> args, String key) {
        for (int i = 0; i < args.length - 1; i++) {
          if (args[i] == key) return args[i + 1];
        }
        return '';
      }

      final service = SmartAutoClickerService(
        commandRunner: (exe, args) async {
          final joined = args.join(' ');
          cmds.add(joined);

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
          if (joined.contains(SmartAutoClickerService.actionGetStatus)) {
            final reqId = extractExtra(args, 'request_id');
            lastStatusJson = jsonEncode({
              'ok': true,
              'requestId': reqId,
              'action': 'GET_STATUS',
              'lastAction': 'IDLE',
              'timestampMs': DateTime.now().millisecondsSinceEpoch,
              'packageName': 'com.buzbuz.smartautoclicker.debug',
              'accessibilityReady': true,
              'overlayPermissionGranted': true,
              'scenarioLoaded': scenarioRunning,
              'isDetecting': scenarioRunning,
              'detectionState': scenarioRunning ? 'DETECTING' : 'INACTIVE',
              if (scenarioRunning) 'activeScenarioId': 1,
              if (scenarioRunning) 'activeScenarioName': 'Facebook Smart Like',
              if (scenarioRunning) 'activeScenarioType': 'smart',
            });
            return ProcessResult(0, 0, 'Broadcast completed: result=0\n', '');
          }
          if (joined.contains(SmartAutoClickerService.actionListScenarios)) {
            final reqId = extractExtra(args, 'request_id');
            lastStatusJson = jsonEncode({
              'ok': true,
              'requestId': reqId,
              'action': 'LIST_SCENARIOS',
              'lastAction': 'LIST_SCENARIOS',
              'timestampMs': DateTime.now().millisecondsSinceEpoch,
              'packageName': 'com.buzbuz.smartautoclicker.debug',
              'accessibilityReady': true,
              'overlayPermissionGranted': true,
              'scenarioLoaded': false,
              'isDetecting': false,
              'scenarios': imported
                  ? [
                      {'id': 1, 'name': 'Facebook Smart Like', 'type': 'smart', 'eventCount': 2},
                    ]
                  : [],
            });
            return ProcessResult(0, 0, 'Broadcast completed: result=0\n', '');
          }
          if (joined.contains(SmartAutoClickerService.actionImportBackup)) {
            imported = true;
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
                {'id': 1, 'name': 'Facebook Smart Like', 'type': 'smart', 'eventCount': 2},
              ],
            });
            return ProcessResult(0, 0, 'Broadcast completed: result=0\n', '');
          }
          if (joined.contains('RemoteControlLauncherActivity')) {
            scenarioRunning = true;
            final reqId = extractExtra(args, 'request_id');
            lastStatusJson = jsonEncode({
              'ok': true,
              'requestId': reqId,
              'action': 'START_SCENARIO',
              'lastAction': 'START_SCENARIO',
              'timestampMs': DateTime.now().millisecondsSinceEpoch,
              'packageName': 'com.buzbuz.smartautoclicker.debug',
              'accessibilityReady': true,
              'overlayPermissionGranted': true,
              'scenarioLoaded': true,
              'isDetecting': true,
              'activeScenarioId': 1,
              'activeScenarioName': 'Facebook Smart Like',
              'activeScenarioType': 'smart',
            });
            return ProcessResult(0, 0, 'Starting: Intent\n', '');
          }
          if (joined.contains('shell cat /sdcard/Android/data/com.buzbuz.smartautoclicker.debug/files/remote_status.json')) {
            return ProcessResult(0, 0, lastStatusJson, '');
          }
          return ProcessResult(0, 0, '', '');
        },
      );

      final res = await service.provisionAndAutoStartOnDevice(
        serial: 'emulator-5554',
        adbExeOverride: 'adb',
        autoStartScenario: true,
        hideMenu: true,
        verifyTimeout: const Duration(seconds: 2),
        verifyPollDelay: const Duration(milliseconds: 20),
        verifyStabilizeDelay: const Duration(milliseconds: 15),
      );

      expect(res.provisioned, isTrue);
      expect(res.started, isTrue, reason: res.error);
      expect(res.scenarioName, 'Facebook Smart Like');
      expect(cmds.any((c) => c.contains('fb_smart_like.zip')), isTrue);
      expect(cmds.any((c) => c.contains('monkey -p com.facebook.katana')), isTrue);
      expect(cmds.any((c) => c.contains("'Facebook Smart Like'") && c.contains('--el duration_seconds 0')), isTrue);
      final startIdx = cmds.indexWhere((c) => c.contains('RemoteControlLauncherActivity'));
      final verifyStatusIdx = cmds.indexWhere((c) => c.contains(SmartAutoClickerService.actionGetStatus), startIdx + 1);
      final openFbIdx = cmds.indexWhere((c) => c.contains('monkey -p com.facebook.katana'));
      expect(startIdx, greaterThanOrEqualTo(0));
      expect(verifyStatusIdx, greaterThan(startIdx));
      expect(openFbIdx, greaterThan(verifyStatusIdx));
    });

    test('runScheduledScenario ép RESUME và chỉ mở ứng dụng mục tiêu SAU KHI xác nhận isDetecting=true', () async {
      final zipFile = File(p.join(workDir.path, 'yt_gate.zip'))..writeAsStringSync('fake-zip-bytes');
      final recordedCmds = <String>[];
      String lastStatusJson = '';
      bool scenarioLoaded = false;
      bool isDetecting = false;
      int detectingStatusPolls = 0;

      String extractExtra(List<String> args, String key) {
        for (int i = 0; i < args.length - 1; i++) {
          if (args[i] == key) return args[i + 1];
        }
        return '';
      }

      final service = SmartAutoClickerService(
        commandRunner: (exe, args) async {
          final joined = args.join(' ');
          recordedCmds.add(joined);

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
              'packageName': 'com.buzbuz.smartautoclicker.debug',
              'accessibilityReady': true,
              'overlayPermissionGranted': true,
              'scenarioLoaded': false,
              'isDetecting': false,
              'successCount': 1,
              'scenarios': [
                {'id': 9, 'name': 'YouTube Smart Like', 'type': 'smart', 'eventCount': 3},
              ],
            });
            return ProcessResult(0, 0, '', '');
          }
          if (joined.contains('RemoteControlLauncherActivity')) {
            // Mô phỏng trường hợp Android vừa load xong kịch bản (RECORDING) nhưng CHƯA vào DETECTING
            scenarioLoaded = true;
            isDetecting = false;
            final reqId = extractExtra(args, 'request_id');
            lastStatusJson = jsonEncode({
              'ok': true,
              'requestId': reqId,
              'action': 'START_SCENARIO',
              'lastAction': 'START_SCENARIO',
              'packageName': 'com.buzbuz.smartautoclicker.debug',
              'accessibilityReady': true,
              'overlayPermissionGranted': true,
              'scenarioLoaded': true,
              'isDetecting': false,
              'detectionState': 'RECORDING',
              'activeScenarioId': 9,
              'activeScenarioName': 'YouTube Smart Like',
              'activeScenarioType': 'smart',
            });
            return ProcessResult(0, 0, '', '');
          }
          if (joined.contains(SmartAutoClickerService.actionResumeScenario)) {
            isDetecting = true;
            final reqId = extractExtra(args, 'request_id');
            lastStatusJson = jsonEncode({
              'ok': true,
              'requestId': reqId,
              'action': 'RESUME_SCENARIO',
              'lastAction': 'RESUME_SCENARIO',
              'packageName': 'com.buzbuz.smartautoclicker.debug',
              'accessibilityReady': true,
              'overlayPermissionGranted': true,
              'scenarioLoaded': true,
              'isDetecting': true,
              'detectionState': 'DETECTING',
              'activeScenarioId': 9,
              'activeScenarioName': 'YouTube Smart Like',
              'activeScenarioType': 'smart',
            });
            return ProcessResult(0, 0, '', '');
          }
          if (joined.contains(SmartAutoClickerService.actionGetStatus)) {
            final reqId = extractExtra(args, 'request_id');
            if (isDetecting) detectingStatusPolls++;
            final autoStopped = detectingStatusPolls >= 2;
            lastStatusJson = jsonEncode({
              'ok': true,
              'requestId': reqId,
              'action': 'GET_STATUS',
              'lastAction': autoStopped ? 'AUTO_STOPPED' : 'START_SCENARIO',
              'packageName': 'com.buzbuz.smartautoclicker.debug',
              'accessibilityReady': true,
              'overlayPermissionGranted': true,
              'scenarioLoaded': autoStopped ? false : scenarioLoaded,
              'isDetecting': autoStopped ? false : isDetecting,
              'detectionState': autoStopped ? 'INACTIVE' : (isDetecting ? 'DETECTING' : 'RECORDING'),
              'activeScenarioId': autoStopped ? null : (scenarioLoaded ? 9 : null),
              'activeScenarioName': autoStopped ? null : (scenarioLoaded ? 'YouTube Smart Like' : null),
              'activeScenarioType': autoStopped ? null : (scenarioLoaded ? 'smart' : null),
            });
            return ProcessResult(0, 0, '', '');
          }
          if (joined.contains(SmartAutoClickerService.actionStopScenario)) {
            scenarioLoaded = false;
            isDetecting = false;
            final reqId = extractExtra(args, 'request_id');
            lastStatusJson = jsonEncode({
              'ok': true,
              'requestId': reqId,
              'action': 'STOP_SCENARIO',
              'lastAction': 'STOP_SCENARIO',
              'packageName': 'com.buzbuz.smartautoclicker.debug',
              'accessibilityReady': true,
              'overlayPermissionGranted': true,
              'scenarioLoaded': false,
              'isDetecting': false,
            });
            return ProcessResult(0, 0, '', '');
          }
          if (joined.contains('shell cat /sdcard/Android/data/com.buzbuz.smartautoclicker.debug/files/remote_status.json')) {
            return ProcessResult(0, 0, lastStatusJson, '');
          }
          return ProcessResult(0, 0, '', '');
        },
      );

      final result = await service.runScheduledScenario(
        serial: 'emulator-5554',
        adbExeOverride: 'adb',
        backupZipPath: zipFile.path,
        scenarioType: 'smart',
        targetUrl: 'https://www.youtube.com/shorts',
        durationSeconds: 30,
        hideMenu: true,
        recordHistory: false,
        pollInterval: const Duration(milliseconds: 50),
        isCancelled: () => false,
      );

      expect(result.completed, isTrue, reason: result.failureReason);
      final resumeIdx = recordedCmds.indexWhere((c) => c.contains(SmartAutoClickerService.actionResumeScenario));
      final openYoutubeIdx = recordedCmds.indexWhere(
        (c) => c.contains('am start -a android.intent.action.VIEW -d https://www.youtube.com/shorts'),
      );
      expect(resumeIdx, greaterThanOrEqualTo(0));
      expect(openYoutubeIdx, greaterThan(resumeIdx));
    });

    test('runScheduledScenario chặn tuyệt đối mở ứng dụng mục tiêu nếu Smart-AutoClicker không vào được trạng thái đang chạy', () async {
      final zipFile = File(p.join(workDir.path, 'never_detecting.zip'))..writeAsStringSync('fake-zip-bytes');
      final recordedCmds = <String>[];
      String lastStatusJson = '';

      String extractExtra(List<String> args, String key) {
        for (int i = 0; i < args.length - 1; i++) {
          if (args[i] == key) return args[i + 1];
        }
        return '';
      }

      final service = SmartAutoClickerService(
        commandRunner: (exe, args) async {
          final joined = args.join(' ');
          recordedCmds.add(joined);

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
              'packageName': 'com.buzbuz.smartautoclicker.debug',
              'accessibilityReady': true,
              'overlayPermissionGranted': true,
              'scenarioLoaded': false,
              'isDetecting': false,
              'successCount': 1,
              'scenarios': [
                {'id': 11, 'name': 'TikTok Smart Like', 'type': 'smart', 'eventCount': 2},
              ],
            });
            return ProcessResult(0, 0, '', '');
          }
          if (joined.contains('RemoteControlLauncherActivity') ||
              joined.contains(SmartAutoClickerService.actionGetStatus) ||
              joined.contains(SmartAutoClickerService.actionResumeScenario) ||
              joined.contains(SmartAutoClickerService.actionStopScenario)) {
            final reqId = extractExtra(args, 'request_id');
            lastStatusJson = jsonEncode({
              'ok': true,
              'requestId': reqId,
              'action': 'GET_STATUS',
              'lastAction': 'START_SCENARIO',
              'packageName': 'com.buzbuz.smartautoclicker.debug',
              'accessibilityReady': true,
              'overlayPermissionGranted': true,
              'scenarioLoaded': true,
              'isDetecting': false,
              'detectionState': 'RECORDING',
            });
            return ProcessResult(0, 0, '', '');
          }
          if (joined.contains('shell cat /sdcard/Android/data/com.buzbuz.smartautoclicker.debug/files/remote_status.json')) {
            return ProcessResult(0, 0, lastStatusJson, '');
          }
          return ProcessResult(0, 0, '', '');
        },
      );

      final result = await service.runScheduledScenario(
        serial: 'emulator-5554',
        adbExeOverride: 'adb',
        backupZipPath: zipFile.path,
        scenarioType: 'smart',
        targetUrl: 'https://www.tiktok.com',
        durationSeconds: 30,
        hideMenu: true,
        recordHistory: false,
        pollInterval: const Duration(milliseconds: 50),
        isCancelled: () => false,
      );

      expect(result.completed, isFalse);
      expect(result.failureReason, contains('chặn không mở ứng dụng mục tiêu'));
      // BẮT BUỘC: 0 lệnh mở TikTok hay bất kỳ app mục tiêu nào khi Smart-AutoClicker chưa xác nhận chạy!
      expect(recordedCmds.any((c) => c.contains('android.intent.action.VIEW')), isFalse);
      expect(recordedCmds.any((c) => c.contains('monkey -p')), isFalse);
    });

    test('provisionAndAutoStartOnDevice chặn tuyệt đối mở app mục tiêu khi Smart-AutoClicker không xác nhận đang chạy', () async {
      final cmds = <String>[];
      String lastStatusJson = '';

      String extractExtra(List<String> args, String key) {
        for (int i = 0; i < args.length - 1; i++) {
          if (args[i] == key) return args[i + 1];
        }
        return '';
      }

      final service = SmartAutoClickerService(
        commandRunner: (exe, args) async {
          final joined = args.join(' ');
          cmds.add(joined);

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
          if (joined.contains(SmartAutoClickerService.actionListScenarios)) {
            final reqId = extractExtra(args, 'request_id');
            lastStatusJson = jsonEncode({
              'ok': true,
              'requestId': reqId,
              'action': 'LIST_SCENARIOS',
              'lastAction': 'LIST_SCENARIOS',
              'packageName': 'com.buzbuz.smartautoclicker.debug',
              'accessibilityReady': true,
              'overlayPermissionGranted': true,
              'scenarioLoaded': false,
              'isDetecting': false,
              'scenarios': [
                {'id': 1, 'name': 'Facebook Smart Like', 'type': 'smart', 'eventCount': 2},
              ],
            });
            return ProcessResult(0, 0, '', '');
          }
          if (joined.contains('RemoteControlLauncherActivity') ||
              joined.contains(SmartAutoClickerService.actionGetStatus) ||
              joined.contains(SmartAutoClickerService.actionResumeScenario) ||
              joined.contains(SmartAutoClickerService.actionStopScenario)) {
            final reqId = extractExtra(args, 'request_id');
            lastStatusJson = jsonEncode({
              'ok': true,
              'requestId': reqId,
              'action': 'GET_STATUS',
              'lastAction': 'IDLE',
              'packageName': 'com.buzbuz.smartautoclicker.debug',
              'accessibilityReady': true,
              'overlayPermissionGranted': true,
              'scenarioLoaded': false,
              'isDetecting': false,
              'detectionState': 'INACTIVE',
            });
            return ProcessResult(0, 0, '', '');
          }
          if (joined.contains('shell cat /sdcard/Android/data/com.buzbuz.smartautoclicker.debug/files/remote_status.json')) {
            return ProcessResult(0, 0, lastStatusJson, '');
          }
          return ProcessResult(0, 0, '', '');
        },
      );

      final res = await service.provisionAndAutoStartOnDevice(
        serial: 'emulator-5554',
        adbExeOverride: 'adb',
        autoStartScenario: true,
        targetAppOrUrl: 'https://www.youtube.com/shorts',
        hideMenu: true,
        verifyTimeout: const Duration(milliseconds: 250),
        verifyPollDelay: const Duration(milliseconds: 25),
        verifyStabilizeDelay: const Duration(milliseconds: 15),
      );

      expect(res.started, isFalse);
      expect(res.error, contains('chặn không mở ứng dụng mục tiêu'));
      expect(cmds.any((c) => c.contains('android.intent.action.VIEW')), isFalse);
      expect(cmds.any((c) => c.contains('monkey -p')), isFalse);
    });

    test('clickerDurationSeconds=0 được bảo toàn qua Model/SQLite/ScheduleProvider và chạy liên tục tới khi tự tắt bằng tay', () async {
      // 1. Kiểm tra Model & ScheduleProvider không ép 0 về 120
      final continuousTask = ScheduleTaskModel(
        id: 88,
        title: 'Chạy liên tục tới khi tự tắt',
        taskType: 'smart_clicker',
        executionMode: 'device',
        targetUrl: 'https://www.tiktok.com',
        clickerScenarioName: 'TikTok Smart Like',
        clickerScenarioType: 'smart',
        clickerDurationSeconds: 0,
        personaIps: const ['10.0.0.88'],
        scheduledTime: DateTime(2026, 12, 6, 20, 0),
      );
      final roundTrip = ScheduleTaskModel.fromMap(continuousTask.toMap());
      expect(roundTrip.clickerDurationSeconds, 0);
      expect(roundTrip.isContinuousClicker, isTrue);

      final provider = ScheduleProvider(autoStart: false)
        ..serverResolverOverride = (() async => null)
        ..personasLoaderOverride = (() async => {});
      final okCreate = await provider.createTask(
        title: 'Nuôi nick liên tục 0s',
        taskType: 'smart_clicker',
        executionMode: 'device',
        targetUrl: 'https://www.facebook.com',
        clickerScenarioName: 'Facebook Smart Like',
        clickerDurationSeconds: 0,
        personaIps: const ['10.0.0.88'],
        scheduledTime: DateTime(2026, 12, 6, 21, 0),
      );
      expect(okCreate, isTrue);
      await provider.loadTasks(recoverInterrupted: false);
      final saved = provider.tasks.firstWhere((t) => t.title == 'Nuôi nick liên tục 0s');
      expect(saved.clickerDurationSeconds, 0);
      expect(saved.isContinuousClicker, isTrue);

      // 2. Kiểm tra runScheduledScenario(durationSeconds: 0) gửi --el duration_seconds 0 và chỉ dừng khi người dùng hủy bằng tay
      final zipFile = File(p.join(workDir.path, 'continuous_0s.zip'))..writeAsStringSync('fake-zip-bytes');
      final recordedCmds = <String>[];
      String lastStatusJson = '';
      int runningPolls = 0;
      bool userStoppedManually = false;

      String extractExtra(List<String> args, String key) {
        for (int i = 0; i < args.length - 1; i++) {
          if (args[i] == key) return args[i + 1];
        }
        return '';
      }

      final service = SmartAutoClickerService(
        commandRunner: (exe, args) async {
          final joined = args.join(' ');
          recordedCmds.add(joined);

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
              'packageName': 'com.buzbuz.smartautoclicker.debug',
              'accessibilityReady': true,
              'overlayPermissionGranted': true,
              'scenarioLoaded': false,
              'isDetecting': false,
              'successCount': 1,
              'scenarios': [
                {'id': 55, 'name': 'Facebook Smart Like', 'type': 'smart', 'eventCount': 2},
              ],
            });
            return ProcessResult(0, 0, '', '');
          }
          if (joined.contains('RemoteControlLauncherActivity')) {
            final reqId = extractExtra(args, 'request_id');
            lastStatusJson = jsonEncode({
              'ok': true,
              'requestId': reqId,
              'action': 'START_SCENARIO',
              'lastAction': 'START_SCENARIO',
              'packageName': 'com.buzbuz.smartautoclicker.debug',
              'accessibilityReady': true,
              'overlayPermissionGranted': true,
              'scenarioLoaded': true,
              'isDetecting': true,
              'detectionState': 'DETECTING',
              'activeScenarioId': 55,
              'activeScenarioName': 'Facebook Smart Like',
              'activeScenarioType': 'smart',
            });
            return ProcessResult(0, 0, '', '');
          }
          if (joined.contains(SmartAutoClickerService.actionGetStatus)) {
            final reqId = extractExtra(args, 'request_id');
            runningPolls++;
            // Giả lập người dùng chỉ bấm dừng tay sau khi chạy qua nhiều vòng poll
            if (runningPolls >= 5) {
              userStoppedManually = true;
            }
            lastStatusJson = jsonEncode({
              'ok': true,
              'requestId': reqId,
              'action': 'GET_STATUS',
              'lastAction': 'START_SCENARIO',
              'packageName': 'com.buzbuz.smartautoclicker.debug',
              'accessibilityReady': true,
              'overlayPermissionGranted': true,
              'scenarioLoaded': true,
              'isDetecting': true,
              'detectionState': 'DETECTING',
              'activeScenarioId': 55,
              'activeScenarioName': 'Facebook Smart Like',
              'activeScenarioType': 'smart',
            });
            return ProcessResult(0, 0, '', '');
          }
          if (joined.contains(SmartAutoClickerService.actionStopScenario)) {
            final reqId = extractExtra(args, 'request_id');
            lastStatusJson = jsonEncode({
              'ok': true,
              'requestId': reqId,
              'action': 'STOP_SCENARIO',
              'lastAction': 'STOP_SCENARIO',
              'packageName': 'com.buzbuz.smartautoclicker.debug',
              'accessibilityReady': true,
              'overlayPermissionGranted': true,
              'scenarioLoaded': false,
              'isDetecting': false,
            });
            return ProcessResult(0, 0, '', '');
          }
          if (joined.contains('shell cat /sdcard/Android/data/com.buzbuz.smartautoclicker.debug/files/remote_status.json')) {
            return ProcessResult(0, 0, lastStatusJson, '');
          }
          return ProcessResult(0, 0, '', '');
        },
      );

      final runRes = await service.runScheduledScenario(
        serial: 'emulator-5554',
        adbExeOverride: 'adb',
        backupZipPath: zipFile.path,
        scenarioType: 'smart',
        targetUrl: 'https://www.facebook.com',
        durationSeconds: 0,
        hideMenu: true,
        recordHistory: false,
        pollInterval: const Duration(milliseconds: 30),
        isCancelled: () => userStoppedManually,
      );

      expect(runRes.cancelled, isTrue);
      expect(runningPolls, greaterThanOrEqualTo(5));
      expect(
        recordedCmds.any((c) => c.contains('RemoteControlLauncherActivity') && c.contains('--el duration_seconds 0')),
        isTrue,
      );
      expect(recordedCmds.any((c) => c.contains(SmartAutoClickerService.actionStopScenario)), isTrue);
    });

    test('dismissBlockingPopupsViaBridge tự thoát Form quảng cáo Facebook (bấm X -> Rời khỏi -> vuốt qua bài QC) và thoát Chrome redirect', () async {
      final cmds = <String>[];
      String lastReqId = '';
      int uiDumpStep = 0;

      const step1LeadForm = '''
<hierarchy rotation="0">
  <node package="com.facebook.katana" content-desc="Close" bounds="[846,195][942,291]" />
  <node package="com.facebook.katana" class="android.widget.EditText" editable="true" text="Nhập câu trả lời của bạn." bounds="[90,820][990,980]" />
  <node package="com.facebook.katana" text="Suggested answers" bounds="[90,1010][500,1070]" />
  <node package="com.facebook.katana" text="Tiếp tục" bounds="[60,1730][1020,1855]" />
</hierarchy>
''';
      const step2LeaveConfirm = '''
<hierarchy rotation="0">
  <node package="com.facebook.katana" text="Bạn có muốn rời khỏi biểu mẫu này không?" bounds="[120,760][960,840]" />
  <node package="com.facebook.katana" text="Rời khỏi" bounds="[550,940][920,1040]" />
</hierarchy>
''';
      const step3BackOnFeed = '''
<hierarchy rotation="0">
  <node package="com.facebook.katana" text="Like" content-desc="Like" bounds="[40,1320][320,1410]" />
  <node package="com.facebook.katana" text="Comment" content-desc="Comment" bounds="[360,1320][680,1410]" />
</hierarchy>
''';
      const step4ChromeRedirect = '''
<hierarchy rotation="0">
  <node package="com.android.chrome" text="https://quangcao-batdongsan.vn" bounds="[40,100][1040,200]" />
  <node package="com.android.chrome" text="Đăng ký nhận bảng giá" bounds="[80,400][1000,520]" />
</hierarchy>
''';

      final service = SmartAutoClickerService(
        commandRunner: (exe, args) async {
          final joined = args.join(' ');
          cmds.add(joined);
          final reqIdx = args.indexOf('request_id');
          if (reqIdx != -1 && reqIdx + 1 < args.length) {
            lastReqId = args[reqIdx + 1];
          }
          if (joined.contains('dumpsys package')) {
            return ProcessResult(0, 0, 'com.buzbuz.smartautoclicker.remote.DUMP_UI_TREE', '');
          }
          if (joined.contains('wm size')) {
            return ProcessResult(0, 0, 'Physical size: 1080x1920\n', '');
          }
          if (joined.contains('cat /sdcard/Android/data/com.buzbuz.smartautoclicker.debug/files/remote_status.json')) {
            return ProcessResult(
              0,
              0,
              jsonEncode({
                'ok': true,
                'requestId': lastReqId,
                'action': 'DUMP_UI_TREE',
                'lastAction': 'DUMP_UI_TREE',
                'packageName': 'com.buzbuz.smartautoclicker.debug',
                'accessibilityReady': true,
                'overlayPermissionGranted': true,
                'scenarioLoaded': true,
                'isDetecting': true,
              }),
              '',
            );
          }
          if (joined.contains('cat /sdcard/Android/data/com.buzbuz.smartautoclicker.debug/files/remote_ui_dump.xml')) {
            uiDumpStep++;
            if (uiDumpStep == 1) return ProcessResult(0, 0, step1LeadForm, '');
            if (uiDumpStep == 2) return ProcessResult(0, 0, step2LeaveConfirm, '');
            if (uiDumpStep == 3) return ProcessResult(0, 0, step3BackOnFeed, '');
            if (uiDumpStep == 4) return ProcessResult(0, 0, step4ChromeRedirect, '');
            return ProcessResult(0, 0, step3BackOnFeed, '');
          }
          return ProcessResult(0, 0, '', '');
        },
      );

      // Lượt 1: Thoát Facebook Lead Ad Form -> xác nhận Rời khỏi -> vuốt qua bài quảng cáo
      final dismissed1 = await service.dismissBlockingPopupsViaBridge(
        adbExe: 'adb',
        serial: 'emulator-5554',
        packageName: SmartAutoClickerService.debugPackageName,
        expectedPlatformSpec: SocialPlatformSpec.facebook,
        settleDelay: const Duration(milliseconds: 10),
      );
      expect(dismissed1, 2);
      expect(cmds.any((c) => c.contains('input tap 894 243')), isTrue);
      expect(cmds.any((c) => c.contains('input tap 735 990')), isTrue);
      expect(cmds.any((c) => c.contains('input swipe')), isTrue);

      // Lượt 2: Quảng cáo đá sang Chrome -> bấm BACK quay lại Facebook
      cmds.clear();
      final dismissed2 = await service.dismissBlockingPopupsViaBridge(
        adbExe: 'adb',
        serial: 'emulator-5554',
        packageName: SmartAutoClickerService.debugPackageName,
        expectedPlatformSpec: SocialPlatformSpec.facebook,
        settleDelay: const Duration(milliseconds: 10),
      );
      expect(dismissed2, 1);
      expect(cmds.any((c) => c.contains('input keyevent 4')), isTrue);
      expect(cmds.any((c) => c.contains('input swipe')), isTrue);
    });

    test('runScheduledScenario tự học bổ sung nút Close/X giữa phiên và nạp nóng (hot-reload) kịch bản mới không ngắt Accessibility', () async {
      final shot = img.Image(width: 1080, height: 1920);
      img.fill(shot, color: img.ColorRgb8(245, 245, 245));
      img.fillRect(shot, x1: 860, y1: 210, x2: 930, y2: 280, color: img.ColorRgb8(20, 20, 20));
      final fakeScreenshotPng = Uint8List.fromList(img.encodePng(shot));

      final initialZip = File(p.join(workDir.path, 'hot_reload_init.zip'))..writeAsStringSync('init-zip');
      final recordedCmds = <String>[];
      String lastReqId = '';
      String lastAction = 'IDLE';
      int uiDumpCalls = 0;
      int importCount = 0;
      int statusCallsAfterReload = 0;

      const adFormXml = '''
<hierarchy rotation="0">
  <node package="com.facebook.katana" content-desc="Close" bounds="[846,195][942,291]" />
  <node package="com.facebook.katana" class="android.widget.EditText" editable="true" text="Nhập câu trả lời của bạn." bounds="[90,820][990,980]" />
  <node package="com.facebook.katana" text="Suggested answers" bounds="[90,1010][500,1070]" />
  <node package="com.facebook.katana" text="Tiếp tục" bounds="[60,1730][1020,1855]" />
</hierarchy>
''';
      const normalFeedXml = '''
<hierarchy rotation="0">
  <node package="com.facebook.katana" text="Like" content-desc="Like" bounds="[40,1320][320,1410]" />
  <node package="com.facebook.katana" text="Comment" content-desc="Comment" bounds="[360,1320][680,1410]" />
</hierarchy>
''';

      Future<ProcessResult> fakeAdb(String exe, List<String> args, {bool binaryStdout = false}) async {
        final joined = args.join(' ');
        recordedCmds.add(joined);
        final reqIdx = args.indexOf('request_id');
        if (reqIdx != -1 && reqIdx + 1 < args.length) {
          lastReqId = args[reqIdx + 1];
        }
        if (joined.contains('screencap')) {
          return ProcessResult(0, 0, fakeScreenshotPng, '');
        }
        if (joined.contains('pm list packages com.buzbuz.smartautoclicker')) {
          return ProcessResult(0, 0, 'package:com.buzbuz.smartautoclicker.debug\n', '');
        }
        if (joined.contains('dumpsys package com.buzbuz.smartautoclicker.debug')) {
          return ProcessResult(
            0,
            0,
            'RemoteControlReceiver com.buzbuz.smartautoclicker.remote.LIST_SCENARIOS com.buzbuz.smartautoclicker.remote.DUMP_UI_TREE',
            '',
          );
        }
        if (joined.contains('wm size')) {
          return ProcessResult(0, 0, 'Physical size: 1080x1920\n', '');
        }
        if (joined.contains(SmartAutoClickerService.actionImportBackup)) {
          importCount++;
          lastAction = 'IMPORT_BACKUP';
          return ProcessResult(0, 0, '', '');
        }
        if (joined.contains('RemoteControlLauncherActivity')) {
          lastAction = 'START_SCENARIO';
          return ProcessResult(0, 0, '', '');
        }
        if (joined.contains(SmartAutoClickerService.actionGetStatus)) {
          lastAction = 'GET_STATUS';
          if (importCount >= 2) statusCallsAfterReload++;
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
        if (joined.contains('cat /sdcard/Android/data/com.buzbuz.smartautoclicker.debug/files/remote_status.json')) {
          final autoStop = importCount >= 2 && statusCallsAfterReload >= 2;
          return ProcessResult(
            0,
            0,
            jsonEncode({
              'ok': true,
              'requestId': lastReqId,
              'action': lastAction,
              'lastAction': autoStop ? 'AUTO_STOPPED' : lastAction,
              'packageName': 'com.buzbuz.smartautoclicker.debug',
              'accessibilityReady': true,
              'overlayPermissionGranted': true,
              'scenarioLoaded': !autoStop && lastAction != 'STOP_SCENARIO',
              'isDetecting': !autoStop && lastAction != 'STOP_SCENARIO',
              'detectionState': autoStop ? 'INACTIVE' : 'DETECTING',
              'activeScenarioId': autoStop ? null : 77,
              'activeScenarioName': autoStop ? null : 'Facebook Smart Like',
              'activeScenarioType': autoStop ? null : 'smart',
              'successCount': 1,
              'scenarios': [
                {'id': 77, 'name': 'Facebook Smart Like', 'type': 'smart', 'eventCount': 4},
              ],
            }),
            '',
          );
        }
        if (joined.contains('cat /sdcard/Android/data/com.buzbuz.smartautoclicker.debug/files/remote_ui_dump.xml')) {
          uiDumpCalls++;
          // Lần đầu tiên sau khi vào vòng chạy (uiDumpCalls == 2 sau lần dọn popup lúc mở app) gặp Form quảng cáo
          if (uiDumpCalls == 2) return ProcessResult(0, 0, adFormXml, '');
          return ProcessResult(0, 0, normalFeedXml, '');
        }
        return ProcessResult(0, 0, '', '');
      }

      final clickerService = SmartAutoClickerService(
        commandRunner: (exe, args) => fakeAdb(exe, args),
      );
      final liveBuilder = SmartScenarioBuilderService(
        clickerService: clickerService,
        libraryRootOverride: workDir.path,
        rawAdbRunner: fakeAdb,
      );

      final result = await clickerService.runScheduledScenario(
        serial: 'emulator-5554',
        adbExeOverride: 'adb',
        backupZipPath: initialZip.path,
        scenarioName: 'Facebook Smart Like',
        scenarioType: 'smart',
        targetUrl: 'https://www.facebook.com',
        requestedActions: const ['scroll', 'like', 'dismiss_popup'],
        durationSeconds: 30,
        hideMenu: true,
        recordHistory: false,
        pollInterval: const Duration(milliseconds: 30),
        adGuardInterval: const Duration(milliseconds: 20),
        liveSelfLearnInterval: const Duration(seconds: 60),
        scenarioBuilderOverride: liveBuilder,
        isCancelled: () => false,
      );

      expect(result.completed, isTrue, reason: result.failureReason);
      // 1 lần import ban đầu + 1 lần import nạp nóng sau khi tự học nút Close/X
      expect(importCount, 2);
      expect(result.evidence, contains('đã tự học bổ sung & nạp nóng 1 lần'));
      expect(recordedCmds.any((c) => c.contains('input tap 894 243')), isTrue);
      expect(recordedCmds.any((c) => c.contains('uiautomator')), isFalse);
    });

    test('LDPlayer trắng (0 kịch bản, mục tiêu TikTok): Người dẫn đường PHẢI bật & xác nhận chạy TRƯỚC khi mở TikTok', () async {
      final recordedEvents = <String>[];
      String lastReqId = '';
      String lastAction = '';
      bool importedBootstrap = false;
      bool clickerDetecting = false;

      Future<ProcessResult> fakeLdPlayerAdb(String exe, List<String> args) async {
        final joined = args.join(' ');
        if (joined.contains('pm list packages')) {
          return ProcessResult(0, 0, 'package:com.buzbuz.smartautoclicker.debug\n', '');
        }
        if (joined.contains('dumpsys package com.buzbuz.smartautoclicker.debug')) {
          return ProcessResult(
            0,
            0,
            'versionCode=1050000\ncom.buzbuz.smartautoclicker.remote.RemoteControlReceiver\nDUMP_UI_TREE\n',
            '',
          );
        }
        if (joined.contains('wm size')) {
          return ProcessResult(0, 0, 'Physical size: 900x1600\n', '');
        }
        if (joined.contains('settings get secure enabled_accessibility_services')) {
          return ProcessResult(0, 0, 'com.buzbuz.smartautoclicker.debug/com.buzbuz.smartautoclicker.SmartAutoClickerService\n', '');
        }
        if (joined.contains('push ')) {
          recordedEvents.add('PUSH_BOOTSTRAP_ZIP');
          return ProcessResult(0, 0, '1 file pushed.\n', '');
        }
        if (joined.contains('am broadcast')) {
          final reqIdx = args.indexOf('request_id');
          if (reqIdx != -1 && reqIdx + 1 < args.length) lastReqId = args[reqIdx + 1];
          if (joined.contains('IMPORT_BACKUP')) {
            lastAction = 'IMPORT_BACKUP';
            importedBootstrap = true;
            recordedEvents.add('IMPORT_BOOTSTRAP');
          } else if (joined.contains('LIST_SCENARIOS')) {
            lastAction = 'LIST_SCENARIOS';
          } else if (joined.contains('GET_STATUS')) {
            lastAction = 'GET_STATUS';
          }
          return ProcessResult(0, 0, 'Broadcast completed: result=0\n', '');
        }
        if (joined.contains('am start -n com.buzbuz.smartautoclicker.debug/com.buzbuz.smartautoclicker.remote.RemoteControlLauncherActivity')) {
          final reqIdx = args.indexOf('request_id');
          if (reqIdx != -1 && reqIdx + 1 < args.length) lastReqId = args[reqIdx + 1];
          lastAction = 'START_SCENARIO';
          clickerDetecting = true;
          recordedEvents.add('START_CLICKER');
          return ProcessResult(0, 0, 'Starting: Intent\n', '');
        }
        if (joined.contains('monkey -p com.zhiliaoapp.musically') || joined.contains('tiktok.com')) {
          recordedEvents.add('OPEN_TIKTOK');
          return ProcessResult(0, 0, 'Events injected: 1\n', '');
        }
        if (joined.contains('cat /sdcard/Android/data/com.buzbuz.smartautoclicker.debug/files/remote_status.json')) {
          return ProcessResult(
            0,
            0,
            jsonEncode({
              'requestId': lastReqId,
              'action': lastAction,
              'ok': true,
              'accessibilityReady': true,
              'overlayPermissionGranted': true,
              'scenarioLoaded': clickerDetecting,
              'isDetecting': clickerDetecting,
              'detectionState': clickerDetecting ? 'DETECTING' : 'INACTIVE',
              'activeScenarioName': clickerDetecting ? 'TikTok Smart Auto' : null,
              'activeScenarioType': clickerDetecting ? 'smart' : null,
              'scenarios': importedBootstrap
                  ? [
                      {'id': 11, 'name': 'TikTok Smart Auto', 'type': 'smart', 'eventCount': 1},
                    ]
                  : [],
            }),
            '',
          );
        }
        return ProcessResult(0, 0, '', '');
      }

      final service = SmartAutoClickerService(commandRunner: fakeLdPlayerAdb);
      final res = await service.provisionAndAutoStartOnDevice(
        serial: 'emulator-5554',
        adbExeOverride: 'adb',
        autoStartScenario: true,
        targetAppOrUrl: 'https://www.tiktok.com',
        verifyTimeout: const Duration(seconds: 2),
        verifyPollDelay: const Duration(milliseconds: 20),
        verifyStabilizeDelay: const Duration(milliseconds: 10),
      );

      expect(res.started, isTrue, reason: res.error);
      final idxStartClicker = recordedEvents.indexOf('START_CLICKER');
      final idxOpenTikTok = recordedEvents.indexOf('OPEN_TIKTOK');
      expect(idxStartClicker, greaterThanOrEqualTo(0));
      expect(idxOpenTikTok, greaterThan(idxStartClicker),
          reason: 'Người dẫn đường PHẢI bật & xác nhận chạy TRƯỚC khi mở TikTok: $recordedEvents');
    });

    test('LDPlayer 9 (Android 9 API 28): tự nhận diện MediaProjectionPermissionActivity qua dumpsys window windows và tích Don\'t show again + Start now', () async {
      final tappedPoints = <String>[];
      String lastReqId = '';
      bool projectionApproved = false;

      Future<ProcessResult> fakeApi28Adb(String exe, List<String> args) async {
        final joined = args.join(' ');
        if (joined.contains('am start -n com.buzbuz.smartautoclicker.debug/com.buzbuz.smartautoclicker.remote.RemoteControlLauncherActivity')) {
          final reqIdx = args.indexOf('request_id');
          if (reqIdx != -1 && reqIdx + 1 < args.length) lastReqId = args[reqIdx + 1];
          return ProcessResult(0, 0, 'Starting: Intent\n', '');
        }
        if (joined.contains('dumpsys window displays')) {
          // Android 9 (LDPlayer 9): dumpsys window displays KHÔNG có mCurrentFocus!
          return ProcessResult(0, 0, 'WINDOW MANAGER DISPLAY CONTENTS\nDisplay: mDisplayId=0 init=900x1600\n', '');
        }
        if (joined.contains('dumpsys window windows')) {
          return ProcessResult(
            0,
            0,
            'Window #4 Window{123 u0 com.android.systemui/com.android.systemui.media.MediaProjectionPermissionActivity}\nmCurrentFocus=Window{123 u0 com.android.systemui/com.android.systemui.media.MediaProjectionPermissionActivity}\n',
            '',
          );
        }
        if (joined.contains('uiautomator dump /sdcard/mxh_mp_ui.xml')) {
          const dialogXml = '''
<hierarchy rotation="0">
  <node text="Người dẫn đường will start capturing everything on your screen." resource-id="android:id/message" bounds="[80,600][820,760]" />
  <node text="Don't show again" resource-id="com.android.systemui:id/remember" checked="false" bounds="[80,780][420,860]" />
  <node text="Start now" resource-id="android:id/button1" bounds="[560,880][820,960]" />
</hierarchy>
''';
          return ProcessResult(0, 0, dialogXml, '');
        }
        if (joined.contains('input tap ')) {
          final x = args[args.length - 2];
          final y = args[args.length - 1];
          tappedPoints.add('$x,$y');
          if (x == '690' && y == '920') {
            projectionApproved = true;
          }
          return ProcessResult(0, 0, '', '');
        }
        if (joined.contains('cat /sdcard/Android/data/com.buzbuz.smartautoclicker.debug/files/remote_status.json')) {
          if (!projectionApproved) {
            return ProcessResult(0, 0, '', '');
          }
          return ProcessResult(
            0,
            0,
            jsonEncode({
              'requestId': lastReqId,
              'action': 'START_SCENARIO',
              'ok': true,
              'accessibilityReady': true,
              'overlayPermissionGranted': true,
              'scenarioLoaded': true,
              'isDetecting': true,
              'detectionState': 'DETECTING',
            }),
            '',
          );
        }
        return ProcessResult(0, 0, '', '');
      }

      final service = SmartAutoClickerService(commandRunner: fakeApi28Adb);
      final status = await service.startScenario(
        adbExe: 'adb',
        serial: 'emulator-5554',
        packageName: SmartAutoClickerService.debugPackageName,
        scenarioName: 'Facebook Smart Like',
        scenarioType: 'smart',
      );

      expect(status, isNotNull);
      expect(status!.ok, isTrue);
      expect(status.isDetecting, isTrue);
      // Tích checkbox "Don't show again" (250,820) rồi bấm "Start now" (690,920)
      expect(tappedPoints, ['250,820', '690,920']);
    });

    test('openTargetInNativeApp mở link Page Facebook bằng app Facebook (fb://facewebmodal + -p com.facebook.katana / lite), không rơi sang Chrome', () async {
      // 1. Trường hợp LDPlayer cài Facebook chính (com.facebook.katana)
      final katanaCmds = <String>[];
      final katanaSvc = SmartAutoClickerService(
        commandRunner: (exe, args) async {
          final joined = args.join(' ');
          katanaCmds.add(joined);
          if (joined.contains('pm list packages')) {
            return ProcessResult(0, 0, 'package:com.android.chrome\npackage:com.facebook.katana\n', '');
          }
          return ProcessResult(0, 0, 'Starting: Intent { act=android.intent.action.VIEW }\n', '');
        },
      );

      final resPage = await katanaSvc.openTargetInNativeApp(
        adbExe: 'adb',
        serial: 'emulator-5554',
        targetAppOrUrl: 'https://www.facebook.com/VnExpress.net',
      );
      expect(resPage.opened, isTrue);
      expect(resPage.resolvedPackage, 'com.facebook.katana');
      expect(
        katanaCmds.any(
          (c) =>
              c.contains("-d 'fb://facewebmodal/f?href=https%3A%2F%2Fwww.facebook.com%2FVnExpress.net'") &&
              c.contains('-p com.facebook.katana'),
        ),
        isTrue,
      );

      // 2. Trang chủ Facebook -> mở thẳng fb://feed trong com.facebook.katana
      expect(
        SmartAutoClickerService.buildFacebookDeepLinkUri('https://www.facebook.com/'),
        'fb://feed',
      );

      // 3. Trường hợp LDPlayer chỉ cài Facebook Lite (com.facebook.lite)
      final liteCmds = <String>[];
      final liteSvc = SmartAutoClickerService(
        commandRunner: (exe, args) async {
          final joined = args.join(' ');
          liteCmds.add(joined);
          if (joined.contains('pm list packages')) {
            return ProcessResult(0, 0, 'package:com.android.chrome\npackage:com.facebook.lite\n', '');
          }
          return ProcessResult(0, 0, 'Starting: Intent\n', '');
        },
      );
      final resLite = await liteSvc.openTargetInNativeApp(
        adbExe: 'adb',
        serial: 'emulator-5554',
        targetAppOrUrl: 'https://www.facebook.com/VnExpress.net',
      );
      expect(resLite.opened, isTrue);
      expect(resLite.resolvedPackage, 'com.facebook.lite');
      expect(
        liteCmds.any((c) => c.contains('-d https://www.facebook.com/VnExpress.net -p com.facebook.lite')),
        isTrue,
      );

      // 4. Trường hợp com.facebook.katana từ chối deep link -> thử https + -p com.facebook.katana rồi monkey (KHÔNG mở Chrome)
      final fallbackCmds = <String>[];
      final fallbackSvc = SmartAutoClickerService(
        commandRunner: (exe, args) async {
          final joined = args.join(' ');
          fallbackCmds.add(joined);
          if (joined.contains('pm list packages')) {
            return ProcessResult(0, 0, 'package:com.android.chrome\npackage:com.facebook.katana\n', '');
          }
          if (joined.contains('am start')) {
            return ProcessResult(0, 0, '', 'Error: Activity not started, unable to resolve Intent');
          }
          return ProcessResult(0, 0, 'Events injected: 1\n', '');
        },
      );
      final resFallback = await fallbackSvc.openTargetInNativeApp(
        adbExe: 'adb',
        serial: 'emulator-5554',
        targetAppOrUrl: 'https://www.facebook.com/SomePage',
      );
      expect(resFallback.opened, isTrue);
      expect(resFallback.resolvedPackage, 'com.facebook.katana');
      expect(fallbackCmds.any((c) => c.contains('monkey -p com.facebook.katana')), isTrue);
      // Đảm bảo không có lệnh am start trần nào không có -p đẩy sang Chrome
      expect(fallbackCmds.where((c) => c.contains('am start') && !c.contains('-p ')), isEmpty);

      // 5. Trường hợp thiết bị thật sự CHƯA cài Facebook -> mới tạm mở bằng trình duyệt mặc định
      final noAppCmds = <String>[];
      final noAppSvc = SmartAutoClickerService(
        commandRunner: (exe, args) async {
          final joined = args.join(' ');
          noAppCmds.add(joined);
          if (joined.contains('pm list packages')) {
            return ProcessResult(0, 0, 'package:com.android.chrome\n', '');
          }
          return ProcessResult(0, 0, 'Starting: Intent\n', '');
        },
      );
      final resNoApp = await noAppSvc.openTargetInNativeApp(
        adbExe: 'adb',
        serial: 'emulator-5554',
        targetAppOrUrl: 'https://www.facebook.com/SomePage',
      );
      expect(resNoApp.opened, isTrue);
      expect(noAppCmds.any((c) => c.contains('am start -a android.intent.action.VIEW -d https://www.facebook.com/SomePage')), isTrue);

      // 6. Chặn lệnh AI gọi am start trần cho link Facebook/TikTok nhưng bỏ qua Chrome chủ đích hoặc báo điện tử
      expect(
        SmartAutoClickerService.extractSocialViewUrlFromAdbCommand(
          'shell am start -a android.intent.action.VIEW -d "https://www.facebook.com/VnExpress.net"',
        ),
        'https://www.facebook.com/VnExpress.net',
      );
      expect(
        SmartAutoClickerService.extractSocialViewUrlFromAdbCommand(
          'shell am start -a android.intent.action.VIEW -d https://www.facebook.com/VnExpress.net -p com.android.chrome',
        ),
        isNull,
      );
      expect(
        SmartAutoClickerService.extractSocialViewUrlFromAdbCommand(
          'shell am start -a android.intent.action.VIEW -d https://vnexpress.net',
        ),
        isNull,
      );
    });

    test('LDPlayer clone lệch serial (emulator-5556 offline, 127.0.0.1:5557 online): inspectDevice tự chuyển alias và không báo chưa cài', () async {
      final cmds = <String>[];
      String lastReqId = '';

      final service = SmartAutoClickerService(
        commandRunner: (exe, args) async {
          final joined = args.join(' ');
          cmds.add(joined);
          final reqIdx = args.indexOf('request_id');
          if (reqIdx != -1 && reqIdx + 1 < args.length) {
            lastReqId = args[reqIdx + 1];
          }
          if (joined == 'devices') {
            return ProcessResult(
              0,
              0,
              'List of devices attached\nemulator-5556\toffline\n127.0.0.1:5557\tdevice\n',
              '',
            );
          }
          // Lệnh gửi vào emulator-5556 phải thất bại giống máy ảo clone thật
          if (args.length >= 2 && args[1] == 'emulator-5556') {
            return ProcessResult(0, 1, '', "error: device 'emulator-5556' offline");
          }
          if (joined.contains('pm list packages com.buzbuz.smartautoclicker')) {
            return ProcessResult(0, 0, 'package:com.buzbuz.smartautoclicker.debug\n', '');
          }
          if (joined.contains('dumpsys package com.buzbuz.smartautoclicker.debug')) {
            return ProcessResult(
              0,
              0,
              'versionCode=1050000\ncom.buzbuz.smartautoclicker.debug/com.buzbuz.smartautoclicker.remote.RemoteControlReceiver\n',
              '',
            );
          }
          if (joined.contains('remote_status.json')) {
            return ProcessResult(
              0,
              0,
              jsonEncode({
                'ok': true,
                'requestId': lastReqId,
                'action': 'LIST_SCENARIOS',
                'lastAction': 'LIST_SCENARIOS',
                'packageName': 'com.buzbuz.smartautoclicker.debug',
                'accessibilityReady': true,
                'overlayPermissionGranted': true,
                'scenarios': [],
              }),
              '',
            );
          }
          return ProcessResult(0, 0, '', '');
        },
      );

      final report = await service.inspectDevice(
        serial: 'emulator-5556',
        adbExeOverride: 'adb',
        autoInstallAndGrant: true,
      );

      expect(report.installed, isTrue);
      expect(report.hasRemoteBridge, isTrue);
      expect(report.packageName, SmartAutoClickerService.debugPackageName);
      expect(report.error, isNull);
      // Tuyệt đối không chạy adb install khi máy clone đã có sẵn bản hợp lệ
      expect(cmds.any((c) => c.contains(' install ')), isFalse);
      // Toàn bộ lệnh cấp quyền & quét phải chạy trên serial online thật 127.0.0.1:5557
      expect(cmds.any((c) => c.contains('-s 127.0.0.1:5557 shell appops set')), isTrue);
    });

    test('LDPlayer clone khi pm list packages lỗi/rỗng: fallback pm path & query-receivers vẫn phát hiện Người dẫn đường cài sẵn', () async {
      int pmListCalls = 0;
      final service = SmartAutoClickerService(
        commandRunner: (exe, args) async {
          final joined = args.join(' ');
          if (joined.contains('pm list packages com.buzbuz.smartautoclicker')) {
            pmListCalls++;
            // Giả lập pm list packages <filter> lỗi tạm thời trên LDPlayer clone
            return ProcessResult(0, 1, '', "cmd: Can't find service: package");
          }
          if (joined.contains('pm path com.buzbuz.smartautoclicker.debug')) {
            return ProcessResult(
              0,
              0,
              'package:/data/app/com.buzbuz.smartautoclicker.debug-abc/base.apk\n',
              '',
            );
          }
          if (joined.contains('dumpsys package com.buzbuz.smartautoclicker.debug')) {
            return ProcessResult(0, 0, 'versionCode=1050000\nRemoteControlReceiver\n', '');
          }
          return ProcessResult(0, 0, '', '');
        },
      );

      final pkg = await service.ensureInstalled(
        adbExe: 'adb',
        serial: 'emulator-5558',
        transientRetryDelay: const Duration(milliseconds: 5),
      );
      expect(pkg, SmartAutoClickerService.debugPackageName);
      expect(pmListCalls, 3);
    });

    test('LDPlayer clone đã cài sẵn Người dẫn đường có Remote Bridge nhưng nâng cấp APK đụng INSTALL_FAILED_UPDATE_INCOMPATIBLE: giữ nguyên bản cài sẵn, không báo lỗi', () async {
      final tmpDir = Directory.systemTemp.createTempSync('clicker_clone_apk_');
      addTearDown(() => tmpDir.deleteSync(recursive: true));
      final fakeApk = File(p.join(tmpDir.path, 'nguoi-dan-duong-universal.apk'))..writeAsBytesSync([0x50, 0x4b, 3, 4]);

      final cmds = <String>[];
      final service = SmartAutoClickerService(
        commandRunner: (exe, args) async {
          final joined = args.join(' ');
          cmds.add(joined);
          if (joined.contains('pm list packages com.buzbuz.smartautoclicker')) {
            return ProcessResult(0, 0, 'package:com.buzbuz.smartautoclicker.debug\n', '');
          }
          if (joined.contains('dumpsys package com.buzbuz.smartautoclicker.debug')) {
            // Giả lập máy clone đang có bản Remote Bridge cũ hơn (versionCode=1040000) với khóa ký khác
            return ProcessResult(
              0,
              0,
              'versionCode=1040000\ncom.buzbuz.smartautoclicker.debug/com.buzbuz.smartautoclicker.remote.RemoteControlReceiver\n',
              '',
            );
          }
          if (joined.contains('install')) {
            return ProcessResult(
              0,
              1,
              '',
              'Failure [INSTALL_FAILED_UPDATE_INCOMPATIBLE: Package com.buzbuz.smartautoclicker.debug signatures do not match previously installed version; ignoring!]',
            );
          }
          return ProcessResult(0, 0, '', '');
        },
      );

      final pkg = await service.ensureInstalled(
        adbExe: 'adb',
        serial: 'emulator-5560',
        apkPathOverride: fakeApk.path,
        transientRetryDelay: const Duration(milliseconds: 5),
      );

      expect(pkg, SmartAutoClickerService.debugPackageName);
      // Không được gỡ app cài sẵn (tránh xóa sạch kịch bản đã clone của người dùng!)
      expect(cmds.any((c) => c.contains(' uninstall ')), isFalse);
    });

    test('LDPlayer khi adb install streaming lỗi -> tự fallback sang adb push + pm install thành công', () async {
      final tmpDir = Directory.systemTemp.createTempSync('clicker_pm_fallback_');
      addTearDown(() => tmpDir.deleteSync(recursive: true));
      final fakeApk = File(p.join(tmpDir.path, 'nguoi-dan-duong-universal.apk'))..writeAsBytesSync([0x50, 0x4b, 3, 4]);

      bool installedViaPm = false;
      final cmds = <String>[];
      final service = SmartAutoClickerService(
        commandRunner: (exe, args) async {
          final joined = args.join(' ');
          cmds.add(joined);
          if (joined.contains('pm list packages com.buzbuz.smartautoclicker')) {
            return ProcessResult(
              0,
              0,
              installedViaPm ? 'package:com.buzbuz.smartautoclicker.debug\n' : '',
              '',
            );
          }
          if (args.contains('install') && !args.contains('pm')) {
            return ProcessResult(0, 1, '', 'adb: failed to install: Broken pipe');
          }
          if (args.contains('push')) {
            return ProcessResult(0, 0, '1 file pushed.\n', '');
          }
          if (joined.contains('pm install')) {
            installedViaPm = true;
            return ProcessResult(0, 0, 'Success\n', '');
          }
          return ProcessResult(0, 0, '', '');
        },
      );

      final pkg = await service.ensureInstalled(
        adbExe: 'adb',
        serial: 'emulator-5562',
        apkPathOverride: fakeApk.path,
        transientRetryDelay: const Duration(milliseconds: 5),
      );

      expect(pkg, SmartAutoClickerService.debugPackageName);
      expect(cmds.any((c) => c.contains('push') && c.contains('/data/local/tmp/nguoi_dan_duong_install.apk')), isTrue);
      expect(cmds.any((c) => c.contains('pm install -r -d -g /data/local/tmp/nguoi_dan_duong_install.apk')), isTrue);
      expect(cmds.any((c) => c.contains('rm -f /data/local/tmp/nguoi_dan_duong_install.apk')), isTrue);
    });

    test('LDPlayer clone #7 (emulator-5568 not found khi adb devices rỗng): chủ động adb connect 127.0.0.1:5569 + đọc cổng .vbox thành công', () async {
      // Kiểm chứng parser cổng hostport từ tệp .vbox VirtualBox của LDPlayer
      const sampleVbox = '''
<NAT>
  <Forwarding name="ADB" proto="1" hostip="127.0.0.1" hostport="5569" guestport="5555"/>
  <Forwarding name="WEB" proto="1" hostport="8080" guestport="80"/>
</NAT>
''';
      expect(LdPlayerAdbParser.parseVboxAdbHostPort(sampleVbox), 5569);

      bool tcpConnected = false;
      String lastReqId = '';
      final cmds = <String>[];

      final service = SmartAutoClickerService(
        ldPlayerVboxPortLookup: (idx) async => idx == 7 ? 5569 : null,
        commandRunner: (exe, args) async {
          final joined = args.join(' ');
          cmds.add(joined);
          final reqIdx = args.indexOf('request_id');
          if (reqIdx != -1 && reqIdx + 1 < args.length) {
            lastReqId = args[reqIdx + 1];
          }
          if (joined == 'devices') {
            // Ban đầu RỖNG hoàn toàn (y hệt lúc adb.exe báo device 'emulator-5568' not found!)
            return ProcessResult(
              0,
              0,
              tcpConnected
                  ? 'List of devices attached\n127.0.0.1:5569\tdevice\n'
                  : 'List of devices attached\n\n',
              '',
            );
          }
          if (joined == 'connect 127.0.0.1:5569') {
            tcpConnected = true;
            return ProcessResult(0, 0, 'connected to 127.0.0.1:5569\n', '');
          }
          if (args.length >= 2 && args[1] == 'emulator-5568') {
            return ProcessResult(0, 1, '', "adb.exe: device 'emulator-5568' not found");
          }
          if (joined.contains('pm list packages com.buzbuz.smartautoclicker')) {
            return ProcessResult(0, 0, 'package:com.buzbuz.smartautoclicker.debug\n', '');
          }
          if (joined.contains('dumpsys package com.buzbuz.smartautoclicker.debug')) {
            return ProcessResult(
              0,
              0,
              'versionCode=1050000\ncom.buzbuz.smartautoclicker.debug/com.buzbuz.smartautoclicker.remote.RemoteControlReceiver\n',
              '',
            );
          }
          if (joined.contains('remote_status.json')) {
            return ProcessResult(
              0,
              0,
              jsonEncode({
                'ok': true,
                'requestId': lastReqId,
                'action': 'LIST_SCENARIOS',
                'lastAction': 'LIST_SCENARIOS',
                'packageName': 'com.buzbuz.smartautoclicker.debug',
                'accessibilityReady': true,
                'overlayPermissionGranted': true,
                'scenarios': [],
              }),
              '',
            );
          }
          return ProcessResult(0, 0, '', '');
        },
      );

      final report = await service.inspectDevice(
        serial: 'emulator-5568',
        adbExeOverride: 'adb',
        autoInstallAndGrant: false,
      );

      expect(report.installed, isTrue);
      expect(report.hasRemoteBridge, isTrue);
      expect(report.resolvedSerial, '127.0.0.1:5569');
      expect(report.error, isNull);
      expect(cmds.contains('connect 127.0.0.1:5569'), isTrue);
    });

    test('LDPlayer clone #7 đang tắt Gỡ lỗi ADB (adbDebug=0): quét thường báo đúng nguyên nhân ADB (không báo nhầm chưa cài); bấm Cài & Cấp quyền tự bật ADB + restart thành công', () async {
      bool vmRestartedWithAdb = false;
      bool tcpConnected = false;
      String lastReqId = '';

      final service = SmartAutoClickerService(
        ldPlayerVboxPortLookup: (idx) async => 5569,
        ldPlayerAdbDebugLookup: (idx) async => vmRestartedWithAdb ? 1 : 0,
        ldPlayerRestartAdb: (idx, {onStatus}) async {
          expect(idx, 7);
          vmRestartedWithAdb = true;
          return true;
        },
        ldPlayerRecoveryPollInterval: const Duration(milliseconds: 5),
        ldPlayerRecoveryMaxPolls: 5,
        commandRunner: (exe, args) async {
          final joined = args.join(' ');
          final reqIdx = args.indexOf('request_id');
          if (reqIdx != -1 && reqIdx + 1 < args.length) {
            lastReqId = args[reqIdx + 1];
          }
          if (joined == 'devices') {
            return ProcessResult(
              0,
              0,
              tcpConnected
                  ? 'List of devices attached\n127.0.0.1:5569\tdevice\n'
                  : 'List of devices attached\n\n',
              '',
            );
          }
          if (joined == 'connect 127.0.0.1:5569') {
            if (vmRestartedWithAdb) {
              tcpConnected = true;
              return ProcessResult(0, 0, 'connected to 127.0.0.1:5569\n', '');
            }
            return ProcessResult(0, 0, 'cannot connect to 127.0.0.1:5569: Connection refused\n', '');
          }
          if (joined.contains('getprop sys.boot_completed')) {
            return ProcessResult(0, 0, '1\n', '');
          }
          if (joined.contains('pm list packages com.buzbuz.smartautoclicker')) {
            return ProcessResult(0, 0, 'package:com.buzbuz.smartautoclicker.debug\n', '');
          }
          if (joined.contains('dumpsys package com.buzbuz.smartautoclicker.debug')) {
            return ProcessResult(
              0,
              0,
              'versionCode=1050000\ncom.buzbuz.smartautoclicker.debug/com.buzbuz.smartautoclicker.remote.RemoteControlReceiver\n',
              '',
            );
          }
          if (joined.contains('remote_status.json')) {
            return ProcessResult(
              0,
              0,
              jsonEncode({
                'ok': true,
                'requestId': lastReqId,
                'action': 'LIST_SCENARIOS',
                'lastAction': 'LIST_SCENARIOS',
                'packageName': 'com.buzbuz.smartautoclicker.debug',
                'accessibilityReady': true,
                'overlayPermissionGranted': true,
                'scenarios': [],
              }),
              '',
            );
          }
          return ProcessResult(0, 0, '', '');
        },
      );

      // 1. Quét thụ động (khi mới mở dialog): báo rõ lỗi ADB bị tắt, KHÔNG báo nhầm "Thiết bị chưa cài đặt Người dẫn đường."
      final passiveReport = await service.inspectDevice(
        serial: 'emulator-5568',
        adbExeOverride: 'adb',
        autoInstallAndGrant: false,
      );
      expect(passiveReport.error, isNotNull);
      expect(passiveReport.error, contains('adbDebug=0'));
      expect(passiveReport.error, isNot(contains('Thiết bị chưa cài đặt')));
      expect(vmRestartedWithAdb, isFalse);

      // 2. Bấm "Cài APK & Cấp quyền ADB": tự bật adbDebug=1 + khởi động lại LDPlayer #7 -> kết nối 127.0.0.1:5569 -> nhận diện bản cài sẵn thành công!
      final activeReport = await service.inspectDevice(
        serial: 'emulator-5568',
        adbExeOverride: 'adb',
        autoInstallAndGrant: true,
      );
      expect(vmRestartedWithAdb, isTrue);
      expect(activeReport.installed, isTrue);
      expect(activeReport.hasRemoteBridge, isTrue);
      expect(activeReport.resolvedSerial, '127.0.0.1:5569');
      expect(activeReport.error, isNull);
    });
  });
}
