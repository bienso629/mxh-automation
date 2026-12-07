import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:agent_mxh_auto/core/services/database_service.dart';
import 'package:agent_mxh_auto/core/services/native_ai_service.dart';
import 'package:agent_mxh_auto/models/persona_profile_model.dart';
import 'package:agent_mxh_auto/models/schedule_task_model.dart';
import 'package:agent_mxh_auto/providers/schedule_provider.dart';

void main() {
  final testUserKey = 'flex_plan_${DateTime.now().millisecondsSinceEpoch}';

  setUpAll(() async {
    await DatabaseService().switchUser(testUserKey);
  });

  tearDownAll(() async {
    await DatabaseService().closeForLogout();
    try {
      final dbPath = p.join(DatabaseService.resolveDefaultDataDir(), 'chat_history_$testUserKey.db');
      final f = File(dbPath);
      if (f.existsSync()) f.deleteSync();
    } catch (_) {}
  });

  group('Flexible Channel & Multi-Action Schedule Planning', () {
    test('ScheduleTaskModel tương thích bản ghi cũ và lưu/đọc đầy đủ trường kênh đa hành động + lặp lịch', () {
      final legacy = ScheduleTaskModel.fromMap({
        'id': 1,
        'title': 'Like cũ',
        'task_type': 'like',
        'target_url': 'https://facebook.com/post/123',
        'persona_ips': '10.0.0.1',
        'scheduled_time': '2026-12-06T12:00:00.000',
      });
      expect(legacy.targetType, 'post');
      expect(legacy.effectiveActions, ['like']);
      expect(legacy.maxItems, 1);
      expect(legacy.isRecurring, isFalse);
      expect(legacy.computeNextOccurrence(DateTime(2026, 12, 6, 13)), isNull);

      final channelTask = ScheduleTaskModel(
        id: 2,
        title: 'Nuôi kênh YouTube & TikTok',
        taskType: 'channel_engage',
        executionMode: 'device',
        targetUrl: 'https://www.youtube.com/@MixiGaming\nhttps://www.tiktok.com/@mixigaming',
        targetType: 'channel',
        actions: const ['watch', 'like', 'comment', 'subscribe'],
        maxItems: 3,
        selectionStrategy: 'random',
        recurrenceRule: 'daily',
        commentStyle: 'ai_contextual',
        commentContent: 'Bình luận thân thiện theo nội dung video',
        personaIps: const ['10.0.0.1'],
        scheduledTime: DateTime(2026, 12, 6, 16, 0),
      );
      final roundTrip = ScheduleTaskModel.fromMap(channelTask.toMap());
      expect(roundTrip.isChannelEngage, isTrue);
      expect(roundTrip.targetType, 'channel');
      expect(roundTrip.targetUrls.length, 2);
      expect(roundTrip.effectiveActions, ['watch', 'like', 'comment', 'subscribe']);
      expect(roundTrip.maxItems, 3);
      expect(roundTrip.selectionStrategy, 'random');
      expect(roundTrip.recurrenceRule, 'daily');
      expect(roundTrip.commentStyle, 'ai_contextual');

      final nextRun = roundTrip.computeNextOccurrence(DateTime(2026, 12, 6, 16, 5));
      expect(nextRun, DateTime(2026, 12, 7, 16, 0));
    });

    test('buildScheduledTaskPrompt sinh hướng dẫn chi tiết cho tương tác kênh YouTube/FB/TikTok nhiều bài và bình luận mẫu nhiều dòng', () {
      final persona = PersonaProfile(
        ip: '127.0.0.1',
        name: 'Vịnh Xuân Quyền',
        age: 25,
        gender: 'Nam',
        bio: 'Thích công nghệ và phim hành động',
        avatarPrompt: '',
      );

      final ytChannelTask = ScheduleTaskModel(
        id: 10,
        title: 'Tương tác kênh YouTube',
        taskType: 'channel_engage',
        executionMode: 'device',
        targetUrl: 'https://www.youtube.com/@TestChannel',
        targetType: 'channel',
        actions: const ['watch', 'subscribe', 'like', 'comment'],
        maxItems: 3,
        selectionStrategy: 'random',
        commentStyle: 'ai_contextual',
        commentContent: 'Khen ngắn gọn và hỏi thêm trải nghiệm',
        personaIps: const ['127.0.0.1'],
        scheduledTime: DateTime(2026, 12, 6, 16, 0),
      );

      final prompt = ScheduleProvider.buildScheduledTaskPrompt(
        ytChannelTask,
        persona,
        adbSerial: 'emulator-5554',
      );
      expect(prompt, contains('YouTube'));
      expect(prompt, contains('https://www.youtube.com/@TestChannel'));
      expect(prompt, contains('3 bài'));
      expect(prompt, contains('NGẪU NHIÊN'));
      expect(prompt, contains('Đăng ký / Subscribe'));
      expect(prompt, contains('BẤM LIKE / TIM'));
      expect(prompt, contains('BÌNH LUẬN'));
      expect(prompt, contains('Vịnh Xuân Quyền'));
      expect(prompt, contains('Khen ngắn gọn và hỏi thêm trải nghiệm'));

      final fixedSamplesTask = ytChannelTask.copyWith(
        commentStyle: 'fixed',
        commentContent: 'Video cuốn quá bác ơi\nXem mãi không chán luôn',
      );
      final fixedPrompt = ScheduleProvider.buildScheduledTaskPrompt(
        fixedSamplesTask,
        persona,
        adbSerial: 'emulator-5554',
      );
      expect(fixedPrompt, contains('Video cuốn quá bác ơi'));
      expect(fixedPrompt, contains('Xem mãi không chán luôn'));
    });

    test('ScheduleProvider lưu DB tác vụ kênh lặp hàng ngày, chạy hoàn tất và tự sinh lịch cho ngày hôm sau', () async {
      final provider = ScheduleProvider(autoStart: false)
        ..serverResolverOverride = (() async => null)
        ..personasLoaderOverride = (() async => {
              '10.0.0.11': PersonaProfile(
                ip: '10.0.0.11',
                name: 'Nhân vật YouTube',
                age: 26,
                gender: 'Nữ',
                bio: 'Yêu ẩm thực',
                avatarPrompt: '',
              ),
            });

      final startTime = DateTime.now().subtract(const Duration(minutes: 2));
      final created = await provider.createTask(
        title: 'Nuôi kênh YouTube hàng ngày',
        taskType: 'channel_engage',
        executionMode: 'device',
        targetUrl: 'https://www.youtube.com/@AmThucViet',
        targetType: 'channel',
        actions: const ['watch', 'like', 'comment'],
        maxItems: 3,
        selectionStrategy: 'uninteracted',
        recurrenceRule: 'daily',
        commentStyle: 'ai_contextual',
        commentContent: 'Bình luận khen món ăn hấp dẫn',
        personaIps: const ['10.0.0.11'],
        scheduledTime: startTime,
      );
      expect(created, isTrue);

      await provider.loadTasks(recoverInterrupted: false);
      final persisted = provider.tasks.firstWhere((t) => t.title == 'Nuôi kênh YouTube hàng ngày');
      expect(persisted.targetType, 'channel');
      expect(persisted.actions, ['watch', 'like', 'comment']);
      expect(persisted.maxItems, 3);
      expect(persisted.selectionStrategy, 'uninteracted');
      expect(persisted.recurrenceRule, 'daily');

      String capturedPrompt = '';
      provider.aiTaskRunnerOverride = ({
        required persona,
        required task,
        required server,
        required prompt,
        required scopeWorkingDir,
        required onStatus,
        required isCancelled,
      }) async {
        capturedPrompt = prompt;
        return const AiTaskExecutionResult(
          outcome: 'completed',
          reply: 'Đã tương tác 3 video trên kênh @AmThucViet',
          evidence: 'Đã xem, like và bình luận 3 video mới nhất',
        );
      };

      final executed = await provider.executeTaskNow(persisted);
      expect(executed?.status, 'completed');
      expect(capturedPrompt, contains('https://www.youtube.com/@AmThucViet'));
      expect(capturedPrompt, contains('3 bài/video CHƯA từng Like'));

      // Xác thực đã tự tạo phiên lặp kế tiếp ở trạng thái pending cho ngày hôm sau
      final nextDayTasks = provider.tasks.where(
        (t) => t.title == 'Nuôi kênh YouTube hàng ngày' && t.status == 'pending' && t.id != persisted.id,
      ).toList();
      expect(nextDayTasks.length, 1);
      expect(nextDayTasks.first.scheduledTime.isAfter(DateTime.now()), isTrue);
      expect(nextDayTasks.first.actions, ['watch', 'like', 'comment']);
      expect(nextDayTasks.first.maxItems, 3);
      expect(nextDayTasks.first.recurrenceRule, 'daily');
    });

    test('Sắp xếp danh sách công việc mới nhất lên đầu theo giờ lịch trình và thời điểm tạo', () async {
      final provider = ScheduleProvider(autoStart: false);
      final baseDay = DateTime(2026, 12, 20);
      final tOld = DateTime(2026, 12, 20, 15, 0);
      final tMid = DateTime(2026, 12, 20, 16, 6);
      final tNew = DateTime(2026, 12, 20, 16, 41);

      await provider.createTask(
        title: 'Task cũ 15:00',
        taskType: 'smart_clicker',
        executionMode: 'device',
        targetUrl: 'https://www.facebook.com',
        personaIps: const ['10.0.0.11'],
        scheduledTime: tOld,
      );
      await provider.createTask(
        title: 'Task giữa 16:06',
        taskType: 'smart_clicker',
        executionMode: 'device',
        targetUrl: 'https://www.facebook.com',
        personaIps: const ['10.0.0.11'],
        scheduledTime: tMid,
      );
      await provider.createTask(
        title: 'Task mới nhất 16:41 (tạo trước)',
        taskType: 'smart_clicker',
        executionMode: 'device',
        targetUrl: 'https://www.facebook.com',
        personaIps: const ['10.0.0.11'],
        scheduledTime: tNew,
      );
      await Future.delayed(const Duration(milliseconds: 20));
      await provider.createTask(
        title: 'Task mới nhất 16:41 (tạo sau)',
        taskType: 'smart_clicker',
        executionMode: 'device',
        targetUrl: 'https://www.facebook.com',
        personaIps: const ['10.0.0.11'],
        scheduledTime: tNew,
      );

      await provider.loadTasks(recoverInterrupted: false);
      provider.setSelectedDate(baseDay);
      final ordered = provider.tasksForSelectedDate.map((t) => t.title).toList();
      expect(ordered, [
        'Task mới nhất 16:41 (tạo sau)',
        'Task mới nhất 16:41 (tạo trước)',
        'Task giữa 16:06',
        'Task cũ 15:00',
      ]);
    });
  });
}
