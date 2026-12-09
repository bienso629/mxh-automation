import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:agent_mxh_auto/core/services/auto_video_upload_service.dart';
import 'package:agent_mxh_auto/core/services/database_service.dart';
import 'package:agent_mxh_auto/core/services/smart_autoclicker_service.dart';
import 'package:agent_mxh_auto/models/persona_profile_model.dart';
import 'package:agent_mxh_auto/models/video_upload_log_model.dart';

void main() {
  final testUserKey = 'autovideo_test_${DateTime.now().millisecondsSinceEpoch}';
  late Directory tempRoot;

  setUpAll(() async {
    await DatabaseService().switchUser(testUserKey);
    tempRoot = Directory.systemTemp.createTempSync('agent_mxh_autovideo_test_');
    AutoVideoUploadService.setDocumentsBaseDirForTest(p.join(tempRoot.path, 'FakeDocuments'));
  });

  tearDownAll(() async {
    AutoVideoUploadService().resetForUserSwitch();
    AutoVideoUploadService.setDocumentsBaseDirForTest(null);
    final dbPath = DatabaseService().resolvedPath;
    await DatabaseService().closeForLogout();
    if (dbPath != null && File(dbPath).existsSync()) {
      try {
        File(dbPath).deleteSync();
      } catch (_) {}
    }
    if (tempRoot.existsSync()) {
      try {
        tempRoot.deleteSync(recursive: true);
      } catch (_) {}
    }
  });

  group('AutoVideoUploadService - Model & SQLite Persistence', () {
    test('PersonaProfile lưu và nạp nguyên vẹn 6 trường cấu hình thư mục thả video qua JSON và SQLite', () async {
      final watchDir = p.join(tempRoot.path, 'nick_ao_01');
      final profile = PersonaProfile(
        ip: '127.0.0.1',
        entryKey: '127.0.0.1##vid1',
        name: 'Hoàng Nam Review',
        age: 25,
        gender: 'Nam',
        bio: 'Chuyên review đồ công nghệ',
        avatarPrompt: '',
        autoPostVideoEnabled: true,
        videoWatchFolder: watchDir,
        autoPostVideoPlatform: 'tiktok',
        autoPostVideoExecutionTarget: 'device',
        autoPostVideoCaptionTemplate: '{filename} #review #xuhuong',
        autoPostVideoMoveDone: false,
      );

      final fromJson = PersonaProfile.fromJson(profile.toJson());
      expect(fromJson.autoPostVideoEnabled, isTrue);
      expect(fromJson.videoWatchFolder, watchDir);
      expect(fromJson.autoPostVideoPlatform, 'tiktok');
      expect(fromJson.autoPostVideoExecutionTarget, 'device');
      expect(fromJson.autoPostVideoCaptionTemplate, '{filename} #review #xuhuong');
      expect(fromJson.autoPostVideoMoveDone, isFalse);

      final saved = await DatabaseService().upsertPersonaProfile(profile);
      expect(saved, isTrue);

      final loadedMap = await DatabaseService().getPersonaProfiles();
      final loaded = loadedMap['127.0.0.1##vid1'];
      expect(loaded, isNotNull);
      expect(loaded!.autoPostVideoEnabled, isTrue);
      expect(loaded.videoWatchFolder, watchDir);
      expect(loaded.autoPostVideoPlatform, 'tiktok');
      expect(loaded.autoPostVideoExecutionTarget, 'device');
      expect(loaded.autoPostVideoCaptionTemplate, '{filename} #review #xuhuong');
      expect(loaded.autoPostVideoMoveDone, isFalse);
    });

    test('SQLite video_upload_logs chống đăng trùng và hỗ trợ truy vấn/xóa lịch sử theo từng profile', () async {
      const key = '127.0.0.1##vid_dedup';
      final sampleFile = File(p.join(tempRoot.path, 'sample_dedup.mp4'));
      sampleFile.writeAsBytesSync(List<int>.filled(64, 7));

      final fp = AutoVideoUploadService.computeFileFingerprint(
        personaKey: key,
        videoFile: sampleFile,
      );

      expect(await DatabaseService().hasUploadedVideo(key, fp), isFalse);

      await DatabaseService().insertVideoUploadLog(VideoUploadLog(
        personaKey: key,
        personaName: 'Hoàng Nam Review',
        platform: 'facebook',
        executionMode: 'device',
        filePath: sampleFile.path,
        fileName: 'sample_dedup.mp4',
        fileFingerprint: fp,
        caption: 'Clip test đầu tiên',
        status: 'posted',
        evidence: 'Đã đăng thành công lên Reels',
      ));

      expect(await DatabaseService().hasUploadedVideo(key, fp), isTrue);

      final logs = await DatabaseService().getVideoUploadLogs(personaKey: key);
      expect(logs.length, 1);
      expect(logs.first.fileName, 'sample_dedup.mp4');
      expect(logs.first.evidence, contains('Reels'));

      await DatabaseService().clearVideoUploadLogs(personaKey: key);
      expect(await DatabaseService().hasUploadedVideo(key, fp), isFalse);
    });

    test('Profile mới mặc định bật autoPostVideoEnabled và syncWatchersWithPersonas tự tạo sẵn thư mục cho MỌI nick trên đĩa', () {
      final pOn = PersonaProfile(
        ip: '127.0.0.1',
        entryKey: '127.0.0.1##auto_dir_1',
        name: 'Nick Một',
        age: 24,
        gender: 'Nữ',
        bio: '',
        avatarPrompt: '',
      );
      final pOff = PersonaProfile(
        ip: '127.0.0.1',
        entryKey: '127.0.0.1##auto_dir_2',
        name: 'Nick Hai',
        age: 26,
        gender: 'Nam',
        bio: '',
        avatarPrompt: '',
        autoPostVideoEnabled: false,
      );

      // Mặc định bật tự động theo dõi thư mục thả video cho profile mới (và bản ghi JSON cũ chưa có khóa)
      expect(pOn.autoPostVideoEnabled, isTrue);
      expect(
        PersonaProfile.fromJson({'ip': '127.0.0.1', 'name': 'Legacy', 'age': 25, 'gender': 'Nam', 'bio': ''}).autoPostVideoEnabled,
        isTrue,
      );
      expect(pOff.autoPostVideoEnabled, isFalse);

      final svc = AutoVideoUploadService.forTest();
      svc.syncWatchersWithPersonas({
        pOn.effectiveEntryKey: pOn,
        pOff.effectiveEntryKey: pOff,
      });

      final rootDir = Directory(AutoVideoUploadService.resolveRootWatchFolder());
      final dirOn = Directory(AutoVideoUploadService.resolveEffectiveWatchFolder(pOn));
      final dirOff = Directory(AutoVideoUploadService.resolveEffectiveWatchFolder(pOff));

      // Cả thư mục gốc lẫn thư mục riêng của từng nick đều được tạo thật trên đĩa ngay lập tức
      expect(rootDir.existsSync(), isTrue);
      expect(dirOn.existsSync(), isTrue);
      expect(dirOff.existsSync(), isTrue);

      // Nick bật -> đang theo dõi; nick tắt -> vẫn có sẵn thư mục nhưng không bật watcher
      expect(svc.isWatching(pOn.effectiveEntryKey), isTrue);
      expect(svc.isWatching(pOff.effectiveEntryKey), isFalse);

      svc.resetForUserSwitch();
    });
  });

  group('AutoVideoUploadService - Folder Scan, Caption & Done Move', () {
    test('scanPendingVideoFiles lọc đúng định dạng video, bỏ qua tệp tạm và thư mục con da_dang', () {
      final dir = Directory(p.join(tempRoot.path, 'scan_test'))..createSync(recursive: true);
      final doneDir = Directory(p.join(dir.path, 'da_dang'))..createSync(recursive: true);

      final v1 = File(p.join(dir.path, 'video_01.mp4'))..writeAsBytesSync([1, 2, 3, 4]);
      final v2 = File(p.join(dir.path, 'video_02.mov'))..writeAsBytesSync([5, 6, 7, 8]);
      File(p.join(dir.path, 'dang_chep.mp4.part')).writeAsBytesSync([1, 2]);
      File(p.join(dir.path, 'note.txt')).writeAsStringSync('caption');
      File(p.join(dir.path, 'rong.mp4')).writeAsBytesSync([]);
      File(p.join(doneDir.path, 'da_xong.mp4')).writeAsBytesSync([9, 9, 9]);

      // Ép thời gian sửa đổi để kiểm tra thứ tự cũ -> mới (FIFO)
      v1.setLastModifiedSync(DateTime(2026, 1, 1, 10, 0));
      v2.setLastModifiedSync(DateTime(2026, 1, 1, 10, 5));

      final pending = AutoVideoUploadService.scanPendingVideoFiles(dir);
      expect(pending.map((f) => p.basename(f.path)).toList(), ['video_01.mp4', 'video_02.mov']);
    });

    test('resolveCaptionForVideo ưu tiên file .txt cùng tên -> mẫu caption {filename} -> tên tệp làm sạch', () {
      final dir = Directory(p.join(tempRoot.path, 'caption_test'))..createSync(recursive: true);
      final vidWithTxt = File(p.join(dir.path, 'clip_khuyen_mai.mp4'))..writeAsBytesSync([1, 2, 3]);
      File(p.join(dir.path, 'clip_khuyen_mai.txt')).writeAsStringSync('Ưu đãi cuối tuần cực sốc #sale');

      final vidTemplate = File(p.join(dir.path, 'review_tai_nghe_moi.mp4'))..writeAsBytesSync([1, 2, 3]);

      final personaWithTemplate = PersonaProfile(
        ip: '127.0.0.1',
        entryKey: '127.0.0.1##cap',
        name: 'Ngọc Mai',
        age: 24,
        gender: 'Nữ',
        bio: '',
        avatarPrompt: '',
        autoPostVideoCaptionTemplate: 'Hôm nay xem {filename} nhé cả nhà!',
      );
      final personaNoTemplate = personaWithTemplate.copyWith(clearAutoPostVideoCaptionTemplate: true);

      // 1. Có file .txt đi kèm -> lấy nguyên văn nội dung file .txt
      expect(
        AutoVideoUploadService.resolveCaptionForVideo(videoFile: vidWithTxt, persona: personaWithTemplate),
        'Ưu đãi cuối tuần cực sốc #sale',
      );
      // 2. Không có .txt nhưng có mẫu -> thay {filename}
      expect(
        AutoVideoUploadService.resolveCaptionForVideo(videoFile: vidTemplate, persona: personaWithTemplate),
        'Hôm nay xem review tai nghe moi nhé cả nhà!',
      );
      // 3. Không có .txt và không có mẫu -> làm sạch tên tệp
      expect(
        AutoVideoUploadService.resolveCaptionForVideo(videoFile: vidTemplate, persona: personaNoTemplate),
        'review tai nghe moi',
      );
    });

    test('moveFileToDoneFolder di chuyển cả video lẫn file .txt đi kèm vào thư mục con da_dang/', () async {
      final dir = Directory(p.join(tempRoot.path, 'move_test'))..createSync(recursive: true);
      final vid = File(p.join(dir.path, 'demo_clip.mp4'))..writeAsBytesSync([10, 20, 30]);
      final txt = File(p.join(dir.path, 'demo_clip.txt'))..writeAsStringSync('Caption đi kèm');

      final moved = await AutoVideoUploadService.moveFileToDoneFolder(vid);
      expect(moved, isNotNull);
      expect(vid.existsSync(), isFalse);
      expect(txt.existsSync(), isFalse);
      expect(moved!.existsSync(), isTrue);
      expect(p.basename(moved.parent.path), 'da_dang');
      expect(File(p.join(moved.parent.path, 'demo_clip.txt')).existsSync(), isTrue);
    });
  });

  group('AutoVideoUploadService - End-to-End LDPlayer Flow & Smart-AutoClicker Safety', () {
    test('Thả video mới vào thư mục -> tạm dừng Người dẫn đường -> đẩy ADB + MediaScanner -> mở Facebook native -> đăng xong bật lại Người dẫn đường + chuyển vào da_dang/', () async {
      final watchDir = Directory(p.join(tempRoot.path, 'ldplayer_nick_a'))..createSync(recursive: true);
      final videoFile = File(p.join(watchDir.path, 'clip_san_pham_01.mp4'))..writeAsBytesSync(List<int>.filled(128, 42));
      final sidecarTxt = File(p.join(watchDir.path, 'clip_san_pham_01.txt'))..writeAsStringSync('Hàng mới về cực đẹp #facebookreels');

      final recordedEvents = <String>[];
      String lastReqId = '';
      bool clickerDetecting = true; // Giả lập Người dẫn đường ĐANG chạy nuôi nick trên LDPlayer này!

      Future<ProcessResult> fakeAdbRunner(String exe, List<String> args) async {
        final joined = args.join(' ');

        // 1. Dò gói Smart-AutoClicker
        if (joined.contains('pm list packages com.buzbuz.smartautoclicker')) {
          return ProcessResult(0, 0, 'package:com.buzbuz.smartautoclicker\n', '');
        }
        // 2. Dò gói ứng dụng Facebook native
        if (joined.contains('pm list packages com.facebook.katana')) {
          return ProcessResult(0, 0, 'package:com.facebook.katana\n', '');
        }
        // 3. Các lệnh điều khiển từ xa Smart-AutoClicker
        if (joined.contains(SmartAutoClickerService.actionGetStatus) ||
            joined.contains(SmartAutoClickerService.actionPauseScenario) ||
            joined.contains(SmartAutoClickerService.actionResumeScenario)) {
          final reqIdx = args.indexOf('request_id');
          if (reqIdx >= 0 && reqIdx + 1 < args.length) {
            lastReqId = args[reqIdx + 1];
          }
          if (joined.contains(SmartAutoClickerService.actionPauseScenario)) {
            clickerDetecting = false;
            recordedEvents.add('CLICKER_PAUSE');
          } else if (joined.contains(SmartAutoClickerService.actionResumeScenario)) {
            clickerDetecting = true;
            recordedEvents.add('CLICKER_RESUME');
          }
          return ProcessResult(0, 0, 'Broadcast completed: result=0\n', '');
        }
        if (joined.contains('remote_status.json')) {
          final payload = jsonEncode({
            'requestId': lastReqId,
            'success': true,
            'isDetecting': clickerDetecting,
            'overlayRunning': true,
            'scenarioName': 'NuoiFB_NickA',
          });
          return ProcessResult(0, 0, payload, '');
        }
        // 4. Đẩy video vào LDPlayer + MediaScanner
        if (args.contains('push')) {
          recordedEvents.add('ADB_PUSH:${args.last}');
          return ProcessResult(0, 0, '1 file pushed.\n', '');
        }
        if (joined.contains('MEDIA_SCANNER_SCAN_FILE')) {
          recordedEvents.add('MEDIA_SCANNER');
          return ProcessResult(0, 0, 'Broadcast completed: result=0\n', '');
        }
        // 5. Mở ứng dụng Facebook native (KHÔNG mở Chrome)
        if (joined.contains('am start') && joined.contains('com.facebook.katana')) {
          recordedEvents.add('OPEN_NATIVE_FACEBOOK');
          return ProcessResult(0, 0, 'Starting: Intent\n', '');
        }
        if (joined.contains('monkey -p com.facebook.katana')) {
          recordedEvents.add('OPEN_NATIVE_FACEBOOK');
          return ProcessResult(0, 0, 'Events injected: 1\n', '');
        }
        return ProcessResult(0, 0, '', '');
      }

      String? receivedCaption;
      String? receivedRemotePath;
      String? receivedSerial;

      final service = AutoVideoUploadService.forTest(
        adbRunner: fakeAdbRunner,
        publisherOverride: ({
          required PersonaProfile persona,
          required String executionMode,
          required String platform,
          required File localVideoFile,
          String? deviceSerial,
          String? remoteDeviceVideoPath,
          required String caption,
          required void Function(String status) onStatus,
        }) async {
          recordedEvents.add('AI_PUBLISH:$platform:$executionMode');
          receivedCaption = caption;
          receivedRemotePath = remoteDeviceVideoPath;
          receivedSerial = deviceSerial;
          return (ok: true, evidence: 'Đã đăng thành công lên Facebook Reels', error: null);
        },
      );

      final persona = PersonaProfile(
        ip: '127.0.0.1',
        entryKey: '127.0.0.1##ld_nick_a',
        name: 'Nick A LDPlayer',
        age: 23,
        gender: 'Nữ',
        bio: '',
        avatarPrompt: '',
        autoPostVideoEnabled: true,
        videoWatchFolder: watchDir.path,
        autoPostVideoPlatform: 'facebook',
        autoPostVideoExecutionTarget: 'device',
        autoPostVideoMoveDone: true,
      );

      // Lần quét 1: phát hiện clip_san_pham_01.mp4 và đăng hoàn chỉnh
      final run1 = await service.scanAndUploadPendingVideos(
        persona: persona,
        adbExeOverride: 'adb',
        deviceSerialOverride: 'emulator-5554',
        fileStabilityDelay: const Duration(milliseconds: 20),
        stepDelay: const Duration(milliseconds: 10),
      );

      expect(run1.ok, isTrue);
      expect(run1.postedCount, 1);
      expect(run1.failedCount, 0);
      expect(receivedSerial, 'emulator-5554');
      expect(receivedCaption, 'Hàng mới về cực đẹp #facebookreels');
      expect(receivedRemotePath, startsWith('/sdcard/DCIM/Camera/mxh_'));
      expect(receivedRemotePath, endsWith('clip_san_pham_01.mp4'));

      // Kiểm chứng đúng trình tự an toàn: Pause clicker -> Push ADB -> MediaScanner -> Mở FB native -> Đăng -> Resume clicker!
      final pauseIdx = recordedEvents.indexOf('CLICKER_PAUSE');
      final pushIdx = recordedEvents.indexWhere((e) => e.startsWith('ADB_PUSH:'));
      final scanIdx = recordedEvents.indexOf('MEDIA_SCANNER');
      final openFbIdx = recordedEvents.indexOf('OPEN_NATIVE_FACEBOOK');
      final pubIdx = recordedEvents.indexOf('AI_PUBLISH:facebook:device');
      final resumeIdx = recordedEvents.indexOf('CLICKER_RESUME');

      expect(pauseIdx, greaterThanOrEqualTo(0));
      expect(pushIdx, greaterThan(pauseIdx));
      expect(scanIdx, greaterThan(pushIdx));
      expect(openFbIdx, greaterThan(scanIdx));
      expect(pubIdx, greaterThan(openFbIdx));
      expect(resumeIdx, greaterThan(pubIdx));
      expect(clickerDetecting, isTrue);

      // Tệp video + .txt đã tự chuyển sang da_dang/
      expect(videoFile.existsSync(), isFalse);
      expect(sidecarTxt.existsSync(), isFalse);
      expect(File(p.join(watchDir.path, 'da_dang', 'clip_san_pham_01.mp4')).existsSync(), isTrue);
      expect(File(p.join(watchDir.path, 'da_dang', 'clip_san_pham_01.txt')).existsSync(), isTrue);

      // Lịch sử đã lưu vào SQLite
      final logs = await DatabaseService().getVideoUploadLogs(personaKey: persona.effectiveEntryKey);
      expect(logs.length, 1);
      expect(logs.first.status, 'posted');

      // Lần quét 2: không còn video chờ -> không đăng lặp
      final run2 = await service.scanAndUploadPendingVideos(
        persona: persona,
        adbExeOverride: 'adb',
        deviceSerialOverride: 'emulator-5554',
        fileStabilityDelay: const Duration(milliseconds: 20),
        stepDelay: const Duration(milliseconds: 10),
      );
      expect(run2.ok, isTrue);
      expect(run2.foundCount, 0);
      expect(run2.postedCount, 0);
    });

    test('Nếu bước đăng video gặp lỗi, Người dẫn đường vẫn được tự động bật lại (finally safety)', () async {
      final watchDir = Directory(p.join(tempRoot.path, 'ldplayer_nick_fail'))..createSync(recursive: true);
      File(p.join(watchDir.path, 'clip_loi.mp4')).writeAsBytesSync(List<int>.filled(64, 9));

      String lastReqId = '';
      bool clickerDetecting = true;
      bool resumedCalled = false;

      Future<ProcessResult> fakeAdbRunner(String exe, List<String> args) async {
        final joined = args.join(' ');
        if (joined.contains('pm list packages com.buzbuz.smartautoclicker')) {
          return ProcessResult(0, 0, 'package:com.buzbuz.smartautoclicker\n', '');
        }
        if (joined.contains('pm list packages com.ss.android.ugc.trill')) {
          return ProcessResult(0, 0, 'package:com.ss.android.ugc.trill\n', '');
        }
        if (joined.contains(SmartAutoClickerService.actionGetStatus) ||
            joined.contains(SmartAutoClickerService.actionPauseScenario) ||
            joined.contains(SmartAutoClickerService.actionResumeScenario)) {
          final reqIdx = args.indexOf('request_id');
          if (reqIdx >= 0 && reqIdx + 1 < args.length) lastReqId = args[reqIdx + 1];
          if (joined.contains(SmartAutoClickerService.actionPauseScenario)) clickerDetecting = false;
          if (joined.contains(SmartAutoClickerService.actionResumeScenario)) {
            clickerDetecting = true;
            resumedCalled = true;
          }
          return ProcessResult(0, 0, 'Broadcast completed: result=0\n', '');
        }
        if (joined.contains('remote_status.json')) {
          return ProcessResult(
            0,
            0,
            jsonEncode({'requestId': lastReqId, 'success': true, 'isDetecting': clickerDetecting}),
            '',
          );
        }
        return ProcessResult(0, 0, '', '');
      }

      final service = AutoVideoUploadService.forTest(
        adbRunner: fakeAdbRunner,
        publisherOverride: ({
          required PersonaProfile persona,
          required String executionMode,
          required String platform,
          required File localVideoFile,
          String? deviceSerial,
          String? remoteDeviceVideoPath,
          required String caption,
          required void Function(String status) onStatus,
        }) async {
          return (ok: false, evidence: null, error: 'Tài khoản TikTok chưa đăng nhập');
        },
      );

      final persona = PersonaProfile(
        ip: '127.0.0.1',
        entryKey: '127.0.0.1##ld_nick_fail',
        name: 'Nick Fail Test',
        age: 22,
        gender: 'Nam',
        bio: '',
        avatarPrompt: '',
        autoPostVideoEnabled: true,
        videoWatchFolder: watchDir.path,
        autoPostVideoPlatform: 'tiktok',
        autoPostVideoExecutionTarget: 'device',
        autoPostVideoMoveDone: true,
      );

      final res = await service.scanAndUploadPendingVideos(
        persona: persona,
        adbExeOverride: 'adb',
        deviceSerialOverride: 'emulator-5556',
        fileStabilityDelay: const Duration(milliseconds: 20),
        stepDelay: const Duration(milliseconds: 10),
      );

      expect(res.ok, isFalse);
      expect(res.failedCount, 1);
      expect(resumedCalled, isTrue);
      expect(clickerDetecting, isTrue);
      // Video lỗi giữ nguyên trong thư mục gốc (chưa chuyển vào da_dang/)
      expect(File(p.join(watchDir.path, 'clip_loi.mp4')).existsSync(), isTrue);
    });
  });
}
