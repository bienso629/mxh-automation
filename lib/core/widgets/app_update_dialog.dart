import 'dart:io';
import 'package:flutter/material.dart';
import '../services/app_update_service.dart';
import '../theme/app_theme.dart';
import 'app_toast.dart';
import 'tadu_dialog.dart';

/// Hiển thị hộp thoại thông báo có bản cập nhật mới kèm thanh tiến trình tải và tự động cài đặt.
Future<void> showAppUpdateDialog(
  BuildContext context, {
  required AppUpdateCheckResult checkResult,
}) {
  return showDialog<void>(
    context: context,
    barrierDismissible: !checkResult.mandatory,
    builder: (ctx) => _AppUpdateDialog(checkResult: checkResult),
  );
}

class _AppUpdateDialog extends StatefulWidget {
  final AppUpdateCheckResult checkResult;

  const _AppUpdateDialog({required this.checkResult});

  @override
  State<_AppUpdateDialog> createState() => _AppUpdateDialogState();
}

class _AppUpdateDialogState extends State<_AppUpdateDialog> {
  final AppUpdateService _updateService = AppUpdateService();
  bool _isWorking = false;
  AppUpdateDownloadProgress? _progress;
  String? _errorMsg;
  String? _infoMsg;

  Future<void> _startDownloadAndInstall() async {
    if (_isWorking) return;
    setState(() {
      _isWorking = true;
      _errorMsg = null;
      _infoMsg = null;
      _progress = const AppUpdateDownloadProgress(
        receivedBytes: 0,
        status: 'Đang chuẩn bị tải gói cập nhật...',
      );
    });

    try {
      final downloadedFile = await _updateService.downloadUpdatePackage(
        widget.checkResult,
        onProgress: (prog) {
          if (mounted) {
            setState(() => _progress = prog);
          }
        },
      );

      if (!mounted) return;
      setState(() {
        _progress = AppUpdateDownloadProgress(
          receivedBytes: downloadedFile.lengthSync(),
          totalBytes: downloadedFile.lengthSync(),
          status: 'Đang khởi chạy trình cài đặt bản mới...',
        );
      });

      final installRes = await _updateService.installDownloadedUpdate(
        downloadedFile,
        packageKind: widget.checkResult.packageKind,
        expectedVersion: widget.checkResult.latestVersion,
      );

      if (!mounted) return;
      if (installRes.started) {
        setState(() {
          _infoMsg = installRes.message;
          _isWorking = false;
        });
        AppToast.success(context, installRes.message);
        if (installRes.shouldExitApp) {
          await Future.delayed(const Duration(milliseconds: 650));
          exit(0);
        }
      } else {
        setState(() {
          _errorMsg = installRes.message;
          _isWorking = false;
        });
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _errorMsg = e.toString().replaceFirst('Exception: ', '');
        _isWorking = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final res = widget.checkResult;
    final notes = (res.releaseNotes?.trim().isNotEmpty == true)
        ? res.releaseNotes!.trim()
        : 'Bản cập nhật mới đã sẵn sàng trên Google Drive. Khuyên cập nhật để nhận các bản vá lỗi và tính năng mới nhất.';

    return TaduDialog(
      minWidth: 480,
      maxWidth: 580,
      title: Row(
        children: [
          const Icon(Icons.system_update_alt_rounded, color: AppColors.primaryLight, size: 22),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              'Có phiên bản mới ${res.displayLatestVersion}',
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Thanh so sánh phiên bản hiện tại -> phiên bản mới
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: AppColors.sidebarBg,
              borderRadius: BorderRadius.circular(6),
              border: Border.all(color: AppColors.primary.withValues(alpha: 0.45)),
            ),
            child: Row(
              children: [
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('Đang dùng', style: TextStyle(fontSize: 10.5, color: AppColors.textDim)),
                    const SizedBox(height: 2),
                    Text(
                      res.displayCurrentVersion,
                      style: const TextStyle(
                        fontFamily: 'monospace',
                        fontSize: 14,
                        fontWeight: FontWeight.bold,
                        color: AppColors.textMuted,
                      ),
                    ),
                  ],
                ),
                const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 16),
                  child: Icon(Icons.arrow_forward_rounded, size: 18, color: AppColors.primaryLight),
                ),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('Phiên bản mới', style: TextStyle(fontSize: 10.5, color: AppColors.accent)),
                    const SizedBox(height: 2),
                    Text(
                      res.displayLatestVersion,
                      style: const TextStyle(
                        fontFamily: 'monospace',
                        fontSize: 15,
                        fontWeight: FontWeight.bold,
                        color: AppColors.primaryLight,
                      ),
                    ),
                  ],
                ),
                const Spacer(),
                if (res.releaseDate != null && res.releaseDate!.isNotEmpty)
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                    decoration: BoxDecoration(
                      color: AppColors.inputBg,
                      borderRadius: BorderRadius.circular(4),
                      border: Border.all(color: AppColors.borderDark),
                    ),
                    child: Text(
                      res.releaseDate!,
                      style: const TextStyle(fontFamily: 'monospace', fontSize: 10.5, color: AppColors.textMuted),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 12),

          if (res.assetFileName != null && res.assetFileName!.isNotEmpty) ...[
            Row(
              children: [
                const Icon(Icons.inventory_2_outlined, size: 14, color: AppColors.accentCyan),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    'Gói cài đặt: ${res.assetFileName}',
                    style: const TextStyle(fontFamily: 'monospace', fontSize: 11.5, color: AppColors.accentCyan),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
          ],

          const Text(
            'Nội dung cập nhật:',
            style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: AppColors.textWhite),
          ),
          const SizedBox(height: 6),
          Container(
            width: double.infinity,
            constraints: const BoxConstraints(maxHeight: 150),
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: AppColors.inputBg,
              borderRadius: BorderRadius.circular(6),
              border: Border.all(color: AppColors.borderDark),
            ),
            child: SingleChildScrollView(
              child: Text(
                notes,
                style: const TextStyle(fontSize: 12, color: AppColors.textBody, height: 1.45),
              ),
            ),
          ),

          if (_isWorking && _progress != null) ...[
            const SizedBox(height: 14),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Expanded(
                  child: Text(
                    _progress!.status,
                    style: const TextStyle(fontSize: 11.5, color: AppColors.primaryLight, fontWeight: FontWeight.w600),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  _progress!.fraction != null
                      ? '${(_progress!.fraction! * 100).toStringAsFixed(0)}% (${_progress!.formattedSize})'
                      : _progress!.formattedSize,
                  style: const TextStyle(fontFamily: 'monospace', fontSize: 11, color: AppColors.textMuted),
                ),
              ],
            ),
            const SizedBox(height: 6),
            ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: LinearProgressIndicator(
                value: _progress!.fraction,
                minHeight: 7,
                backgroundColor: AppColors.borderDark,
                valueColor: const AlwaysStoppedAnimation<Color>(AppColors.primary),
              ),
            ),
          ],

          if (_infoMsg != null) ...[
            const SizedBox(height: 12),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: AppColors.accent.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(6),
                border: Border.all(color: AppColors.accent.withValues(alpha: 0.4)),
              ),
              child: Text(_infoMsg!, style: const TextStyle(fontSize: 11.5, color: AppColors.accent)),
            ),
          ],

          if (_errorMsg != null) ...[
            const SizedBox(height: 12),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: AppColors.danger.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(6),
                border: Border.all(color: AppColors.danger.withValues(alpha: 0.45)),
              ),
              child: Text(_errorMsg!, style: const TextStyle(fontSize: 11.5, color: AppColors.danger)),
            ),
          ],

          const SizedBox(height: 8),
          const Text(
            'Dữ liệu nhân vật, lịch trình và kho kịch bản Người dẫn đường nằm tách biệt nên được giữ nguyên 100% khi cập nhật.',
            style: TextStyle(fontSize: 10.5, color: AppColors.textDim),
          ),
        ],
      ),
      actions: [
        if (!res.mandatory && !_isWorking)
          TextButton(
            onPressed: () async {
              if (res.latestVersion != null && res.latestVersion!.isNotEmpty) {
                await _updateService.saveUpdateSettings(skippedVersion: res.latestVersion);
              }
              if (context.mounted) Navigator.pop(context);
            },
            child: const Text('Bỏ qua bản này', style: TextStyle(color: AppColors.textDim)),
          ),
        if (!_isWorking)
          TextButton(
            onPressed: () => _updateService.openDriveFolderInBrowser(res.driveFolderUrl),
            child: const Text('Mở Google Drive', style: TextStyle(color: AppColors.accentCyan)),
          ),
        if (!res.mandatory && !_isWorking)
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Để sau', style: TextStyle(color: AppColors.textMuted)),
          ),
        ElevatedButton.icon(
          onPressed: _isWorking ? null : _startDownloadAndInstall,
          icon: _isWorking
              ? const SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(strokeWidth: 2, color: Color(0xFF070B14)),
                )
              : const Icon(Icons.download_rounded, size: 16),
          label: Text(_isWorking ? 'Đang cập nhật...' : 'Tải & Cập nhật ngay'),
        ),
      ],
    );
  }
}
