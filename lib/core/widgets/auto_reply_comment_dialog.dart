import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../../models/comment_reply_log_model.dart';
import '../../models/persona_profile_model.dart';
import '../services/auto_reply_comment_service.dart';
import '../services/database_service.dart';
import '../services/persona_service.dart';
import '../theme/app_theme.dart';
import 'app_toast.dart';
import 'tadu_dialog.dart';

/// Hộp thoại cấu hình, chạy ngay, bật/tắt vòng lặp tự động và xem nhật ký trả lời comment cho từng Profile.
Future<void> showAutoReplyCommentDialog(
  BuildContext context, {
  required PersonaProfile persona,
  required ValueChanged<PersonaProfile> onPersonaUpdated,
}) {
  return showDialog<void>(
    context: context,
    builder: (ctx) => _AutoReplyCommentDialog(
      initialPersona: persona,
      onPersonaUpdated: onPersonaUpdated,
    ),
  );
}

class _AutoReplyCommentDialog extends StatefulWidget {
  final PersonaProfile initialPersona;
  final ValueChanged<PersonaProfile> onPersonaUpdated;

  const _AutoReplyCommentDialog({
    required this.initialPersona,
    required this.onPersonaUpdated,
  });

  @override
  State<_AutoReplyCommentDialog> createState() => _AutoReplyCommentDialogState();
}

class _AutoReplyCommentDialogState extends State<_AutoReplyCommentDialog> {
  late PersonaProfile _persona;
  late bool _enabled;
  late String _mode;
  late String _platform;
  late String _execTarget;
  late TextEditingController _urlsCtrl;
  late TextEditingController _promptCtrl;
  late TextEditingController _templatesCtrl;
  late TextEditingController _skipKwCtrl;
  late TextEditingController _intervalCtrl;
  late TextEditingController _maxPerRunCtrl;

  int _activeTab = 0; // 0 = Cấu hình, 1 = Nhật ký
  bool _isSaving = false;
  bool _isLoadingLogs = false;
  List<CommentReplyLog> _logs = [];

  @override
  void initState() {
    super.initState();
    _persona = widget.initialPersona;
    _enabled = _persona.autoReplyCommentEnabled;
    _mode = _persona.autoReplyMode;
    _platform = _persona.autoReplyPlatform;
    _execTarget = _persona.autoReplyExecutionTarget;
    _urlsCtrl = TextEditingController(text: _persona.autoReplyTargetUrls ?? '');
    _promptCtrl = TextEditingController(text: _persona.autoReplyPrompt ?? '');
    _templatesCtrl = TextEditingController(text: _persona.autoReplyTemplates ?? '');
    _skipKwCtrl = TextEditingController(text: _persona.autoReplySkipKeywords ?? '');
    _intervalCtrl = TextEditingController(text: _persona.autoReplyIntervalMinutes.toString());
    _maxPerRunCtrl = TextEditingController(text: _persona.autoReplyMaxPerRun.toString());
    _loadLogs();
  }

