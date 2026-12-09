import 'dart:io';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import '../../core/services/database_service.dart';
import '../../core/services/persona_service.dart';
import '../../core/services/smart_autoclicker_service.dart';
import '../../core/services/smart_scenario_builder_service.dart';
import '../../core/services/socks5_proxy_service.dart';
import '../../core/theme/app_theme.dart';
import '../../core/widgets/app_toast.dart';
import '../../core/widgets/smart_autoclicker_device_dialog.dart';
import '../../core/widgets/tadu_dialog.dart';
import '../../models/clicker_knowledge_model.dart';
import '../../models/persona_profile_model.dart';
import '../../models/schedule_task_model.dart';
import '../../providers/schedule_provider.dart';
import '../../providers/server_provider.dart';

class CalendarScreen extends StatefulWidget {
  const CalendarScreen({super.key});

  @override
  State<CalendarScreen> createState() => _CalendarScreenState();
}

class _CalendarScreenState extends State<CalendarScreen> {
  DateTime _currentMonth = DateTime(DateTime.now().year, DateTime.now().month, 1);
  String _viewMode = 'month'; // 'month' | 'day'
  final PersonaService _personaService = PersonaService();
  Map<String, PersonaProfile> _personasMap = {};

  @override
  void initState() {
    super.initState();
    _loadPersonas();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      context.read<ScheduleProvider>().loadTasks();
    });
  }

  Future<void> _loadPersonas() async {
    final list = await _personaService.loadSavedPersonas();
    if (mounted) {
      setState(() {
        _personasMap = list;
      });
    }
  }

  void _prevPeriod() {
    final provider = context.read<ScheduleProvider>();
    if (_viewMode == 'month') {
      setState(() {
        _currentMonth = DateTime(_currentMonth.year, _currentMonth.month - 1, 1);
      });
    } else if (_viewMode == 'week') {
      final prevWeek = provider.selectedDate.subtract(const Duration(days: 7));
      provider.setSelectedDate(prevWeek);
      setState(() {
        _currentMonth = DateTime(prevWeek.year, prevWeek.month, 1);
      });
    } else {
      final prevDay = provider.selectedDate.subtract(const Duration(days: 1));
      provider.setSelectedDate(prevDay);
      setState(() {
        _currentMonth = DateTime(prevDay.year, prevDay.month, 1);
      });
    }
  }

  void _nextPeriod() {
    final provider = context.read<ScheduleProvider>();
    if (_viewMode == 'month') {
      setState(() {
        _currentMonth = DateTime(_currentMonth.year, _currentMonth.month + 1, 1);
      });
    } else if (_viewMode == 'week') {
      final nextWeek = provider.selectedDate.add(const Duration(days: 7));
      provider.setSelectedDate(nextWeek);
      setState(() {
        _currentMonth = DateTime(nextWeek.year, nextWeek.month, 1);
      });
    } else {
      final nextDay = provider.selectedDate.add(const Duration(days: 1));
      provider.setSelectedDate(nextDay);
      setState(() {
        _currentMonth = DateTime(nextDay.year, nextDay.month, 1);
      });
    }
  }

  void _goToToday() {
    final now = DateTime.now();
    setState(() {
      _currentMonth = DateTime(now.year, now.month, 1);
    });
    context.read<ScheduleProvider>().setSelectedDate(DateTime(now.year, now.month, now.day));
  }

  String _formatFullDateVN(DateTime date) {
    const weekdayNames = {
      1: 'Thứ 2',
      2: 'Thứ 3',
      3: 'Thứ 4',
      4: 'Thứ 5',
      5: 'Thứ 6',
      6: 'Thứ 7',
      7: 'Chủ Nhật',
    };
    final dayName = weekdayNames[date.weekday] ?? 'Thứ ${date.weekday}';
    final formattedDate = DateFormat('dd/MM/yyyy').format(date);
    return '$dayName, $formattedDate';
  }

  void _showCreateTaskDialog(BuildContext context, {DateTime? initialDate, ScheduleTaskModel? editingTask}) {
    final scheduleProvider = context.read<ScheduleProvider>();
    final isEdit = editingTask != null;
    final targetDate = editingTask?.scheduledTime ?? initialDate ?? scheduleProvider.selectedDate;

    final titleCtrl = TextEditingController(text: editingTask?.title ?? '');
    final urlCtrl = TextEditingController(text: editingTask?.targetUrl ?? '');
    final commentCtrl = TextEditingController(text: editingTask?.commentContent ?? '');
    final clickerScenarioCtrl = TextEditingController(text: editingTask?.clickerScenarioName ?? '');
    final clickerDurationCtrl = TextEditingController(
      text: '${editingTask?.clickerDurationSeconds ?? 120}',
    );
    final clickerBroadcastCtrl = TextEditingController(text: editingTask?.clickerBroadcastAction ?? '');
    String clickerScenarioType = editingTask?.clickerScenarioType ?? 'auto';
    bool clickerHideMenu = editingTask?.clickerHideMenu ?? true;

    // Quy chuẩn hóa loại tác vụ mềm dẻo:
    // Các tác vụ cũ 'like' / 'comment' khi sửa sẽ mở mượt trong chế độ linh hoạt với tổ hợp hành động tương ứng.
    String taskType;
    if (editingTask == null) {
      taskType = 'channel_engage';
    } else if (editingTask.taskType == 'like' || editingTask.taskType == 'comment') {
      taskType = 'channel_engage';
    } else {
      taskType = editingTask.taskType;
    }

    String targetType = editingTask != null ? editingTask.targetType : 'channel';
    final selectedActions = <String>{
      if (editingTask != null)
        ...editingTask.effectiveActions.where((a) => const {'watch', 'like', 'comment', 'subscribe', 'share'}.contains(a))
      else ...const ['watch', 'like', 'comment'],
    };
    if (selectedActions.isEmpty) {
      selectedActions.addAll(const ['like', 'comment']);
    }
    int maxItems = editingTask?.maxItems ?? (targetType == 'post' ? 1 : 3);
    String selectionStrategy = editingTask?.selectionStrategy ?? 'latest';
    String recurrenceRule = editingTask?.recurrenceRule ?? 'once';
    String commentStyle = editingTask?.commentStyle ?? 'ai_contextual';
    final initialAutoReplyCfg = editingTask?.isAutoReplyComment == true
        ? editingTask!.autoReplyConfig
        : (platform: 'auto', prompt: '', templates: '', skipKeywords: '');
    String autoReplyMode = editingTask?.isAutoReplyComment == true ? editingTask!.autoReplyMode : 'ai';
    String autoReplyPlatform = initialAutoReplyCfg.platform;
    final autoReplyPromptCtrl = TextEditingController(text: initialAutoReplyCfg.prompt);
    final autoReplyTemplatesCtrl = TextEditingController(text: initialAutoReplyCfg.templates);
    final autoReplySkipKwCtrl = TextEditingController(text: initialAutoReplyCfg.skipKeywords);
    final autoReplyMaxCtrl = TextEditingController(
      text: '${editingTask?.isAutoReplyComment == true ? editingTask!.maxItems : 5}',
    );

    // Tổ hợp hành động dành riêng cho chế độ Người dẫn đường
    final smartClickerActions = <String>{
      if (editingTask != null && editingTask.taskType == 'smart_clicker' && editingTask.actions.isNotEmpty)
        ...editingTask.actions.where(
          (a) => const {'scroll', 'watch_video', 'view_photo', 'like', 'comment', 'subscribe', 'dismiss_popup'}.contains(a),
        )
      else ...const ['scroll', 'like', 'dismiss_popup'],
    };
    if (smartClickerActions.isEmpty) {
      smartClickerActions.addAll(const ['scroll', 'like', 'dismiss_popup']);
    }
    String smartClickerPlatformId = SocialPlatformSpec.resolve(
      platformOrHint: '${editingTask?.clickerScenarioName ?? ''} ${editingTask?.targetUrl ?? ''}',
    ).id;
    if (!SocialPlatformSpec.presets.any((p) => p.id == smartClickerPlatformId)) {
      smartClickerPlatformId = 'facebook';
    }
    bool showClickerAdvanced = (editingTask?.clickerBroadcastAction?.trim().isNotEmpty ?? false);
    bool isGeneratingSampleComments = false;
    List<ClickerLearnedKnowledge> learnedClickers = const [];
    bool loadedLearnedClickers = false;

    Iterable<String> effectiveNativeClickerActions() {
      if (smartClickerActions.contains('comment') && commentStyle == 'ai_contextual') {
        final rest = smartClickerActions.where((a) => a != 'comment').toList();
        return rest.isEmpty ? const ['scroll', 'dismiss_popup'] : rest;
      }
      return smartClickerActions;
    }

    if (taskType == 'smart_clicker' && smartClickerActions.contains('comment')) {
      final defaultStaticText = SmartScenarioBuilderService.defaultSampleCommentsForPlatform(
        smartClickerPlatformId,
      ).join('\n');
      if (commentStyle == 'fixed' && commentCtrl.text.trim().isEmpty) {
        commentCtrl.text = defaultStaticText;
      } else if (commentStyle == 'ai_contextual' && commentCtrl.text.trim() == defaultStaticText) {
        commentCtrl.clear();
      }
    }

    final rawExecutionMode = editingTask?.executionMode.trim() ?? '';
    String executionMode = taskType == 'smart_clicker'
        ? 'device'
        : (rawExecutionMode.isNotEmpty ? rawExecutionMode : 'device'); // 'device' | 'browser'
    TimeOfDay selectedTime = editingTask != null
        ? TimeOfDay(hour: editingTask.scheduledTime.hour, minute: editingTask.scheduledTime.minute)
        : (initialDate != null && (initialDate.hour != 0 || initialDate.minute != 0)
            ? TimeOfDay(hour: initialDate.hour, minute: initialDate.minute)
            : TimeOfDay.now());
    DateTime chosenDate = DateTime(targetDate.year, targetDate.month, targetDate.day);
    final selectedIps = <String>{if (editingTask != null) ...editingTask.personaIps};
    bool resetProgressOnSave = false;
    int personaCurrentPage = 1;
    const int personaPageSize = 10;
    final searchPersonaCtrl = TextEditingController();
    String searchPersonaQuery = '';

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (dialogCtx, setDialogState) {
          if (!loadedLearnedClickers) {
            loadedLearnedClickers = true;
            DatabaseService().getClickerKnowledgeList().then((list) {
              if (dialogCtx.mounted) {
                setDialogState(() => learnedClickers = list);
              }
            }).catchError((_) {});
          }
          final allPersonasRaw = _personasMap.values.toList();
          final allPersonas = searchPersonaQuery.trim().isEmpty
              ? allPersonasRaw
              : allPersonasRaw.where((p) {
                  final q = searchPersonaQuery.trim().toLowerCase();
                  return p.name.toLowerCase().contains(q) || p.ip.toLowerCase().contains(q);
                }).toList();

          return TaduDialog(
            minWidth: 560,
            maxWidth: 680,
            title: Row(
              children: [
                Icon(isEdit ? Icons.edit_calendar_rounded : Icons.add_task_rounded, color: AppColors.primaryLight, size: 22),
                const SizedBox(width: 8),
                Text(isEdit ? 'Chỉnh Sửa Kế Hoạch Tác Vụ' : 'Lên Kế Hoạch Tác Vụ Cho Nhân Vật'),
              ],
            ),
            content: Column(
              mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // Chọn nhanh mẫu kế hoạch phổ biến (1 bấm)
                  if (!isEdit) ...[
                    const Text(
                      'Mẫu kế hoạch nhanh (tùy biến tiếp bên dưới):',
                      style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: AppColors.textMuted),
                    ),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        _buildQuickPresetChip(
                          label: 'Kênh YouTube (Xem + Like + Comment)',
                          icon: Icons.play_circle_outline_rounded,
                          onTap: () => setDialogState(() {
                            taskType = 'channel_engage';
                            targetType = 'channel';
                            selectedActions
                              ..clear()
                              ..addAll(['watch', 'like', 'comment']);
                            maxItems = 3;
                            selectionStrategy = 'latest';
                            commentStyle = 'ai_contextual';
                            if (urlCtrl.text.trim().isEmpty) {
                              urlCtrl.text = 'https://www.youtube.com/@';
                            }
                          }),
                        ),
                        _buildQuickPresetChip(
                          label: 'Tài khoản / Page Facebook',
                          icon: Icons.public_rounded,
                          onTap: () => setDialogState(() {
                            taskType = 'channel_engage';
                            targetType = 'channel';
                            selectedActions
                              ..clear()
                              ..addAll(['like', 'comment']);
                            maxItems = 3;
                            selectionStrategy = 'uninteracted';
                            commentStyle = 'ai_contextual';
                            if (urlCtrl.text.trim().isEmpty) {
                              urlCtrl.text = 'https://www.facebook.com/';
                            }
                          }),
                        ),
                        _buildQuickPresetChip(
                          label: 'Kênh TikTok (Tim + Comment + Follow)',
                          icon: Icons.music_note_rounded,
                          onTap: () => setDialogState(() {
                            taskType = 'channel_engage';
                            targetType = 'channel';
                            selectedActions
                              ..clear()
                              ..addAll(['watch', 'like', 'comment', 'subscribe']);
                            maxItems = 3;
                            selectionStrategy = 'random';
                            commentStyle = 'ai_contextual';
                            if (urlCtrl.text.trim().isEmpty) {
                              urlCtrl.text = 'https://www.tiktok.com/@';
                            }
                          }),
                        ),
                        _buildQuickPresetChip(
                          label: 'Người dẫn đường (0 token)',
                          icon: Icons.touch_app_rounded,
                          customIcon: buildNguoiDanDuongIcon(size: 15, borderRadius: 3.5),
                          onTap: () => setDialogState(() {
                            taskType = 'smart_clicker';
                            executionMode = 'device';
                          }),
                        ),
                        _buildQuickPresetChip(
                          label: 'Tự động trả lời comment',
                          icon: Icons.quickreply_rounded,
                          onTap: () => setDialogState(() {
                            taskType = 'auto_reply_comment';
                            autoReplyMode = 'ai';
                            recurrenceRule = 'every_15m';
                            if (autoReplyMaxCtrl.text.trim().isEmpty) {
                              autoReplyMaxCtrl.text = '5';
                            }
                          }),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                  ],

                  // Tiêu đề (tự sinh nếu để trống)
                  const Text('Tiêu đề kế hoạch (để trống sẽ tự đặt theo mục tiêu):', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: AppColors.textWhite)),
                  const SizedBox(height: 6),
                  SizedBox(
                    height: 36,
                    child: TextField(
                      controller: titleCtrl,
                      style: const TextStyle(fontSize: 12.5, color: AppColors.textWhite),
                      decoration: const InputDecoration(
                        contentPadding: EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                        hintText: 'Ví dụ: Nuôi tương tác kênh YouTube mới ra video',
                        hintStyle: TextStyle(fontSize: 12, color: AppColors.textDim),
                      ),
                    ),
                  ),
                  const SizedBox(height: 14),

                  // Hình thức thực thi: Mở trình duyệt hoặc Mở thiết bị
                  const Text('Phương thức chạy tác vụ:', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: AppColors.textWhite)),
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      Expanded(
                        child: _buildExecutionModeRadio(
                          'device',
                          'Mở thiết bị',
                          Icons.phone_android_rounded,
                          'Máy ảo AVD hoặc ngoại vi WiFi',
                          executionMode,
                          (v) => setDialogState(() => executionMode = v),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: _buildExecutionModeRadio(
                          'browser',
                          'Mở trình duyệt',
                          Icons.open_in_browser_rounded,
                          'Chrome profile riêng theo IP',
                          executionMode,
                          (v) => setDialogState(() => executionMode = v),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 14),

                  // Loại kế hoạch
                  const Text('Chế độ kế hoạch tự động:', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: AppColors.textWhite)),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: [
                      _buildTypeRadio(
                        'channel_engage',
                        'Tương tác Kênh / Bài (Linh hoạt)',
                        Icons.hub_rounded,
                        taskType,
                        (v) => setDialogState(() => taskType = v),
                      ),
                      _buildTypeRadio(
                        'livestream',
                        'Xem Livestream',
                        Icons.live_tv_rounded,
                        taskType,
                        (v) => setDialogState(() => taskType = v),
                      ),
                      _buildTypeRadio(
                        'post',
                        'Đăng bài viết',
                        Icons.post_add_rounded,
                        taskType,
                        (v) => setDialogState(() => taskType = v),
                      ),
                      _buildTypeRadio(
                        'smart_clicker',
                        'Người dẫn đường (Lai AI)',
                        Icons.touch_app_rounded,
                        taskType,
                        (v) {
                          setDialogState(() {
                            taskType = v;
                            executionMode = 'device';
                          });
                        },
                        customIcon: buildNguoiDanDuongIcon(size: 16, borderRadius: 3.5),
                      ),
                      _buildTypeRadio(
                        'auto_reply_comment',
                        'Tự động trả lời comment',
                        Icons.quickreply_rounded,
                        taskType,
                        (v) => setDialogState(() => taskType = v),
                      ),
                    ],
                  ),
                  const SizedBox(height: 14),

                  // Khối cấu hình mềm dẻo cho chế độ Tương tác Kênh / Tài khoản / Bài viết
                  if (taskType == 'channel_engage') ...[
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: AppColors.sidebarBg,
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(color: AppColors.primary.withValues(alpha: 0.35)),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text(
                            'Phạm vi mục tiêu:',
                            style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: AppColors.textWhite),
                          ),
                          const SizedBox(height: 6),
                          Wrap(
                            spacing: 6,
                            runSpacing: 6,
                            children: [
                              _buildTypeRadio('channel', 'Kênh / Trang cá nhân', Icons.account_box_rounded, targetType, (v) {
                                setDialogState(() {
                                  targetType = v;
                                  if (maxItems < 2) maxItems = 3;
                                });
                              }),
                              _buildTypeRadio('post', 'Bài viết / Video cụ thể', Icons.article_rounded, targetType, (v) {
                                setDialogState(() {
                                  targetType = v;
                                  maxItems = 1;
                                });
                              }),
                              _buildTypeRadio('feed', 'Lướt bảng tin tự do', Icons.dynamic_feed_rounded, targetType, (v) {
                                setDialogState(() {
                                  targetType = v;
                                  if (maxItems < 2) maxItems = 3;
                                });
                              }),
                            ],
                          ),
                          const SizedBox(height: 10),
                          const Text(
                            'Tổ hợp hành động (chọn kết hợp nhiều thao tác cùng lúc):',
                            style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: AppColors.textWhite),
                          ),
                          const SizedBox(height: 6),
                          Wrap(
                            spacing: 6,
                            runSpacing: 6,
                            children: [
                              for (final act in const [
                                ('watch', 'Xem tự nhiên', Icons.visibility_rounded),
                                ('like', 'Bấm Like / Tim', Icons.favorite_rounded),
                                ('comment', 'Bình luận', Icons.mode_comment_rounded),
                                ('subscribe', 'Đăng ký / Follow', Icons.person_add_alt_1_rounded),
                                ('share', 'Chia sẻ', Icons.share_rounded),
                              ])
                                _buildMultiActionToggleChip(
                                  label: act.$2,
                                  icon: act.$3,
                                  selected: selectedActions.contains(act.$1),
                                  onTap: () => setDialogState(() {
                                    if (selectedActions.contains(act.$1)) {
                                      if (selectedActions.length > 1) {
                                        selectedActions.remove(act.$1);
                                      }
                                    } else {
                                      selectedActions.add(act.$1);
                                    }
                                  }),
                                ),
                            ],
                          ),
                          if (targetType != 'post') ...[
                            const SizedBox(height: 10),
                            Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Expanded(
                                  flex: 2,
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      const Text(
                                        'Số bài / video mỗi lượt:',
                                        style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: AppColors.textWhite),
                                      ),
                                      const SizedBox(height: 5),
                                      Wrap(
                                        spacing: 5,
                                        runSpacing: 5,
                                        children: [
                                          for (final count in const [1, 2, 3, 5, 10])
                                            InkWell(
                                              onTap: () => setDialogState(() => maxItems = count),
                                              borderRadius: BorderRadius.circular(4),
                                              child: Container(
                                                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
                                                decoration: BoxDecoration(
                                                  color: maxItems == count
                                                      ? AppColors.primary.withValues(alpha: 0.16)
                                                      : AppColors.cardBg,
                                                  borderRadius: BorderRadius.circular(4),
                                                  border: Border.all(
                                                    color: maxItems == count ? AppColors.primaryLight : AppColors.borderDark,
                                                  ),
                                                ),
                                                child: Text(
                                                  '$count bài',
                                                  style: TextStyle(
                                                    fontSize: 11,
                                                    fontWeight: maxItems == count ? FontWeight.bold : FontWeight.w500,
                                                    color: maxItems == count ? AppColors.primaryLight : AppColors.textBody,
                                                  ),
                                                ),
                                              ),
                                            ),
                                        ],
                                      ),
                                    ],
                                  ),
                                ),
                                const SizedBox(width: 10),
                                Expanded(
                                  flex: 3,
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      const Text(
                                        'Cách chọn bài trên kênh:',
                                        style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: AppColors.textWhite),
                                      ),
                                      const SizedBox(height: 5),
                                      Wrap(
                                        spacing: 5,
                                        runSpacing: 5,
                                        children: [
                                          _buildTypeRadio('latest', 'Mới nhất', Icons.new_releases_outlined, selectionStrategy, (v) => setDialogState(() => selectionStrategy = v)),
                                          _buildTypeRadio('random', 'Ngẫu nhiên', Icons.shuffle_rounded, selectionStrategy, (v) => setDialogState(() => selectionStrategy = v)),
                                          _buildTypeRadio('uninteracted', 'Chưa thích', Icons.filter_alt_outlined, selectionStrategy, (v) => setDialogState(() => selectionStrategy = v)),
                                        ],
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(height: 14),
                  ],

                  // Cấu hình kịch bản Smart-AutoClicker khi chọn smart_clicker
                  if (taskType == 'smart_clicker') ...[
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: AppColors.sidebarBg,
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(color: AppColors.primary.withValues(alpha: 0.4)),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              buildNguoiDanDuongIcon(size: 18, borderRadius: 4),
                              const SizedBox(width: 6),
                              const Expanded(
                                child: Text(
                                  'Cấu hình kịch bản Người dẫn đường (chạy native trên thiết bị Android)',
                                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: AppColors.textWhite),
                                ),
                              ),
                              TextButton.icon(
                                onPressed: () async {
                                  final sacService = SmartAutoClickerService();
                                  final socks5 = Socks5ProxyService();
                                  String? resolvedSerial;
                                  String? deviceLabel;

                                  for (final ipKey in selectedIps) {
                                    final persona = _personasMap[ipKey];
                                    if (persona == null) continue;
                                    if (persona.useExternalDevice &&
                                        (persona.externalDeviceAddress?.trim().isNotEmpty ?? false)) {
                                      final addr = persona.externalDeviceAddress!.trim();
                                      try {
                                        await socks5.connectRemoteDevice(addr);
                                      } catch (_) {}
                                      resolvedSerial = addr;
                                      deviceLabel = '${persona.name} ($addr)';
                                      break;
                                    }
                                    final runningSerial = await socks5.getRunningDeviceSerialForIp(
                                      persona.ip,
                                      entryKey: persona.effectiveEntryKey,
                                    );
                                    if (runningSerial != null && runningSerial.isNotEmpty) {
                                      resolvedSerial = runningSerial;
                                      deviceLabel = '${persona.name} ($runningSerial)';
                                      break;
                                    }
                                    if (LdPlayerAdbParser.isAdbConnectedId(persona.avdName)) {
                                      final parsed = LdPlayerAdbParser.parseAdbSerial(persona.avdName);
                                      if (parsed != null && parsed.isNotEmpty) {
                                        resolvedSerial = parsed;
                                        deviceLabel = '${persona.name} ($parsed)';
                                        break;
                                      }
                                    }
                                  }

                                  if (resolvedSerial == null) {
                                    final online = await sacService.listOnlineAdbDevices();
                                    if (online.isNotEmpty) {
                                      resolvedSerial = online.first;
                                      deviceLabel = online.first;
                                    }
                                  }

                                  if (!dialogCtx.mounted) return;
                                  if (resolvedSerial == null) {
                                    AppToast.warning(
                                      dialogCtx,
                                      'Chưa phát hiện thiết bị Android nào đang kết nối ADB. Hãy mở thiết bị hoặc chọn nhân vật có thiết bị ngoại vi.',
                                    );
                                    return;
                                  }

                                  final chosen = await showSmartAutoClickerDeviceDialog(
                                    dialogCtx,
                                    serial: resolvedSerial,
                                    deviceLabel: deviceLabel,
                                    selectionMode: true,
                                  );
                                  if (chosen != null && dialogCtx.mounted) {
                                    setDialogState(() {
                                      clickerScenarioCtrl.text = chosen.name;
                                      clickerScenarioType = chosen.type;
                                    });
                                  }
                                },
                                icon: const Icon(Icons.radar_rounded, size: 14, color: AppColors.primaryLight),
                                label: const Text(
                                  'Quét từ thiết bị',
                                  style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: AppColors.primaryLight),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 8),
                          const Text(
                            '1. Chọn nền tảng mục tiêu:',
                            style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: AppColors.textWhite),
                          ),
                          const SizedBox(height: 5),
                          Wrap(
                            spacing: 6,
                            runSpacing: 6,
                            children: [
                              for (final spec in SocialPlatformSpec.presets)
                                InkWell(
                                  onTap: () {
                                    setDialogState(() {
                                      final prevDefaults = SmartScenarioBuilderService.defaultSampleCommentsForPlatform(
                                        smartClickerPlatformId,
                                      ).join('\n');
                                      smartClickerPlatformId = spec.id;
                                      clickerScenarioCtrl.text = SmartScenarioBuilderService.buildScenarioNameForActions(
                                        spec,
                                        effectiveNativeClickerActions(),
                                      );
                                      if (smartClickerActions.contains('comment') &&
                                          commentStyle == 'fixed' &&
                                          (commentCtrl.text.trim().isEmpty || commentCtrl.text.trim() == prevDefaults)) {
                                        commentCtrl.text = SmartScenarioBuilderService.defaultSampleCommentsForPlatform(
                                          spec.id,
                                        ).join('\n');
                                      }
                                    });
                                  },
                                  borderRadius: BorderRadius.circular(4),
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
                                    decoration: BoxDecoration(
                                      color: smartClickerPlatformId == spec.id
                                          ? AppColors.primary.withValues(alpha: 0.16)
                                          : AppColors.cardBg,
                                      borderRadius: BorderRadius.circular(4),
                                      border: Border.all(
                                        color: smartClickerPlatformId == spec.id
                                            ? AppColors.primaryLight
                                            : AppColors.borderDark,
                                      ),
                                    ),
                                    child: Text(
                                      spec.displayName,
                                      style: TextStyle(
                                        fontSize: 11,
                                        fontWeight: FontWeight.w600,
                                        color: smartClickerPlatformId == spec.id
                                            ? AppColors.primaryLight
                                            : AppColors.textBody,
                                      ),
                                    ),
                                  ),
                                ),
                            ],
                          ),
                          const SizedBox(height: 10),
                          const Text(
                            '2. Tổ hợp hành động thực hiện:',
                            style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: AppColors.textWhite),
                          ),
                          const SizedBox(height: 6),
                          Wrap(
                            spacing: 6,
                            runSpacing: 6,
                            children: [
                              for (final act in const [
                                ('scroll', 'Lướt tự nhiên', Icons.swipe_vertical_rounded),
                                ('watch_video', 'Dừng xem video', Icons.play_circle_outline_rounded),
                                ('view_photo', 'Xem hình', Icons.photo_library_outlined),
                                ('like', 'Bấm Like / Tim', Icons.favorite_rounded),
                                ('comment', 'Bình luận', Icons.mode_comment_rounded),
                                ('subscribe', 'Follow / Đăng ký', Icons.person_add_alt_1_rounded),
                                ('dismiss_popup', 'Đóng popup / QC', Icons.close_fullscreen_rounded),
                              ])
                                _buildMultiActionToggleChip(
                                  label: act.$2,
                                  icon: act.$3,
                                  selected: smartClickerActions.contains(act.$1),
                                  onTap: () => setDialogState(() {
                                    if (smartClickerActions.contains(act.$1)) {
                                      if (smartClickerActions.length > 1) {
                                        smartClickerActions.remove(act.$1);
                                      }
                                    } else {
                                      smartClickerActions.add(act.$1);
                                      if (act.$1 == 'comment' &&
                                          commentStyle == 'fixed' &&
                                          commentCtrl.text.trim().isEmpty) {
                                        commentCtrl.text = SmartScenarioBuilderService.defaultSampleCommentsForPlatform(
                                          smartClickerPlatformId,
                                        ).join('\n');
                                      }
                                    }
                                    final spec = SocialPlatformSpec.resolve(platformOrHint: smartClickerPlatformId);
                                    clickerScenarioCtrl.text = SmartScenarioBuilderService.buildScenarioNameForActions(
                                      spec,
                                      effectiveNativeClickerActions(),
                                    );
                                  }),
                                ),
                            ],
                          ),
                          if (smartClickerActions.contains('comment')) ...[
                            const SizedBox(height: 10),
                            const Text(
                              'Cách viết bình luận:',
                              style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: AppColors.textWhite),
                            ),
                            const SizedBox(height: 5),
                            Wrap(
                              spacing: 6,
                              runSpacing: 6,
                              children: [
                                _buildTypeRadio(
                                  'ai_contextual',
                                  'AI đọc bài & tự bình luận (tự nhiên)',
                                  Icons.auto_awesome_rounded,
                                  commentStyle,
                                  (v) => setDialogState(() {
                                    final defaultStatic = SmartScenarioBuilderService.defaultSampleCommentsForPlatform(
                                      smartClickerPlatformId,
                                    ).join('\n');
                                    commentStyle = v;
                                    if (commentCtrl.text.trim() == defaultStatic) {
                                      commentCtrl.clear();
                                    }
                                    final spec = SocialPlatformSpec.resolve(platformOrHint: smartClickerPlatformId);
                                    clickerScenarioCtrl.text = SmartScenarioBuilderService.buildScenarioNameForActions(
                                      spec,
                                      effectiveNativeClickerActions(),
                                    );
                                  }),
                                ),
                                _buildTypeRadio(
                                  'fixed',
                                  'Câu mẫu cố định (0 token)',
                                  Icons.format_list_bulleted_rounded,
                                  commentStyle,
                                  (v) => setDialogState(() {
                                    commentStyle = v;
                                    if (commentCtrl.text.trim().isEmpty) {
                                      commentCtrl.text = SmartScenarioBuilderService.defaultSampleCommentsForPlatform(
                                        smartClickerPlatformId,
                                      ).join('\n');
                                    }
                                    final spec = SocialPlatformSpec.resolve(platformOrHint: smartClickerPlatformId);
                                    clickerScenarioCtrl.text = SmartScenarioBuilderService.buildScenarioNameForActions(
                                      spec,
                                      effectiveNativeClickerActions(),
                                    );
                                  }),
                                ),
                              ],
                            ),
                            const SizedBox(height: 8),
                            if (commentStyle == 'ai_contextual') ...[
                              Container(
                                width: double.infinity,
                                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                                decoration: BoxDecoration(
                                  color: AppColors.accent.withValues(alpha: 0.08),
                                  borderRadius: BorderRadius.circular(5),
                                  border: Border.all(color: AppColors.accent.withValues(alpha: 0.3)),
                                ),
                                child: const Text(
                                  'Chế độ Lai AI: Người dẫn đường vẫn tự lướt, bấm Like/Tim, Follow với 0 token. Định kỳ mỗi ~20 giây hệ thống sẽ tạm dừng, đọc nội dung bài viết/video thật đang mở và gọi AI viết 1 bình luận đúng sắc thái & tính cách nhân vật (tự bỏ qua bài quảng cáo).',
                                  style: TextStyle(fontSize: 11, color: AppColors.textBody, height: 1.35),
                                ),
                              ),
                              const SizedBox(height: 8),
                              const Text(
                                'Gợi ý phong cách bình luận cho AI (tùy chọn — để trống AI tự thích ứng theo bài):',
                                style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: AppColors.textWhite),
                              ),
                              const SizedBox(height: 5),
                              TextField(
                                controller: commentCtrl,
                                minLines: 2,
                                maxLines: 3,
                                style: const TextStyle(fontSize: 12, color: AppColors.textWhite),
                                decoration: const InputDecoration(
                                  contentPadding: EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                                  hintText: 'Ví dụ: Bình luận ngắn gọn dưới 15 từ, giọng thân thiện tự nhiên như người xem thật...',
                                  hintStyle: TextStyle(fontSize: 11.5, color: AppColors.textDim),
                                ),
                              ),
                            ] else ...[
                              Row(
                                children: [
                                  const Expanded(
                                    child: Text(
                                      'Danh sách câu bình luận mẫu xoay vòng (mỗi dòng 1 câu, 0 token AI):',
                                      style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: AppColors.textWhite),
                                    ),
                                  ),
                                  InkWell(
                                    onTap: isGeneratingSampleComments
                                        ? null
                                        : () async {
                                            setDialogState(() => isGeneratingSampleComments = true);
                                            final generated = await SmartScenarioBuilderService().generateSampleCommentsWithAi(
                                              platformId: smartClickerPlatformId,
                                              topicHint: '${titleCtrl.text.trim()} ${urlCtrl.text.trim()}'.trim(),
                                            );
                                            if (!dialogCtx.mounted) return;
                                            setDialogState(() {
                                              commentCtrl.text = generated.join('\n');
                                              isGeneratingSampleComments = false;
                                            });
                                          },
                                    borderRadius: BorderRadius.circular(4),
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                                      decoration: BoxDecoration(
                                        color: AppColors.primary.withValues(alpha: 0.14),
                                        borderRadius: BorderRadius.circular(4),
                                        border: Border.all(color: AppColors.primary.withValues(alpha: 0.45)),
                                      ),
                                      child: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          if (isGeneratingSampleComments)
                                            const SizedBox(
                                              width: 11,
                                              height: 11,
                                              child: CircularProgressIndicator(strokeWidth: 1.5, color: AppColors.primaryLight),
                                            )
                                          else
                                            const Icon(Icons.auto_awesome_rounded, size: 12, color: AppColors.primaryLight),
                                          const SizedBox(width: 4),
                                          Text(
                                            isGeneratingSampleComments ? 'Đang tạo...' : 'AI tạo mới',
                                            style: const TextStyle(
                                              fontSize: 10.5,
                                              fontWeight: FontWeight.bold,
                                              color: AppColors.primaryLight,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 5),
                              TextField(
                                controller: commentCtrl,
                                minLines: 3,
                                maxLines: 5,
                                style: const TextStyle(fontSize: 12, color: AppColors.textWhite),
                                decoration: const InputDecoration(
                                  contentPadding: EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                                  hintText: 'Video hay quá bác ơi!\nNội dung chất lượng thật sự\nCảm ơn đã chia sẻ nha',
                                  hintStyle: TextStyle(fontSize: 11.5, color: AppColors.textDim),
                                ),
                              ),
                            ],
                          ],
                          if (learnedClickers.isNotEmpty) ...[
                            const SizedBox(height: 10),
                            const Text(
                              'Hoặc chọn nhanh kịch bản từ kho AI đã học:',
                              style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: AppColors.textMuted),
                            ),
                            const SizedBox(height: 5),
                            Wrap(
                              spacing: 6,
                              runSpacing: 6,
                              children: [
                                for (final k in learnedClickers.take(6))
                                  InkWell(
                                    onTap: () => setDialogState(() {
                                      clickerScenarioCtrl.text = k.scenarioName;
                                      clickerScenarioType = 'smart';
                                    }),
                                    borderRadius: BorderRadius.circular(4),
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                                      decoration: BoxDecoration(
                                        color: clickerScenarioCtrl.text.trim().toLowerCase() ==
                                                k.scenarioName.toLowerCase()
                                            ? AppColors.accent.withValues(alpha: 0.16)
                                            : AppColors.cardBg,
                                        borderRadius: BorderRadius.circular(4),
                                        border: Border.all(
                                          color: clickerScenarioCtrl.text.trim().toLowerCase() ==
                                                  k.scenarioName.toLowerCase()
                                              ? AppColors.accent
                                              : AppColors.borderDark,
                                        ),
                                      ),
                                      child: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          const Icon(Icons.auto_awesome_rounded, size: 11, color: AppColors.accent),
                                          const SizedBox(width: 4),
                                          Text(
                                            k.scenarioName,
                                            style: const TextStyle(fontSize: 10.5, fontWeight: FontWeight.w600, color: AppColors.textWhite),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                          ],
                          const SizedBox(height: 10),
                          const Text('3. Tên kịch bản Người dẫn đường (tự đồng bộ theo nền tảng & hành động):', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: AppColors.textWhite)),
                          const SizedBox(height: 5),
                          SizedBox(
                            height: 36,
                            child: TextField(
                              controller: clickerScenarioCtrl,
                              style: const TextStyle(fontSize: 12, color: AppColors.textWhite),
                              decoration: const InputDecoration(
                                contentPadding: EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                                hintText: 'Ví dụ: Facebook Smart Like hoặc Facebook Smart Like + Comment',
                                hintStyle: TextStyle(fontSize: 11.5, color: AppColors.textDim),
                              ),
                            ),
                          ),
                          const SizedBox(height: 10),
                          Row(
                            children: [
                              Expanded(
                                flex: 3,
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    const Text('Loại kịch bản:', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: AppColors.textWhite)),
                                    const SizedBox(height: 5),
                                    Wrap(
                                      spacing: 6,
                                      children: [
                                        _buildTypeRadio('auto', 'Tự động', Icons.auto_awesome_rounded, clickerScenarioType, (v) => setDialogState(() => clickerScenarioType = v)),
                                        _buildTypeRadio('smart', 'Smart (OCR/Ảnh)', Icons.visibility_rounded, clickerScenarioType, (v) => setDialogState(() => clickerScenarioType = v)),
                                        _buildTypeRadio('dumb', 'Dumb (Chạm/Vuốt)', Icons.swipe_rounded, clickerScenarioType, (v) => setDialogState(() => clickerScenarioType = v)),
                                      ],
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                flex: 2,
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    const Text('Thời lượng chạy (giây, 0 = liên tục):', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: AppColors.textWhite)),
                                    const SizedBox(height: 5),
                                    SizedBox(
                                      height: 36,
                                      child: TextField(
                                        controller: clickerDurationCtrl,
                                        keyboardType: TextInputType.number,
                                        onChanged: (_) => setDialogState(() {}),
                                        style: const TextStyle(fontSize: 12, fontFamily: 'monospace', color: AppColors.primaryLight),
                                        decoration: const InputDecoration(
                                          contentPadding: EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                                          hintText: '0 = liên tục',
                                          hintStyle: TextStyle(fontSize: 11.5, color: AppColors.textDim),
                                          suffixText: 's',
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 6),
                          Wrap(
                            spacing: 6,
                            runSpacing: 6,
                            children: [
                              for (final preset in const [
                                ('Liên tục (0)', 0),
                                ('1 phút', 60),
                                ('3 phút', 180),
                                ('5 phút', 300),
                                ('15 phút', 900),
                                ('30 phút', 1800),
                              ])
                                InkWell(
                                  onTap: () => setDialogState(() => clickerDurationCtrl.text = '${preset.$2}'),
                                  borderRadius: BorderRadius.circular(4),
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                                    decoration: BoxDecoration(
                                      color: clickerDurationCtrl.text.trim() == '${preset.$2}'
                                          ? AppColors.primary.withValues(alpha: 0.16)
                                          : AppColors.cardBg,
                                      borderRadius: BorderRadius.circular(4),
                                      border: Border.all(
                                        color: clickerDurationCtrl.text.trim() == '${preset.$2}'
                                            ? AppColors.primaryLight
                                            : AppColors.borderDark,
                                      ),
                                    ),
                                    child: Text(
                                      preset.$1,
                                      style: TextStyle(
                                        fontSize: 10.5,
                                        fontWeight: clickerDurationCtrl.text.trim() == '${preset.$2}'
                                            ? FontWeight.bold
                                            : FontWeight.normal,
                                        color: clickerDurationCtrl.text.trim() == '${preset.$2}'
                                            ? AppColors.primaryLight
                                            : AppColors.textBody,
                                      ),
                                    ),
                                  ),
                                ),
                            ],
                          ),
                          const SizedBox(height: 8),
                          InkWell(
                            onTap: () => setDialogState(() => clickerHideMenu = !clickerHideMenu),
                            borderRadius: BorderRadius.circular(4),
                            child: Row(
                              children: [
                                SizedBox(
                                  width: 18,
                                  height: 18,
                                  child: Checkbox(
                                    value: clickerHideMenu,
                                    onChanged: (v) => setDialogState(() => clickerHideMenu = v ?? false),
                                    activeColor: AppColors.primary,
                                    checkColor: const Color(0xFF070B14),
                                    side: const BorderSide(color: AppColors.borderLight),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                const Expanded(
                                  child: Text(
                                    'Ẩn thanh menu nổi Người dẫn đường trong lúc chạy (khuyên bật để tránh chạm nhầm vào nút cấu hình)',
                                    style: TextStyle(fontSize: 11.5, color: AppColors.textBody),
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 6),
                          InkWell(
                            onTap: () => setDialogState(() => showClickerAdvanced = !showClickerAdvanced),
                            borderRadius: BorderRadius.circular(4),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  showClickerAdvanced ? Icons.expand_less_rounded : Icons.expand_more_rounded,
                                  size: 16,
                                  color: AppColors.textMuted,
                                ),
                                const SizedBox(width: 4),
                                const Text(
                                  'Tùy chọn nâng cao (Custom Broadcast Action)',
                                  style: TextStyle(fontSize: 11, color: AppColors.textMuted),
                                ),
                              ],
                            ),
                          ),
                          if (showClickerAdvanced) ...[
                            const SizedBox(height: 6),
                            SizedBox(
                              height: 36,
                              child: TextField(
                                controller: clickerBroadcastCtrl,
                                style: const TextStyle(fontSize: 11.5, fontFamily: 'monospace', color: AppColors.accentCyan),
                                decoration: const InputDecoration(
                                  contentPadding: EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                                  hintText: 'Ví dụ: com.mxh.TRIGGER_FEED_FARM (để trống nếu không dùng)',
                                  hintStyle: TextStyle(fontSize: 11.5, color: AppColors.textDim),
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(height: 14),
                  ],

                  // Khối cấu hình Tự động trả lời comment trong Lịch Kế Hoạch
                  if (taskType == 'auto_reply_comment') ...[
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: AppColors.sidebarBg,
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(color: AppColors.accent.withValues(alpha: 0.45)),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Row(
                            children: [
                              Icon(Icons.quickreply_rounded, size: 15, color: AppColors.accent),
                              SizedBox(width: 6),
                              Expanded(
                                child: Text(
                                  'Cấu hình Tự động trả lời comment (chống trùng bằng SQLite)',
                                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: AppColors.textWhite),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 4),
                          const Text(
                            'Đến giờ hẹn (hoặc lặp định kỳ), hệ thống tự quét và trả lời bình luận mới cho các nhân vật đã chọn, không trả lời lặp lại cùng 1 bình luận.',
                            style: TextStyle(fontSize: 10.5, color: AppColors.textDim),
                          ),
                          const SizedBox(height: 10),
                          const Text('Chế độ tạo câu trả lời:', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: AppColors.textMuted)),
                          const SizedBox(height: 5),
                          Wrap(
                            spacing: 6,
                            runSpacing: 6,
                            children: [
                              for (final m in const [
                                ('ai', 'AI ngữ cảnh (theo tính cách)', Icons.auto_awesome_rounded),
                                ('template', 'Mẫu & Từ khóa (0 token)', Icons.format_list_bulleted_rounded),
                                ('hybrid', 'Kết hợp (Khớp mẫu -> AI)', Icons.merge_type_rounded),
                              ])
                                _buildTypeRadio(
                                  m.$1,
                                  m.$2,
                                  m.$3,
                                  autoReplyMode,
                                  (v) => setDialogState(() => autoReplyMode = v),
                                ),
                            ],
                          ),
                          const SizedBox(height: 10),
                          const Text('Nền tảng ưu tiên:', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: AppColors.textMuted)),
                          const SizedBox(height: 5),
                          Wrap(
                            spacing: 6,
                            runSpacing: 6,
                            children: [
                              for (final p in const [
                                ('auto', 'Tự nhận'),
                                ('facebook', 'Facebook'),
                                ('tiktok', 'TikTok'),
                                ('youtube', 'YouTube'),
                                ('instagram', 'Instagram'),
                              ])
                                InkWell(
                                  onTap: () => setDialogState(() => autoReplyPlatform = p.$1),
                                  borderRadius: BorderRadius.circular(4),
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
                                    decoration: BoxDecoration(
                                      color: autoReplyPlatform == p.$1
                                          ? AppColors.accent.withValues(alpha: 0.16)
                                          : AppColors.cardBg,
                                      borderRadius: BorderRadius.circular(4),
                                      border: Border.all(
                                        color: autoReplyPlatform == p.$1 ? AppColors.accent : AppColors.borderDark,
                                      ),
                                    ),
                                    child: Text(
                                      p.$2,
                                      style: TextStyle(
                                        fontSize: 11,
                                        fontWeight: FontWeight.w600,
                                        color: autoReplyPlatform == p.$1 ? AppColors.accent : AppColors.textBody,
                                      ),
                                    ),
                                  ),
                                ),
                            ],
                          ),
                          if (autoReplyMode == 'ai' || autoReplyMode == 'hybrid') ...[
                            const SizedBox(height: 10),
                            const Text(
                              'Kịch bản / Chỉ dẫn trả lời cho AI (giọng điệu, thông tin sản phẩm, cách xưng hô...):',
                              style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: AppColors.textMuted),
                            ),
                            const SizedBox(height: 5),
                            TextField(
                              controller: autoReplyPromptCtrl,
                              minLines: 2,
                              maxLines: 3,
                              style: const TextStyle(fontSize: 12, color: AppColors.textWhite),
                              decoration: const InputDecoration(
                                contentPadding: EdgeInsets.all(9),
                                hintText: 'VD: Trả lời tự nhiên, thân thiện, xưng em/anh, khách hỏi giá thì mời nhắn tin trực tiếp...',
                                hintStyle: TextStyle(fontSize: 11, color: AppColors.textDim),
                              ),
                            ),
                          ],
                          if (autoReplyMode == 'template' || autoReplyMode == 'hybrid') ...[
                            const SizedBox(height: 10),
                            const Text(
                              'Mẫu câu & Luật từ khóa (mỗi dòng 1 mẫu; cú pháp `từ khóa 1, từ khóa 2 => Câu trả lời`, hỗ trợ `{name}`):',
                              style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: AppColors.textMuted),
                            ),
                            const SizedBox(height: 5),
                            TextField(
                              controller: autoReplyTemplatesCtrl,
                              minLines: 3,
                              maxLines: 4,
                              style: const TextStyle(fontSize: 11.5, color: AppColors.textBody),
                              decoration: const InputDecoration(
                                contentPadding: EdgeInsets.all(9),
                                hintText:
                                    'giá, bao nhiêu, ib => Dạ {name} check inbox giúp em báo giá chi tiết ạ!\nCảm ơn {name} đã quan tâm bài viết!',
                                hintStyle: TextStyle(fontSize: 10.5, color: AppColors.textDim),
                              ),
                            ),
                          ],
                          const SizedBox(height: 10),
                          Row(
                            children: [
                              Expanded(
                                flex: 3,
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    const Text('Từ khóa bỏ qua (cách nhau dấu phẩy):', style: TextStyle(fontSize: 10.5, color: AppColors.textMuted)),
                                    const SizedBox(height: 4),
                                    SizedBox(
                                      height: 34,
                                      child: TextField(
                                        controller: autoReplySkipKwCtrl,
                                        style: const TextStyle(fontSize: 11.5, color: AppColors.textWhite),
                                        decoration: const InputDecoration(
                                          contentPadding: EdgeInsets.symmetric(horizontal: 9, vertical: 6),
                                          hintText: 'spam, vay vốn, tuyển cộng tác viên',
                                          hintStyle: TextStyle(fontSize: 10.5, color: AppColors.textDim),
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                flex: 1,
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    const Text('Tối đa / lượt:', style: TextStyle(fontSize: 10.5, color: AppColors.textMuted)),
                                    const SizedBox(height: 4),
                                    SizedBox(
                                      height: 34,
                                      child: TextField(
                                        controller: autoReplyMaxCtrl,
                                        keyboardType: TextInputType.number,
                                        style: const TextStyle(fontSize: 12, fontFamily: 'monospace', color: AppColors.accent),
                                        decoration: const InputDecoration(
                                          contentPadding: EdgeInsets.symmetric(horizontal: 9, vertical: 6),
                                          hintText: '5',
                                          suffixText: 'c',
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 14),
                  ],

                  // Đường link mục tiêu (Kênh YouTube / Facebook / TikTok, 1 hoặc nhiều dòng)
                  Text(
                    taskType == 'auto_reply_comment'
                        ? 'Link bài viết / Page / Video cần quét bình luận (mỗi dòng 1 link — để trống sẽ quét trang đang mở):'
                        : taskType == 'smart_clicker'
                            ? 'Đường dẫn mở app / kênh trước khi chạy kịch bản (tùy chọn):'
                            : (taskType == 'channel_engage' && targetType == 'channel')
                                ? 'Link kênh YouTube / tài khoản Facebook / TikTok (có thể nhập nhiều dòng hoặc @handle):'
                                : (taskType == 'channel_engage' && targetType == 'feed')
                                    ? 'Chọn nền tảng hoặc URL bảng tin cần lướt:'
                                    : 'Đường dẫn bài viết / video / livestream:',
                    style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: AppColors.textWhite),
                  ),
                  if (taskType == 'channel_engage' && targetType == 'feed') ...[
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        for (final plat in const [
                          ('YouTube', 'https://www.youtube.com'),
                          ('Facebook', 'https://www.facebook.com'),
                          ('TikTok', 'https://www.tiktok.com'),
                          ('Instagram', 'https://www.instagram.com'),
                        ])
                          InkWell(
                            onTap: () => setDialogState(() => urlCtrl.text = plat.$2),
                            borderRadius: BorderRadius.circular(4),
                            child: Container(
                              padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
                              decoration: BoxDecoration(
                                color: urlCtrl.text.trim() == plat.$2
                                    ? AppColors.primary.withValues(alpha: 0.16)
                                    : AppColors.cardBg,
                                borderRadius: BorderRadius.circular(4),
                                border: Border.all(
                                  color: urlCtrl.text.trim() == plat.$2 ? AppColors.primaryLight : AppColors.borderDark,
                                ),
                              ),
                              child: Text(
                                plat.$1,
                                style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w600,
                                  color: urlCtrl.text.trim() == plat.$2 ? AppColors.primaryLight : AppColors.textBody,
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ],
                  const SizedBox(height: 6),
                  TextField(
                    controller: urlCtrl,
                    minLines: (taskType == 'auto_reply_comment' || (taskType == 'channel_engage' && targetType == 'channel')) ? 2 : 1,
                    maxLines: (taskType == 'auto_reply_comment' || (taskType == 'channel_engage' && targetType == 'channel')) ? 4 : 1,
                    style: const TextStyle(fontSize: 12.5, fontFamily: 'monospace', color: AppColors.textWhite),
                    decoration: InputDecoration(
                      contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
                      hintText: taskType == 'auto_reply_comment'
                          ? 'https://www.facebook.com/tenpage/posts/...\nhttps://www.tiktok.com/@kenh/video/...'
                          : (taskType == 'channel_engage' && targetType == 'channel')
                              ? 'https://www.youtube.com/@TenKenh\nhttps://www.facebook.com/tenpage\nhttps://www.tiktok.com/@tenuser'
                              : 'https://www.tiktok.com/@user/video/... hoặc Facebook/YouTube',
                      hintStyle: const TextStyle(fontSize: 11.5, color: AppColors.textDim),
                      prefixIcon: const Icon(Icons.link_rounded, size: 17, color: AppColors.textMuted),
                    ),
                  ),
                  const SizedBox(height: 14),

                  // Nội dung comment / bài viết khi bật bình luận, livestream hoặc đăng bài
                  if (taskType == 'post' ||
                      taskType == 'livestream' ||
                      (taskType == 'channel_engage' && selectedActions.contains('comment'))) ...[
                    Text(
                      taskType == 'post'
                          ? 'Nội dung bài viết / caption (tùy chọn):'
                          : taskType == 'livestream'
                              ? 'Bình luận tương tác trong livestream (tùy chọn):'
                              : 'Cách viết bình luận:',
                      style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: AppColors.textWhite),
                    ),
                    if (taskType == 'channel_engage' && selectedActions.contains('comment')) ...[
                      const SizedBox(height: 6),
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: [
                          _buildTypeRadio(
                            'ai_contextual',
                            'AI tự đọc bài viết câu tự nhiên theo nhân vật',
                            Icons.auto_awesome_rounded,
                            commentStyle,
                            (v) => setDialogState(() => commentStyle = v),
                          ),
                          _buildTypeRadio(
                            'fixed',
                            'Dùng câu mẫu (mỗi dòng 1 mẫu)',
                            Icons.format_list_bulleted_rounded,
                            commentStyle,
                            (v) => setDialogState(() => commentStyle = v),
                          ),
                        ],
                      ),
                    ],
                    const SizedBox(height: 6),
                    TextField(
                      controller: commentCtrl,
                      minLines: 2,
                      maxLines: 3,
                      style: const TextStyle(fontSize: 12.5, color: AppColors.textWhite),
                      decoration: InputDecoration(
                        contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
                        hintText: taskType == 'post'
                            ? 'Nhập nội dung bài viết hoặc mô tả video...'
                            : (commentStyle == 'fixed'
                                ? 'Nhập mỗi dòng 1 câu bình luận mẫu để các nhân vật xoay vòng...'
                                : 'Tùy chọn: gợi ý phong cách bình luận (vd: khen tự nhiên, hỏi thêm chi tiết, ngắn gọn thân thiện)...'),
                        hintStyle: const TextStyle(fontSize: 11.5, color: AppColors.textDim),
                      ),
                    ),
                    const SizedBox(height: 14),
                  ],

                  // Thời gian thực thi
                  Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text('Ngày thực hiện:', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: AppColors.textWhite)),
                            const SizedBox(height: 6),
                            InkWell(
                              onTap: () async {
                                final picked = await showDatePicker(
                                  context: dialogCtx,
                                  initialDate: chosenDate,
                                  firstDate: DateTime.now().subtract(const Duration(days: 30)),
                                  lastDate: DateTime.now().add(const Duration(days: 365)),
                                );
                                if (picked != null) {
                                  setDialogState(() => chosenDate = picked);
                                }
                              },
                              child: Container(
                                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                                decoration: BoxDecoration(
                                  color: AppColors.inputBg,
                                  borderRadius: BorderRadius.circular(4),
                                  border: Border.all(color: AppColors.borderDark),
                                ),
                                child: Row(
                                  children: [
                                    const Icon(Icons.calendar_month_rounded, size: 16, color: AppColors.primaryLight),
                                    const SizedBox(width: 8),
                                    Text(DateFormat('dd/MM/yyyy').format(chosenDate), style: const TextStyle(fontSize: 13)),
                                  ],
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text('Khung giờ bắt đầu:', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: AppColors.textWhite)),
                            const SizedBox(height: 6),
                            InkWell(
                              onTap: () async {
                                final picked = await showTimePicker(
                                  context: dialogCtx,
                                  initialTime: selectedTime,
                                );
                                if (picked != null) {
                                  setDialogState(() => selectedTime = picked);
                                }
                              },
                              child: Container(
                                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                                decoration: BoxDecoration(
                                  color: AppColors.inputBg,
                                  borderRadius: BorderRadius.circular(4),
                                  border: Border.all(color: AppColors.borderDark),
                                ),
                                child: Row(
                                  children: [
                                    const Icon(Icons.schedule_rounded, size: 16, color: AppColors.primaryLight),
                                    const SizedBox(width: 8),
                                    Text(
                                      '${selectedTime.hour.toString().padLeft(2, '0')}:${selectedTime.minute.toString().padLeft(2, '0')}',
                                      style: const TextStyle(fontSize: 13),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),

                  // Tần suất lặp lại lịch trình
                  const Text('Tần suất lặp lại tự động:', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: AppColors.textWhite)),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final rec in const [
                        ('once', 'Chạy 1 lần', Icons.looks_one_outlined),
                        ('every_5m', 'Mỗi 5 phút', Icons.timer_rounded),
                        ('every_15m', 'Mỗi 15 phút', Icons.timer_outlined),
                        ('every_30m', 'Mỗi 30 phút', Icons.av_timer_rounded),
                        ('every_1h', 'Mỗi 1 giờ', Icons.hourglass_bottom_rounded),
                        ('every_6h', 'Mỗi 6 giờ', Icons.update_rounded),
                        ('every_12h', 'Mỗi 12 giờ', Icons.schedule_rounded),
                        ('daily', 'Hàng ngày', Icons.repeat_rounded),
                        ('weekly', 'Hàng tuần', Icons.date_range_rounded),
                      ])
                        _buildTypeRadio(
                          rec.$1,
                          rec.$2,
                          rec.$3,
                          recurrenceRule,
                          (v) => setDialogState(() => recurrenceRule = v),
                        ),
                    ],
                  ),
                  const SizedBox(height: 14),

                  // Chọn nhân vật thực hiện kèm phân trang dạng số và multi-select theo trang
                  Builder(
                    builder: (context) {
                      final totalPersonas = allPersonas.length;
                      final totalPages = (totalPersonas / personaPageSize).ceil();
                      final safePage = totalPages == 0 ? 1 : personaCurrentPage.clamp(1, totalPages);
                      final startIndex = (safePage - 1) * personaPageSize;
                      final pagePersonas = allPersonas.skip(startIndex).take(personaPageSize).toList();
                      final allInPageSelected = pagePersonas.isNotEmpty && pagePersonas.every((p) => selectedIps.contains(p.effectiveEntryKey));

                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          // Hàng tiêu đề & Công cụ chọn
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Text(
                                'Phân bổ nhân vật thực hiện (${selectedIps.length}/$totalPersonas):',
                                style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.bold, color: AppColors.textWhite),
                              ),
                              Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  if (pagePersonas.isNotEmpty) ...[
                                    InkWell(
                                      borderRadius: BorderRadius.circular(4),
                                      onTap: () {
                                        setDialogState(() {
                                          if (allInPageSelected) {
                                            for (final p in pagePersonas) {
                                              selectedIps.remove(p.effectiveEntryKey);
                                            }
                                          } else {
                                            for (final p in pagePersonas) {
                                              selectedIps.add(p.effectiveEntryKey);
                                            }
                                          }
                                        });
                                      },
                                      child: Container(
                                        height: 28,
                                        padding: const EdgeInsets.symmetric(horizontal: 10),
                                        alignment: Alignment.center,
                                        decoration: BoxDecoration(
                                          color: allInPageSelected ? AppColors.primary.withValues(alpha: 0.15) : AppColors.cardBg,
                                          borderRadius: BorderRadius.circular(4),
                                          border: Border.all(
                                            color: allInPageSelected ? AppColors.primaryLight : AppColors.borderDark,
                                            width: 1,
                                          ),
                                        ),
                                        child: Row(
                                          mainAxisSize: MainAxisSize.min,
                                          crossAxisAlignment: CrossAxisAlignment.center,
                                          children: [
                                            Icon(
                                              allInPageSelected ? Icons.check_box_outlined : Icons.library_add_check_outlined,
                                              size: 14,
                                              color: allInPageSelected ? AppColors.primaryLight : AppColors.textBody,
                                            ),
                                            const SizedBox(width: 4),
                                            Text(
                                              allInPageSelected ? 'Bỏ chọn trang này' : 'Chọn trang này',
                                              style: TextStyle(
                                                fontSize: 12,
                                                height: 1.2,
                                                fontWeight: FontWeight.bold,
                                                color: allInPageSelected ? AppColors.primaryLight : AppColors.textBody,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                  ],
                                  InkWell(
                                    onTap: () {
                                      setDialogState(() {
                                        if (selectedIps.length == totalPersonas) {
                                          selectedIps.clear();
                                        } else {
                                          selectedIps.addAll(allPersonas.map((p) => p.effectiveEntryKey));
                                        }
                                      });
                                    },
                                    borderRadius: BorderRadius.circular(4),
                                    child: Container(
                                      height: 28,
                                      padding: const EdgeInsets.symmetric(horizontal: 10),
                                      alignment: Alignment.center,
                                      decoration: BoxDecoration(
                                        color: AppColors.primary.withValues(alpha: 0.2),
                                        borderRadius: BorderRadius.circular(4),
                                        border: Border.all(color: AppColors.primaryLight.withValues(alpha: 0.6), width: 1),
                                      ),
                                      child: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        crossAxisAlignment: CrossAxisAlignment.center,
                                        children: [
                                          Icon(
                                            selectedIps.length == totalPersonas ? Icons.clear_all_rounded : Icons.done_all_rounded,
                                            size: 14,
                                            color: AppColors.primaryLight,
                                          ),
                                          const SizedBox(width: 4),
                                          Text(
                                            selectedIps.length == totalPersonas ? 'Bỏ chọn hết' : 'Chọn tất cả',
                                            style: const TextStyle(
                                              fontSize: 12,
                                              height: 1.2,
                                              fontWeight: FontWeight.bold,
                                              color: AppColors.primaryLight,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ],
                          ),
                          const SizedBox(height: 8),

                          // Ô tìm kiếm nhân vật theo tên hoặc IP
                          SizedBox(
                            height: 36,
                            child: TextField(
                              controller: searchPersonaCtrl,
                              textAlignVertical: TextAlignVertical.center,
                              style: const TextStyle(fontSize: 12.5, color: AppColors.textWhite),
                              decoration: InputDecoration(
                                hintText: 'Tìm kiếm nhân vật theo tên hoặc IP...',
                                hintStyle: const TextStyle(fontSize: 12, color: AppColors.textDim),
                                prefixIcon: const Icon(Icons.search_rounded, size: 16, color: AppColors.primaryLight),
                                prefixIconConstraints: const BoxConstraints(minWidth: 36, maxHeight: 36),
                                suffixIcon: searchPersonaQuery.isNotEmpty
                                    ? IconButton(
                                        icon: const Icon(Icons.clear_rounded, size: 14, color: AppColors.textDim),
                                        padding: EdgeInsets.zero,
                                        constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
                                        onPressed: () {
                                          searchPersonaCtrl.clear();
                                          setDialogState(() {
                                            searchPersonaQuery = '';
                                            personaCurrentPage = 1;
                                          });
                                        },
                                      )
                                    : null,
                                suffixIconConstraints: const BoxConstraints(minWidth: 34, maxHeight: 36),
                                contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 0),
                              ),
                              onChanged: (val) {
                                setDialogState(() {
                                  searchPersonaQuery = val;
                                  personaCurrentPage = 1;
                                });
                              },
                            ),
                          ),
                          const SizedBox(height: 8),

                          // Bảng danh sách row nhân vật rộng rãi & avatar to
                          Container(
                            decoration: BoxDecoration(
                              color: AppColors.inputBg,
                              borderRadius: BorderRadius.circular(6),
                              border: Border.all(color: AppColors.borderDark),
                            ),
                            child: allPersonas.isEmpty
                                ? Center(
                                    child: Padding(
                                      padding: const EdgeInsets.symmetric(vertical: 24, horizontal: 16),
                                      child: Column(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Icon(Icons.search_off_rounded, size: 28, color: AppColors.textDim.withValues(alpha: 0.6)),
                                          const SizedBox(height: 6),
                                          Text(
                                            searchPersonaQuery.isNotEmpty
                                                ? 'Không tìm thấy nhân vật nào khớp với "$searchPersonaQuery"'
                                                : 'Chưa có nhân vật nào trong hệ thống',
                                            style: const TextStyle(color: AppColors.textDim, fontSize: 12),
                                          ),
                                        ],
                                      ),
                                    ),
                                  )
                                : ListView.separated(
                                    shrinkWrap: true,
                                    physics: const NeverScrollableScrollPhysics(),
                                    itemCount: pagePersonas.length,
                                    separatorBuilder: (context, index) => const Divider(height: 1, color: AppColors.borderDark),
                                    itemBuilder: (context, idx) {
                                      final p = pagePersonas[idx];
                                      final isSelected = selectedIps.contains(p.effectiveEntryKey);
                                      final hasAvatar = p.avatarUrl != null && p.avatarUrl!.isNotEmpty;

                                      return InkWell(
                                        onTap: () {
                                          setDialogState(() {
                                            if (isSelected) {
                                              selectedIps.remove(p.effectiveEntryKey);
                                            } else {
                                              selectedIps.add(p.effectiveEntryKey);
                                            }
                                          });
                                        },
                                        hoverColor: AppColors.primary.withValues(alpha: 0.06),
                                        child: Padding(
                                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                                          child: Row(
                                            children: [
                                              Icon(
                                                isSelected ? Icons.check_box_rounded : Icons.check_box_outline_blank_rounded,
                                                size: 19,
                                                color: isSelected ? AppColors.primaryLight : AppColors.textDim,
                                              ),
                                              const SizedBox(width: 12),

                                              // Avatar to rõ nét (38x38)
                                              Container(
                                                width: 38,
                                                height: 38,
                                                decoration: BoxDecoration(
                                                  color: AppColors.cardBg,
                                                  borderRadius: BorderRadius.circular(8),
                                                  border: Border.all(
                                                    color: isSelected
                                                        ? AppColors.primaryLight
                                                        : (p.gender.toLowerCase() == 'nữ'
                                                            ? Colors.pinkAccent.withValues(alpha: 0.5)
                                                            : AppColors.accentCyan.withValues(alpha: 0.5)),
                                                    width: isSelected ? 1.5 : 1.0,
                                                  ),
                                                ),
                                                child: ClipRRect(
                                                  borderRadius: BorderRadius.circular(7),
                                                  child: hasAvatar
                                                      ? (p.avatarUrl!.startsWith('http')
                                                          ? Image.network(
                                                              p.avatarUrl!,
                                                              fit: BoxFit.cover,
                                                              errorBuilder: (ctx, err, stack) => _buildFallbackAvatar(p),
                                                            )
                                                          : Image.file(
                                                              File(p.avatarUrl!),
                                                              fit: BoxFit.cover,
                                                              errorBuilder: (ctx, err, stack) => _buildFallbackAvatar(p),
                                                            ))
                                                      : _buildFallbackAvatar(p),
                                                ),
                                              ),
                                              const SizedBox(width: 12),

                                              // Thông tin tên, giới tính, tuổi và IP
                                              Expanded(
                                                child: Column(
                                                  crossAxisAlignment: CrossAxisAlignment.start,
                                                  mainAxisSize: MainAxisSize.min,
                                                  children: [
                                                    Row(
                                                      children: [
                                                        Flexible(
                                                          child: Text(
                                                            p.name,
                                                            maxLines: 1,
                                                            overflow: TextOverflow.ellipsis,
                                                            style: TextStyle(
                                                              fontSize: 13,
                                                              fontWeight: isSelected ? FontWeight.bold : FontWeight.w600,
                                                              color: isSelected ? AppColors.textWhite : AppColors.textBody,
                                                            ),
                                                          ),
                                                        ),
                                                        const SizedBox(width: 8),
                                                        Container(
                                                          padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1.5),
                                                          decoration: BoxDecoration(
                                                            color: p.gender.toLowerCase() == 'nữ'
                                                                ? Colors.pinkAccent.withValues(alpha: 0.15)
                                                                : AppColors.accentCyan.withValues(alpha: 0.15),
                                                            borderRadius: BorderRadius.circular(3),
                                                          ),
                                                          child: Text(
                                                            '${p.gender} • ${p.age}t',
                                                            style: TextStyle(
                                                              fontSize: 10,
                                                              fontWeight: FontWeight.w600,
                                                              color: p.gender.toLowerCase() == 'nữ'
                                                                  ? Colors.pinkAccent
                                                                  : AppColors.accentCyan,
                                                            ),
                                                          ),
                                                        ),
                                                      ],
                                                    ),
                                                    const SizedBox(height: 3),
                                                    Row(
                                                      children: [
                                                        const Icon(Icons.public_rounded, size: 12, color: AppColors.textDim),
                                                        const SizedBox(width: 4),
                                                        Text(
                                                          p.ip,
                                                          style: const TextStyle(
                                                            fontSize: 11,
                                                            fontFamily: 'monospace',
                                                            color: AppColors.textDim,
                                                          ),
                                                        ),
                                                        if (p.bio.isNotEmpty) ...[
                                                          const SizedBox(width: 8),
                                                          Expanded(
                                                            child: Text(
                                                              p.bio,
                                                              maxLines: 1,
                                                              overflow: TextOverflow.ellipsis,
                                                              style: const TextStyle(
                                                                fontSize: 10.5,
                                                                color: AppColors.textMuted,
                                                                fontStyle: FontStyle.italic,
                                                              ),
                                                            ),
                                                          ),
                                                        ],
                                                      ],
                                                    ),
                                                  ],
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                      );
                                    },
                                  ),
                          ),

                          // Phân trang
                          if (totalPages > 1) ...[
                            const SizedBox(height: 10),
                            Row(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                InkWell(
                                  onTap: safePage > 1
                                      ? () => setDialogState(() => personaCurrentPage = safePage - 1)
                                      : null,
                                  borderRadius: BorderRadius.circular(4),
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
                                    decoration: BoxDecoration(
                                      color: safePage > 1 ? AppColors.cardBg : Colors.transparent,
                                      borderRadius: BorderRadius.circular(4),
                                      border: Border.all(
                                        color: safePage > 1 ? AppColors.borderDark : AppColors.borderDark.withValues(alpha: 0.3),
                                      ),
                                    ),
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Icon(
                                          Icons.chevron_left_rounded,
                                          size: 15,
                                          color: safePage > 1 ? AppColors.textBody : AppColors.textDim,
                                        ),
                                        const SizedBox(width: 2),
                                        Text('Trước', style: TextStyle(fontSize: 11, color: safePage > 1 ? AppColors.textBody : AppColors.textDim)),
                                      ],
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Wrap(
                                  spacing: 4,
                                  children: List.generate(totalPages, (index) {
                                    final pNum = index + 1;
                                    final isCur = pNum == safePage;
                                    return InkWell(
                                      onTap: () => setDialogState(() => personaCurrentPage = pNum),
                                      borderRadius: BorderRadius.circular(4),
                                      child: Container(
                                        width: 28,
                                        height: 28,
                                        alignment: Alignment.center,
                                        decoration: BoxDecoration(
                                          color: isCur ? AppColors.primaryLight : AppColors.cardBg,
                                          borderRadius: BorderRadius.circular(4),
                                          border: Border.all(
                                            color: isCur ? AppColors.primaryLight : AppColors.borderDark,
                                          ),
                                        ),
                                        child: Text(
                                          '$pNum',
                                          style: TextStyle(
                                            fontSize: 11.5,
                                            fontWeight: isCur ? FontWeight.bold : FontWeight.w500,
                                            color: isCur ? const Color(0xFF070B14) : AppColors.textBody,
                                          ),
                                        ),
                                      ),
                                    );
                                  }),
                                ),
                                const SizedBox(width: 8),
                                InkWell(
                                  onTap: safePage < totalPages
                                      ? () => setDialogState(() => personaCurrentPage = safePage + 1)
                                      : null,
                                  borderRadius: BorderRadius.circular(4),
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
                                    decoration: BoxDecoration(
                                      color: safePage < totalPages ? AppColors.cardBg : Colors.transparent,
                                      borderRadius: BorderRadius.circular(4),
                                      border: Border.all(
                                        color: safePage < totalPages ? AppColors.borderDark : AppColors.borderDark.withValues(alpha: 0.3),
                                      ),
                                    ),
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Text('Sau', style: TextStyle(fontSize: 11, color: safePage < totalPages ? AppColors.textBody : AppColors.textDim)),
                                        const SizedBox(width: 2),
                                        Icon(
                                          Icons.chevron_right_rounded,
                                          size: 15,
                                          color: safePage < totalPages ? AppColors.textBody : AppColors.textDim,
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ],
                      );
                    },
                  ),
                  if (isEdit && editingTask.status != 'pending') ...[
                    const SizedBox(height: 12),
                    InkWell(
                      onTap: () => setDialogState(() => resetProgressOnSave = !resetProgressOnSave),
                      borderRadius: BorderRadius.circular(6),
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                        decoration: BoxDecoration(
                          color: AppColors.inputBg,
                          borderRadius: BorderRadius.circular(6),
                          border: Border.all(
                            color: resetProgressOnSave ? AppColors.primaryLight : AppColors.borderDark,
                          ),
                        ),
                        child: Row(
                          children: [
                            Icon(
                              resetProgressOnSave ? Icons.check_box_rounded : Icons.check_box_outline_blank_rounded,
                              size: 18,
                              color: resetProgressOnSave ? AppColors.primaryLight : AppColors.textDim,
                            ),
                            const SizedBox(width: 8),
                            const Expanded(
                              child: Text(
                                'Đặt lại trạng thái về "Đang chờ" và xóa tiến độ cũ để tự chạy lại toàn bộ theo giờ mới',
                                style: TextStyle(fontSize: 11.5, color: AppColors.textBody),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogCtx),
                child: const Text('Hủy', style: TextStyle(color: AppColors.textMuted)),
              ),
              ElevatedButton.icon(
                onPressed: () async {
                  final rawTitle = titleCtrl.text.trim();
                  final url = urlCtrl.text.trim();
                  final scenarioName = clickerScenarioCtrl.text.trim();
                  final broadcastAction = clickerBroadcastCtrl.text.trim();
                  final parsedDuration = int.tryParse(clickerDurationCtrl.text.trim()) ?? 120;

                  final effectiveScenarioNameToSave = (taskType == 'smart_clicker' && scenarioName.isEmpty)
                      ? SmartScenarioBuilderService.buildScenarioNameForActions(
                          SocialPlatformSpec.resolve(platformOrHint: smartClickerPlatformId),
                          effectiveNativeClickerActions(),
                        )
                      : scenarioName;

                  if (taskType == 'smart_clicker') {
                    if (smartClickerActions.contains('comment') &&
                        commentStyle == 'fixed' &&
                        commentCtrl.text.trim().isEmpty) {
                      commentCtrl.text = SmartScenarioBuilderService.defaultSampleCommentsForPlatform(
                        smartClickerPlatformId,
                      ).join('\n');
                    }
                  } else if (taskType == 'auto_reply_comment') {
                    if (autoReplyMode == 'template' && autoReplyTemplatesCtrl.text.trim().isEmpty) {
                      AppToast.warning(
                        dialogCtx,
                        'Chế độ Mẫu & Từ khóa cần nhập ít nhất 1 dòng mẫu câu trả lời.',
                      );
                      return;
                    }
                  } else if (url.isEmpty) {
                    AppToast.warning(
                      dialogCtx,
                      (taskType == 'channel_engage' && targetType == 'channel')
                          ? 'Vui lòng nhập ít nhất 1 link kênh / tài khoản YouTube, Facebook hoặc TikTok'
                          : 'Vui lòng nhập đường dẫn mục tiêu',
                    );
                    return;
                  }
                  if (selectedIps.isEmpty) {
                    AppToast.warning(dialogCtx, 'Vui lòng chọn ít nhất 1 nhân vật');
                    return;
                  }

                  final parsedAutoReplyMax = (int.tryParse(autoReplyMaxCtrl.text.trim()) ?? 5).clamp(1, 50);
                  final title = rawTitle.isNotEmpty
                      ? rawTitle
                      : _buildAutoTaskTitle(
                          taskType: taskType,
                          targetType: targetType,
                          url: url,
                          actions: taskType == 'smart_clicker'
                              ? smartClickerActions.toList()
                              : selectedActions.toList(),
                          maxItems: taskType == 'auto_reply_comment' ? parsedAutoReplyMax : maxItems,
                          scenarioName: effectiveScenarioNameToSave,
                          autoReplyMode: autoReplyMode,
                          autoReplyPlatform: autoReplyPlatform,
                        );

                  final effectiveTaskActions = taskType == 'channel_engage'
                      ? selectedActions.toList()
                      : (taskType == 'smart_clicker'
                          ? smartClickerActions.toList()
                          : (taskType == 'auto_reply_comment' ? const <String>['auto_reply_comment'] : <String>[]));
                  final effectiveTargetType = taskType == 'channel_engage' ? targetType : 'post';
                  final effectiveMaxItems = taskType == 'auto_reply_comment'
                      ? parsedAutoReplyMax
                      : ((taskType == 'channel_engage' && targetType != 'post') ? maxItems : 1);
                  final effectiveCommentStyle = taskType == 'auto_reply_comment' ? autoReplyMode : commentStyle;
                  final effectiveCommentContent = taskType == 'auto_reply_comment'
                      ? ScheduleTaskModel.encodeAutoReplyConfig(
                          platform: autoReplyPlatform,
                          prompt: autoReplyPromptCtrl.text,
                          templates: autoReplyTemplatesCtrl.text,
                          skipKeywords: autoReplySkipKwCtrl.text,
                        )
                      : commentCtrl.text.trim();

                  final scheduledDateTime = DateTime(
                    chosenDate.year,
                    chosenDate.month,
                    chosenDate.day,
                    selectedTime.hour,
                    selectedTime.minute,
                  );

                  final ok = isEdit
                      ? await scheduleProvider.updateTask(
                          existing: editingTask,
                          title: title,
                          taskType: taskType,
                          executionMode: taskType == 'smart_clicker' ? 'device' : executionMode,
                          targetUrl: url,
                          targetType: effectiveTargetType,
                          actions: effectiveTaskActions,
                          maxItems: effectiveMaxItems,
                          selectionStrategy: selectionStrategy,
                          recurrenceRule: recurrenceRule,
                          commentStyle: effectiveCommentStyle,
                          commentContent: effectiveCommentContent,
                          clickerScenarioName: effectiveScenarioNameToSave,
                          clickerScenarioType: clickerScenarioType,
                          clickerBackupPath: editingTask.clickerBackupPath,
                          clickerDurationSeconds: parsedDuration < 0 ? 0 : parsedDuration,
                          clickerBroadcastAction: broadcastAction,
                          clickerHideMenu: clickerHideMenu,
                          personaIps: selectedIps.toList(),
                          scheduledTime: scheduledDateTime,
                          resetToPending: resetProgressOnSave,
                        )
                      : await scheduleProvider.createTask(
                          title: title,
                          taskType: taskType,
                          executionMode: taskType == 'smart_clicker' ? 'device' : executionMode,
                          targetUrl: url,
                          targetType: effectiveTargetType,
                          actions: effectiveTaskActions,
                          maxItems: effectiveMaxItems,
                          selectionStrategy: selectionStrategy,
                          recurrenceRule: recurrenceRule,
                          commentStyle: effectiveCommentStyle,
                          commentContent: effectiveCommentContent,
                          clickerScenarioName: effectiveScenarioNameToSave,
                          clickerScenarioType: clickerScenarioType,
                          clickerDurationSeconds: parsedDuration < 0 ? 0 : parsedDuration,
                          clickerBroadcastAction: broadcastAction,
                          clickerHideMenu: clickerHideMenu,
                          personaIps: selectedIps.toList(),
                          scheduledTime: scheduledDateTime,
                        );

                  if (dialogCtx.mounted) {
                    Navigator.pop(dialogCtx);
                    if (ok) {
                      setState(() {
                        _currentMonth = DateTime(chosenDate.year, chosenDate.month, 1);
                      });
                      scheduleProvider.setSelectedDate(DateTime(chosenDate.year, chosenDate.month, chosenDate.day));
                      AppToast.success(
                        context,
                        isEdit
                            ? 'Đã cập nhật kế hoạch "$title" thành công'
                            : 'Đã lên lịch thành công cho ${selectedIps.length} nhân vật',
                      );
                    } else {
                      AppToast.error(context, isEdit ? 'Không thể cập nhật kế hoạch' : 'Không thể lưu lịch trình');
                    }
                  }
                },
                icon: const Icon(Icons.check_rounded, size: 16),
                label: Text(isEdit ? 'Lưu Thay Đổi' : 'Lưu Kế Hoạch', style: const TextStyle(fontWeight: FontWeight.bold)),
              ),
            ],
          );
        },
      ),
    );
  }

  static String _actionDisplayLabel(String action) => switch (action) {
        'watch' => 'Xem',
        'scroll' => 'Lướt tự nhiên',
        'watch_video' => 'Dừng xem video',
        'view_photo' => 'Xem hình',
        'like' => 'Like/Tim',
        'comment' => 'Bình luận',
        'subscribe' => 'Theo dõi',
        'dismiss_popup' => 'Đóng popup',
        'share' => 'Chia sẻ',
        'post' => 'Đăng bài',
        'smart_clicker' => 'Người dẫn đường',
        'auto_reply_comment' => 'Trả lời comment',
        _ => action,
      };

  static String _buildAutoTaskTitle({
    required String taskType,
    required String targetType,
    required String url,
    required List<String> actions,
    required int maxItems,
    required String scenarioName,
    String autoReplyMode = 'ai',
    String autoReplyPlatform = 'auto',
  }) {
    if (taskType == 'smart_clicker') {
      return scenarioName.isNotEmpty ? 'Người dẫn đường — $scenarioName' : 'Người dẫn đường tự chạy';
    }
    if (taskType == 'auto_reply_comment') {
      final modeTag = switch (autoReplyMode) {
        'template' => 'Mẫu & Từ khóa',
        'hybrid' => 'Kết hợp',
        _ => 'AI',
      };
      final platTag = switch (autoReplyPlatform) {
        'facebook' => ' Facebook',
        'tiktok' => ' TikTok',
        'youtube' => ' YouTube',
        'instagram' => ' Instagram',
        _ => '',
      };
      return 'Tự động trả lời comment$platTag ($modeTag • tối đa $maxItems)';
    }
    final lower = url.toLowerCase();
    final plat = lower.contains('youtube') || lower.contains('youtu.be')
        ? 'YouTube'
        : lower.contains('tiktok')
            ? 'TikTok'
            : lower.contains('facebook') || lower.contains('fb.')
                ? 'Facebook'
                : lower.contains('instagram')
                    ? 'Instagram'
                    : 'MXH';
    if (taskType == 'livestream') return 'Xem Livestream $plat';
    if (taskType == 'post') return 'Đăng bài $plat';
    final actStr = actions.map(_actionDisplayLabel).join(' + ');
    final scope = targetType == 'channel'
        ? 'kênh $plat'
        : (targetType == 'feed' ? 'bảng tin $plat' : 'bài $plat');
    final countPart = targetType == 'post' ? '' : ' • $maxItems bài';
    return 'Tương tác $scope ($actStr$countPart)';
  }

  Widget _buildQuickPresetChip({
    required String label,
    required IconData icon,
    required VoidCallback onTap,
    Widget? customIcon,
  }) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(4),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
        decoration: BoxDecoration(
          color: AppColors.cardBg,
          borderRadius: BorderRadius.circular(4),
          border: Border.all(color: AppColors.borderLight),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            customIcon ?? Icon(icon, size: 13, color: AppColors.primaryLight),
            const SizedBox(width: 5),
            Text(
              label,
              style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: AppColors.textWhite),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildMultiActionToggleChip({
    required String label,
    required IconData icon,
    required bool selected,
    required VoidCallback onTap,
  }) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(4),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
        decoration: BoxDecoration(
          color: selected ? AppColors.primary.withValues(alpha: 0.16) : AppColors.cardBg,
          borderRadius: BorderRadius.circular(4),
          border: Border.all(
            color: selected ? AppColors.primaryLight : AppColors.borderDark,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              selected ? Icons.check_box_rounded : Icons.check_box_outline_blank_rounded,
              size: 14,
              color: selected ? AppColors.primaryLight : AppColors.textDim,
            ),
            const SizedBox(width: 5),
            Icon(icon, size: 13, color: selected ? AppColors.primaryLight : AppColors.textMuted),
            const SizedBox(width: 4),
            Text(
              label,
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: selected ? FontWeight.bold : FontWeight.w500,
                color: selected ? AppColors.primaryLight : AppColors.textBody,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildExecutionModeRadio(
    String mode,
    String label,
    IconData icon,
    String subtitle,
    String currentMode,
    Function(String) onSelect,
  ) {
    final isSelected = currentMode == mode;
    return InkWell(
      onTap: () => onSelect(mode),
      borderRadius: BorderRadius.circular(6),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: isSelected ? AppColors.primary.withValues(alpha: 0.15) : AppColors.cardBg,
          borderRadius: BorderRadius.circular(6),
          border: Border.all(
            color: isSelected ? AppColors.primaryLight : AppColors.borderDark,
            width: isSelected ? 1.5 : 1,
          ),
        ),
        child: Row(
          children: [
            Icon(
              icon,
              size: 20,
              color: isSelected ? AppColors.primaryLight : AppColors.textMuted,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    label,
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: isSelected ? FontWeight.bold : FontWeight.w600,
                      color: isSelected ? AppColors.textWhite : AppColors.textBody,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
                    style: const TextStyle(
                      fontSize: 10.5,
                      color: AppColors.textDim,
                    ),
                  ),
                ],
              ),
            ),
            Icon(
              isSelected ? Icons.radio_button_checked_rounded : Icons.radio_button_off_rounded,
              size: 16,
              color: isSelected ? AppColors.primaryLight : AppColors.textDim,
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildTypeRadio(
    String type,
    String label,
    IconData icon,
    String currentType,
    Function(String) onSelect, {
    Widget? customIcon,
  }) {
    final isSelected = currentType == type;
    return InkWell(
      onTap: () => onSelect(type),
      borderRadius: BorderRadius.circular(4),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: isSelected ? AppColors.primary.withValues(alpha: 0.15) : AppColors.cardBg,
          borderRadius: BorderRadius.circular(4),
          border: Border.all(
            color: isSelected ? AppColors.primaryLight : AppColors.borderDark,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            customIcon ?? Icon(icon, size: 14, color: isSelected ? AppColors.primaryLight : AppColors.textMuted),
            const SizedBox(width: 6),
            Text(
              label,
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
                color: isSelected ? AppColors.primaryLight : AppColors.textBody,
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheduleProvider = context.watch<ScheduleProvider>();
    final serverProvider = context.watch<ServerProvider>();

    String headerTitle = '';
    if (_viewMode == 'month') {
      headerTitle = 'Lịch Kế Hoạch MXH (Tháng ${DateFormat('MM/yyyy').format(_currentMonth)})';
    } else if (_viewMode == 'week') {
      final monday = scheduleProvider.selectedDate.subtract(Duration(days: scheduleProvider.selectedDate.weekday - 1));
      final sunday = monday.add(const Duration(days: 6));
      headerTitle = 'Lịch Tuần: ${DateFormat('dd/MM').format(monday)} - ${DateFormat('dd/MM/yyyy').format(sunday)}';
    } else {
      headerTitle = 'Lịch Trình Chi Tiết: ${_formatFullDateVN(scheduleProvider.selectedDate)}';
    }

    return Scaffold(
      backgroundColor: AppColors.bgDark,
      body: Container(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Header Lịch
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Row(
                  children: [
                    Icon(
                      _viewMode == 'month'
                          ? Icons.calendar_month_rounded
                          : (_viewMode == 'week' ? Icons.view_week_rounded : Icons.view_day_rounded),
                      color: AppColors.primaryLight,
                      size: 22,
                    ),
                    const SizedBox(width: 8),
                    Text(
                      headerTitle,
                      style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold, color: AppColors.textWhite),
                    ),
                  ],
                ),
                Row(
                  children: [
                    // Nút chuyển đổi 3 chế độ: Tháng, Tuần, Ngày
                    Container(
                      padding: const EdgeInsets.all(2),
                      decoration: BoxDecoration(
                        color: AppColors.cardBg,
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(color: AppColors.borderDark),
                      ),
                      child: Row(
                        children: [
                          _buildViewModeButton('month', 'Tháng', Icons.calendar_view_month_rounded),
                          const SizedBox(width: 2),
                          _buildViewModeButton('week', 'Tuần', Icons.view_week_rounded),
                          const SizedBox(width: 2),
                          _buildViewModeButton('day', 'Ngày', Icons.view_day_rounded),
                        ],
                      ),
                    ),
                    const SizedBox(width: 10),
                    IconButton(
                      icon: const Icon(Icons.chevron_left_rounded, color: AppColors.textBody),
                      onPressed: _prevPeriod,
                      tooltip: _viewMode == 'month' ? 'Tháng trước' : (_viewMode == 'week' ? 'Tuần trước' : 'Ngày trước'),
                    ),
                    OutlinedButton(
                      onPressed: _goToToday,
                      style: OutlinedButton.styleFrom(
                        side: const BorderSide(color: AppColors.borderDark),
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                      ),
                      child: const Text('Hôm nay', style: TextStyle(fontSize: 12, color: AppColors.textWhite)),
                    ),
                    IconButton(
                      icon: const Icon(Icons.chevron_right_rounded, color: AppColors.textBody),
                      onPressed: _nextPeriod,
                      tooltip: _viewMode == 'month' ? 'Tháng sau' : (_viewMode == 'week' ? 'Tuần sau' : 'Ngày sau'),
                    ),
                    const SizedBox(width: 12),
                    ElevatedButton.icon(
                      onPressed: () => _showCreateTaskDialog(context, initialDate: scheduleProvider.selectedDate),
                      icon: const Icon(Icons.add_rounded, size: 16),
                      label: const Text('Tạo Kế Hoạch Mới', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12.5)),
                    ),
                  ],
                ),
              ],
            ),
            const SizedBox(height: 12),

            // Banner cảnh báo & khôi phục nhanh khi có tác vụ hẹn giờ bị lỗi / hoàn thành 1 phần / đang chờ thử lại
            if (scheduleProvider.attentionTasks.isNotEmpty) ...[
              Container(
                margin: const EdgeInsets.only(bottom: 12),
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                decoration: BoxDecoration(
                  color: AppColors.warning.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(color: AppColors.warning.withValues(alpha: 0.45)),
                ),
                child: Row(
                  children: [
                    const Icon(Icons.warning_amber_rounded, size: 18, color: AppColors.warning),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        'Có ${scheduleProvider.attentionTasks.length} tác vụ hẹn giờ chưa hoàn thành 100% (lỗi / hoàn thành 1 phần / đang chờ tự thử lại). '
                        'Hệ thống đã giữ checkpoint các nhân vật đã xong để chạy tiếp phần còn lại.',
                        style: const TextStyle(fontSize: 12, color: AppColors.textWhite),
                      ),
                    ),
                    const SizedBox(width: 10),
                    ElevatedButton.icon(
                      onPressed: () async {
                        AppToast.info(context, 'Đang chạy tiếp phần chưa hoàn thành của các tác vụ lỗi...');
                        final count = await scheduleProvider.retryAllFailedOrPartialTasks(
                          defaultServer: serverProvider.selectedServer,
                        );
                        if (context.mounted) {
                          AppToast.info(context, 'Đã xử lý chạy tiếp $count tác vụ.');
                        }
                      },
                      style: ElevatedButton.styleFrom(
                        backgroundColor: AppColors.primary,
                        foregroundColor: const Color(0xFF070B14),
                        elevation: 0,
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(4)),
                      ),
                      icon: const Icon(Icons.play_arrow_rounded, size: 15),
                      label: const Text('Chạy tiếp phần lỗi', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
                    ),
                  ],
                ),
              ),
            ],

            if (_viewMode == 'month') ...[
              // Bảng ngày trong tuần (T2 - CN)
              Container(
                padding: const EdgeInsets.symmetric(vertical: 8),
                decoration: BoxDecoration(
                  color: AppColors.cardBg,
                  borderRadius: BorderRadius.circular(4),
                  border: Border.all(color: AppColors.borderDark),
                ),
                child: Row(
                  children: ['Thứ 2', 'Thứ 3', 'Thứ 4', 'Thứ 5', 'Thứ 6', 'Thứ 7', 'Chủ Nhật'].map((dayName) {
                    return Expanded(
                      child: Center(
                        child: Text(
                          dayName,
                          style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: AppColors.textMuted),
                        ),
                      ),
                    );
                  }).toList(),
                ),
              ),
              const SizedBox(height: 8),

              // Lưới ngày (Month Days Grid full width)
              Expanded(
                child: _buildMonthCalendarGrid(scheduleProvider),
              ),
            ] else if (_viewMode == 'week') ...[
              // Chế độ xem theo Tuần (Week View Timeline)
              Expanded(
                child: _buildWeekCalendarView(scheduleProvider),
              ),
            ] else ...[
              // Chế độ xem theo ngày với Timeline 24h
              Expanded(
                child: _buildDayTimelineView(scheduleProvider, serverProvider),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildViewModeButton(String mode, String label, IconData icon) {
    final isSelected = _viewMode == mode;
    return InkWell(
      onTap: () => setState(() => _viewMode = mode),
      borderRadius: BorderRadius.circular(4),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
          color: isSelected ? AppColors.primary.withValues(alpha: 0.2) : Colors.transparent,
          borderRadius: BorderRadius.circular(4),
          border: isSelected ? Border.all(color: AppColors.primaryLight) : null,
        ),
        child: Row(
          children: [
            Icon(icon, size: 14, color: isSelected ? AppColors.primaryLight : AppColors.textMuted),
            const SizedBox(width: 4),
            Text(
              label,
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
                color: isSelected ? AppColors.primaryLight : AppColors.textMuted,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildMonthCalendarGrid(ScheduleProvider provider) {
    final firstDayOfMonth = DateTime(_currentMonth.year, _currentMonth.month, 1);
    final daysInMonth = DateTime(_currentMonth.year, _currentMonth.month + 1, 0).day;
    // Thứ trong tuần: DateTime.weekday (1: Monday ... 7: Sunday)
    final startingWeekday = firstDayOfMonth.weekday; // 1 = T2, 7 = CN

    final leadingOffset = startingWeekday - 1;
    final totalDaysWithOffset = leadingOffset + daysInMonth;
    final totalWeeks = (totalDaysWithOffset / 7).ceil();
    final totalSlots = totalWeeks * 7;
    final today = DateTime.now();

    return LayoutBuilder(
      builder: (context, constraints) {
        const double crossAxisSpacing = 6.0;
        const double mainAxisSpacing = 6.0;
        const int crossAxisCount = 7;

        final availableWidth = constraints.maxWidth;
        final availableHeight = constraints.maxHeight;

        // Tính chiều rộng thực của mỗi cột (7 ngày)
        final cellWidth = (availableWidth - (crossAxisSpacing * (crossAxisCount - 1))) / crossAxisCount;

        // Tính chiều cao thực của mỗi hàng (totalWeeks hàng) để vừa khít 100% không cuộn
        final totalMainSpacing = mainAxisSpacing * (totalWeeks - 1);
        final rawCellHeight = (availableHeight - totalMainSpacing) / totalWeeks;
        final cellHeight = rawCellHeight > 0 ? rawCellHeight : 1.0;
        final dynamicAspectRatio = (cellWidth > 0 && cellHeight > 0) ? (cellWidth / cellHeight) : 1.0;

        return GridView.builder(
          physics: const NeverScrollableScrollPhysics(),
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: crossAxisCount,
            crossAxisSpacing: crossAxisSpacing,
            mainAxisSpacing: mainAxisSpacing,
            childAspectRatio: dynamicAspectRatio,
          ),
          itemCount: totalSlots,
          itemBuilder: (context, index) {
        final dayOffset = index - (startingWeekday - 1);
        if (dayOffset < 0 || dayOffset >= daysInMonth) {
          return Container(
            decoration: BoxDecoration(
              color: AppColors.cardBg.withValues(alpha: 0.2),
              borderRadius: BorderRadius.circular(4),
            ),
          );
        }

        final dayNumber = dayOffset + 1;
        final cellDate = DateTime(_currentMonth.year, _currentMonth.month, dayNumber);
        final isToday = cellDate.year == today.year && cellDate.month == today.month && cellDate.day == today.day;
        final isSelected = cellDate.year == provider.selectedDate.year &&
            cellDate.month == provider.selectedDate.month &&
            cellDate.day == provider.selectedDate.day;

        // Đếm số tác vụ trong ngày này (mới nhất lên đầu)
        final dayTasks = provider.tasks.where((t) {
          return t.scheduledTime.year == cellDate.year &&
              t.scheduledTime.month == cellDate.month &&
              t.scheduledTime.day == cellDate.day;
        }).toList()
          ..sort(ScheduleProvider.compareNewestFirst);

        return InkWell(
          onTap: () {
            provider.setSelectedDate(cellDate);
            _showDayTasksDialog(context, cellDate);
          },
          borderRadius: BorderRadius.circular(4),
          child: Container(
            padding: const EdgeInsets.all(6),
            decoration: BoxDecoration(
              color: isSelected
                  ? AppColors.primary.withValues(alpha: 0.15)
                  : (isToday ? AppColors.primaryLight.withValues(alpha: 0.05) : AppColors.cardBg),
              borderRadius: BorderRadius.circular(4),
              border: Border.all(
                color: isSelected
                    ? AppColors.primary
                    : (isToday ? AppColors.primaryLight.withValues(alpha: 0.4) : AppColors.borderDark),
                width: isSelected ? 1.5 : 1,
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      '$dayNumber',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: (isSelected || isToday) ? FontWeight.bold : FontWeight.w500,
                        color: isSelected
                            ? AppColors.primaryLight
                            : (isToday ? AppColors.primaryLight : AppColors.textWhite),
                      ),
                    ),
                    if (dayTasks.isNotEmpty)
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                        decoration: BoxDecoration(
                          color: AppColors.primary.withValues(alpha: 0.2),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Text(
                          '${dayTasks.length}',
                          style: const TextStyle(fontSize: 10, fontWeight: FontWeight.bold, color: AppColors.primaryLight),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 4),
                if (dayTasks.isNotEmpty) ...[
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        ...dayTasks.take(2).map((t) {
                          Color tagColor = AppColors.primaryLight;
                          if (t.taskType == 'channel_engage') tagColor = AppColors.accentCyan;
                          if (t.taskType == 'comment') tagColor = AppColors.accentCyan;
                          if (t.taskType == 'livestream') tagColor = Colors.purpleAccent;
                          if (t.taskType == 'post') tagColor = AppColors.accent;
                          if (t.taskType == 'smart_clicker') tagColor = AppColors.warning;
                          if (t.taskType == 'auto_reply_comment') tagColor = AppColors.accent;

                          final timeStr = DateFormat('HH:mm').format(t.scheduledTime);
                          final taskLabel = t.title.trim().isNotEmpty ? t.title.trim() : t.taskType;

                          return InkWell(
                            onTap: () => _showTaskDetailDialog(context, t),
                            borderRadius: BorderRadius.circular(3),
                            child: Container(
                              margin: const EdgeInsets.only(bottom: 2),
                              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1.5),
                              decoration: BoxDecoration(
                                color: tagColor.withValues(alpha: 0.15),
                                borderRadius: BorderRadius.circular(3),
                                border: Border.all(color: tagColor.withValues(alpha: 0.35), width: 0.5),
                              ),
                              child: Row(
                                children: [
                                  Text(
                                    timeStr,
                                    style: TextStyle(
                                      fontSize: 9.5,
                                      fontFamily: 'monospace',
                                      fontWeight: FontWeight.bold,
                                      color: tagColor,
                                    ),
                                  ),
                                  const SizedBox(width: 3),
                                  Expanded(
                                    child: Text(
                                      taskLabel,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 10,
                                        color: AppColors.textWhite.withValues(alpha: 0.9),
                                        fontWeight: FontWeight.w500,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 3),
                                  Container(
                                    width: 6,
                                    height: 6,
                                    decoration: BoxDecoration(
                                      shape: BoxShape.circle,
                                      color: _statusDotColor(t.status),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          );
                        }),
                        if (dayTasks.length > 2)
                          Padding(
                            padding: const EdgeInsets.only(left: 2, top: 1),
                            child: Text(
                              '+${dayTasks.length - 2} tác vụ khác',
                              style: const TextStyle(
                                fontSize: 9.5,
                                color: AppColors.textMuted,
                                fontStyle: FontStyle.italic,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ] else
                  const Spacer(),
              ],
            ),
          ),
        );
      },
    );
      },
    );
  }

  Widget _buildDayTimelineView(ScheduleProvider provider, ServerProvider serverProvider) {
    final selectedDate = provider.selectedDate;
    final allDayTasks = provider.tasks.where((t) {
      return t.scheduledTime.year == selectedDate.year &&
          t.scheduledTime.month == selectedDate.month &&
          t.scheduledTime.day == selectedDate.day;
    }).toList();

    return Container(
      decoration: BoxDecoration(
        color: AppColors.cardBg,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: AppColors.borderDark),
      ),
      child: Column(
        children: [
          // Header tóm tắt ngày
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            decoration: const BoxDecoration(
              border: Border(bottom: BorderSide(color: AppColors.borderDark)),
            ),
            child: Row(
              children: [
                const Icon(Icons.access_time_rounded, size: 18, color: AppColors.primaryLight),
                const SizedBox(width: 8),
                Text(
                  'Dòng thời gian 24 giờ (${allDayTasks.length} tác vụ)',
                  style: const TextStyle(fontSize: 13, fontWeight: FontWeight.bold, color: AppColors.textWhite),
                ),
                const Spacer(),
                Text(
                  'Nhấp vào khung giờ bất kỳ để tạo tác vụ mới',
                  style: const TextStyle(fontSize: 11, color: AppColors.textDim),
                ),
              ],
            ),
          ),

          // Danh sách 24 khung giờ
          Expanded(
            child: ListView.builder(
              padding: const EdgeInsets.symmetric(vertical: 6),
              itemCount: 24,
              itemBuilder: (context, hour) {
                final hourTasks = allDayTasks.where((t) => t.scheduledTime.hour == hour).toList();
                final hourStr = '${hour.toString().padLeft(2, '0')}:00';
                final isCurrentHour = DateTime.now().year == selectedDate.year &&
                    DateTime.now().month == selectedDate.month &&
                    DateTime.now().day == selectedDate.day &&
                    DateTime.now().hour == hour;

                return InkWell(
                  onTap: () {
                    _showCreateTaskDialog(
                      context,
                      initialDate: DateTime(
                        selectedDate.year,
                        selectedDate.month,
                        selectedDate.day,
                        hour,
                        0,
                      ),
                    );
                  },
                  hoverColor: AppColors.primary.withValues(alpha: 0.05),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                    decoration: BoxDecoration(
                      color: isCurrentHour ? AppColors.primary.withValues(alpha: 0.05) : Colors.transparent,
                      border: Border(
                        bottom: BorderSide(
                          color: AppColors.borderDark.withValues(alpha: 0.5),
                          width: 0.5,
                        ),
                      ),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        // Cột mốc giờ
                        SizedBox(
                          width: 55,
                          child: Text(
                            hourStr,
                            style: TextStyle(
                              fontSize: 12,
                              fontFamily: 'monospace',
                              fontWeight: isCurrentHour ? FontWeight.bold : FontWeight.w500,
                              color: isCurrentHour ? AppColors.primaryLight : AppColors.textMuted,
                            ),
                          ),
                        ),

                        // Cột hiển thị tác vụ trong khung giờ
                        Expanded(
                          child: hourTasks.isEmpty
                              ? const SizedBox(
                                  height: 24,
                                  child: Align(
                                    alignment: Alignment.centerLeft,
                                    child: Text(
                                      '-- trống --',
                                      style: TextStyle(fontSize: 11, color: AppColors.textDim),
                                    ),
                                  ),
                                )
                              : Wrap(
                                  spacing: 8,
                                  runSpacing: 6,
                                  children: hourTasks.map((t) {
                                    Color tagColor = AppColors.primaryLight;
                                    IconData iconData = Icons.favorite_rounded;
                                    if (t.taskType == 'channel_engage') {
                                      tagColor = AppColors.accentCyan;
                                      iconData = Icons.hub_rounded;
                                    } else if (t.taskType == 'comment') {
                                      tagColor = AppColors.accentCyan;
                                      iconData = Icons.mode_comment_rounded;
                                    } else if (t.taskType == 'livestream') {
                                      tagColor = Colors.purpleAccent;
                                      iconData = Icons.live_tv_rounded;
                                    } else if (t.taskType == 'post') {
                                      tagColor = AppColors.accent;
                                      iconData = Icons.post_add_rounded;
                                    } else if (t.taskType == 'smart_clicker') {
                                      tagColor = AppColors.warning;
                                      iconData = Icons.touch_app_rounded;
                                    } else if (t.taskType == 'auto_reply_comment') {
                                      tagColor = AppColors.accent;
                                      iconData = Icons.quickreply_rounded;
                                    }

                                    final timeStr = DateFormat('HH:mm').format(t.scheduledTime);
                                    final isRunning = t.status == 'running';

                                    return InkWell(
                                      onTap: () => _showTaskDetailDialog(context, t),
                                      borderRadius: BorderRadius.circular(5),
                                      child: Container(
                                        constraints: const BoxConstraints(maxWidth: 280),
                                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                                        decoration: BoxDecoration(
                                          color: tagColor.withValues(alpha: 0.12),
                                          borderRadius: BorderRadius.circular(5),
                                          border: Border.all(
                                            color: isRunning ? AppColors.primaryLight : tagColor.withValues(alpha: 0.4),
                                            width: isRunning ? 1.5 : 1,
                                          ),
                                        ),
                                        child: Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            Icon(iconData, size: 14, color: tagColor),
                                            const SizedBox(width: 6),
                                            Text(
                                              timeStr,
                                              style: TextStyle(
                                                fontSize: 11,
                                                fontFamily: 'monospace',
                                                fontWeight: FontWeight.bold,
                                                color: tagColor,
                                              ),
                                            ),
                                            const SizedBox(width: 6),
                                            Flexible(
                                              child: Text(
                                                t.title.trim().isNotEmpty ? t.title.trim() : t.taskType,
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style: const TextStyle(
                                                  fontSize: 11.5,
                                                  fontWeight: FontWeight.w600,
                                                  color: AppColors.textWhite,
                                                ),
                                              ),
                                            ),
                                            const SizedBox(width: 8),
                                            Container(
                                              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1.5),
                                              decoration: BoxDecoration(
                                                color: (t.executionMode == 'device' ? Colors.purpleAccent : AppColors.accentCyan).withValues(alpha: 0.15),
                                                borderRadius: BorderRadius.circular(3),
                                              ),
                                              child: Icon(
                                                t.executionMode == 'device' ? Icons.phone_android_rounded : Icons.open_in_browser_rounded,
                                                size: 11,
                                                color: t.executionMode == 'device' ? Colors.purpleAccent : AppColors.accentCyan,
                                              ),
                                            ),
                                            const SizedBox(width: 6),
                                            _buildStatusBadge(t.status),
                                          ],
                                        ),
                                      ),
                                    );
                                  }).toList(),
                                ),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildWeekCalendarView(ScheduleProvider provider) {
    final selectedDate = provider.selectedDate;
    // Tính ngày Thứ 2 đầu tuần (weekday: 1=Mon, 7=Sun)
    final monday = selectedDate.subtract(Duration(days: selectedDate.weekday - 1));
    final weekDays = List.generate(7, (i) => monday.add(Duration(days: i)));
    final today = DateTime.now();

    return Container(
      decoration: BoxDecoration(
        color: AppColors.cardBg,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: AppColors.borderDark),
      ),
      child: Column(
        children: [
          // Header các ngày trong tuần (T2 - CN kèm ngày tháng)
          Container(
            padding: const EdgeInsets.symmetric(vertical: 10),
            decoration: const BoxDecoration(
              border: Border(bottom: BorderSide(color: AppColors.borderDark)),
            ),
            child: Row(
              children: [
                // Khoảng trống căn chỉnh cột giờ
                const SizedBox(width: 60),
                ...weekDays.map((day) {
                  const dayNames = ['T2', 'T3', 'T4', 'T5', 'T6', 'T7', 'CN'];
                  final isToday = day.year == today.year && day.month == today.month && day.day == today.day;
                  final isSelected = day.year == selectedDate.year && day.month == selectedDate.month && day.day == selectedDate.day;

                  return Expanded(
                    child: InkWell(
                      onTap: () {
                        provider.setSelectedDate(day);
                        _showDayTasksDialog(context, day);
                      },
                      borderRadius: BorderRadius.circular(4),
                      child: Container(
                        padding: const EdgeInsets.symmetric(vertical: 4),
                        decoration: BoxDecoration(
                          color: isSelected ? AppColors.primary.withValues(alpha: 0.15) : Colors.transparent,
                          borderRadius: BorderRadius.circular(4),
                          border: isSelected ? Border.all(color: AppColors.primaryLight, width: 1) : null,
                        ),
                        child: Column(
                          children: [
                            Text(
                              dayNames[day.weekday - 1],
                              style: TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.bold,
                                color: isToday ? AppColors.primaryLight : AppColors.textMuted,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              DateFormat('dd/MM').format(day),
                              style: TextStyle(
                                fontSize: 12.5,
                                fontWeight: (isToday || isSelected) ? FontWeight.bold : FontWeight.w500,
                                color: (isToday || isSelected) ? AppColors.primaryLight : AppColors.textWhite,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  );
                }),
              ],
            ),
          ),

          // Lưới timeline 24 giờ của 7 ngày trong tuần
          Expanded(
            child: ListView.builder(
              padding: const EdgeInsets.symmetric(vertical: 4),
              itemCount: 24,
              itemBuilder: (context, hour) {
                final hourStr = '${hour.toString().padLeft(2, '0')}:00';

                return Container(
                  constraints: const BoxConstraints(minHeight: 52),
                  decoration: BoxDecoration(
                    border: Border(
                      bottom: BorderSide(
                        color: AppColors.borderDark.withValues(alpha: 0.5),
                        width: 0.5,
                      ),
                    ),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      // Cột mốc giờ
                      SizedBox(
                        width: 60,
                        child: Padding(
                          padding: const EdgeInsets.only(left: 10, top: 8),
                          child: Text(
                            hourStr,
                            style: const TextStyle(
                              fontSize: 11,
                              fontFamily: 'monospace',
                              color: AppColors.textMuted,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ),
                      ),

                      // 7 cột tương ứng 7 ngày
                      ...weekDays.map((day) {
                        final cellTasks = provider.tasks.where((t) {
                          return t.scheduledTime.year == day.year &&
                              t.scheduledTime.month == day.month &&
                              t.scheduledTime.day == day.day &&
                              t.scheduledTime.hour == hour;
                        }).toList()
                          ..sort(ScheduleProvider.compareNewestFirst);

                        final isTodayCell = day.year == today.year &&
                            day.month == today.month &&
                            day.day == today.day &&
                            today.hour == hour;

                        return Expanded(
                          child: InkWell(
                            onTap: () {
                              _showCreateTaskDialog(
                                context,
                                initialDate: DateTime(day.year, day.month, day.day, hour, 0),
                              );
                            },
                            child: Container(
                              padding: const EdgeInsets.all(4),
                              decoration: BoxDecoration(
                                color: isTodayCell ? AppColors.primary.withValues(alpha: 0.05) : Colors.transparent,
                                border: Border(
                                  left: BorderSide(
                                    color: AppColors.borderDark.withValues(alpha: 0.3),
                                    width: 0.5,
                                  ),
                                ),
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: cellTasks.map((t) {
                                  Color tagColor = AppColors.primaryLight;
                                  if (t.taskType == 'channel_engage') tagColor = AppColors.accentCyan;
                                  if (t.taskType == 'comment') tagColor = AppColors.accentCyan;
                                  if (t.taskType == 'livestream') tagColor = Colors.purpleAccent;
                                  if (t.taskType == 'post') tagColor = AppColors.accent;
                                  if (t.taskType == 'smart_clicker') tagColor = AppColors.warning;
                                  if (t.taskType == 'auto_reply_comment') tagColor = AppColors.accent;

                                  final timeStr = DateFormat('HH:mm').format(t.scheduledTime);
                                  final label = t.title.trim().isNotEmpty ? t.title.trim() : t.taskType;

                                  return InkWell(
                                    onTap: () => _showTaskDetailDialog(context, t),
                                    borderRadius: BorderRadius.circular(4),
                                    child: Container(
                                      margin: const EdgeInsets.only(bottom: 3),
                                      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 3),
                                      decoration: BoxDecoration(
                                        color: tagColor.withValues(alpha: 0.15),
                                        borderRadius: BorderRadius.circular(4),
                                        border: Border.all(color: tagColor.withValues(alpha: 0.4), width: 0.5),
                                      ),
                                      child: Row(
                                        children: [
                                          Text(
                                            timeStr,
                                            style: TextStyle(
                                              fontSize: 9.5,
                                              fontFamily: 'monospace',
                                              fontWeight: FontWeight.bold,
                                              color: tagColor,
                                            ),
                                          ),
                                          const SizedBox(width: 4),
                                          Expanded(
                                            child: Text(
                                              label,
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: const TextStyle(
                                                fontSize: 10,
                                                color: AppColors.textWhite,
                                                fontWeight: FontWeight.w500,
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  );
                                }).toList(),
                              ),
                            ),
                          ),
                        );
                      }),
                    ],
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Color _statusDotColor(String status) {
    switch (status) {
      case 'completed':
        return AppColors.accent;
      case 'running':
        return AppColors.primaryLight;
      case 'retrying':
      case 'partial':
        return AppColors.warning;
      case 'failed':
        return AppColors.danger;
      case 'cancelled':
        return AppColors.textDim;
      default:
        return AppColors.textMuted;
    }
  }

  void _showTaskOutcomeToast(BuildContext context, ScheduleTaskModel? result) {
    if (!context.mounted || result == null) return;
    if (result.status == 'completed') {
      AppToast.success(context, 'Tác vụ đã hoàn tất 100% (${result.completedIps.length}/${result.personaIps.length} nhân vật)');
    } else if (result.status == 'retrying') {
      AppToast.warning(context, 'Còn ${result.remainingIps.length} nhân vật lỗi. Hệ thống đã hẹn tự thử lại.');
    } else if (result.status == 'partial') {
      AppToast.warning(context, 'Hoàn thành 1 phần (${result.completedIps.length}/${result.personaIps.length}). Đã gửi cảnh báo.');
    } else if (result.status == 'failed') {
      AppToast.error(context, 'Tác vụ thất bại. Đã gửi cảnh báo.');
    }
  }

  /// Bật dialog chi tiết danh sách công việc trong một ngày cụ thể để xem, tinh chỉnh, chạy tiếp, chạy lại hoặc xóa
  void _showDayTasksDialog(BuildContext context, DateTime date) {
    final serverProvider = context.read<ServerProvider>();
    final dayLabel = _formatFullDateVN(date);

    showDialog(
      context: context,
      builder: (ctx) => Consumer<ScheduleProvider>(
        builder: (dialogCtx, scheduleProvider, _) {
          final dayTasks = scheduleProvider.tasks.where((t) {
            return t.scheduledTime.year == date.year &&
                t.scheduledTime.month == date.month &&
                t.scheduledTime.day == date.day;
          }).toList()
            ..sort(ScheduleProvider.compareNewestFirst);

          final attentionCount = dayTasks.where((t) => t.needsAttention).length;

          return TaduDialog(
            minWidth: 620,
            maxWidth: 760,
            title: Row(
              children: [
                const Icon(Icons.event_note_rounded, color: AppColors.primaryLight, size: 22),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Công Việc Ngày $dayLabel (${dayTasks.length})',
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
            content: dayTasks.isEmpty
                ? Padding(
                    padding: const EdgeInsets.symmetric(vertical: 28),
                    child: Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.event_available_rounded,
                            size: 38,
                            color: AppColors.textDim.withValues(alpha: 0.6),
                          ),
                          const SizedBox(height: 10),
                          Text(
                            'Chưa có công việc nào được lên lịch cho $dayLabel.',
                            style: const TextStyle(fontSize: 13, color: AppColors.textMuted),
                          ),
                          const SizedBox(height: 14),
                          ElevatedButton.icon(
                            onPressed: () {
                              Navigator.pop(dialogCtx);
                              _showCreateTaskDialog(context, initialDate: date);
                            },
                            icon: const Icon(Icons.add_rounded, size: 16),
                            label: const Text('Tạo Kế Hoạch Cho Ngày Này', style: TextStyle(fontWeight: FontWeight.bold)),
                          ),
                        ],
                      ),
                    ),
                  )
                : Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (attentionCount > 0) ...[
                        Container(
                          margin: const EdgeInsets.only(bottom: 12),
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                          decoration: BoxDecoration(
                            color: AppColors.warning.withValues(alpha: 0.12),
                            borderRadius: BorderRadius.circular(6),
                            border: Border.all(color: AppColors.warning.withValues(alpha: 0.4)),
                          ),
                          child: Row(
                            children: [
                              const Icon(Icons.warning_amber_rounded, size: 16, color: AppColors.warning),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  'Có $attentionCount công việc chưa xong 100% trong ngày này.',
                                  style: const TextStyle(fontSize: 11.5, color: AppColors.textWhite),
                                ),
                              ),
                              const SizedBox(width: 8),
                              ElevatedButton.icon(
                                onPressed: () async {
                                  AppToast.info(context, 'Đang chạy tiếp phần lỗi trong ngày $dayLabel...');
                                  for (final t in dayTasks.where((e) => e.needsAttention)) {
                                    await scheduleProvider.resumeTask(t, defaultServer: serverProvider.selectedServer);
                                  }
                                },
                                style: ElevatedButton.styleFrom(
                                  backgroundColor: AppColors.primary,
                                  foregroundColor: const Color(0xFF070B14),
                                  elevation: 0,
                                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(4)),
                                ),
                                icon: const Icon(Icons.play_arrow_rounded, size: 15),
                                label: const Text('Chạy tiếp tất cả lỗi', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
                              ),
                            ],
                          ),
                        ),
                      ],
                      ...dayTasks.map((t) => _buildDayDialogTaskItem(context, dialogCtx, t, scheduleProvider, serverProvider)),
                    ],
                  ),
            leadingActions: [
              OutlinedButton.icon(
                onPressed: () {
                  Navigator.pop(dialogCtx);
                  _showCreateTaskDialog(context, initialDate: date);
                },
                style: OutlinedButton.styleFrom(
                  foregroundColor: AppColors.primaryLight,
                  backgroundColor: AppColors.cardBg,
                  side: BorderSide(color: AppColors.primaryLight.withValues(alpha: 0.45)),
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(4)),
                ),
                icon: const Icon(Icons.add_rounded, size: 15),
                label: const Text('Thêm công việc', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
              ),
            ],
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogCtx),
                child: const Text('Đóng', style: TextStyle(color: AppColors.textMuted)),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _buildDayDialogTaskItem(
    BuildContext rootContext,
    BuildContext dialogCtx,
    ScheduleTaskModel task,
    ScheduleProvider scheduleProvider,
    ServerProvider serverProvider,
  ) {
    final isRunning = task.status == 'running';
    final isQueued = scheduleProvider.isTaskQueuedForResource(task.id);
    final isRetrying = task.status == 'retrying';
    final isCompleted = task.status == 'completed';
    final hasResumeWork =
        (task.status == 'partial' || task.status == 'failed' || task.status == 'retrying' || task.status == 'cancelled') &&
            task.hasCheckpointProgress;

    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppColors.sidebarBg,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(
          color: isRunning
              ? AppColors.primaryLight
              : (task.needsAttention ? AppColors.warning.withValues(alpha: 0.5) : AppColors.borderDark),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _buildTaskCard(dialogCtx, task),
          const SizedBox(height: 12),
          const Divider(height: 1, color: AppColors.borderDark),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            alignment: WrapAlignment.end,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              OutlinedButton.icon(
                onPressed: isRunning
                    ? null
                    : () => _showCreateTaskDialog(rootContext, editingTask: task),
                style: OutlinedButton.styleFrom(
                  foregroundColor: AppColors.textWhite,
                  backgroundColor: AppColors.cardBg,
                  side: const BorderSide(color: AppColors.borderLight),
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(4)),
                ),
                icon: Icon(
                  Icons.edit_outlined,
                  size: 14,
                  color: isRunning ? AppColors.textDim : AppColors.primaryLight,
                ),
                label: const Text('Chỉnh sửa', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
              ),
              if (hasResumeWork && !isRunning)
                ElevatedButton.icon(
                  onPressed: () async {
                    AppToast.info(rootContext, 'Đang chạy tiếp ${task.remainingIps.length} nhân vật chưa xong...');
                    final res = await scheduleProvider.resumeTask(
                      task,
                      defaultServer: serverProvider.selectedServer,
                    );
                    if (rootContext.mounted) {
                      _showTaskOutcomeToast(rootContext, res);
                    }
                  },
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppColors.primary,
                    foregroundColor: const Color(0xFF070B14),
                    elevation: 0,
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(4)),
                  ),
                  icon: const Icon(Icons.play_arrow_rounded, size: 15),
                  label: Text(
                    'Chạy tiếp (${task.remainingIps.length} lỗi)',
                    style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold),
                  ),
                ),
              ElevatedButton.icon(
                onPressed: isRunning
                    ? null
                    : () async {
                        AppToast.info(rootContext, 'Bắt đầu thực thi "${task.title}"...');
                        final res = (isCompleted || hasResumeWork)
                            ? await scheduleProvider.restartTaskFromScratch(
                                task,
                                defaultServer: serverProvider.selectedServer,
                              )
                            : await scheduleProvider.executeTaskNow(
                                task,
                                defaultServer: serverProvider.selectedServer,
                              );
                        if (rootContext.mounted) {
                          _showTaskOutcomeToast(rootContext, res);
                        }
                      },
                style: ElevatedButton.styleFrom(
                  backgroundColor: (isCompleted || hasResumeWork) ? AppColors.cardBg : AppColors.primary,
                  foregroundColor: (isCompleted || hasResumeWork) ? AppColors.textWhite : const Color(0xFF070B14),
                  elevation: 0,
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(4),
                    side: (isCompleted || hasResumeWork) ? const BorderSide(color: AppColors.borderLight) : BorderSide.none,
                  ),
                ),
                icon: isRunning
                    ? const SizedBox(width: 12, height: 12, child: CircularProgressIndicator(strokeWidth: 1.5))
                    : Icon((isCompleted || hasResumeWork) ? Icons.replay_rounded : Icons.play_arrow_rounded, size: 15),
                label: Text(
                  isRunning
                      ? (isQueued ? 'Đang xếp hàng...' : 'Đang chạy...')
                      : ((isCompleted || hasResumeWork) ? 'Chạy lại toàn bộ' : 'Chạy ngay'),
                  style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold),
                ),
              ),
              if (isRunning || isRetrying)
                OutlinedButton.icon(
                  onPressed: () async {
                    await scheduleProvider.cancelOrResetStuckTask(task, resetToPending: false);
                    if (rootContext.mounted) {
                      AppToast.warning(rootContext, 'Đã dừng / gỡ kẹt "${task.title}".');
                    }
                  },
                  style: OutlinedButton.styleFrom(
                    foregroundColor: AppColors.danger,
                    backgroundColor: AppColors.danger.withValues(alpha: 0.08),
                    side: BorderSide(color: AppColors.danger.withValues(alpha: 0.45)),
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(4)),
                  ),
                  icon: const Icon(Icons.stop_circle_outlined, size: 14),
                  label: const Text('Gỡ kẹt / Dừng', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
                ),
              OutlinedButton.icon(
                onPressed: () async {
                  if (task.id != null) {
                    await scheduleProvider.deleteTask(task.id!);
                    if (rootContext.mounted) {
                      AppToast.info(rootContext, 'Đã xóa công việc "${task.title}"');
                    }
                  }
                },
                style: OutlinedButton.styleFrom(
                  foregroundColor: AppColors.danger,
                  backgroundColor: AppColors.danger.withValues(alpha: 0.06),
                  side: BorderSide(color: AppColors.danger.withValues(alpha: 0.4)),
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(4)),
                ),
                icon: const Icon(Icons.delete_outline_rounded, size: 15, color: AppColors.danger),
                label: const Text('Xóa', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
              ),
            ],
          ),
        ],
      ),
    );
  }

  void _showTaskDetailDialog(BuildContext context, ScheduleTaskModel initialTask) {
    final serverProvider = context.read<ServerProvider>();

    showDialog(
      context: context,
      builder: (ctx) => Consumer<ScheduleProvider>(
        builder: (dialogCtx, scheduleProvider, _) {
          final task = scheduleProvider.getTaskById(initialTask.id) ?? initialTask;
          final isCompleted = task.status == 'completed';
          final isRunning = task.status == 'running';
          final isQueued = scheduleProvider.isTaskQueuedForResource(task.id);
          final isRetrying = task.status == 'retrying';
          final hasResumeWork = (task.status == 'partial' || task.status == 'failed' || task.status == 'retrying' || task.status == 'cancelled') &&
              task.hasCheckpointProgress;

          return TaduDialog(
            minWidth: 560,
            maxWidth: 680,
            title: const Row(
              children: [
                Icon(Icons.assignment_rounded, color: AppColors.primaryLight, size: 22),
                SizedBox(width: 8),
                Text('Chi Tiết Tác Vụ Lịch Trình'),
              ],
            ),
            content: _buildTaskCard(dialogCtx, task),
            leadingActions: [
              Tooltip(
                message: 'Xóa tác vụ',
                child: OutlinedButton(
                  onPressed: () async {
                    if (task.id != null) {
                      await scheduleProvider.deleteTask(task.id!);
                      if (dialogCtx.mounted) {
                        Navigator.pop(dialogCtx);
                      }
                      if (context.mounted) {
                        AppToast.info(context, 'Đã xóa tác vụ lịch trình');
                      }
                    }
                  },
                  style: OutlinedButton.styleFrom(
                    foregroundColor: AppColors.danger,
                    backgroundColor: AppColors.danger.withValues(alpha: 0.06),
                    side: BorderSide(color: AppColors.danger.withValues(alpha: 0.4)),
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
                    minimumSize: const Size(40, 40),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(4)),
                  ),
                  child: const Icon(Icons.delete_outline_rounded, size: 16, color: AppColors.danger),
                ),
              ),
              if (!isRunning)
                OutlinedButton.icon(
                  onPressed: () {
                    Navigator.pop(dialogCtx);
                    _showCreateTaskDialog(context, editingTask: task);
                  },
                  style: OutlinedButton.styleFrom(
                    foregroundColor: AppColors.textWhite,
                    backgroundColor: AppColors.cardBg,
                    side: const BorderSide(color: AppColors.borderLight),
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(4)),
                  ),
                  icon: const Icon(Icons.edit_outlined, size: 14, color: AppColors.primaryLight),
                  label: const Text('Chỉnh sửa', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
                ),
              if (isRunning || isRetrying)
                OutlinedButton.icon(
                  onPressed: () async {
                    await scheduleProvider.cancelOrResetStuckTask(task, resetToPending: false);
                    if (context.mounted) {
                      AppToast.warning(context, 'Đã dừng / gỡ kẹt tác vụ.');
                    }
                  },
                  style: OutlinedButton.styleFrom(
                    foregroundColor: AppColors.danger,
                    backgroundColor: AppColors.danger.withValues(alpha: 0.08),
                    side: BorderSide(color: AppColors.danger.withValues(alpha: 0.45)),
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(4)),
                  ),
                  icon: const Icon(Icons.stop_circle_outlined, size: 14),
                  label: const Text('Gỡ kẹt', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
                ),
            ],
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogCtx),
                child: const Text('Đóng', style: TextStyle(color: AppColors.textMuted)),
              ),
              if (hasResumeWork && !isRunning)
                ElevatedButton.icon(
                  onPressed: () async {
                    AppToast.info(context, 'Đang chạy tiếp ${task.remainingIps.length} nhân vật chưa xong...');
                    final res = await scheduleProvider.resumeTask(
                      task,
                      defaultServer: serverProvider.selectedServer,
                    );
                    if (context.mounted) {
                      _showTaskOutcomeToast(context, res);
                    }
                  },
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppColors.primary,
                    foregroundColor: const Color(0xFF070B14),
                    elevation: 0,
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(4)),
                  ),
                  icon: const Icon(Icons.play_arrow_rounded, size: 15),
                  label: Text(
                    'Chạy tiếp (${task.remainingIps.length})',
                    style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold),
                  ),
                ),
              ElevatedButton.icon(
                onPressed: isRunning
                    ? null
                    : () async {
                        AppToast.info(context, 'Bắt đầu thực thi tác vụ cho các nhân vật...');
                        final res = (isCompleted || hasResumeWork)
                            ? await scheduleProvider.restartTaskFromScratch(
                                task,
                                defaultServer: serverProvider.selectedServer,
                              )
                            : await scheduleProvider.executeTaskNow(
                                task,
                                defaultServer: serverProvider.selectedServer,
                              );
                        if (context.mounted) {
                          _showTaskOutcomeToast(context, res);
                        }
                      },
                style: ElevatedButton.styleFrom(
                  backgroundColor: (isCompleted || hasResumeWork) ? AppColors.cardBg : AppColors.primary,
                  foregroundColor: (isCompleted || hasResumeWork) ? AppColors.textWhite : const Color(0xFF070B14),
                  elevation: 0,
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(4),
                    side: (isCompleted || hasResumeWork) ? const BorderSide(color: AppColors.borderLight) : BorderSide.none,
                  ),
                ),
                icon: isRunning
                    ? const SizedBox(width: 12, height: 12, child: CircularProgressIndicator(strokeWidth: 1.5))
                    : Icon((isCompleted || hasResumeWork) ? Icons.replay_rounded : Icons.play_arrow_rounded, size: 15),
                label: Text(
                  isRunning
                      ? (isQueued ? 'Đang xếp hàng...' : 'Đang chạy...')
                      : ((isCompleted || hasResumeWork) ? 'Chạy lại' : 'Kích hoạt ngay'),
                  style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _buildTaskCard(
    BuildContext context,
    ScheduleTaskModel task,
  ) {
    Color typeColor = AppColors.primaryLight;
    IconData typeIcon = Icons.favorite_rounded;
    String typeLabel = 'Like / Tim';

    if (task.taskType == 'channel_engage') {
      typeColor = AppColors.accentCyan;
      typeIcon = Icons.hub_rounded;
      typeLabel = task.targetType == 'channel'
          ? 'Kênh / Tài khoản'
          : (task.targetType == 'feed' ? 'Lướt bảng tin' : 'Đa hành động');
    } else if (task.taskType == 'comment') {
      typeColor = AppColors.accentCyan;
      typeIcon = Icons.mode_comment_rounded;
      typeLabel = 'Bình luận';
    } else if (task.taskType == 'livestream') {
      typeColor = Colors.purpleAccent;
      typeIcon = Icons.live_tv_rounded;
      typeLabel = 'Xem Livestream';
    } else if (task.taskType == 'post') {
      typeColor = AppColors.accent;
      typeIcon = Icons.post_add_rounded;
      typeLabel = 'Đăng bài';
    } else if (task.taskType == 'smart_clicker') {
      typeColor = AppColors.warning;
      typeIcon = Icons.touch_app_rounded;
      typeLabel = 'Người dẫn đường';
    } else if (task.taskType == 'auto_reply_comment') {
      typeColor = AppColors.accent;
      typeIcon = Icons.quickreply_rounded;
      typeLabel = 'Trả lời comment';
    }

    final isCompleted = task.status == 'completed';

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
              decoration: BoxDecoration(
                color: typeColor.withValues(alpha: 0.15),
                borderRadius: BorderRadius.circular(4),
                border: Border.all(color: typeColor.withValues(alpha: 0.3)),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (task.taskType == 'smart_clicker')
                    buildNguoiDanDuongIcon(size: 13, borderRadius: 3)
                  else
                    Icon(typeIcon, size: 12, color: typeColor),
                  const SizedBox(width: 4),
                  Text(typeLabel, style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.bold, color: typeColor)),
                ],
              ),
            ),
            const SizedBox(width: 6),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
              decoration: BoxDecoration(
                color: (task.executionMode == 'device' ? Colors.purpleAccent : AppColors.accentCyan).withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(4),
                border: Border.all(
                  color: (task.executionMode == 'device' ? Colors.purpleAccent : AppColors.accentCyan).withValues(alpha: 0.25),
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    task.executionMode == 'device' ? Icons.phone_android_rounded : Icons.open_in_browser_rounded,
                    size: 11,
                    color: task.executionMode == 'device' ? Colors.purpleAccent : AppColors.accentCyan,
                  ),
                  const SizedBox(width: 3),
                  Text(
                    task.executionMode == 'device' ? 'Thiết bị' : 'Trình duyệt',
                    style: TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.w600,
                      color: task.executionMode == 'device' ? Colors.purpleAccent : AppColors.accentCyan,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Text(
              DateFormat('HH:mm').format(task.scheduledTime),
              style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold, fontFamily: 'monospace', color: AppColors.textWhite),
            ),
            const Spacer(),
            _buildStatusBadge(
              task.status,
              isQueued: context.read<ScheduleProvider>().isTaskQueuedForResource(task.id),
            ),
          ],
        ),
        const SizedBox(height: 12),

        Text(
          task.title,
          style: const TextStyle(fontSize: 14, fontWeight: FontWeight.bold, color: AppColors.textWhite),
        ),
        if (task.isChannelEngage || task.isRecurring || task.actions.length > 1) ...[
          const SizedBox(height: 6),
          Wrap(
            spacing: 6,
            runSpacing: 4,
            children: [
              for (final a in task.effectiveActions)
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  decoration: BoxDecoration(
                    color: AppColors.cardBg,
                    borderRadius: BorderRadius.circular(3),
                    border: Border.all(color: AppColors.borderDark),
                  ),
                  child: Text(
                    _actionDisplayLabel(a),
                    style: const TextStyle(fontSize: 10, fontWeight: FontWeight.w600, color: AppColors.textBody),
                  ),
                ),
              if (task.targetType != 'post')
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  decoration: BoxDecoration(
                    color: AppColors.primary.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(3),
                    border: Border.all(color: AppColors.primary.withValues(alpha: 0.35)),
                  ),
                  child: Text(
                    '${task.maxItems} bài • ${task.selectionStrategyLabel}',
                    style: const TextStyle(fontSize: 10, fontWeight: FontWeight.w600, color: AppColors.primaryLight),
                  ),
                ),
              if (task.isRecurring)
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  decoration: BoxDecoration(
                    color: AppColors.accent.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(3),
                    border: Border.all(color: AppColors.accent.withValues(alpha: 0.35)),
                  ),
                  child: Text(
                    'Lặp: ${task.recurrenceLabel}',
                    style: const TextStyle(fontSize: 10, fontWeight: FontWeight.w600, color: AppColors.accent),
                  ),
                ),
            ],
          ),
        ],
        const SizedBox(height: 6),

        if (task.targetUrl.trim().isNotEmpty)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            decoration: BoxDecoration(
              color: AppColors.inputBg,
              borderRadius: BorderRadius.circular(6),
              border: Border.all(color: AppColors.borderDark),
            ),
            child: Row(
              children: [
                const Icon(Icons.link_rounded, size: 14, color: AppColors.textDim),
                const SizedBox(width: 6),
                Expanded(
                  child: SelectableText(
                    task.targetUrl,
                    style: const TextStyle(fontSize: 11.5, fontFamily: 'monospace', color: AppColors.primaryLight),
                  ),
                ),
              ],
            ),
          ),

        if (task.isSmartClicker) ...[
          const SizedBox(height: 8),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: AppColors.sidebarBg,
              borderRadius: BorderRadius.circular(6),
              border: Border.all(color: AppColors.primary.withValues(alpha: 0.35)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Kịch bản: ${task.clickerScenarioName?.isNotEmpty == true ? task.clickerScenarioName! : '(AI tự học theo ứng dụng)'} • Loại: ${task.clickerScenarioType.toUpperCase()} • Thời lượng: ${task.clickerDurationSeconds == 0 ? 'Liên tục (tự tắt bằng tay)' : '${task.clickerDurationSeconds}s'}',
                  style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: AppColors.primaryLight),
                ),
                if (task.actions.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(
                    'Hành động: ${task.actions.map(_actionDisplayLabel).join(' • ')}',
                    style: const TextStyle(fontSize: 11, color: AppColors.textBody),
                  ),
                ],
                if (task.actions.contains('comment')) ...[
                  const SizedBox(height: 4),
                  Text(
                    task.commentStyle == 'fixed'
                        ? 'Bình luận: Xoay vòng câu mẫu cố định (0 token AI)'
                        : 'Bình luận: AI đọc bài viết/video trực tiếp & bình luận tự nhiên theo ngữ cảnh',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      color: task.commentStyle == 'fixed' ? AppColors.textMuted : AppColors.accent,
                    ),
                  ),
                ],
                if (task.clickerBroadcastAction != null && task.clickerBroadcastAction!.trim().isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(
                    'Broadcast Trigger: ${task.clickerBroadcastAction!.trim()}',
                    style: const TextStyle(fontSize: 11, fontFamily: 'monospace', color: AppColors.accentCyan),
                  ),
                ],
              ],
            ),
          ),
        ],

        if (task.isAutoReplyComment) ...[
          const SizedBox(height: 8),
          () {
            final cfg = task.autoReplyConfig;
            return Container(
              width: double.infinity,
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: AppColors.sidebarBg,
                borderRadius: BorderRadius.circular(6),
                border: Border.all(color: AppColors.accent.withValues(alpha: 0.4)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Chế độ: ${task.autoReplyModeLabel} • Nền tảng: ${cfg.platform.toUpperCase()} • Tối đa: ${task.maxItems} comment/lượt',
                    style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: AppColors.accent),
                  ),
                  if (cfg.prompt.isNotEmpty) ...[
                    const SizedBox(height: 4),
                    Text(
                      'Chỉ dẫn AI: ${cfg.prompt}',
                      style: const TextStyle(fontSize: 11, color: AppColors.textWhite),
                    ),
                  ],
                  if (cfg.templates.isNotEmpty) ...[
                    const SizedBox(height: 4),
                    Text(
                      'Mẫu / Từ khóa:\n${cfg.templates}',
                      style: const TextStyle(fontSize: 11, color: AppColors.textBody),
                    ),
                  ],
                  if (cfg.skipKeywords.isNotEmpty) ...[
                    const SizedBox(height: 4),
                    Text(
                      'Từ khóa bỏ qua: ${cfg.skipKeywords}',
                      style: const TextStyle(fontSize: 10.5, color: AppColors.textMuted),
                    ),
                  ],
                ],
              ),
            );
          }(),
        ],

        if (!task.isAutoReplyComment && task.commentContent != null && task.commentContent!.isNotEmpty) ...[
          const SizedBox(height: 10),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: AppColors.sidebarBg,
              borderRadius: BorderRadius.circular(6),
              border: Border.all(color: AppColors.borderDark),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  (task.commentStyle == 'ai_contextual' && (task.isSmartClicker || task.isChannelEngage))
                      ? 'Gợi ý phong cách bình luận cho AI:'
                      : 'Nội dung bình luận:',
                  style: const TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: AppColors.textMuted),
                ),
                const SizedBox(height: 4),
                Text(
                  task.commentContent!,
                  style: const TextStyle(fontSize: 12, color: AppColors.textWhite),
                ),
              ],
            ),
          ),
        ],

        const SizedBox(height: 12),
        // Tiến độ checkpoint & danh sách nhân vật (xanh = xong, đỏ = lỗi, xám = chờ)
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(
              'Tiến độ: ${task.completedIps.length}/${task.personaIps.length} nhân vật hoàn thành'
              '${task.failedIps.isNotEmpty ? ' • ${task.failedIps.length} lỗi' : ''}',
              style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: AppColors.textMuted),
            ),
            if (task.retryCount > 0 || task.status == 'retrying')
              Text(
                'Thử lại: ${task.retryCount}/${task.maxRetries}'
                '${task.nextRetryAt != null ? ' (lúc ${DateFormat('HH:mm').format(task.nextRetryAt!)})' : ''}',
                style: const TextStyle(fontSize: 10.5, color: AppColors.warning, fontWeight: FontWeight.bold),
              ),
          ],
        ),
        if (task.personaIps.isNotEmpty) ...[
          const SizedBox(height: 6),
          ClipRRect(
            borderRadius: BorderRadius.circular(3),
            child: LinearProgressIndicator(
              value: (task.completedIps.length / task.personaIps.length).clamp(0.0, 1.0),
              minHeight: 5,
              backgroundColor: AppColors.inputBg,
              valueColor: AlwaysStoppedAnimation<Color>(
                isCompleted
                    ? AppColors.accent
                    : (task.status == 'failed' ? AppColors.danger : AppColors.warning),
              ),
            ),
          ),
        ],
        const SizedBox(height: 8),
        Row(
          children: [
            Text(
              '${task.personaIps.length} nhân vật tham gia: ',
              style: const TextStyle(fontSize: 11.5, color: AppColors.textMuted),
            ),
            Expanded(
              child: SizedBox(
                height: 24,
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  itemCount: task.personaIps.length,
                  separatorBuilder: (context, index) => const SizedBox(width: 5),
                  itemBuilder: (context, pIdx) {
                    final key = task.personaIps[pIdx];
                    final p = _personasMap[key] ?? _personasMap[key.split('##').first];
                    final initial = (p != null && p.name.isNotEmpty) ? p.name[0].toUpperCase() : '?';
                    final isDoneP = task.completedIps.contains(key);
                    final isFailP = task.failedIps.contains(key);
                    final statusLabel = isDoneP ? 'Đã xong' : (isFailP ? 'Lỗi' : 'Chưa chạy');
                    final badgeColor = isDoneP
                        ? AppColors.accent
                        : (isFailP ? AppColors.danger : AppColors.primaryLight);
                    return Tooltip(
                      message: '${p != null ? '${p.name} (${p.ip})' : key} — $statusLabel',
                      child: CircleAvatar(
                        radius: 12,
                        backgroundColor: badgeColor.withValues(alpha: 0.2),
                        child: Text(initial, style: TextStyle(fontSize: 10, fontWeight: FontWeight.bold, color: badgeColor)),
                      ),
                    );
                  },
                ),
              ),
            ),
          ],
        ),

        if (task.resultNote != null && task.resultNote!.isNotEmpty) ...[
          const SizedBox(height: 10),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: (isCompleted
                      ? AppColors.accent
                      : (task.status == 'failed' ? AppColors.danger : AppColors.warning))
                  .withValues(alpha: 0.1),
              borderRadius: BorderRadius.circular(4),
              border: Border.all(
                color: (isCompleted
                        ? AppColors.accent
                        : (task.status == 'failed' ? AppColors.danger : AppColors.warning))
                    .withValues(alpha: 0.3),
              ),
            ),
            child: SelectableText(
              task.resultNote!,
              style: TextStyle(
                fontSize: 11.5,
                color: isCompleted
                    ? AppColors.accent
                    : (task.status == 'failed' ? AppColors.danger : AppColors.warning),
              ),
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildStatusBadge(String status, {bool isQueued = false}) {
    Color bg = AppColors.bgDark;
    Color fg = AppColors.textMuted;
    String label = 'Đang chờ';

    if (isQueued && status == 'running') {
      bg = AppColors.accentCyan.withValues(alpha: 0.16);
      fg = AppColors.accentCyan;
      label = 'Đang xếp hàng';
    } else if (status == 'running') {
      bg = AppColors.primary.withValues(alpha: 0.2);
      fg = AppColors.primaryLight;
      label = 'Đang chạy';
    } else if (status == 'retrying') {
      bg = AppColors.warning.withValues(alpha: 0.18);
      fg = AppColors.warning;
      label = 'Chờ thử lại';
    } else if (status == 'partial') {
      bg = AppColors.warning.withValues(alpha: 0.18);
      fg = AppColors.warning;
      label = 'Xong 1 phần';
    } else if (status == 'completed') {
      bg = AppColors.accent.withValues(alpha: 0.15);
      fg = AppColors.accent;
      label = 'Hoàn tất';
    } else if (status == 'failed') {
      bg = AppColors.danger.withValues(alpha: 0.15);
      fg = AppColors.danger;
      label = 'Thất bại';
    } else if (status == 'cancelled') {
      bg = AppColors.textDim.withValues(alpha: 0.15);
      fg = AppColors.textDim;
      label = 'Đã hủy';
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: fg.withValues(alpha: 0.3)),
      ),
      child: Text(
        label,
        style: TextStyle(fontSize: 10, fontWeight: FontWeight.bold, color: fg),
      ),
    );
  }

  Widget _buildFallbackAvatar(PersonaProfile p) {
    final isFemale = p.gender.toLowerCase() == 'nữ';
    return Container(
      color: isFemale
          ? Colors.pinkAccent.withValues(alpha: 0.25)
          : AppColors.accentCyan.withValues(alpha: 0.25),
      alignment: Alignment.center,
      child: Text(
        p.name.isNotEmpty ? p.name[0].toUpperCase() : '?',
        style: TextStyle(
          fontSize: 14,
          fontWeight: FontWeight.bold,
          color: isFemale ? Colors.pinkAccent : AppColors.accentCyan,
        ),
      ),
    );
  }
}

