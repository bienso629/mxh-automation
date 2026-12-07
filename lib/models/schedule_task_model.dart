class ScheduleTaskModel {
  final int? id;
  final String title;
  final String taskType; // 'channel_engage' | 'like' | 'comment' | 'livestream' | 'post' | 'smart_clicker'
  final String executionMode; // 'browser' | 'device'
  final String targetUrl; // Có thể chứa 1 hoặc nhiều link kênh / tài khoản / bài viết (mỗi dòng 1 mục tiêu)
  final String targetType; // 'channel' | 'post' | 'feed'
  final List<String> actions; // Tổ hợp hành động: ['watch', 'like', 'comment', 'subscribe', 'share']
  final int maxItems; // Số bài viết / video tương tác trên mỗi kênh hoặc bảng tin
  final String selectionStrategy; // 'latest' | 'random' | 'uninteracted'
  final String recurrenceRule; // 'once' | 'daily' | 'every_6h' | 'every_12h' | 'weekly'
  final String commentStyle; // 'ai_contextual' | 'fixed'
  final String? commentContent;
  final String? clickerScenarioName;
  final String clickerScenarioType; // 'auto' | 'smart' | 'dumb'
  final String? clickerBackupPath;
  final int clickerDurationSeconds;
  final String? clickerBroadcastAction;
  final bool clickerHideMenu;
  final List<String> personaIps;
  final List<String> completedIps;
  final List<String> failedIps;
  final DateTime scheduledTime;
  final String status; // 'pending' | 'running' | 'retrying' | 'partial' | 'completed' | 'failed' | 'cancelled'
  final String? resultNote;
  final int retryCount;
  final int maxRetries;
  final DateTime? nextRetryAt;
  final DateTime? startedAt;
  final DateTime? completedAt;
  final DateTime createdAt;

  ScheduleTaskModel({
    this.id,
    required this.title,
    required this.taskType,
    this.executionMode = 'device',
    required this.targetUrl,
    this.targetType = 'post',
    this.actions = const [],
    this.maxItems = 1,
    this.selectionStrategy = 'latest',
    this.recurrenceRule = 'once',
    this.commentStyle = 'ai_contextual',
    this.commentContent,
    this.clickerScenarioName,
    this.clickerScenarioType = 'auto',
    this.clickerBackupPath,
    this.clickerDurationSeconds = 120,
    this.clickerBroadcastAction,
    this.clickerHideMenu = false,
    required this.personaIps,
    this.completedIps = const [],
    this.failedIps = const [],
    required this.scheduledTime,
    this.status = 'pending',
    this.resultNote,
    this.retryCount = 0,
    this.maxRetries = 3,
    this.nextRetryAt,
    this.startedAt,
    this.completedAt,
    DateTime? createdAt,
  }) : createdAt = createdAt ?? DateTime.now();

  bool get isSmartClicker => taskType == 'smart_clicker';
  bool get isContinuousClicker => isSmartClicker && clickerDurationSeconds == 0;

  bool get isChannelEngage =>
      taskType == 'channel_engage' || targetType == 'channel' || targetType == 'feed';

  bool get isRecurring => recurrenceRule != 'once';

  /// Danh sách từng link kênh / tài khoản / bài viết (hỗ trợ nhập nhiều dòng).
  List<String> get targetUrls => targetUrl
      .split(RegExp(r'[\r\n]+'))
      .map((s) => s.trim())
      .where((s) => s.isNotEmpty)
      .toList();

  /// Danh sách hành động thực tế sẽ thực hiện (tương thích ngược với các tác vụ cũ chỉ chọn 1 `taskType`).
  List<String> get effectiveActions {
    if (actions.isNotEmpty) return actions;
    switch (taskType) {
      case 'channel_engage':
        return const ['watch', 'like', 'comment'];
      case 'like':
        return const ['like'];
      case 'comment':
        return const ['comment'];
      case 'livestream':
        return commentContent != null && commentContent!.trim().isNotEmpty
            ? const ['watch', 'comment']
            : const ['watch'];
      case 'post':
        return const ['post'];
      case 'smart_clicker':
        return const ['smart_clicker'];
      default:
        return const ['like'];
    }
  }

  String get recurrenceLabel => switch (recurrenceRule) {
        'daily' => 'Hàng ngày',
        'every_6h' => 'Mỗi 6 giờ',
        'every_12h' => 'Mỗi 12 giờ',
        'weekly' => 'Hàng tuần',
        _ => 'Chạy 1 lần',
      };

  String get selectionStrategyLabel => switch (selectionStrategy) {
        'random' => 'Chọn ngẫu nhiên',
        'uninteracted' => 'Ưu tiên bài chưa tương tác',
        _ => 'Bài/video mới nhất',
      };

  /// Tính thời điểm chạy kế tiếp nếu lịch trình có bật lặp lại.
  DateTime? computeNextOccurrence(DateTime referenceNow) {
    final Duration? step = switch (recurrenceRule) {
      'every_6h' => const Duration(hours: 6),
      'every_12h' => const Duration(hours: 12),
      'daily' => const Duration(days: 1),
      'weekly' => const Duration(days: 7),
      _ => null,
    };
    if (step == null) return null;
    var next = scheduledTime.add(step);
    while (!next.isAfter(referenceNow)) {
      next = next.add(step);
    }
    return next;
  }

  /// Danh sách các nhân vật chưa hoàn thành (dùng cho cơ chế chạy tiếp / resume)
  List<String> get remainingIps {
    final doneSet = completedIps.toSet();
    return personaIps.where((ip) => !doneSet.contains(ip)).toList();
  }

  bool get hasCheckpointProgress => completedIps.isNotEmpty && remainingIps.isNotEmpty;

  bool get needsAttention => status == 'failed' || status == 'partial' || status == 'retrying';

  static List<String> _parseCsvList(dynamic raw) {
    final str = raw?.toString() ?? '';
    if (str.trim().isEmpty) return const [];
    return str.split(',').map((s) => s.trim()).where((s) => s.isNotEmpty).toList();
  }

  Map<String, dynamic> toMap() {
    return {
      if (id != null) 'id': id,
      'title': title,
      'task_type': taskType,
      'execution_mode': executionMode,
      'target_url': targetUrl,
      'target_type': targetType,
      'actions': actions.join(','),
      'max_items': maxItems,
      'selection_strategy': selectionStrategy,
      'recurrence_rule': recurrenceRule,
      'comment_style': commentStyle,
      'comment_content': commentContent,
      'clicker_scenario_name': clickerScenarioName,
      'clicker_scenario_type': clickerScenarioType,
      'clicker_backup_path': clickerBackupPath,
      'clicker_duration_seconds': clickerDurationSeconds,
      'clicker_broadcast_action': clickerBroadcastAction,
      'clicker_hide_menu': clickerHideMenu ? 1 : 0,
      'persona_ips': personaIps.join(','),
      'completed_ips': completedIps.join(','),
      'failed_ips': failedIps.join(','),
      'scheduled_time': scheduledTime.toIso8601String(),
      'status': status,
      'result_note': resultNote,
      'retry_count': retryCount,
      'max_retries': maxRetries,
      'next_retry_at': nextRetryAt?.toIso8601String(),
      'started_at': startedAt?.toIso8601String(),
      'completed_at': completedAt?.toIso8601String(),
      'created_at': createdAt.toIso8601String(),
    };
  }

  factory ScheduleTaskModel.fromMap(Map<String, dynamic> map) {
    final parsedRetry = int.tryParse(map['retry_count']?.toString() ?? '') ?? 0;
    final parsedMax = int.tryParse(map['max_retries']?.toString() ?? '') ?? 3;
    final parsedDuration = int.tryParse(map['clicker_duration_seconds']?.toString() ?? '') ?? 120;
    final parsedMaxItems = int.tryParse(map['max_items']?.toString() ?? '') ?? 1;
    final rawScenarioType = map['clicker_scenario_type']?.toString().trim().toLowerCase() ?? '';
    final scenarioType = (rawScenarioType == 'smart' || rawScenarioType == 'dumb') ? rawScenarioType : 'auto';
    final rawHideMenu = map['clicker_hide_menu'];
    final hideMenu = rawHideMenu == 1 || rawHideMenu == true || rawHideMenu?.toString().toLowerCase() == 'true';

    final rawTargetType = map['target_type']?.toString().trim().toLowerCase() ?? '';
    final targetType = (rawTargetType == 'channel' || rawTargetType == 'feed' || rawTargetType == 'post')
        ? rawTargetType
        : ((map['task_type']?.toString() == 'channel_engage') ? 'channel' : 'post');

    final rawStrategy = map['selection_strategy']?.toString().trim().toLowerCase() ?? '';
    final strategy = (rawStrategy == 'random' || rawStrategy == 'uninteracted') ? rawStrategy : 'latest';

    final rawRecurrence = map['recurrence_rule']?.toString().trim().toLowerCase() ?? '';
    final recurrence = const {'daily', 'every_6h', 'every_12h', 'weekly'}.contains(rawRecurrence)
        ? rawRecurrence
        : 'once';

    final rawCommentStyle = map['comment_style']?.toString().trim().toLowerCase() ?? '';
    final commentStyle = rawCommentStyle == 'fixed' ? 'fixed' : 'ai_contextual';

    return ScheduleTaskModel(
      id: map['id'] as int?,
      title: map['title']?.toString() ?? '',
      taskType: map['task_type']?.toString() ?? 'like',
      executionMode: (map['execution_mode']?.toString().trim().isNotEmpty ?? false)
          ? map['execution_mode']!.toString().trim()
          : 'device',
      targetUrl: map['target_url']?.toString() ?? '',
      targetType: targetType,
      actions: _parseCsvList(map['actions']),
      maxItems: parsedMaxItems.clamp(1, 50),
      selectionStrategy: strategy,
      recurrenceRule: recurrence,
      commentStyle: commentStyle,
      commentContent: map['comment_content']?.toString(),
      clickerScenarioName: map['clicker_scenario_name']?.toString(),
      clickerScenarioType: scenarioType,
      clickerBackupPath: map['clicker_backup_path']?.toString(),
      clickerDurationSeconds: parsedDuration < 0 ? 120 : parsedDuration,
      clickerBroadcastAction: map['clicker_broadcast_action']?.toString(),
      clickerHideMenu: hideMenu,
      personaIps: _parseCsvList(map['persona_ips']),
      completedIps: _parseCsvList(map['completed_ips']),
      failedIps: _parseCsvList(map['failed_ips']),
      scheduledTime: DateTime.tryParse(map['scheduled_time']?.toString() ?? '') ?? DateTime.now(),
      status: map['status']?.toString() ?? 'pending',
      resultNote: map['result_note']?.toString(),
      retryCount: parsedRetry < 0 ? 0 : parsedRetry,
      maxRetries: parsedMax <= 0 ? 3 : parsedMax,
      nextRetryAt: map['next_retry_at'] != null ? DateTime.tryParse(map['next_retry_at'].toString()) : null,
      startedAt: map['started_at'] != null ? DateTime.tryParse(map['started_at'].toString()) : null,
      completedAt: map['completed_at'] != null ? DateTime.tryParse(map['completed_at'].toString()) : null,
      createdAt: DateTime.tryParse(map['created_at']?.toString() ?? '') ?? DateTime.now(),
    );
  }

  ScheduleTaskModel copyWith({
    int? id,
    String? title,
    String? taskType,
    String? executionMode,
    String? targetUrl,
    String? targetType,
    List<String>? actions,
    int? maxItems,
    String? selectionStrategy,
    String? recurrenceRule,
    String? commentStyle,
    String? commentContent,
    String? clickerScenarioName,
    bool clearClickerScenarioName = false,
    String? clickerScenarioType,
    String? clickerBackupPath,
    bool clearClickerBackupPath = false,
    int? clickerDurationSeconds,
    String? clickerBroadcastAction,
    bool clearClickerBroadcastAction = false,
    bool? clickerHideMenu,
    List<String>? personaIps,
    List<String>? completedIps,
    List<String>? failedIps,
    DateTime? scheduledTime,
    String? status,
    String? resultNote,
    int? retryCount,
    int? maxRetries,
    DateTime? nextRetryAt,
    bool clearNextRetryAt = false,
    DateTime? startedAt,
    bool clearStartedAt = false,
    DateTime? completedAt,
    bool clearCompletedAt = false,
    DateTime? createdAt,
  }) {
    return ScheduleTaskModel(
      id: id ?? this.id,
      title: title ?? this.title,
      taskType: taskType ?? this.taskType,
      executionMode: executionMode ?? this.executionMode,
      targetUrl: targetUrl ?? this.targetUrl,
      targetType: targetType ?? this.targetType,
      actions: actions ?? this.actions,
      maxItems: maxItems ?? this.maxItems,
      selectionStrategy: selectionStrategy ?? this.selectionStrategy,
      recurrenceRule: recurrenceRule ?? this.recurrenceRule,
      commentStyle: commentStyle ?? this.commentStyle,
      commentContent: commentContent ?? this.commentContent,
      clickerScenarioName: clearClickerScenarioName ? null : (clickerScenarioName ?? this.clickerScenarioName),
      clickerScenarioType: clickerScenarioType ?? this.clickerScenarioType,
      clickerBackupPath: clearClickerBackupPath ? null : (clickerBackupPath ?? this.clickerBackupPath),
      clickerDurationSeconds: clickerDurationSeconds ?? this.clickerDurationSeconds,
      clickerBroadcastAction: clearClickerBroadcastAction ? null : (clickerBroadcastAction ?? this.clickerBroadcastAction),
      clickerHideMenu: clickerHideMenu ?? this.clickerHideMenu,
      personaIps: personaIps ?? this.personaIps,
      completedIps: completedIps ?? this.completedIps,
      failedIps: failedIps ?? this.failedIps,
      scheduledTime: scheduledTime ?? this.scheduledTime,
      status: status ?? this.status,
      resultNote: resultNote ?? this.resultNote,
      retryCount: retryCount ?? this.retryCount,
      maxRetries: maxRetries ?? this.maxRetries,
      nextRetryAt: clearNextRetryAt ? null : (nextRetryAt ?? this.nextRetryAt),
      startedAt: clearStartedAt ? null : (startedAt ?? this.startedAt),
      completedAt: clearCompletedAt ? null : (completedAt ?? this.completedAt),
      createdAt: createdAt ?? this.createdAt,
    );
  }
}
