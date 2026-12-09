import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../../models/persona_profile_model.dart';
import '../../models/video_upload_log_model.dart';
import '../services/auto_video_upload_service.dart';
import '../services/database_service.dart';
import '../services/persona_service.dart';
import '../theme/app_theme.dart';
import 'app_toast.dart';
import 'tadu_dialog.dart';

/// Hộp thoại quản lý thư mục thả video tự động cho từng Profile:
/// - Chọn / mở thư mục riêng trên máy tính của profile.
/// - Bật/tắt chế độ tự động theo dõi thư mục (thả video vào là tự đăng đúng nick).
/// - Quét & đăng ngay các video đang nằm chờ và xem nhật ký video đã đăng.
Future<void> showAutoVideoUploadDialog(
  BuildContext context, {
  required PersonaProfile persona,
  required ValueChanged<PersonaProfile> onPersonaUpdated,
}) {
  return showDialog<void>(
    context: context,
    builder: (ctx) => _AutoVideoUploadDialog(
      initialPersona: persona,
      onPersonaUpdated: onPersonaUpdated,
    ),
  );
}

class _AutoVideoUploadDialog extends StatefulWidget {
  final PersonaProfile initialPersona;
  final ValueChanged<PersonaProfile> onPersonaUpdated;

  const _AutoVideoUploadDialog({
    required this.initialPersona,
    required this.onPersonaUpdated,
  });

  @override
  State<_AutoVideoUploadDialog> createState() => _AutoVideoUploadDialogState();
}

class _AutoVideoUploadDialogState extends State<_AutoVideoUploadDialog> {
  late PersonaProfile _persona;
  late bool _enabled;
  late String _platform;
  late String _execTarget;
  late bool _moveDone;
  late TextEditingController _folderCtrl;
  late TextEditingController _captionCtrl;

  int _activeTab = 0; // 0 = Cấu hình, 1 = Lịch sử video đã đăng
  bool _isSaving = false;
  bool _isLoadingLogs = false;
  int _pendingVideoCount = 0;
  List<VideoUploadLog> _logs = [];

  @override
  void initState() {
    super.initState();
    _persona = widget.initialPersona;
    _enabled = _persona.autoPostVideoEnabled;
    _platform = _persona.autoPostVideoPlatform;
    _execTarget = _persona.autoPostVideoExecutionTarget;
    _moveDone = _persona.autoPostVideoMoveDone;
    _folderCtrl = TextEditingController(
      text: AutoVideoUploadService.resolveEffectiveWatchFolder(_persona),
    );
    _captionCtrl = TextEditingController(text: _persona.autoPostVideoCaptionTemplate ?? '');
    _refreshPendingCount();
    _loadLogs();
  }

  @override
  void dispose() {
    _folderCtrl.dispose();
    _captionCtrl.dispose();
    super.dispose();
  }

  String _effectiveFolderPath() {
    final typed = _folderCtrl.text.trim();
    return typed.isNotEmpty ? typed : AutoVideoUploadService.resolveDefaultWatchFolder(_persona);
  }

  void _refreshPendingCount() {
    final dir = Directory(_effectiveFolderPath());
    final count = AutoVideoUploadService.scanPendingVideoFiles(dir).length;
    if (mounted) {
      setState(() => _pendingVideoCount = count);
    } else {
      _pendingVideoCount = count;
    }
  }