  @override
  void dispose() {
    _urlsCtrl.dispose();
    _promptCtrl.dispose();
    _templatesCtrl.dispose();
    _skipKwCtrl.dispose();
    _intervalCtrl.dispose();
    _maxPerRunCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadLogs() async {
    setState(() => _isLoadingLogs = true);
    try {
      final rows = await DatabaseService().getCommentReplyLogs(
        personaKey: _persona.effectiveEntryKey,
        limit: 80,
      );
      if (mounted) {
        setState(() => _logs = rows);
      }
    } finally {
      if (mounted) {
        setState(() => _isLoadingLogs = false);
      }
    }
  }

  PersonaProfile _buildUpdatedPersona() {
    final interval = (int.tryParse(_intervalCtrl.text.trim()) ?? _persona.autoReplyIntervalMinutes).clamp(1, 1440);
    final maxPerRun = (int.tryParse(_maxPerRunCtrl.text.trim()) ?? _persona.autoReplyMaxPerRun).clamp(1, 50);
    final urls = _urlsCtrl.text.trim();
    final prompt = _promptCtrl.text.trim();
    final templates = _templatesCtrl.text.trim();
    final skipKw = _skipKwCtrl.text.trim();

    return _persona.copyWith(
      autoReplyCommentEnabled: _enabled,
      autoReplyMode: _mode,
      autoReplyPlatform: _platform,
      autoReplyExecutionTarget: _execTarget,
      autoReplyTargetUrls: urls.isNotEmpty ? urls : null,
      clearAutoReplyTargetUrls: urls.isEmpty,
      autoReplyPrompt: prompt.isNotEmpty ? prompt : null,
      clearAutoReplyPrompt: prompt.isEmpty,
      autoReplyTemplates: templates.isNotEmpty ? templates : null,
      clearAutoReplyTemplates: templates.isEmpty,
      autoReplySkipKeywords: skipKw.isNotEmpty ? skipKw : null,
      clearAutoReplySkipKeywords: skipKw.isEmpty,
      autoReplyIntervalMinutes: interval,
      autoReplyMaxPerRun: maxPerRun,
    );
  }

  Future<PersonaProfile?> _saveConfig({bool showSuccessToast = true}) async {
    if (_mode == 'template' && _templatesCtrl.text.trim().isEmpty) {
      AppToast.warning(context, 'Chế độ Mẫu & Từ khóa cần nhập ít nhất 1 dòng mẫu câu trả lời.');
      return null;
    }
    setState(() => _isSaving = true);
    try {
      final updated = _buildUpdatedPersona();
      await PersonaService().updatePersona(updated);
      _persona = updated;
      widget.onPersonaUpdated(updated);
      if (mounted && showSuccessToast) {
        AppToast.success(context, 'Đã lưu cấu hình tự động trả lời comment cho ${updated.name}!');
      }
      return updated;
    } catch (e) {
      if (mounted) {
        AppToast.error(context, 'Lỗi lưu cấu hình: $e');
      }
      return null;
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  Future<void> _handleRunOnce() async {
    final saved = await _saveConfig(showSuccessToast: false);
    if (saved == null || !mounted) return;
    final service = AutoReplyCommentService();
    final res = await service.runSingleAutoReplyCycle(persona: saved);
    await _loadLogs();
    if (!mounted) return;
    if (res.ok) {
      AppToast.success(context, res.summary);
    } else {
      AppToast.warning(context, res.error ?? res.summary);
    }
  }

  Future<void> _handleToggleMonitoring() async {
    final service = AutoReplyCommentService();
    final key = _persona.effectiveEntryKey;
    if (service.isMonitoring(key)) {
      service.stopMonitoringForPersona(key);
      if (mounted) {
        AppToast.info(context, 'Đã dừng tự động trả lời comment cho ${_persona.name}.');
      }
      return;
    }
    setState(() => _enabled = true);
    final saved = await _saveConfig(showSuccessToast: false);
    if (saved == null || !mounted) return;
    service.startMonitoringForPersona(saved, runImmediately: true);
    AppToast.success(
      context,
      'Đã bật theo dõi trả lời comment tự động mỗi ${saved.autoReplyIntervalMinutes} phút cho ${saved.name}!',
    );
  }

  Widget _buildChoiceChip({
    required String label,
    required bool selected,
    required VoidCallback onTap,
    Color activeColor = AppColors.primaryLight,
  }) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(5),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
          color: selected ? activeColor.withValues(alpha: 0.16) : AppColors.sidebarBg,
          borderRadius: BorderRadius.circular(5),
          border: Border.all(
            color: selected ? activeColor : AppColors.borderDark,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 11,
            fontWeight: selected ? FontWeight.bold : FontWeight.w500,
            color: selected ? activeColor : AppColors.textMuted,
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final autoReplySvc = context.watch<AutoReplyCommentService>();
    final state = autoReplySvc.stateFor(_persona.effectiveEntryKey);

    return TaduDialog(
      minWidth: 580,
      maxWidth: 680,
      title: Row(
        children: [
          Icon(
            Icons.quickreply_rounded,
            size: 20,
            color: state.isMonitoring ? AppColors.accent : AppColors.primaryLight,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Tự động trả lời comment — ${_persona.name}',
                  style: const TextStyle(fontSize: 14, fontWeight: FontWeight.bold),
                  overflow: TextOverflow.ellipsis,
                ),
                Text(
                  'Profile: ${_persona.effectiveEntryKey} (IP ${_persona.ip})',
                  style: const TextStyle(fontSize: 10.5, fontFamily: 'monospace', color: AppColors.textMuted),
                ),
              ],
            ),
          ),
        ],
      ),
      content: SizedBox(
        height: 490,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Thanh trạng thái trực tiếp + 2 nút điều khiển tức thì
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: state.isMonitoring
                    ? AppColors.accent.withValues(alpha: 0.1)
                    : AppColors.sidebarBg,
                borderRadius: BorderRadius.circular(6),
                border: Border.all(
                  color: state.isMonitoring
                      ? AppColors.accent.withValues(alpha: 0.5)
                      : AppColors.borderDark,
                ),
              ),
              child: Row(
                children: [
                  if (state.isRunningCycle)
                    const SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(strokeWidth: 2, color: AppColors.accent),
                    )
                  else
                    Container(
                      width: 9,
                      height: 9,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: state.isMonitoring ? AppColors.accent : AppColors.textDim,
                      ),
                    ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          state.statusMessage,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                            color: state.lastError != null
                                ? AppColors.warning
                                : (state.isMonitoring ? AppColors.accent : AppColors.textBody),
                          ),
                        ),
                        if (state.sessionRepliedCount > 0 || state.lastRunAt != null)
                          Text(
                            'Phiên này đã trả lời: ${state.sessionRepliedCount} comment'
                            '${state.lastRunAt != null ? ' • Lần quét gần nhất: ${state.lastRunAt!.hour.toString().padLeft(2, '0')}:${state.lastRunAt!.minute.toString().padLeft(2, '0')}:${state.lastRunAt!.second.toString().padLeft(2, '0')}' : ''}',
                            style: const TextStyle(fontSize: 10, color: AppColors.textMuted),
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  OutlinedButton.icon(
                    onPressed: (state.isRunningCycle || _isSaving) ? null : _handleRunOnce,
                    icon: const Icon(Icons.bolt_rounded, size: 14),
                    label: const Text('Quét ngay', style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold)),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: AppColors.primaryLight,
                      side: const BorderSide(color: AppColors.primary),
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                      minimumSize: Size.zero,
                    ),
                  ),
                  const SizedBox(width: 6),
                  ElevatedButton.icon(
                    onPressed: _isSaving ? null : _handleToggleMonitoring,
                    icon: Icon(
                      state.isMonitoring ? Icons.stop_rounded : Icons.play_arrow_rounded,
                      size: 15,
                    ),
                    label: Text(
                      state.isMonitoring ? 'Dừng tự động' : 'Bật tự động',
                      style: const TextStyle(fontSize: 11, fontWeight: FontWeight.bold),
                    ),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: state.isMonitoring ? AppColors.danger : AppColors.accent,
                      foregroundColor: state.isMonitoring ? Colors.white : const Color(0xFF070B14),
                      elevation: 0,
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                      minimumSize: Size.zero,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 10),

