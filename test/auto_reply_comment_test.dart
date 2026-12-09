import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:agent_mxh_auto/core/services/auto_reply_comment_service.dart';
import 'package:agent_mxh_auto/core/services/database_service.dart';
import 'package:agent_mxh_auto/models/comment_reply_log_model.dart';
import 'package:agent_mxh_auto/models/persona_profile_model.dart';
import 'package:agent_mxh_auto/models/schedule_task_model.dart';
import 'package:agent_mxh_auto/providers/schedule_provider.dart';

void main() {
  final testUserKey = 'autoreply_test_${DateTime.now().millisecondsSinceEpoch}';

  setUpAll(() async {
    await DatabaseService().switchUser(testUserKey);
  });

  tearDownAll(() async {
    final dbPath = DatabaseService().resolvedPath;
    await DatabaseService().closeForLogout();
    if (dbPath != null && File(dbPath).existsSync()) {
      try {
        File(dbPath).deleteSync();
      } catch (_) {}
    }
  });

  group('AutoReplyCommentService - Model & SQLite Persistence', () {
    test('PersonaProfile lưu và nạp nguyên vẹn 10 trường cấu hình tự động trả lời comment qua JSON và SQLite', () async {
      final profile = PersonaProfile(
        ip: '127.0.0.1',
        entryKey: '127.0.0.1##ar1',
        name: 'Minh Anh CSKH',
        age: 26,
        gender: 'Nữ',
        bio: 'Tư vấn viên nhiệt tình',
        avatarPrompt: '',
        autoReplyCommentEnabled: true,
        autoReplyMode: 'hybrid',
        autoReplyPlatform: 'facebook',
        autoReplyExecutionTarget: 'device',
        autoReplyTargetUrls: 'https://www.facebook.com/shopdemo/posts/123\nhttps://www.facebook.com/shopdemo/posts/456',
        autoReplyPrompt: 'Trả lời nhẹ nhàng, xưng em/anh, hỏi giá thì mời inbox.',
        autoReplyTemplates: 'giá, ib => Dạ {name} check inbox giúp em ạ!\nCảm ơn {name} đã ủng hộ!',
        autoReplySkipKeywords: 'spam, vay vốn, tuyển cộng tác viên',
        autoReplyIntervalMinutes: 10,
        autoReplyMaxPerRun: 8,
      );

      // JSON round-trip
      final fromJson = PersonaProfile.fromJson(profile.toJson());
      expect(fromJson.autoReplyCommentEnabled, isTrue);
      expect(fromJson.autoReplyMode, 'hybrid');
      expect(fromJson.autoReplyPlatform, 'facebook');
      expect(fromJson.autoReplyExecutionTarget, 'device');
      expect(fromJson.autoReplyTargetUrls, contains('posts/456'));
      expect(fromJson.autoReplyPrompt, contains('mời inbox'));
      expect(fromJson.autoReplyTemplates, contains('{name}'));
      expect(fromJson.autoReplySkipKeywords, contains('vay vốn'));
      expect(fromJson.autoReplyIntervalMinutes, 10);
      expect(fromJson.autoReplyMaxPerRun, 8);

      // SQLite round-trip (có mã hóa các trường văn bản)
      final saved = await DatabaseService().upsertPersonaProfile(profile);
      expect(saved, isTrue);

      final loadedMap = await DatabaseService().getPersonaProfiles();
      final loaded = loadedMap['127.0.0.1##ar1'];
      expect(loaded, isNotNull);
      expect(loaded!.autoReplyCommentEnabled, isTrue);
      expect(loaded.autoReplyMode, 'hybrid');
      expect(loaded.autoReplyPlatform, 'facebook');
      expect(loaded.autoReplyExecutionTarget, 'device');
      expect(loaded.autoReplyTargetUrls, profile.autoReplyTargetUrls);
      expect(loaded.autoReplyPrompt, profile.autoReplyPrompt);
      expect(loaded.autoReplyTemplates, profile.autoReplyTemplates);
      expect(loaded.autoReplySkipKeywords, profile.autoReplySkipKeywords);
      expect(loaded.autoReplyIntervalMinutes, 10);
      expect(loaded.autoReplyMaxPerRun, 8);
    });

    test('SQLite comment_reply_logs chống trả lời trùng và thống kê chính xác theo từng profile', () async {
      const key = '127.0.0.1##ar_dedup';
      final fp = AutoReplyCommentService.computeCommentFingerprint(
        personaKey: key,
        targetUrl: 'https://www.facebook.com/page/posts/1',
        author: 'Nguyễn Văn B',
        commentText: 'Sản phẩm này giá bao nhiêu vậy shop?',
      );

      expect(await DatabaseService().hasRepliedToComment(key, fp), isFalse);

      await DatabaseService().insertCommentReplyLog(CommentReplyLog(
        personaKey: key,
        personaName: 'Minh Anh CSKH',
        platform: 'facebook',
        executionMode: 'browser',
        targetUrl: 'https://www.facebook.com/page/posts/1',
        commentFingerprint: fp,
        commentAuthor: 'Nguyễn Văn B',
        commentText: 'Sản phẩm này giá bao nhiêu vậy shop?',
        replyText: 'Dạ Nguyễn Văn B check inbox giúp em ạ!',
        status: 'replied',
      ));

      expect(await DatabaseService().hasRepliedToComment(key, fp), isTrue);
      expect(await DatabaseService().countCommentRepliesForPersona(key), 1);

      final logs = await DatabaseService().getCommentReplyLogs(personaKey: key);
      expect(logs.length, 1);
      expect(logs.first.commentAuthor, 'Nguyễn Văn B');
      expect(logs.first.replyText, contains('check inbox'));

      await DatabaseService().clearCommentReplyLogs(personaKey: key);
      expect(await DatabaseService().hasRepliedToComment(key, fp), isFalse);
    });
  });

  group('AutoReplyCommentService - Matching, Filtering & XML Parsing', () {
    test('matchTemplateReply khớp từ khóa, thay biến {name} và xoay vòng mẫu chung', () {
      const templates = '''
# Luật từ khóa
giá, bao nhiêu, ib => Dạ {name} kiểm tra tin nhắn giúp em báo giá nhé!
địa chỉ, ở đâu -> Shop ở Hà Nội và giao toàn quốc ạ, {name} nhé.
Cảm ơn {name} đã ghé thăm bài viết!
Rất vui được {ten} quan tâm ạ!
''';

      expect(
        AutoReplyCommentService.matchTemplateReply(
          templatesRaw: templates,
          author: 'Tuấn Anh',
          commentText: 'Cho mình hỏi mẫu này giá bao nhiêu?',
        ),
        'Dạ Tuấn Anh kiểm tra tin nhắn giúp em báo giá nhé!',
      );

      expect(
        AutoReplyCommentService.matchTemplateReply(
          templatesRaw: templates,
          author: 'Lan Phương',
          commentText: 'Shop ở đâu vậy ạ',
        ),
        'Shop ở Hà Nội và giao toàn quốc ạ, Lan Phương nhé.',
      );

      // Không khớp từ khóa -> xoay vòng mẫu chung
      expect(
        AutoReplyCommentService.matchTemplateReply(
          templatesRaw: templates,
          author: 'Hùng',
          commentText: 'Đẹp quá trời luôn!',
          fallbackRotationIndex: 0,
        ),
        'Cảm ơn Hùng đã ghé thăm bài viết!',
      );
      expect(
        AutoReplyCommentService.matchTemplateReply(
          templatesRaw: templates,
          author: 'Hùng',
          commentText: 'Đẹp quá trời luôn!',
          fallbackRotationIndex: 1,
        ),
        'Rất vui được Hùng quan tâm ạ!',
      );
    });

    test('evaluateSkipReason chặn bình luận tự viết, từ khóa spam và sanitizeReplyOutput lọc tiền tố/SKIP', () {
      final skipKw = AutoReplyCommentService.parseSkipKeywords('spam, vay vốn, tuyển dụng');

      expect(
        AutoReplyCommentService.evaluateSkipReason(
          author: 'Minh Anh CSKH',
          commentText: 'Cảm ơn mọi người!',
          personaName: 'Minh Anh CSKH',
          skipKeywords: skipKw,
        ),
        isNotNull,
      );
      expect(
        AutoReplyCommentService.evaluateSkipReason(
          author: 'Nick Rác',
          commentText: 'Hỗ trợ vay vốn siêu tốc không thế chấp',
          personaName: 'Minh Anh CSKH',
          skipKeywords: skipKw,
        ),
        contains('vay vốn'),
      );
      expect(
        AutoReplyCommentService.evaluateSkipReason(
          author: 'Khách Thật',
          commentText: 'Mẫu này còn màu đen không shop?',
          personaName: 'Minh Anh CSKH',
          skipKeywords: skipKw,
        ),
        isNull,
      );

      expect(AutoReplyCommentService.sanitizeReplyOutput('SKIP'), isNull);
      expect(
        AutoReplyCommentService.sanitizeReplyOutput('Trả lời: "Dạ mẫu này còn đủ màu đen ạ!"'),
        'Dạ mẫu này còn đủ màu đen ạ!',
      );
    });

    test('extractVisibleCommentsFromXml đọc đúng danh sách bình luận + nút Trả lời trên Android XML', () {
      const sampleXml = '''
<hierarchy rotation="0">
  <node text="Nguyễn Hoàng" bounds="[140,300][420,345]" clickable="true" class="android.widget.TextView" />
  <node text="Mẫu này giá bao nhiêu vậy shop ơi?" bounds="[140,350][920,415]" clickable="false" class="android.widget.TextView" />
  <node text="2 giờ" bounds="[140,425][220,460]" clickable="false" class="android.widget.TextView" />
  <node text="Thích" bounds="[240,425][330,460]" clickable="true" class="android.widget.TextView" />
  <node text="Trả lời" bounds="[350,425][470,460]" clickable="true" class="android.widget.TextView" />

  <node text="Minh Anh CSKH" bounds="[140,560][420,605]" clickable="true" class="android.widget.TextView" />
  <node text="Dạ em cảm ơn mọi người đã ủng hộ!" bounds="[140,610][880,670]" clickable="false" class="android.widget.TextView" />
  <node text="Trả lời" bounds="[350,680][470,715]" clickable="true" class="android.widget.TextView" />
</hierarchy>
''';

      final scan = AutoReplyCommentService.extractVisibleCommentsFromXml(
        xmlContent: sampleXml,
        platformId: 'facebook',
        targetUrl: 'https://www.facebook.com/shop/posts/99',
        personaKey: '127.0.0.1##xml',
        screenWidth: 1080,
        screenHeight: 1920,
      );

      expect(scan.comments.length, 2);
      expect(scan.comments[0].author, 'Nguyễn Hoàng');
      expect(scan.comments[0].text, 'Mẫu này giá bao nhiêu vậy shop ơi?');
      expect(scan.comments[0].androidReplyBounds?.left, 350);
      expect(scan.comments[1].author, 'Minh Anh CSKH');
    });
  });

  group('AutoReplyCommentService - End-to-End Device Auto-Reply & Deduplication', () {
    test('runSingleAutoReplyCycle trên Android tự mở app Facebook native, bỏ qua tự comment/spam, trả lời đúng 1 lần và không lặp lại', () async {
      final recordedCmds = <String>[];
      bool replyBoxOpen = false;

      const commentListXml = '''
<hierarchy rotation="0">
  <node text="Minh Anh CSKH" bounds="[140,260][420,300]" clickable="true" class="android.widget.TextView" />
  <node text="Mời cả nhà đặt hàng nhé" bounds="[140,305][820,355]" clickable="false" class="android.widget.TextView" />
  <node text="Trả lời" bounds="[350,365][470,400]" clickable="true" class="android.widget.TextView" />

  <node text="Tài Khoản Spam" bounds="[140,460][440,500]" clickable="true" class="android.widget.TextView" />
  <node text="Cho vay vốn online siêu nhanh" bounds="[140,505][860,555]" clickable="false" class="android.widget.TextView" />
  <node text="Trả lời" bounds="[350,565][470,600]" clickable="true" class="android.widget.TextView" />

  <node text="Trần Thảo" bounds="[140,660][380,700]" clickable="true" class="android.widget.TextView" />
  <node text="Áo này giá bao nhiêu shop ơi?" bounds="[140,705][860,755]" clickable="false" class="android.widget.TextView" />
  <node text="Trả lời" bounds="[350,765][470,800]" clickable="true" class="android.widget.TextView" />
</hierarchy>
''';

      const replyBoxXml = '''
<hierarchy rotation="0">
  <node text="Viết câu trả lời..." bounds="[60,1720][900,1840]" clickable="true" focusable="true" class="android.widget.EditText" />
  <node content-desc="Gửi" bounds="[920,1720][1040,1840]" clickable="true" class="android.widget.ImageButton" />
</hierarchy>
''';

      final svc = AutoReplyCommentService.forTest(
        adbRunner: (exe, args) async {
          final joined = args.join(' ');
          recordedCmds.add(joined);
          if (joined.contains('pm list packages com.buzbuz.smartautoclicker')) {
            return ProcessResult(0, 0, '', '');
          }
          if (joined.contains('pm list packages')) {
            return ProcessResult(0, 0, 'package:com.facebook.katana\n', '');
          }
          if (joined.contains('wm size')) {
            return ProcessResult(0, 0, 'Physical size: 1080x1920\n', '');
          }
          if (joined.contains('input tap 410 783')) {
            replyBoxOpen = true;
            return ProcessResult(0, 0, '', '');
          }
          if (joined.contains('input tap 980 1780')) {
            replyBoxOpen = false;
            return ProcessResult(0, 0, '', '');
          }
          if (joined.contains('cat /sdcard/mxh_autoreply_ui.xml')) {
            return ProcessResult(0, 0, replyBoxOpen ? replyBoxXml : commentListXml, '');
          }
          return ProcessResult(0, 0, 'Starting: Intent\n', '');
        },
      );

      final persona = PersonaProfile(
        ip: '127.0.0.1',
        entryKey: '127.0.0.1##e2e_dev',
        name: 'Minh Anh CSKH',
        age: 26,
        gender: 'Nữ',
        bio: 'Tư vấn bán hàng',
        avatarPrompt: '',
        autoReplyCommentEnabled: true,
        autoReplyMode: 'template',
        autoReplyPlatform: 'facebook',
        autoReplyExecutionTarget: 'device',
        autoReplyTargetUrls: 'https://www.facebook.com/shopdemo/posts/888',
        autoReplyTemplates: 'giá, bao nhiêu => Dạ {name} check inbox em gửi bảng giá nhé!',
        autoReplySkipKeywords: 'vay vốn',
        autoReplyMaxPerRun: 5,
      );

      // Lượt 1: phải trả lời đúng 1 comment hợp lệ ("Trần Thảo"), bỏ qua tự viết & spam
      final run1 = await svc.runSingleAutoReplyCycle(
        persona: persona,
        adbExeOverride: 'adb',
        deviceSerialOverride: 'emulator-5554',
        stepDelay: const Duration(milliseconds: 5),
      );
      expect(run1.ok, isTrue);
      expect(run1.executionMode, 'device');
      expect(run1.scannedCount, 3);
      expect(run1.repliedCount, 1);
      expect(run1.skippedCount, 2);
      // Mở bằng deep link app Facebook native (không rơi sang Chrome)
      expect(
        recordedCmds.any((c) => c.contains('fb://facewebmodal/f?href=') && c.contains('-p com.facebook.katana')),
        isTrue,
      );
      // Đã bấm nút Trả lời của Trần Thảo (410, 783) và bấm nút Gửi (980, 1780)
      expect(recordedCmds.any((c) => c.contains('input tap 410 783')), isTrue);
      expect(recordedCmds.any((c) => c.contains('input tap 980 1780')), isTrue);

      // Lượt 2 trên cùng màn hình -> chống trùng 100%, không trả lời lại Trần Thảo!
      final run2 = await svc.runSingleAutoReplyCycle(
        persona: persona,
        adbExeOverride: 'adb',
        deviceSerialOverride: 'emulator-5554',
        stepDelay: const Duration(milliseconds: 5),
      );
      expect(run2.ok, isTrue);
      expect(run2.repliedCount, 0);
      expect(run2.skippedCount, 3);
    });
  });

  group('Lịch Kế Hoạch - Tác vụ Tự động trả lời comment (auto_reply_comment)', () {
    test('ScheduleTaskModel & ScheduleProvider lưu, chạy và lặp lại chu kỳ ngắn (every_15m) đúng cấu hình', () async {
      final persona = PersonaProfile(
        ip: '127.0.0.1',
        entryKey: '127.0.0.1##sched_ar',
        name: 'Lan Anh Lịch Trình',
        age: 25,
        gender: 'Nữ',
        bio: 'Hỗ trợ khách hàng',
        avatarPrompt: '',
      );
      await DatabaseService().upsertPersonaProfile(persona);

      final provider = ScheduleProvider();
      PersonaProfile? capturedPersona;
      provider.personasLoaderOverride = () async => {persona.effectiveEntryKey: persona};
      provider.autoReplyTaskRunnerOverride = ({
        required PersonaProfile effectivePersona,
        required ScheduleTaskModel task,
        String? adbSerial,
        String? adbPath,
        required void Function(String status) onStatus,
      }) async {
        capturedPersona = effectivePersona;
        onStatus('Đang quét bình luận theo lịch...');
        return const AutoReplyRunSummary(
          ok: true,
          executionMode: 'device',
          scannedCount: 4,
          repliedCount: 2,
          skippedCount: 2,
          summary: 'Đã trả lời 2/4 bình luận theo Lịch Kế Hoạch.',
        );
      };

      final encodedCfg = ScheduleTaskModel.encodeAutoReplyConfig(
        platform: 'facebook',
        prompt: 'Xưng em/anh, giọng niềm nở.',
        templates: 'giá => Dạ {name} check inbox ạ!',
        skipKeywords: 'spam, vay vốn',
      );
      final scheduledAt = DateTime.now().subtract(const Duration(minutes: 1));

      final created = await provider.createTask(
        title: 'Trả lời comment Page sáng nay',
        taskType: 'auto_reply_comment',
        executionMode: 'device',
        targetUrl: 'https://www.facebook.com/demo/posts/100',
        actions: const ['auto_reply_comment'],
        maxItems: 7,
        recurrenceRule: 'every_15m',
        commentStyle: 'hybrid',
        commentContent: encodedCfg,
        personaIps: [persona.effectiveEntryKey],
        scheduledTime: scheduledAt,
      );
      expect(created, isTrue);

      // Kiểm chứng đọc lại từ SQLite bảo toàn toàn bộ trường auto_reply_comment & every_15m
      final stored = await DatabaseService().getScheduleTasks();
      final savedTask = stored.firstWhere((t) => t.title == 'Trả lời comment Page sáng nay');
      expect(savedTask.isAutoReplyComment, isTrue);
      expect(savedTask.autoReplyMode, 'hybrid');
      expect(savedTask.recurrenceRule, 'every_15m');
      expect(savedTask.recurrenceLabel, 'Mỗi 15 phút');
      expect(savedTask.maxItems, 7);
      expect(savedTask.autoReplyConfig.platform, 'facebook');
      expect(savedTask.autoReplyConfig.prompt, 'Xưng em/anh, giọng niềm nở.');
      expect(savedTask.autoReplyConfig.templates, contains('{name}'));
      expect(savedTask.autoReplyConfig.skipKeywords, 'spam, vay vốn');

      // Thực thi tác vụ qua ScheduleProvider
      final executed = await provider.executeTaskNow(savedTask);
      expect(executed, isNotNull);
      expect(executed!.status, 'completed');
      expect(capturedPersona, isNotNull);
      expect(capturedPersona!.autoReplyMode, 'hybrid');
      expect(capturedPersona!.autoReplyPlatform, 'facebook');
      expect(capturedPersona!.autoReplyExecutionTarget, 'device');
      expect(capturedPersona!.autoReplyMaxPerRun, 7);
      expect(capturedPersona!.autoReplyTargetUrls, 'https://www.facebook.com/demo/posts/100');
      expect(capturedPersona!.autoReplySkipKeywords, 'spam, vay vốn');

      // Tự sinh phiên lặp lại kế tiếp sau 15 phút
      final nextPending = provider.tasks.where(
        (t) => t.title == 'Trả lời comment Page sáng nay' && t.status == 'pending' && t.id != savedTask.id,
      );
      expect(nextPending, isNotEmpty);
      provider.dispose();
    });
  });
}