  Future<void> _loadLogs() async {
    setState(() => _isLoadingLogs = true);
    try {
      final rows = await DatabaseService().getVideoUploadLogs(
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
    final folder = _folderCtrl.text.trim();
    final caption = _captionCtrl.text.trim();
    return _persona.copyWith(
      autoPostVideoEnabled: _enabled,
      videoWatchFolder: folder.isNotEmpty ? folder : null,
      clearVideoWatchFolder: folder.isEmpty,
      autoPostVideoPlatform: _platform,
      autoPostVideoExecutionTarget: _execTarget,
      autoPostVideoCaptionTemplate: caption.isNotEmpty ? caption : null,
      clearAutoPostVideoCaptionTemplate: caption.isEmpty,
      autoPostVideoMoveDone: _moveDone,
    );
  }

  Future<PersonaProfile?> _saveConfig({bool showSuccessToast = true, bool syncWatcher = true}) async {
    setState(() => _isSaving = true);
    try {
      final updated = _buildUpdatedPersona();
      final dir = AutoVideoUploadService.ensureWatchFolderExists(updated);
      if (_folderCtrl.text.trim().isEmpty) {
        _folderCtrl.text = dir.path;
      }
      await PersonaService().updatePersona(updated);
      _persona = updated;
      widget.onPersonaUpdated(updated);

      if (syncWatcher) {
        final svc = AutoVideoUploadService();
        if (updated.autoPostVideoEnabled) {
          svc.startWatchingForPersona(updated, scanImmediately: false);
        } else {
          svc.stopWatchingForPersona(updated.effectiveEntryKey);
        }
      }

      _refreshPendingCount();
      if (mounted && showSuccessToast) {
        AppToast.success(context, 'Đã lưu cấu hình thư mục thả video cho ${updated.name}!');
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

  Future<void> _handlePickFolder() async {
    try {
      final selected = await FilePicker.platform.getDirectoryPath(
        dialogTitle: 'Chọn thư mục thả video cho ${_persona.name}',
        initialDirectory: Directory(_effectiveFolderPath()).existsSync() ? _effectiveFolderPath() : null,
      );
      if (selected != null && selected.trim().isNotEmpty && mounted) {
        setState(() {
          _folderCtrl.text = selected.trim();
        });
        _refreshPendingCount();
      }
    } catch (e) {
      if (mounted) {
        AppToast.error(context, 'Không thể mở hộp thoại chọn thư mục: $e');
      }
    }
  }

  Future<void> _handleOpenFolder() async {
    final targetPath = _effectiveFolderPath();
    final ok = await AutoVideoUploadService.openFolderInSystemExplorer(targetPath);
    _refreshPendingCount();
    if (!mounted) return;
    if (!ok) {
      AppToast.warning(context, 'Không thể tự mở thư mục. Đường dẫn: $targetPath');
    }
  }

  Future<void> _handleScanAndUploadNow() async {
    final saved = await _saveConfig(showSuccessToast: false, syncWatcher: false);
    if (saved == null || !mounted) return;
    final service = AutoVideoUploadService();
    final res = await service.scanAndUploadPendingVideos(persona: saved);
    _refreshPendingCount();
    await _loadLogs();
    if (!mounted) return;
    if (res.ok) {
      AppToast.success(context, res.summary);
    } else {
      AppToast.warning(context, res.error ?? res.summary);
    }
  }

  Future<void> _handleToggleWatching() async {
    final service = AutoVideoUploadService();
    final key = _persona.effectiveEntryKey;
    if (service.isWatching(key)) {
      setState(() => _enabled = false);
      await _saveConfig(showSuccessToast: false, syncWatcher: false);
      service.stopWatchingForPersona(key);
      if (mounted) {
        AppToast.info(context, 'Đã dừng theo dõi thư mục video của ${_persona.name}.');
      }
      return;
    }
    setState(() => _enabled = true);
    final saved = await _saveConfig(showSuccessToast: false, syncWatcher: false);
    if (saved == null || !mounted) return;
    service.startWatchingForPersona(saved, scanImmediately: true);
    AppToast.success(
      context,
      'Đã bật theo dõi thư mục video cho ${saved.name}! Thả video vào là tự đăng.',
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
    final videoSvc = context.watch<AutoVideoUploadService>();
    final state = videoSvc.stateFor(_persona.effectiveEntryKey);

    return TaduDialog(
      minWidth: 600,
      maxWidth: 700,
      title: Row(
        children: [
          Icon(
            Icons.video_library_rounded,
            size: 20,
            color: state.isWatching ? AppColors.accent : AppColors.primaryLight,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Thư mục tự động đăng video — ${_persona.name}',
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
        height: 500,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Thanh trạng thái trực tiếp + 3 nút điều khiển nhanh
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: state.isWatching
                    ? AppColors.accent.withValues(alpha: 0.1)
                    : AppColors.sidebarBg,
                borderRadius: BorderRadius.circular(6),
                border: Border.all(
                  color: state.isWatching
                      ? AppColors.accent.withValues(alpha: 0.5)
                      : AppColors.borderDark,
                ),
              ),
              child: Row(
                children: [
                  if (state.isUploading)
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
                        color: state.isWatching ? AppColors.accent : AppColors.textDim,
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
                                : (state.isWatching ? AppColors.accent : AppColors.textBody),
                          ),
                        ),
                        if (state.sessionPostedCount > 0 || state.lastScanAt != null || _pendingVideoCount > 0)
                          Text(
                            'Chờ trong thư mục: $_pendingVideoCount video'
                            '${state.sessionPostedCount > 0 ? ' • Phiên này đã đăng: ${state.sessionPostedCount}' : ''}'
                            '${state.lastScanAt != null ? ' • Quét lúc ${state.lastScanAt!.hour.toString().padLeft(2, '0')}:${state.lastScanAt!.minute.toString().padLeft(2, '0')}:${state.lastScanAt!.second.toString().padLeft(2, '0')}' : ''}',
                            style: const TextStyle(fontSize: 10, color: AppColors.textMuted),
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 6),
                  OutlinedButton.icon(
                    onPressed: _handleOpenFolder,
                    icon: const Icon(Icons.folder_open_rounded, size: 14),
                    label: const Text('Mở thư mục', style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold)),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: AppColors.accentCyan,
                      side: const BorderSide(color: AppColors.accentCyan),
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                      minimumSize: Size.zero,
                    ),
                  ),
                  const SizedBox(width: 6),
                  OutlinedButton.icon(
                    onPressed: (state.isUploading || _isSaving) ? null : _handleScanAndUploadNow,
                    icon: const Icon(Icons.bolt_rounded, size: 14),
                    label: const Text('Đăng ngay', style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold)),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: AppColors.primaryLight,
                      side: const BorderSide(color: AppColors.primary),
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                      minimumSize: Size.zero,
                    ),
                  ),
                  const SizedBox(width: 6),
                  ElevatedButton.icon(
                    onPressed: _isSaving ? null : _handleToggleWatching,
                    icon: Icon(
                      state.isWatching ? Icons.stop_rounded : Icons.play_arrow_rounded,
                      size: 15,
                    ),
                    label: Text(
                      state.isWatching ? 'Dừng' : 'Bật theo dõi',
                      style: const TextStyle(fontSize: 11, fontWeight: FontWeight.bold),
                    ),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: state.isWatching ? AppColors.danger : AppColors.accent,
                      foregroundColor: state.isWatching ? Colors.white : const Color(0xFF070B14),
                      elevation: 0,
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                      minimumSize: Size.zero,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 10),

            // Tabs
            Row(
              children: [
                _buildChoiceChip(
                  label: 'Cấu hình thư mục thả video',
                  selected: _activeTab == 0,
                  onTap: () => setState(() => _activeTab = 0),
                ),
                const SizedBox(width: 8),
                _buildChoiceChip(
                  label: 'Lịch sử video đã đăng (${_logs.length})',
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
                        'Tự động theo dõi thư mục thả video của profile này',
                        style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.bold, color: AppColors.textWhite),
                      ),
                      Text(
                        'Chép video (.mp4, .mov, .mkv...) vào thư mục -> tự tạm dừng Người dẫn đường trên đúng LDPlayer của nick -> đẩy ADB & đăng video -> tự bật lại nuôi tiếp.',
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

          const Text(
            'Thư mục thả video trên máy tính (riêng biệt cho profile này):',
            style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: AppColors.textMuted),
          ),
          const SizedBox(height: 5),
          Row(
            children: [
              Expanded(
                child: SizedBox(
                  height: 36,
                  child: TextField(
                    controller: _folderCtrl,
                    onChanged: (_) => _refreshPendingCount(),
                    style: const TextStyle(fontSize: 11.5, fontFamily: 'monospace', color: AppColors.primaryLight),
                    decoration: const InputDecoration(
                      contentPadding: EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                      hintText: 'Đường dẫn thư mục trên máy tính...',
                      hintStyle: TextStyle(fontSize: 11, color: AppColors.textDim),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 6),
              OutlinedButton.icon(
                onPressed: _handlePickFolder,
                icon: const Icon(Icons.drive_folder_upload_rounded, size: 14),
                label: const Text('Chọn', style: TextStyle(fontSize: 11)),
                style: OutlinedButton.styleFrom(
                  foregroundColor: AppColors.textWhite,
                  side: const BorderSide(color: AppColors.borderDark),
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                  minimumSize: const Size(0, 36),
                ),
              ),
              const SizedBox(width: 6),
              OutlinedButton(
                onPressed: () {
                  setState(() {
                    _folderCtrl.text = AutoVideoUploadService.resolveDefaultWatchFolder(_persona);
                  });
                  _refreshPendingCount();
                },
                style: OutlinedButton.styleFrom(
                  foregroundColor: AppColors.textMuted,
                  side: const BorderSide(color: AppColors.borderDark),
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                  minimumSize: const Size(0, 36),
                ),
                child: const Text('Mặc định', style: TextStyle(fontSize: 11)),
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
                    const Text('Nền tảng đăng video:', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: AppColors.textMuted)),
                    const SizedBox(height: 5),
                    Wrap(
                      spacing: 5,
                      runSpacing: 5,
                      children: [
                        for (final p in [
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
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('Môi trường đăng:', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: AppColors.textMuted)),
                    const SizedBox(height: 5),
                    Wrap(
                      spacing: 5,
                      runSpacing: 5,
                      children: [
                        _buildChoiceChip(
                          label: 'Tự động',
                          selected: _execTarget == 'auto',
                          onTap: () => setState(() => _execTarget = 'auto'),
                          activeColor: AppColors.accentCyan,
                        ),
                        _buildChoiceChip(
                          label: 'LDPlayer / Android',
                          selected: _execTarget == 'device',
                          onTap: () => setState(() => _execTarget = 'device'),
                          activeColor: AppColors.accentCyan,
                        ),
                        _buildChoiceChip(
                          label: 'Trình duyệt',
                          selected: _execTarget == 'browser',
                          onTap: () => setState(() => _execTarget = 'browser'),
                          activeColor: AppColors.accentCyan,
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
            'Mẫu caption mặc định (hỗ trợ `{filename}` — hoặc bỏ thêm tệp `.txt` cùng tên cạnh video để đặt caption riêng từng clip):',
            style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: AppColors.textMuted),
          ),
          const SizedBox(height: 5),
          TextField(
            controller: _captionCtrl,
            minLines: 2,
            maxLines: 3,
            style: const TextStyle(fontSize: 12, color: AppColors.textWhite),
            decoration: const InputDecoration(
              contentPadding: EdgeInsets.all(10),
              hintText: 'VD: {filename} #reels #xuhuong\nMẹo: Nếu trong thư mục có clip1.mp4 kèm clip1.txt thì hệ thống ưu tiên nội dung file clip1.txt.',
              hintStyle: TextStyle(fontSize: 10.5, color: AppColors.textDim),
            ),
          ),
          const SizedBox(height: 10),

          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(
              color: AppColors.inputBg,
              borderRadius: BorderRadius.circular(6),
              border: Border.all(color: AppColors.borderDark),
            ),
            child: Row(
              children: [
                Checkbox(
                  value: _moveDone,
                  onChanged: (v) => setState(() => _moveDone = v ?? true),
                  visualDensity: VisualDensity.compact,
                ),
                const SizedBox(width: 4),
                const Expanded(
                  child: Text(
                    'Tự động chuyển video đã đăng xong (và file .txt đi kèm) vào thư mục con `da_dang/` để giữ gọn thư mục thả video.',
                    style: TextStyle(fontSize: 11, color: AppColors.textBody),
                  ),
                ),
              ],
            ),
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
            const Expanded(
              child: Text(
                'Nhật ký video đã đăng của profile này (SQLite tự chặn đăng trùng ngay cả khi chép lại tệp cũ):',
                style: TextStyle(fontSize: 11, color: AppColors.textMuted),
              ),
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
                          await DatabaseService().clearVideoUploadLogs(personaKey: _persona.effectiveEntryKey);
                          await _loadLogs();
                          if (mounted) {
                            AppToast.info(context, 'Đã xóa lịch sử đăng video của ${_persona.name}.');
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
                        'Chưa có video nào được tự động đăng từ thư mục của profile này.',
                        style: TextStyle(fontSize: 12, color: AppColors.textDim),
                      ),
                    )
                  : ListView.separated(
                      itemCount: _logs.length,
                      separatorBuilder: (_, __) => const SizedBox(height: 6),
                      itemBuilder: (ctx, i) {
                        final log = _logs[i];
                        final ok = log.status == 'posted';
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
                                      ok ? 'ĐÃ ĐĂNG' : 'THẤT BẠI',
                                      style: TextStyle(
                                        fontSize: 9.5,
                                        fontWeight: FontWeight.bold,
                                        color: ok ? AppColors.accent : AppColors.danger,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 6),
                                  Text(
                                    '${log.platform.toUpperCase()} • ${log.executionMode == 'device' ? 'LDPlayer / Android' : 'Browser'}',
                                    style: const TextStyle(fontSize: 10, color: AppColors.accentCyan, fontFamily: 'monospace'),
                                  ),
                                  const Spacer(),
                                  Text(ts, style: const TextStyle(fontSize: 10, color: AppColors.textDim, fontFamily: 'monospace')),
                                ],
                              ),
                              const SizedBox(height: 6),
                              Text(
                                'Tệp: ${log.fileName}',
                                style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: AppColors.textWhite),
                              ),
                              if (log.caption.isNotEmpty) ...[
                                const SizedBox(height: 3),
                                Text(
                                  'Caption: ${log.caption}',
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(fontSize: 11, color: AppColors.textMuted),
                                ),
                              ],
                              if (ok && log.evidence != null && log.evidence!.isNotEmpty) ...[
                                const SizedBox(height: 3),
                                Text(
                                  'Kết quả: ${log.evidence}',
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(fontSize: 10.5, color: AppColors.textDim),
                                ),
                              ],
                              if (!ok && log.errorNote != null && log.errorNote!.isNotEmpty) ...[
                                const SizedBox(height: 3),
                                Text(
                                  'Lỗi: ${log.errorNote}',
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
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