            // Tabs: Cấu hình | Nhật ký trả lời
            Row(
              children: [
                _buildChoiceChip(
                  label: 'Cấu hình tự động trả lời',
                  selected: _activeTab == 0,
                  onTap: () => setState(() => _activeTab = 0),
                ),
                const SizedBox(width: 8),
                _buildChoiceChip(
                  label: 'Nhật ký đã trả lời (${_logs.length})',
                  selected: _activeTab == 1,
                  onTap: () {
                    setState(() => _activeTab = 1);
                    _loadLogs();
                  },
                  activeColor: AppColors.accentCyan,
                ),
              ],
            ),
            const SizedBox(height: 10),

            Expanded(
              child: _activeTab == 0 ? _buildConfigTab() : _buildLogsTab(),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Đóng', style: TextStyle(color: AppColors.textMuted)),
        ),
        ElevatedButton.icon(
          onPressed: _isSaving ? null : () => _saveConfig(showSuccessToast: true),
          icon: _isSaving
              ? const SizedBox(
                  width: 13,
                  height: 13,
                  child: CircularProgressIndicator(strokeWidth: 1.5, color: Color(0xFF070B14)),
                )
              : const Icon(Icons.save_rounded, size: 15),
          label: Text(
            _isSaving ? 'Đang lưu...' : 'Lưu cấu hình',
            style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 12),
          ),
          style: ElevatedButton.styleFrom(
            backgroundColor: AppColors.primary,
            foregroundColor: const Color(0xFF070B14),
            elevation: 0,
          ),
        ),
      ],
    );
  }

  Widget _buildConfigTab() {
    return SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(
              color: AppColors.inputBg,
              borderRadius: BorderRadius.circular(6),
              border: Border.all(color: AppColors.borderDark),
            ),
            child: Row(
              children: [
                const Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Tự bật theo dõi khi mở Browser / Device của profile này',
                        style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.bold, color: AppColors.textWhite),
                      ),
                      Text(
                        'Hệ thống tự chống trùng trong SQLite — tuyệt đối không trả lời lặp lại cùng 1 bình luận.',
                        style: TextStyle(fontSize: 10, color: AppColors.textDim),
                      ),
                    ],
                  ),
                ),
                Switch(
                  value: _enabled,
                  onChanged: (v) => setState(() => _enabled = v),
                ),
              ],
            ),
          ),
          const SizedBox(height: 10),

          const Text('Chế độ tạo câu trả lời:', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: AppColors.textMuted)),
          const SizedBox(height: 5),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              _buildChoiceChip(
                label: 'AI ngữ cảnh (theo tính cách)',
                selected: _mode == 'ai',
                onTap: () => setState(() => _mode = 'ai'),
              ),
              _buildChoiceChip(
                label: 'Mẫu & Từ khóa (0 token)',
                selected: _mode == 'template',
                onTap: () => setState(() => _mode = 'template'),
              ),
              _buildChoiceChip(
                label: 'Kết hợp (Khớp mẫu trước -> AI)',
                selected: _mode == 'hybrid',
                onTap: () => setState(() => _mode = 'hybrid'),
              ),
            ],
          ),
          const SizedBox(height: 10),

          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('Môi trường thực thi:', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: AppColors.textMuted)),
                    const SizedBox(height: 5),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        _buildChoiceChip(
                          label: 'Tự động',
                          selected: _execTarget == 'auto',
                          onTap: () => setState(() => _execTarget = 'auto'),
                          activeColor: AppColors.accentCyan,
                        ),
                        _buildChoiceChip(
                          label: 'Trình duyệt',
                          selected: _execTarget == 'browser',
                          onTap: () => setState(() => _execTarget = 'browser'),
                          activeColor: AppColors.accentCyan,
                        ),
                        _buildChoiceChip(
                          label: 'Thiết bị Android',
                          selected: _execTarget == 'device',
                          onTap: () => setState(() => _execTarget = 'device'),
                          activeColor: AppColors.accentCyan,
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('Nền tảng ưu tiên:', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: AppColors.textMuted)),
                    const SizedBox(height: 5),
                    Wrap(
                      spacing: 5,
                      runSpacing: 5,
                      children: [
                        for (final p in [
                          ('auto', 'Tự nhận'),
                          ('facebook', 'Facebook'),
                          ('tiktok', 'TikTok'),
                          ('youtube', 'YouTube'),
                          ('instagram', 'Instagram'),
                        ])
                          _buildChoiceChip(
                            label: p.$2,
                            selected: _platform == p.$1,
                            onTap: () => setState(() => _platform = p.$1),
                            activeColor: AppColors.accent,
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),

          const Text(
            'Link bài viết / Page / Video cần theo dõi bình luận (mỗi dòng 1 link — để trống sẽ quét trang đang mở):',
            style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: AppColors.textMuted),
          ),
          const SizedBox(height: 5),
          TextField(
            controller: _urlsCtrl,
            minLines: 2,
            maxLines: 3,
            style: const TextStyle(fontSize: 11.5, fontFamily: 'monospace', color: AppColors.primaryLight),
            decoration: const InputDecoration(
              contentPadding: EdgeInsets.all(10),
              hintText: 'https://www.facebook.com/tenpage/posts/...\nhttps://www.tiktok.com/@kenh/video/...',
              hintStyle: TextStyle(fontSize: 11, color: AppColors.textDim),
            ),
          ),
          const SizedBox(height: 10),

          if (_mode == 'ai' || _mode == 'hybrid') ...[
            const Text(
              'Kịch bản / Chỉ dẫn trả lời cho AI (giọng điệu, thông tin sản phẩm, cách xưng hô...):',
              style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: AppColors.textMuted),
            ),
            const SizedBox(height: 5),
            TextField(
              controller: _promptCtrl,
              minLines: 2,
              maxLines: 3,
              style: const TextStyle(fontSize: 12, color: AppColors.textWhite),
              decoration: const InputDecoration(
                contentPadding: EdgeInsets.all(10),
                hintText: 'VD: Trả lời thân thiện, xưng em/anh, khách hỏi giá thì mời nhắn tin trực tiếp để tư vấn chi tiết.',
                hintStyle: TextStyle(fontSize: 11, color: AppColors.textDim),
              ),
            ),
            const SizedBox(height: 10),
          ],

          if (_mode == 'template' || _mode == 'hybrid') ...[
            const Text(
              'Mẫu câu & Luật từ khóa (mỗi dòng 1 mẫu; cú pháp `từ khóa 1, từ khóa 2 => Câu trả lời`, hỗ trợ `{name}`):',
              style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: AppColors.textMuted),
            ),
            const SizedBox(height: 5),
            TextField(
              controller: _templatesCtrl,
              minLines: 3,
              maxLines: 4,
              style: const TextStyle(fontSize: 11.5, color: AppColors.textBody),
              decoration: const InputDecoration(
                contentPadding: EdgeInsets.all(10),
                hintText:
                    'giá, bao nhiêu, ib => Dạ {name} kiểm tra tin nhắn giúp em để em báo giá chi tiết ạ!\nđịa chỉ, ở đâu => Dạ shop giao hàng toàn quốc, {name} nhắn tin em gửi địa chỉ nhé.\nCảm ơn {name} đã quan tâm bài viết ạ!',
                hintStyle: TextStyle(fontSize: 10.5, color: AppColors.textDim),
              ),
            ),
            const SizedBox(height: 10),
          ],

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
                      height: 36,
                      child: TextField(
                        controller: _skipKwCtrl,
                        style: const TextStyle(fontSize: 11.5, color: AppColors.textWhite),
                        decoration: const InputDecoration(
                          contentPadding: EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                          hintText: 'spam, vay vốn, tuyển cộng tác viên',
                          hintStyle: TextStyle(fontSize: 11, color: AppColors.textDim),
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
                    const Text('Chu kỳ (phút):', style: TextStyle(fontSize: 10.5, color: AppColors.textMuted)),
                    const SizedBox(height: 4),
                    SizedBox(
                      height: 36,
                      child: TextField(
                        controller: _intervalCtrl,
                        keyboardType: TextInputType.number,
                        style: const TextStyle(fontSize: 12, fontFamily: 'monospace', color: AppColors.primaryLight),
                        decoration: const InputDecoration(
                          contentPadding: EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                          hintText: '5',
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
                      height: 36,
                      child: TextField(
                        controller: _maxPerRunCtrl,
                        keyboardType: TextInputType.number,
                        style: const TextStyle(fontSize: 12, fontFamily: 'monospace', color: AppColors.accent),
                        decoration: const InputDecoration(
                          contentPadding: EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                          hintText: '5',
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
    );
  }

  Widget _buildLogsTab() {
    return Column(
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            const Text(
              'Lịch sử các bình luận profile này đã tự động trả lời (dùng để chống trả lời trùng):',
              style: TextStyle(fontSize: 11, color: AppColors.textMuted),
            ),
            Row(
              children: [
                TextButton.icon(
                  onPressed: _isLoadingLogs ? null : _loadLogs,
                  icon: const Icon(Icons.refresh_rounded, size: 14),
                  label: const Text('Làm mới', style: TextStyle(fontSize: 11)),
                ),
                TextButton.icon(
                  onPressed: _logs.isEmpty
                      ? null
                      : () async {
                          await DatabaseService().clearCommentReplyLogs(personaKey: _persona.effectiveEntryKey);
                          await _loadLogs();
                          if (mounted) {
                            AppToast.info(context, 'Đã xóa nhật ký trả lời comment của ${_persona.name}.');
                          }
                        },
                  icon: const Icon(Icons.delete_outline_rounded, size: 14, color: AppColors.danger),
                  label: const Text('Xóa lịch sử', style: TextStyle(fontSize: 11, color: AppColors.danger)),
                ),
              ],
            ),
          ],
        ),
        const SizedBox(height: 6),
        Expanded(
          child: _isLoadingLogs
              ? const Center(child: CircularProgressIndicator(color: AppColors.primary))
              : _logs.isEmpty
                  ? const Center(
                      child: Text(
                        'Chưa có bình luận nào được trả lời tự động cho profile này.',
                        style: TextStyle(fontSize: 12, color: AppColors.textDim),
                      ),
                    )
                  : ListView.separated(
                      itemCount: _logs.length,
                      separatorBuilder: (_, __) => const SizedBox(height: 6),
                      itemBuilder: (ctx, i) {
                        final log = _logs[i];
                        final ok = log.status == 'replied';
                        final ts =
                            '${log.createdAt.day.toString().padLeft(2, '0')}/${log.createdAt.month.toString().padLeft(2, '0')} '
                            '${log.createdAt.hour.toString().padLeft(2, '0')}:${log.createdAt.minute.toString().padLeft(2, '0')}';
                        return Container(
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            color: AppColors.inputBg,
                            borderRadius: BorderRadius.circular(6),
                            border: Border.all(
                              color: ok
                                  ? AppColors.accent.withValues(alpha: 0.35)
                                  : AppColors.danger.withValues(alpha: 0.4),
                            ),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                    decoration: BoxDecoration(
                                      color: (ok ? AppColors.accent : AppColors.danger).withValues(alpha: 0.16),
                                      borderRadius: BorderRadius.circular(4),
                                    ),
                                    child: Text(
                                      ok ? 'ĐÃ TRẢ LỜI' : 'THẤT BẠI',
                                      style: TextStyle(
                                        fontSize: 9.5,
                                        fontWeight: FontWeight.bold,
                                        color: ok ? AppColors.accent : AppColors.danger,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 6),
                                  Text(
                                    '${log.platform.toUpperCase()} • ${log.executionMode == 'device' ? 'Android' : 'Browser'}',
                                    style: const TextStyle(fontSize: 10, color: AppColors.accentCyan, fontFamily: 'monospace'),
                                  ),
                                  const Spacer(),
                                  Text(ts, style: const TextStyle(fontSize: 10, color: AppColors.textDim, fontFamily: 'monospace')),
                                ],
                              ),
                              const SizedBox(height: 6),
                              Text(
                                '${log.commentAuthor.isNotEmpty ? log.commentAuthor : 'Người dùng'}: "${log.commentText}"',
                                style: const TextStyle(fontSize: 11.5, color: AppColors.textMuted),
                              ),
                              const SizedBox(height: 4),
                              Text(
                                '-> ${_persona.name}: ${log.replyText}',
                                style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: AppColors.textWhite),
                              ),
                              if (log.errorNote != null && log.errorNote!.isNotEmpty) ...[
                                const SizedBox(height: 3),
                                Text(
                                  'Ghi chú lỗi: ${log.errorNote}',
                                  style: const TextStyle(fontSize: 10.5, color: AppColors.danger),
                                ),
                              ],
                            ],
                          ),
                        );
                      },
                    ),
        ),
      ],
    );
  }
}
