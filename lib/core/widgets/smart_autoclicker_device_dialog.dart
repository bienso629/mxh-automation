import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:path/path.dart' as p;
import '../../models/clicker_knowledge_model.dart';
import '../services/database_service.dart';
import '../services/local_config_service.dart';
import '../services/smart_autoclicker_service.dart';
import '../services/smart_scenario_builder_service.dart';
import '../theme/app_theme.dart';
import 'app_toast.dart';
import 'tadu_dialog.dart';

/// Biểu tượng ứng dụng "Người dẫn đường" dùng thống nhất trên toàn bộ giao diện.
Widget buildNguoiDanDuongIcon({double size = 16, double borderRadius = 4}) {
  return ClipRRect(
    borderRadius: BorderRadius.circular(borderRadius),
    child: Image.asset(
      SmartAutoClickerService.appIconAssetPath,
      width: size,
      height: size,
      fit: BoxFit.cover,
      filterQuality: FilterQuality.medium,
      errorBuilder: (_, __, ___) => Icon(
        Icons.touch_app_rounded,
        size: size,
        color: AppColors.primaryLight,
      ),
    ),
  );
}

/// Hộp thoại quản lý Người dẫn đường trên thiết bị Android:
/// - Tab 1: Kiểm tra trạng thái, cài APK/quyền ADB, tự học & tạo kịch bản cho Facebook/TikTok/YouTube/Instagram
/// - Tab 2: Kho tri thức & kịch bản đã tự học lưu trong SQLite (tái sử dụng cho mọi AVD)
/// - Tab 3: Nhật ký hoạt động đã học và đã làm trên các phần mềm
Future<SmartAutoClickerScenario?> showSmartAutoClickerDeviceDialog(
  BuildContext context, {
  required String serial,
  String? deviceLabel,
  String? personaKey,
  String? personaName,
  bool selectionMode = false,
}) {
  return showDialog<SmartAutoClickerScenario?>(
    context: context,
    builder: (ctx) => _SmartAutoClickerDeviceDialog(
      serial: serial,
      deviceLabel: deviceLabel,
      personaKey: personaKey,
      personaName: personaName,
      selectionMode: selectionMode,
    ),
  );
}

class _SmartAutoClickerDeviceDialog extends StatefulWidget {
  final String serial;
  final String? deviceLabel;
  final String? personaKey;
  final String? personaName;
  final bool selectionMode;

  const _SmartAutoClickerDeviceDialog({
    required this.serial,
    this.deviceLabel,
    this.personaKey,
    this.personaName,
    required this.selectionMode,
  });

  @override
  State<_SmartAutoClickerDeviceDialog> createState() => _SmartAutoClickerDeviceDialogState();
}

class _SmartAutoClickerDeviceDialogState extends State<_SmartAutoClickerDeviceDialog> {
  final SmartAutoClickerService _service = SmartAutoClickerService();
  final SmartScenarioBuilderService _builderService = SmartScenarioBuilderService();
  final LocalConfigService _configService = LocalConfigService();
  final DatabaseService _dbService = DatabaseService();

  int _activeTab = 0; // 0: Thiết bị & Tự học | 1: Kho đã học | 2: Nhật ký
  bool _isBusy = true;
  String _busyMessage = 'Đang kiểm tra Người dẫn đường trên thiết bị...';
  late String _activeSerial;
  String? _resolvedApkPath;
  SmartAutoClickerDeviceReport? _report;

  String _selectedLearnPlatform = 'facebook';
  final TextEditingController _customPackageCtrl = TextEditingController();
  final TextEditingController _customScenarioNameCtrl = TextEditingController();

  List<ClickerLearnedKnowledge> _knowledgeList = const [];
  List<ClickerActivityLog> _activityLogs = const [];
  String _logPlatformFilter = 'all';

  @override
  void initState() {
    super.initState();
    _activeSerial = widget.serial;
    _refreshAll(autoSetup: false);
  }

  @override
  void dispose() {
    _customPackageCtrl.dispose();
    _customScenarioNameCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadDbData() async {
    final knowledge = await _dbService.getClickerKnowledgeList();
    final logs = await _dbService.getClickerActivityLogs(
      limit: 100,
      platform: _logPlatformFilter,
    );
    if (!mounted) return;
    setState(() {
      _knowledgeList = knowledge;
      _activityLogs = logs;
    });
  }

  Future<void> _refreshAll({required bool autoSetup}) async {
    setState(() {
      _isBusy = true;
      _busyMessage = autoSetup
          ? 'Đang kiểm tra kết nối ADB, cài APK & tự cấp quyền...'
          : 'Đang kiểm tra trạng thái và quét kịch bản trên $_activeSerial...';
    });

    final report = await _service.inspectDevice(
      serial: _activeSerial,
      autoInstallAndGrant: autoSetup,
      onStatus: (msg) {
        if (mounted) setState(() => _busyMessage = msg);
      },
    );
    final apkPath = await _service.resolveApkPath();
    final knowledge = await _dbService.getClickerKnowledgeList();
    final logs = await _dbService.getClickerActivityLogs(
      limit: 100,
      platform: _logPlatformFilter,
    );

    if (!mounted) return;
    setState(() {
      if (report.resolvedSerial != null && report.resolvedSerial!.trim().isNotEmpty) {
        _activeSerial = report.resolvedSerial!.trim();
      }
      _resolvedApkPath = apkPath;
      _report = report;
      _knowledgeList = knowledge;
      _activityLogs = logs;
      _isBusy = false;
    });
  }

  Future<void> _pickCustomApk() async {
    final res = await FilePicker.platform.pickFiles(
      dialogTitle: 'Chọn tệp Người dẫn đường APK (nhánh fDroid)',
      type: FileType.custom,
      allowedExtensions: ['apk'],
    );
    final chosen = res?.files.single.path;
    if (chosen == null || chosen.trim().isEmpty) return;

    await _configService.saveConfig({'smart_autoclicker_apk_path': chosen.trim()});
    if (!mounted) return;
    setState(() => _resolvedApkPath = chosen.trim());
    AppToast.success(context, 'Đã lưu đường dẫn APK: ${p.basename(chosen)}');
  }

  Future<void> _runAutoLearn({String? platformOverride, String? pkgOverride, String? nameOverride}) async {
    final platform = platformOverride ?? _selectedLearnPlatform;
    final explicitPkg = (pkgOverride ?? _customPackageCtrl.text).trim();
    final customName = (nameOverride ?? _customScenarioNameCtrl.text).trim();

    setState(() {
      _isBusy = true;
      _busyMessage = 'Đang tự mở $platform và học giao diện trên $_activeSerial...';
    });

    final res = await _builderService.learnAndBuildScenario(
      serial: _activeSerial,
      platform: platform,
      explicitPackage: explicitPkg.isNotEmpty ? explicitPkg : null,
      customScenarioName: customName.isNotEmpty ? customName : null,
      personaKey: widget.personaKey,
      personaName: widget.personaName,
      autoImportToDevice: true,
      onStatus: (msg) {
        if (mounted) setState(() => _busyMessage = msg);
      },
    );

    if (!mounted) return;
    if (res.success) {
      AppToast.success(context, res.message);
    } else {
      AppToast.error(context, res.message);
    }
    await _refreshAll(autoSetup: false);
  }

  Future<void> _importZipFilePath(String zipPath, {String? displayName}) async {
    final pkg = _report?.packageName;
    if (pkg == null || !_report!.hasRemoteBridge) {
      AppToast.warning(context, 'Hãy bấm "Cài APK & Cấp quyền ADB" trước khi nạp kịch bản.');
      return;
    }
    if (!File(zipPath).existsSync()) {
      AppToast.error(context, 'Không tìm thấy tệp kịch bản trên đĩa: $zipPath');
      return;
    }

    setState(() {
      _isBusy = true;
      _busyMessage = 'Đang đẩy và nạp kịch bản ${displayName ?? p.basename(zipPath)}...';
    });

    try {
      final adbExe = await _service.resolveAdbExecutable();
      final status = await _service.pushAndImportBackup(
        adbExe: adbExe,
        serial: _activeSerial,
        packageName: pkg,
        localZipPath: zipPath,
        onStatus: (msg) {
          if (mounted) setState(() => _busyMessage = msg);
        },
      );
      if (!mounted) return;
      if (status != null && status.ok) {
        AppToast.success(context, 'Đã nạp thành công ${status.successCount} kịch bản lên $_activeSerial!');
      } else {
        AppToast.error(context, 'Nạp kịch bản thất bại: ${status?.error ?? 'Không phản hồi'}');
      }
    } catch (e) {
      if (mounted) AppToast.error(context, 'Lỗi nạp kịch bản: $e');
    } finally {
      if (mounted) await _refreshAll(autoSetup: false);
    }
  }

  Future<void> _testRunScenario(SmartAutoClickerScenario scenario) async {
    final pkg = _report?.packageName;
    if (pkg == null) return;
    setState(() {
      _isBusy = true;
      _busyMessage = 'Đang chạy thử "${scenario.name}" (30 giây)...';
    });
    try {
      final adbExe = await _service.resolveAdbExecutable();
      final status = await _service.startScenario(
        adbExe: adbExe,
        serial: _activeSerial,
        packageName: pkg,
        scenarioId: scenario.id,
        scenarioName: scenario.name,
        scenarioType: scenario.type,
        autoPlay: true,
        durationSeconds: 30,
      );
      SmartAutoClickerStatus? verified = status;
      if (status != null && status.ok) {
        verified = await _service.waitForScenarioRunning(
          adbExe: adbExe,
          serial: _activeSerial,
          packageName: pkg,
          initialStatus: status,
          scenarioType: scenario.type,
        );
      }
      if (!mounted) return;
      if (SmartAutoClickerService.isScenarioConfirmedRunning(verified, scenarioType: scenario.type)) {
        AppToast.success(context, 'Đã xác nhận Người dẫn đường đang chạy "${scenario.name}" trên $_activeSerial (tự dừng sau 30s).');
      } else {
        AppToast.error(
          context,
          'Người dẫn đường chưa vào trạng thái đang chạy: ${verified?.error ?? status?.error ?? 'Chưa kích hoạt nhận diện'}',
        );
      }
    } catch (e) {
      if (mounted) AppToast.error(context, 'Lỗi chạy thử: $e');
    } finally {
      if (mounted) setState(() => _isBusy = false);
    }
  }

  Future<void> _stopCurrentScenario() async {
    final pkg = _report?.packageName;
    if (pkg == null) return;
    setState(() {
      _isBusy = true;
      _busyMessage = 'Đang dừng kịch bản trên $_activeSerial...';
    });
    try {
      final adbExe = await _service.resolveAdbExecutable();
      await _service.stopScenario(adbExe: adbExe, serial: _activeSerial, packageName: pkg);
      if (mounted) AppToast.info(context, 'Đã gửi lệnh dừng Người dẫn đường.');
    } catch (e) {
      if (mounted) AppToast.error(context, 'Lỗi dừng kịch bản: $e');
    } finally {
      if (mounted) setState(() => _isBusy = false);
    }
  }

  Widget _buildStatusPill(String label, bool ok) {
    final color = ok ? AppColors.accent : AppColors.warning;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: color.withValues(alpha: 0.4)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(ok ? Icons.check_circle_rounded : Icons.warning_amber_rounded, size: 13, color: color),
          const SizedBox(width: 4),
          Text(label, style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: color)),
        ],
      ),
    );
  }

  Widget _buildTabButton(int index, String label, IconData icon, {int? count}) {
    final selected = _activeTab == index;
    return Expanded(
      child: InkWell(
        onTap: () {
          setState(() => _activeTab = index);
          if (index != 0) _loadDbData();
        },
        borderRadius: BorderRadius.circular(5),
        child: Container(
          height: 34,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: selected ? AppColors.primary.withValues(alpha: 0.16) : Colors.transparent,
            borderRadius: BorderRadius.circular(5),
            border: Border.all(
              color: selected ? AppColors.primary.withValues(alpha: 0.5) : Colors.transparent,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 14, color: selected ? AppColors.primaryLight : AppColors.textMuted),
              const SizedBox(width: 6),
              Text(
                count != null ? '$label ($count)' : label,
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: selected ? FontWeight.bold : FontWeight.w600,
                  color: selected ? AppColors.primaryLight : AppColors.textMuted,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildDeviceAndLearnTab() {
    final report = _report;
    final scenarios = report?.scenarios ?? const <SmartAutoClickerScenario>[];

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Thông tin thiết bị & APK
        Container(
          width: double.infinity,
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: AppColors.inputBg,
            borderRadius: BorderRadius.circular(6),
            border: Border.all(color: AppColors.borderDark),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Icon(Icons.phone_android_rounded, size: 14, color: AppColors.primaryLight),
                  const SizedBox(width: 6),
                  Text(
                    'ADB Serial: $_activeSerial',
                    style: const TextStyle(fontSize: 12, fontFamily: 'monospace', color: AppColors.textWhite),
                  ),
                  const Spacer(),
                  if (report?.packageName != null)
                    Text(
                      report!.packageName!,
                      style: const TextStyle(fontSize: 10.5, fontFamily: 'monospace', color: AppColors.textMuted),
                    ),
                ],
              ),
              const SizedBox(height: 8),
              if (report != null)
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    _buildStatusPill(
                      report.installed
                          ? (report.hasRemoteBridge ? 'Đã cài + Remote Bridge' : 'Bản cũ (thiếu Remote Bridge)')
                          : 'Chưa cài APK',
                      report.installed && report.hasRemoteBridge,
                    ),
                    _buildStatusPill(
                      report.accessibilityReady ? 'Accessibility: Sẵn sàng' : 'Accessibility: Chưa bật',
                      report.accessibilityReady,
                    ),
                    _buildStatusPill(
                      report.overlayGranted ? 'Overlay: Đã cấp' : 'Overlay: Chưa cấp',
                      report.overlayGranted,
                    ),
                  ],
                ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      _resolvedApkPath != null
                          ? 'APK sẵn sàng: ${p.basename(_resolvedApkPath!)}'
                          : 'Chưa có APK cục bộ — bấm "Cài APK & Cấp quyền ADB" sẽ tự tải từ Google Drive',
                      style: TextStyle(
                        fontSize: 11,
                        color: _resolvedApkPath != null ? AppColors.textMuted : AppColors.accentCyan,
                      ),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  TextButton.icon(
                    onPressed: _isBusy ? null : _pickCustomApk,
                    icon: const Icon(Icons.folder_open_rounded, size: 14),
                    label: const Text('Chọn APK', style: TextStyle(fontSize: 11)),
                  ),
                ],
              ),
            ],
          ),
        ),

        const SizedBox(height: 10),

        // Thanh thao tác nhanh
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            ElevatedButton.icon(
              onPressed: _isBusy ? null : () => _refreshAll(autoSetup: true),
              style: ElevatedButton.styleFrom(
                backgroundColor: AppColors.primary,
                foregroundColor: const Color(0xFF070B14),
                elevation: 0,
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(4)),
              ),
              icon: const Icon(Icons.install_mobile_rounded, size: 15),
              label: const Text('Cài APK & Cấp quyền ADB', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.bold)),
            ),
            OutlinedButton.icon(
              onPressed: _isBusy ? null : () => _refreshAll(autoSetup: false),
              style: OutlinedButton.styleFrom(
                backgroundColor: AppColors.cardBg,
                foregroundColor: AppColors.textWhite,
                side: const BorderSide(color: AppColors.borderLight),
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(4)),
              ),
              icon: const Icon(Icons.refresh_rounded, size: 15, color: AppColors.accentCyan),
              label: const Text('Quét lại', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600)),
            ),
            if (report?.hasRemoteBridge == true)
              OutlinedButton.icon(
                onPressed: _isBusy ? null : _stopCurrentScenario,
                style: OutlinedButton.styleFrom(
                  backgroundColor: AppColors.danger.withValues(alpha: 0.08),
                  foregroundColor: AppColors.danger,
                  side: BorderSide(color: AppColors.danger.withValues(alpha: 0.45)),
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(4)),
                ),
                icon: const Icon(Icons.stop_circle_outlined, size: 15),
                label: const Text('Dừng ngay', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600)),
              ),
          ],
        ),

        const SizedBox(height: 12),

        // Khung Tự học giao diện & tự sinh kịch bản Smart cho Facebook, TikTok, YouTube, Instagram...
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
              const Row(
                children: [
                  Icon(Icons.auto_fix_high_rounded, size: 15, color: AppColors.primaryLight),
                  SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      'Tự học giao diện & tạo kịch bản Smart tự động',
                      style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: AppColors.textWhite),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 3),
              const Text(
                'Tự mở phần mềm trên thiết bị, quét UI + chụp màn hình, biên dịch kịch bản v25, lưu kho tri thức SQLite và nạp sẵn lên máy. Khi AI thao tác đa bước trên bất kỳ app nào (kể cả app điểm danh hay game không có XML), chuỗi thao tác cũng tự được ghi vệt và biên dịch đa tầng.',
                style: TextStyle(fontSize: 10.5, color: AppColors.textMuted),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final spec in [
                    ...SocialPlatformSpec.presets,
                    const SocialPlatformSpec(
                      id: 'custom',
                      displayName: 'App khác',
                      candidatePackages: [],
                      defaultScenarioName: 'Custom Smart Auto',
                    ),
                  ])
                    InkWell(
                      onTap: () => setState(() => _selectedLearnPlatform = spec.id),
                      borderRadius: BorderRadius.circular(4),
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
                        decoration: BoxDecoration(
                          color: _selectedLearnPlatform == spec.id
                              ? AppColors.primary.withValues(alpha: 0.16)
                              : AppColors.cardBg,
                          borderRadius: BorderRadius.circular(4),
                          border: Border.all(
                            color: _selectedLearnPlatform == spec.id
                                ? AppColors.primaryLight
                                : AppColors.borderDark,
                          ),
                        ),
                        child: Text(
                          spec.displayName,
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: _selectedLearnPlatform == spec.id ? FontWeight.bold : FontWeight.w500,
                            color: _selectedLearnPlatform == spec.id ? AppColors.primaryLight : AppColors.textBody,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: SizedBox(
                      height: 36,
                      child: TextField(
                        controller: _selectedLearnPlatform == 'custom' ? _customPackageCtrl : _customScenarioNameCtrl,
                        style: const TextStyle(fontSize: 12, color: AppColors.textWhite),
                        decoration: InputDecoration(
                          contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                          hintText: _selectedLearnPlatform == 'custom'
                              ? 'Nhập package ứng dụng (vd: com.zing.zalo)...'
                              : 'Tên kịch bản (để trống dùng mặc định: ${SocialPlatformSpec.resolve(platformOrHint: _selectedLearnPlatform).defaultScenarioName})',
                          hintStyle: const TextStyle(fontSize: 11, color: AppColors.textDim),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  SizedBox(
                    height: 36,
                    child: ElevatedButton.icon(
                      onPressed: _isBusy ? null : () => _runAutoLearn(),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: AppColors.primary,
                        foregroundColor: const Color(0xFF070B14),
                        elevation: 0,
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 0),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(4)),
                      ),
                      icon: const Icon(Icons.psychology_rounded, size: 15),
                      label: const Text('Tự học ngay', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.bold)),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),

        const SizedBox(height: 12),

        if (report?.error != null && report!.error!.isNotEmpty) ...[
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(10),
            margin: const EdgeInsets.only(bottom: 10),
            decoration: BoxDecoration(
              color: AppColors.danger.withValues(alpha: 0.1),
              borderRadius: BorderRadius.circular(6),
              border: Border.all(color: AppColors.danger.withValues(alpha: 0.35)),
            ),
            child: Text(report.error!, style: const TextStyle(fontSize: 11.5, color: AppColors.danger)),
          ),
        ],

        Text(
          'Danh sách kịch bản trên thiết bị (${scenarios.length}):',
          style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: AppColors.textWhite),
        ),
        const SizedBox(height: 6),
        if (scenarios.isEmpty)
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: AppColors.inputBg,
              borderRadius: BorderRadius.circular(6),
              border: Border.all(color: AppColors.borderDark),
            ),
            child: const Text(
              'Chưa có kịch bản nào trên thiết bị. Hãy bấm "Tự học ngay" ở trên để AI tự học giao diện và nạp kiến thức vào Người dẫn đường.',
              style: TextStyle(fontSize: 11.5, color: AppColors.textMuted),
            ),
          )
        else
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 190),
            child: ListView.separated(
              shrinkWrap: true,
              itemCount: scenarios.length,
              separatorBuilder: (_, __) => const SizedBox(height: 6),
              itemBuilder: (_, idx) {
                final s = scenarios[idx];
                final typeColor = s.isSmart ? AppColors.primaryLight : AppColors.accentCyan;
                return Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                  decoration: BoxDecoration(
                    color: AppColors.inputBg,
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(color: AppColors.borderDark),
                  ),
                  child: Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                        decoration: BoxDecoration(
                          color: typeColor.withValues(alpha: 0.15),
                          borderRadius: BorderRadius.circular(4),
                        ),
                        child: Text(
                          s.isSmart ? 'SMART' : 'DUMB',
                          style: TextStyle(fontSize: 10, fontWeight: FontWeight.bold, color: typeColor),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              s.name,
                              style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: AppColors.textWhite),
                              overflow: TextOverflow.ellipsis,
                            ),
                            Text(
                              'ID #${s.id} • ${s.itemCount} ${s.isSmart ? 'sự kiện nhận diện' : 'thao tác chạm/vuốt'}',
                              style: const TextStyle(fontSize: 10.5, color: AppColors.textMuted),
                            ),
                          ],
                        ),
                      ),
                      TextButton(
                        onPressed: () => _testRunScenario(s),
                        child: const Text('Chạy thử 30s', style: TextStyle(fontSize: 11)),
                      ),
                      if (widget.selectionMode) ...[
                        const SizedBox(width: 4),
                        ElevatedButton(
                          onPressed: () => Navigator.pop(context, s),
                          style: ElevatedButton.styleFrom(
                            backgroundColor: AppColors.primary,
                            foregroundColor: const Color(0xFF070B14),
                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                          ),
                          child: const Text('Chọn', style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold)),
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

  Widget _buildKnowledgeTab() {
    if (_knowledgeList.isEmpty) {
      return Container(
        width: double.infinity,
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: AppColors.inputBg,
          borderRadius: BorderRadius.circular(6),
          border: Border.all(color: AppColors.borderDark),
        ),
        child: const Text(
          'Kho tri thức chưa có kịch bản nào được tự học. Quay lại tab "Thiết bị & Tự học", chọn Facebook / TikTok / YouTube / Instagram rồi bấm "Tự học ngay".',
          style: TextStyle(fontSize: 12, color: AppColors.textMuted),
        ),
      );
    }

    return ConstrainedBox(
      constraints: const BoxConstraints(maxHeight: 380),
      child: ListView.separated(
        shrinkWrap: true,
        itemCount: _knowledgeList.length,
        separatorBuilder: (_, __) => const SizedBox(height: 8),
        itemBuilder: (_, idx) {
          final k = _knowledgeList[idx];
          final zipExists = File(k.scenarioZipPath).existsSync();
          return Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: AppColors.inputBg,
              borderRadius: BorderRadius.circular(6),
              border: Border.all(color: AppColors.borderDark),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                      decoration: BoxDecoration(
                        color: AppColors.primary.withValues(alpha: 0.16),
                        borderRadius: BorderRadius.circular(4),
                        border: Border.all(color: AppColors.primary.withValues(alpha: 0.4)),
                      ),
                      child: Text(
                        k.platform.toUpperCase(),
                        style: const TextStyle(fontSize: 10, fontWeight: FontWeight.bold, color: AppColors.primaryLight),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        k.scenarioName,
                        style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.bold, color: AppColors.textWhite),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    Text(
                      '${k.screenResolution} • ${k.uiLanguage}',
                      style: const TextStyle(fontSize: 10.5, fontFamily: 'monospace', color: AppColors.textMuted),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Builder(
                  builder: (_) {
                    final isMultiStepTrace = k.elements.any((e) => e.role.startsWith('step_'));
                    final stepsDesc = isMultiStepTrace
                        ? k.elements.map((e) => e.sampleText?.isNotEmpty == true ? e.sampleText! : e.role).join(' -> ')
                        : k.elements.map((e) => e.role).join(', ');
                    return Text(
                      isMultiStepTrace
                          ? 'Package: ${k.packageName} • Quy trình ${k.elements.length} tầng ($stepsDesc)'
                          : 'Package: ${k.packageName} • Đã học ${k.elements.length} mẫu nút ($stepsDesc)',
                      style: const TextStyle(fontSize: 11, color: AppColors.textBody),
                    );
                  },
                ),
                const SizedBox(height: 3),
                Text(
                  'Lượt sử dụng: ${k.usageCount} (thành công: ${k.successCount}) • Cập nhật: ${DateFormat('dd/MM HH:mm').format(k.updatedAt)}',
                  style: const TextStyle(fontSize: 10.5, color: AppColors.textDim),
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    OutlinedButton.icon(
                      onPressed: (!zipExists || _isBusy)
                          ? null
                          : () => _importZipFilePath(k.scenarioZipPath, displayName: k.scenarioName),
                      style: OutlinedButton.styleFrom(
                        backgroundColor: AppColors.cardBg,
                        foregroundColor: AppColors.textWhite,
                        side: const BorderSide(color: AppColors.borderLight),
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(4)),
                      ),
                      icon: const Icon(Icons.download_done_rounded, size: 14, color: AppColors.accent),
                      label: Text(zipExists ? 'Đồng bộ lên máy này' : 'Cần AI học lại', style: const TextStyle(fontSize: 11)),
                    ),
                    const SizedBox(width: 6),
                    OutlinedButton.icon(
                      onPressed: _isBusy
                          ? null
                          : () => _runAutoLearn(
                                platformOverride: k.platform,
                                pkgOverride: k.packageName,
                                nameOverride: k.scenarioName,
                              ),
                      style: OutlinedButton.styleFrom(
                        backgroundColor: AppColors.cardBg,
                        foregroundColor: AppColors.textWhite,
                        side: const BorderSide(color: AppColors.borderLight),
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(4)),
                      ),
                      icon: const Icon(Icons.refresh_rounded, size: 14, color: AppColors.primaryLight),
                      label: const Text('Học lại', style: TextStyle(fontSize: 11)),
                    ),
                    const Spacer(),
                    if (k.id != null)
                      IconButton(
                        tooltip: 'Xóa bản ghi tri thức này',
                        onPressed: _isBusy
                            ? null
                            : () async {
                                await _dbService.deleteClickerKnowledge(k.id!);
                                await _loadDbData();
                              },
                        icon: const Icon(Icons.delete_outline_rounded, size: 16, color: AppColors.danger),
                      ),
                  ],
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _buildLogsTab() {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final pId in <String>{
                    'all',
                    'facebook',
                    'tiktok',
                    'youtube',
                    'instagram',
                    ..._knowledgeList.map((k) => k.platform.toLowerCase()),
                    ..._activityLogs.map((l) => l.platform.toLowerCase()),
                  })
                    InkWell(
                      onTap: () async {
                        setState(() => _logPlatformFilter = pId);
                        await _loadDbData();
                      },
                      borderRadius: BorderRadius.circular(4),
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                        decoration: BoxDecoration(
                          color: _logPlatformFilter == pId
                              ? AppColors.primary.withValues(alpha: 0.16)
                              : AppColors.inputBg,
                          borderRadius: BorderRadius.circular(4),
                          border: Border.all(
                            color: _logPlatformFilter == pId ? AppColors.primaryLight : AppColors.borderDark,
                          ),
                        ),
                        child: Text(
                          pId == 'all' ? 'Tất cả' : pId.toUpperCase(),
                          style: TextStyle(
                            fontSize: 10.5,
                            fontWeight: FontWeight.w600,
                            color: _logPlatformFilter == pId ? AppColors.primaryLight : AppColors.textMuted,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
            if (_activityLogs.isNotEmpty)
              TextButton.icon(
                onPressed: () async {
                  await _dbService.clearClickerActivityLogs();
                  await _loadDbData();
                },
                icon: const Icon(Icons.delete_sweep_outlined, size: 14, color: AppColors.danger),
                label: const Text('Xóa nhật ký', style: TextStyle(fontSize: 11, color: AppColors.danger)),
              ),
          ],
        ),
        const SizedBox(height: 8),
        if (_activityLogs.isEmpty)
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: AppColors.inputBg,
              borderRadius: BorderRadius.circular(6),
              border: Border.all(color: AppColors.borderDark),
            ),
            child: const Text(
              'Chưa có nhật ký hoạt động nào. Mọi phiên tự học giao diện và chạy kịch bản trên Facebook/TikTok/... sẽ tự động lưu tại đây.',
              style: TextStyle(fontSize: 11.5, color: AppColors.textMuted),
            ),
          )
        else
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 330),
            child: ListView.separated(
              shrinkWrap: true,
              itemCount: _activityLogs.length,
              separatorBuilder: (_, __) => const SizedBox(height: 6),
              itemBuilder: (_, idx) {
                final log = _activityLogs[idx];
                final statusColor = log.status == 'success'
                    ? AppColors.accent
                    : (log.status == 'cancelled' ? AppColors.warning : AppColors.danger);
                final actionLabel = switch (log.actionType) {
                  'learn_ui' => 'AI HỌC UI',
                  'live_self_learn' => 'TỰ HỌC LIVE',
                  'ai_distill' => 'AI RÚT TRÍCH',
                  'ai_trace_learn' => 'AI HỌC QUY TRÌNH',
                  'ai_live_comment' => 'AI BÌNH LUẬN',
                  'scheduled_run' => 'CHẠY LỊCH',
                  'auto_run' => 'TỰ CHẠY AVD',
                  _ => log.actionType.toUpperCase(),
                };
                return Container(
                  padding: const EdgeInsets.all(9),
                  decoration: BoxDecoration(
                    color: AppColors.inputBg,
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(color: AppColors.borderDark),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
                            decoration: BoxDecoration(
                              color: statusColor.withValues(alpha: 0.15),
                              borderRadius: BorderRadius.circular(3),
                            ),
                            child: Text(
                              actionLabel,
                              style: TextStyle(fontSize: 9.5, fontWeight: FontWeight.bold, color: statusColor),
                            ),
                          ),
                          const SizedBox(width: 6),
                          Text(
                            log.platform.toUpperCase(),
                            style: const TextStyle(fontSize: 10, fontWeight: FontWeight.bold, color: AppColors.primaryLight),
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              log.scenarioName,
                              style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: AppColors.textWhite),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          Text(
                            DateFormat('dd/MM HH:mm:ss').format(log.createdAt),
                            style: const TextStyle(fontSize: 10, fontFamily: 'monospace', color: AppColors.textDim),
                          ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Text(log.summary, style: const TextStyle(fontSize: 11, color: AppColors.textBody)),
                      const SizedBox(height: 3),
                      Text(
                        'Thiết bị: ${log.deviceSerial}'
                        '${log.personaName != null && log.personaName!.isNotEmpty ? ' • Nhân vật: ${log.personaName}' : ''}'
                        '${log.durationSeconds > 0 ? ' • Thời lượng: ${log.durationSeconds}s' : ''}',
                        style: const TextStyle(fontSize: 10, color: AppColors.textDim),
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    return TaduDialog(
      minWidth: 600,
      maxWidth: 720,
      title: Row(
        children: [
          buildNguoiDanDuongIcon(size: 24, borderRadius: 6),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              'Người dẫn đường • ${widget.deviceLabel ?? widget.serial}',
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Thanh chuyển 3 tab đồng bộ style AppColors
          Container(
            padding: const EdgeInsets.all(3),
            decoration: BoxDecoration(
              color: AppColors.inputBg,
              borderRadius: BorderRadius.circular(6),
              border: Border.all(color: AppColors.borderDark),
            ),
            child: Row(
              children: [
                _buildTabButton(0, 'Thiết bị & Tự học', Icons.phonelink_setup_rounded),
                const SizedBox(width: 4),
                _buildTabButton(1, 'Kho đã học', Icons.psychology_alt_rounded, count: _knowledgeList.length),
                const SizedBox(width: 4),
                _buildTabButton(2, 'Nhật ký', Icons.history_rounded, count: _activityLogs.length),
              ],
            ),
          ),
          const SizedBox(height: 12),

          if (_isBusy)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: AppColors.sidebarBg,
                borderRadius: BorderRadius.circular(6),
                border: Border.all(color: AppColors.borderDark),
              ),
              child: Row(
                children: [
                  const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2, color: AppColors.primary),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(_busyMessage, style: const TextStyle(fontSize: 12, color: AppColors.textWhite)),
                  ),
                ],
              ),
            )
          else if (_activeTab == 0)
            _buildDeviceAndLearnTab()
          else if (_activeTab == 1)
            _buildKnowledgeTab()
          else
            _buildLogsTab(),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Đóng', style: TextStyle(color: AppColors.textMuted)),
        ),
      ],
    );
  }
}
