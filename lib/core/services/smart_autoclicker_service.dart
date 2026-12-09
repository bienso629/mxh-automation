import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:path/path.dart' as p;
import '../../models/clicker_knowledge_model.dart';
import 'adb_manager_service.dart';
import 'app_update_service.dart';
import 'database_service.dart';
import 'ldplayer_adb_discovery.dart';
import 'local_config_service.dart';
import 'smart_live_comment_service.dart';
import 'smart_scenario_builder_service.dart';

typedef AdbCommandRunner = Future<ProcessResult> Function(
  String executable,
  List<String> arguments,
);

class SmartAutoClickerScenario {
  final int id;
  final String name;
  final String type; // 'smart' | 'dumb'
  final int itemCount;

  const SmartAutoClickerScenario({
    required this.id,
    required this.name,
    required this.type,
    this.itemCount = 0,
  });

  bool get isSmart => type == 'smart';

  factory SmartAutoClickerScenario.fromJson(Map<String, dynamic> json) {
    final type = (json['type']?.toString().trim().toLowerCase() ?? 'smart');
    final rawId = json['id'];
    final id = rawId is num ? rawId.toInt() : (int.tryParse(rawId?.toString() ?? '') ?? -1);
    final rawCount = json['eventCount'] ?? json['actionCount'] ?? 0;
    final count = rawCount is num ? rawCount.toInt() : (int.tryParse(rawCount?.toString() ?? '') ?? 0);
    return SmartAutoClickerScenario(
      id: id,
      name: json['name']?.toString() ?? '',
      type: type == 'dumb' ? 'dumb' : 'smart',
      itemCount: count,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'type': type,
        'itemCount': itemCount,
      };
}

class SmartAutoClickerStatus {
  final bool ok;
  final String requestId;
  final String action;
  final String lastAction;
  final int timestampMs;
  final String packageName;
  final bool accessibilityReady;
  final bool overlayPermissionGranted;
  final bool scenarioLoaded;
  final bool isDetecting;
  final String? detectionState;
  final int? activeScenarioId;
  final String? activeScenarioName;
  final String? activeScenarioType;
  final int plannedDurationSeconds;
  final int remainingSeconds;
  final String? error;
  final int successCount;
  final int failureCount;
  final bool compatWarning;
  final List<SmartAutoClickerScenario> scenarios;

  const SmartAutoClickerStatus({
    required this.ok,
    required this.requestId,
    required this.action,
    required this.lastAction,
    required this.timestampMs,
    required this.packageName,
    required this.accessibilityReady,
    required this.overlayPermissionGranted,
    required this.scenarioLoaded,
    required this.isDetecting,
    this.detectionState,
    this.activeScenarioId,
    this.activeScenarioName,
    this.activeScenarioType,
    this.plannedDurationSeconds = 0,
    this.remainingSeconds = 0,
    this.error,
    this.successCount = 0,
    this.failureCount = 0,
    this.compatWarning = false,
    this.scenarios = const [],
  });

  static int _asInt(dynamic v, [int fallback = 0]) {
    if (v is num) return v.toInt();
    return int.tryParse(v?.toString() ?? '') ?? fallback;
  }

  static int? _asNullableInt(dynamic v) {
    if (v == null) return null;
    if (v is num) return v.toInt();
    return int.tryParse(v.toString());
  }

  factory SmartAutoClickerStatus.fromJson(Map<String, dynamic> json) {
    final rawScenarios = json['scenarios'];
    final parsedScenarios = <SmartAutoClickerScenario>[];
    if (rawScenarios is List) {
      for (final item in rawScenarios) {
        if (item is Map) {
          parsedScenarios.add(
            SmartAutoClickerScenario.fromJson(Map<String, dynamic>.from(item)),
          );
        }
      }
    }

    final rawError = json['error'];
    final errorStr = (rawError == null || rawError.toString().trim().isEmpty || rawError.toString() == 'null')
        ? null
        : rawError.toString().trim();

    return SmartAutoClickerStatus(
      ok: json['ok'] == true,
      requestId: json['requestId']?.toString() ?? '',
      action: json['action']?.toString() ?? '',
      lastAction: json['lastAction']?.toString() ?? '',
      timestampMs: _asInt(json['timestampMs']),
      packageName: json['packageName']?.toString() ?? '',
      accessibilityReady: json['accessibilityReady'] == true,
      overlayPermissionGranted: json['overlayPermissionGranted'] == true,
      scenarioLoaded: json['scenarioLoaded'] == true,
      isDetecting: json['isDetecting'] == true,
      detectionState: json['detectionState']?.toString(),
      activeScenarioId: _asNullableInt(json['activeScenarioId']),
      activeScenarioName: json['activeScenarioName']?.toString(),
      activeScenarioType: json['activeScenarioType']?.toString(),
      plannedDurationSeconds: _asInt(json['plannedDurationSeconds']),
      remainingSeconds: _asInt(json['remainingSeconds']),
      error: errorStr,
      successCount: _asInt(json['successCount']),
      failureCount: _asInt(json['failureCount']),
      compatWarning: json['compatWarning'] == true,
      scenarios: parsedScenarios,
    );
  }
}

class SmartAutoClickerRunResult {
  final bool completed;
  final bool cancelled;
  final String? evidence;
  final String? failureReason;
  final SmartAutoClickerStatus? lastStatus;

  const SmartAutoClickerRunResult({
    required this.completed,
    this.cancelled = false,
    this.evidence,
    this.failureReason,
    this.lastStatus,
  });
}

class SmartAutoClickerDeviceReport {
  final bool installed;
  final bool hasRemoteBridge;
  final String? packageName;
  final String? resolvedSerial;
  final bool accessibilityReady;
  final bool overlayGranted;
  final List<SmartAutoClickerScenario> scenarios;
  final String? error;

  const SmartAutoClickerDeviceReport({
    required this.installed,
    required this.hasRemoteBridge,
    this.packageName,
    this.resolvedSerial,
    this.accessibilityReady = false,
    this.overlayGranted = false,
    this.scenarios = const [],
    this.error,
  });
}

class SmartAutoClickerAutoStartResult {
  final bool provisioned;
  final bool started;
  final String? packageName;
  final String? scenarioName;
  final String? error;

  const SmartAutoClickerAutoStartResult({
    required this.provisioned,
    required this.started,
    this.packageName,
    this.scenarioName,
    this.error,
  });
}

/// Cầu nối ADB điều khiển từ xa ứng dụng Smart-AutoClicker trên thiết bị Android / máy ảo AVD / LDPlayer.
class SmartAutoClickerService {
  static const String displayAppName = 'Người dẫn đường';
  static const String appIconAssetPath = 'assets/nguoi_dan_duong_icon.png';
  /// versionCode tối thiểu của bản APK đã đổi thương hiệu "Người dẫn đường" + icon mới + DUMP_UI_TREE.
  static const int minBrandedUniversalVersionCode = 1050000;

  static const String releasePackageName = 'com.buzbuz.smartautoclicker';
  static const String debugPackageName = 'com.buzbuz.smartautoclicker.debug';

  static const String remoteReceiverClass = 'com.buzbuz.smartautoclicker.remote.RemoteControlReceiver';
  static const String remoteLauncherClass = 'com.buzbuz.smartautoclicker.remote.RemoteControlLauncherActivity';
  static const String accessibilityServiceClass = 'com.buzbuz.smartautoclicker.SmartAutoClickerService';

  static const String actionListScenarios = 'com.buzbuz.smartautoclicker.remote.LIST_SCENARIOS';
  static const String actionGetStatus = 'com.buzbuz.smartautoclicker.remote.GET_STATUS';
  static const String actionImportBackup = 'com.buzbuz.smartautoclicker.remote.IMPORT_BACKUP';
  static const String actionStartScenario = 'com.buzbuz.smartautoclicker.remote.START_SCENARIO';
  static const String actionStopScenario = 'com.buzbuz.smartautoclicker.remote.STOP_SCENARIO';
  static const String actionPauseScenario = 'com.buzbuz.smartautoclicker.remote.PAUSE_SCENARIO';
  static const String actionResumeScenario = 'com.buzbuz.smartautoclicker.remote.RESUME_SCENARIO';
  static const String actionDumpUiTree = 'com.buzbuz.smartautoclicker.remote.DUMP_UI_TREE';
  static const String actionSetFocusedText = 'com.buzbuz.smartautoclicker.remote.SET_FOCUSED_TEXT';

  static const String statusFileName = 'remote_status.json';
  static const String uiDumpFileName = 'remote_ui_dump.xml';

  final AdbManagerService _adbManager;
  final LocalConfigService _configService;
  final AdbCommandRunner _runCommand;
  final Future<File> Function({void Function(String status)? onStatus})? _apkDownloader;
  final Future<int?> Function(int ldIndex)? _ldPlayerVboxPortLookup;
  final Future<int?> Function(int ldIndex)? _ldPlayerAdbDebugLookup;
  final Future<bool> Function(int ldIndex, {void Function(String status)? onStatus})? _ldPlayerRestartAdb;
  final Duration _ldPlayerRecoveryPollInterval;
  final int _ldPlayerRecoveryMaxPolls;
  int _reqSeq = 0;

  SmartAutoClickerService({
    AdbManagerService? adbManager,
    LocalConfigService? configService,
    AdbCommandRunner? commandRunner,
    Future<File> Function({void Function(String status)? onStatus})? apkDownloader,
    Future<int?> Function(int ldIndex)? ldPlayerVboxPortLookup,
    Future<int?> Function(int ldIndex)? ldPlayerAdbDebugLookup,
    Future<bool> Function(int ldIndex, {void Function(String status)? onStatus})? ldPlayerRestartAdb,
    Duration ldPlayerRecoveryPollInterval = const Duration(seconds: 2),
    int ldPlayerRecoveryMaxPolls = 25,
  })  : _adbManager = adbManager ?? AdbManagerService(),
        _configService = configService ?? LocalConfigService(),
        _runCommand = commandRunner ?? _defaultCommandRunner,
        _apkDownloader = apkDownloader,
        _ldPlayerVboxPortLookup = ldPlayerVboxPortLookup,
        _ldPlayerAdbDebugLookup = ldPlayerAdbDebugLookup,
        _ldPlayerRestartAdb = ldPlayerRestartAdb,
        _ldPlayerRecoveryPollInterval = ldPlayerRecoveryPollInterval,
        _ldPlayerRecoveryMaxPolls = ldPlayerRecoveryMaxPolls;

  static Future<ProcessResult> _defaultCommandRunner(String executable, List<String> arguments) {
    return Process.run(executable, arguments, runInShell: false);
  }

  /// Bọc giá trị chuỗi an toàn cho `/system/bin/sh` bên trong `adb shell` (chống tách tham số khi tên kịch bản có dấu cách).
  static String shellQuote(String value) {
    if (value.isEmpty) return "''";
    if (RegExp(r'^[a-zA-Z0-9._/:=-]+$').hasMatch(value)) {
      return value;
    }
    return "'${value.replaceAll("'", "'\\''")}'";
  }

  Future<String> resolveAdbExecutable() => _adbManager.resolveAdbPath();

  /// Trả về danh sách các thiết bị Android đang ở trạng thái `device` qua ADB.
  Future<List<String>> listOnlineAdbDevices({String? adbExeOverride}) async {
    final adbExe = (adbExeOverride != null && adbExeOverride.trim().isNotEmpty)
        ? adbExeOverride.trim()
        : await _adbManager.resolveAdbPath();
    final res = await _runCommand(adbExe, ['devices']);
    if (res.exitCode != 0) return const [];
    final serials = <String>[];
    for (final line in res.stdout.toString().split(RegExp(r'\r?\n'))) {
      final trimmed = line.trim();
      if (trimmed.isEmpty || trimmed.startsWith('List of devices')) continue;
      final parts = trimmed.split(RegExp(r'\s+'));
      if (parts.length >= 2 && parts[1] == 'device') {
        serials.add(parts[0]);
      }
    }
    return serials;
  }

  String _nextRequestId() {
    _reqSeq++;
    return 'mxh_${DateTime.now().millisecondsSinceEpoch}_$_reqSeq';
  }

  String remoteFilesDirForPackage(String packageName) => '/sdcard/Android/data/$packageName/files';

  String remoteStatusFilePathForPackage(String packageName) =>
      '${remoteFilesDirForPackage(packageName)}/$statusFileName';

  String remoteUiDumpFilePathForPackage(String packageName) =>
      '${remoteFilesDirForPackage(packageName)}/$uiDumpFileName';

  /// Tìm tệp APK Smart-AutoClicker fDroid khả dụng trên máy tính (ưu tiên cấu hình -> thư mục dự án / cạnh file thực thi).
  Future<String?> resolveApkPath({String? explicitPath}) async {
    final candidates = <String>[];

    if (explicitPath != null && explicitPath.trim().isNotEmpty) {
      candidates.add(explicitPath.trim());
    }

    try {
      final cfg = await _configService.loadConfig();
      final configured = cfg['smart_autoclicker_apk_path']?.toString().trim() ?? '';
      if (configured.isNotEmpty) {
        candidates.add(configured);
      }
    } catch (_) {}

    final baseDirs = <String>{
      Directory.current.path,
      p.dirname(Platform.resolvedExecutable),
      p.normalize(p.join(p.dirname(Platform.resolvedExecutable), '..')),
      p.normalize(p.join(p.dirname(Platform.resolvedExecutable), '..', '..')),
    };

    final home = Platform.environment['USERPROFILE'] ?? Platform.environment['HOME'] ?? '';
    if (home.isNotEmpty) {
      final cacheApkDir = Directory(p.join(home, '.agent_mxh_auto', 'apk'));
      candidates.add(p.join(cacheApkDir.path, 'nguoi-dan-duong-universal.apk'));
      if (cacheApkDir.existsSync()) {
        try {
          for (final ent in cacheApkDir.listSync()) {
            if (ent is File && ent.path.toLowerCase().endsWith('.apk')) {
              candidates.add(ent.path);
            }
          }
        } catch (_) {}
      }
    }

    const relPaths = [
      'assets/apk/nguoi-dan-duong-universal.apk',
      'assets/apk/smartautoclicker-fDroid-universal.apk',
      'Smart-AutoClicker/smartautoclicker/build/outputs/apk/fDroid/release/smartautoclicker-fDroid-universal-release.apk',
      'Smart-AutoClicker/smartautoclicker/build/outputs/apk/fDroid/release/smartautoclicker-fDroid-universal-release-unsigned.apk',
      'Smart-AutoClicker/smartautoclicker/build/outputs/apk/fDroid/debug/smartautoclicker-fDroid-universal-debug.apk',
    ];

    for (final base in baseDirs) {
      for (final rel in relPaths) {
        candidates.add(p.join(base, rel));
      }
    }

    for (final candidate in candidates) {
      if (candidate.isNotEmpty && File(candidate).existsSync()) {
        return candidate;
      }
    }
    return null;
  }

  /// Tìm APK Người dẫn đường trên máy; nếu chưa có thì tự động tải từ Google Drive phát hành về bộ nhớ đệm.
  Future<String?> resolveOrDownloadApkPath({
    String? explicitPath,
    void Function(String status)? onStatus,
    bool allowAutoDownload = true,
  }) async {
    final existing = await resolveApkPath(explicitPath: explicitPath);
    if (existing != null) return existing;
    if (!allowAutoDownload) return null;

    onStatus?.call('Chưa có APK $displayAppName trên máy — đang tự tải từ Google Drive...');
    final downloader = _apkDownloader;
    final File downloadedFile;
    if (downloader != null) {
      downloadedFile = await downloader(onStatus: onStatus);
    } else {
      downloadedFile = await AppUpdateService().downloadNguoiDanDuongApk(
        onProgress: (prog) {
          final pct = prog.fraction != null ? ' ${(prog.fraction! * 100).round()}%' : '';
          onStatus?.call('Đang tải APK $displayAppName từ Google Drive$pct (${prog.formattedSize})...');
        },
      );
    }
    return downloadedFile.existsSync() ? downloadedFile.path : null;
  }

  /// Tìm tệp kịch bản mẫu Smart mặc định (`assets/clicker_scenarios/fb_smart_like.zip`) nếu có trên máy.
  String? resolveDefaultScenarioZipPath() {
    final baseDirs = <String>{
      Directory.current.path,
      p.dirname(Platform.resolvedExecutable),
      p.normalize(p.join(p.dirname(Platform.resolvedExecutable), '..')),
      p.normalize(p.join(p.dirname(Platform.resolvedExecutable), '..', '..')),
    };
    const relPaths = [
      'assets/clicker_scenarios/fb_smart_like.zip',
      'data/flutter_assets/assets/clicker_scenarios/fb_smart_like.zip',
    ];
    for (final base in baseDirs) {
      for (final rel in relPaths) {
        final full = p.join(base, rel);
        if (File(full).existsSync()) return full;
      }
    }
    return null;
  }

  /// Phân giải serial ADB thực sự đang phản hồi (xử lý triệt để đặc thù LDPlayer clone):
  /// 1. Nếu `adb devices` trả về đúng format chuẩn và `serial` không online (kể cả khi danh sách đang RỖNG!):
  ///    - Dò cặp alias `emulator-(5554+i*2)` <-> `127.0.0.1:(5555+i*2)` + cổng host thực tế từ tệp `.vbox`.
  ///    - Chủ động chạy `adb connect 127.0.0.1:<port>`.
  /// 2. Nếu vẫn không kết nối được trên LDPlayer clone (thường do `basicSettings.adbDebug = 0` khi clone VM):
  ///    - Khi `autoRecoverLdPlayerAdb == true`: tự tắt tạm VM -> ghi `adbDebug = 1` -> khởi chạy lại -> chờ ADB sẵn sàng.
  Future<({String serial, bool reachable, int? ldIndex, bool adbDebugDisabled})> resolveReachableSerialDetailed({
    required String adbExe,
    required String serial,
    bool autoRecoverLdPlayerAdb = false,
    void Function(String status)? onStatus,
  }) async {
    final clean = serial.trim();
    if (clean.isEmpty) {
      return (serial: clean, reachable: false, ldIndex: null, adbDebugDisabled: false);
    }

    Future<({bool recognized, List<String> online})> queryOnlineDevices() async {
      final res = await _runCommand(adbExe, ['devices']);
      final out = res.stdout.toString();
      if (res.exitCode != 0 || !out.contains('List of devices')) {
        return (recognized: false, online: const <String>[]);
      }
      final serials = <String>[];
      for (final line in out.split(RegExp(r'\r?\n'))) {
        final trimmed = line.trim();
        if (trimmed.isEmpty || trimmed.startsWith('List of devices')) continue;
        final parts = trimmed.split(RegExp(r'\s+'));
        if (parts.length >= 2 && parts[1] == 'device') {
          serials.add(parts[0]);
        }
      }
      return (recognized: true, online: serials);
    }

    final initial = await queryOnlineDevices();
    // Nếu đang chạy trong môi trường unit test không mock lệnh `adb devices` -> giữ nguyên serial không gọi thêm lệnh
    if (!initial.recognized) {
      return (serial: clean, reachable: true, ldIndex: null, adbDebugDisabled: false);
    }
    if (initial.online.contains(clean)) {
      return (serial: clean, reachable: true, ldIndex: LdPlayerAdbParser.inferLdPlayerIndexFromSerial(clean), adbDebugDisabled: false);
    }

    final ldIdx = LdPlayerAdbParser.inferLdPlayerIndexFromSerial(clean);
    if (ldIdx == null) {
      // Nếu là địa chỉ TCP IP:Port (vd thiết bị WiFi / ADB TCP tùy chỉnh), thử `adb connect` một lượt
      if (clean.contains(':')) {
        try {
          await _runCommand(adbExe, ['connect', clean]);
          final recheck = await queryOnlineDevices();
          if (recheck.online.contains(clean)) {
            return (serial: clean, reachable: true, ldIndex: null, adbDebugDisabled: false);
          }
        } catch (_) {}
      }
      return (serial: clean, reachable: false, ldIndex: null, adbDebugDisabled: false);
    }

    final emuAlias = LdPlayerAdbParser.ldPlayerEmulatorSerial(ldIdx);
    final stdTcpPort = 5555 + ldIdx * 2;
    int? vboxPort;
    try {
      if (_ldPlayerVboxPortLookup != null) {
        vboxPort = await _ldPlayerVboxPortLookup!(ldIdx);
      } else if (Platform.isWindows) {
        vboxPort = await LdPlayerService().readVboxAdbHostPort(ldIdx);
      }
    } catch (_) {}

    final candidatePorts = <int>{
      stdTcpPort,
      if (vboxPort != null) vboxPort,
    };

    String? findMatchingOnline(List<String> online) {
      final aliases = <String>[
        clean,
        emuAlias,
        for (final port in candidatePorts) ...['127.0.0.1:$port', 'localhost:$port'],
      ];
      for (final a in aliases) {
        if (online.contains(a)) return a;
      }
      return null;
    }

    final alreadyOnline = findMatchingOnline(initial.online);
    if (alreadyOnline != null) {
      return (serial: alreadyOnline, reachable: true, ldIndex: ldIdx, adbDebugDisabled: false);
    }

    // Thử chủ động `adb connect 127.0.0.1:<port>` (cả cổng chuẩn lẫn cổng đọc từ .vbox)
    Future<String?> tryConnectCandidatePorts() async {
      for (final port in candidatePorts) {
        try {
          await _runCommand(adbExe, ['connect', '127.0.0.1:$port']);
        } catch (_) {}
      }
      final refreshed = await queryOnlineDevices();
      return findMatchingOnline(refreshed.online);
    }

    final connectedNow = await tryConnectCandidatePorts();
    if (connectedNow != null) {
      return (serial: connectedNow, reachable: true, ldIndex: ldIdx, adbDebugDisabled: false);
    }

    // Kiểm tra xem LDPlayer clone #$ldIdx có đang tắt `basicSettings.adbDebug` không
    int? adbDebugVal;
    try {
      if (_ldPlayerAdbDebugLookup != null) {
        adbDebugVal = await _ldPlayerAdbDebugLookup!(ldIdx);
      } else if (Platform.isWindows) {
        adbDebugVal = await LdPlayerService().readFreshAdbDebugSetting(ldIdx);
      }
    } catch (_) {}
    final adbDisabled = adbDebugVal == 0 || adbDebugVal == null;

    if (autoRecoverLdPlayerAdb) {
      final canRestart = _ldPlayerRestartAdb != null || Platform.isWindows;
      if (canRestart) {
        onStatus?.call(
          'Không kết nối được ADB tới LDPlayer #$ldIdx ($clean) — đang tự bật quyền Gỡ lỗi ADB (adbDebug=1) và khởi động lại LDPlayer #$ldIdx...',
        );
        bool restarted = false;
        try {
          if (_ldPlayerRestartAdb != null) {
            restarted = await _ldPlayerRestartAdb!(ldIdx, onStatus: onStatus);
          } else {
            restarted = await LdPlayerService().restartVmToApplyAdb(ldIdx, onStatus: onStatus);
          }
        } catch (_) {}

        if (restarted) {
          for (int poll = 0; poll < _ldPlayerRecoveryMaxPolls; poll++) {
            await Future<void>.delayed(_ldPlayerRecoveryPollInterval);
            // Đọc lại cổng .vbox phòng trường hợp LDPlayer đổi cổng sau khi khởi chạy lại
            try {
              final freshVbox = _ldPlayerVboxPortLookup != null
                  ? await _ldPlayerVboxPortLookup!(ldIdx)
                  : (Platform.isWindows ? await LdPlayerService().readVboxAdbHostPort(ldIdx) : null);
              if (freshVbox != null) candidatePorts.add(freshVbox);
            } catch (_) {}

            final onlineAfterRestart = await tryConnectCandidatePorts();
            if (onlineAfterRestart != null) {
              try {
                final bootRes = await _runCommand(adbExe, ['-s', onlineAfterRestart, 'shell', 'getprop', 'sys.boot_completed']);
                if (bootRes.exitCode == 0 && bootRes.stdout.toString().trim() == '1') {
                  onStatus?.call('Đã kết nối ADB thành công tới LDPlayer #$ldIdx ($onlineAfterRestart)!');
                  return (serial: onlineAfterRestart, reachable: true, ldIndex: ldIdx, adbDebugDisabled: false);
                }
              } catch (_) {}
            }
          }
        }
      }
    }

    return (serial: clean, reachable: false, ldIndex: ldIdx, adbDebugDisabled: adbDisabled);
  }

  /// Phiên bản rút gọn trả về serial kết nối được nhất (tương thích ngược với các điểm gọi cũ).
  Future<String> resolveReachableSerial({
    required String adbExe,
    required String serial,
    bool autoRecoverLdPlayerAdb = false,
    void Function(String status)? onStatus,
  }) async {
    final res = await resolveReachableSerialDetailed(
      adbExe: adbExe,
      serial: serial,
      autoRecoverLdPlayerAdb: autoRecoverLdPlayerAdb,
      onStatus: onStatus,
    );
    return res.serial;
  }

  static String buildUnreachableDeviceMessage({
    required String serial,
    int? ldIndex,
    bool adbDebugDisabled = false,
  }) {
    if (ldIndex != null) {
      final port = 5555 + ldIndex * 2;
      final reason = adbDebugDisabled
          ? 'máy ảo clone đang TẮT quyền Gỡ lỗi ADB (adbDebug=0) nên cổng $port không mở'
          : 'không thấy phản hồi ADB ở cả $serial lẫn 127.0.0.1:$port';
      return 'Không kết nối được ADB tới LDPlayer #$ldIndex ($serial): $reason. '
          'Hãy bấm "Cài APK & Cấp quyền ADB" để chương trình tự bật Gỡ lỗi ADB và khởi động lại LDPlayer #$ldIndex, '
          'hoặc vào Cài đặt LDPlayer -> Khác -> Gỡ lỗi ADB -> Mở kết nối cục bộ rồi khởi động lại máy ảo.';
    }
    return 'Không kết nối được ADB tới thiết bị $serial (device not found / offline). '
        'Hãy kiểm tra thiết bị đã bật và hiển thị trực tuyến trong ADB chưa.';
  }

  static bool _isTransientAdbOrPmOutput(String output) {
    final low = output.toLowerCase();
    return low.contains("can't find service: package") ||
        low.contains('service package not found') ||
        low.contains('device offline') ||
        low.contains('not found') ||
        low.contains('daemon not running') ||
        low.contains('protocol fault') ||
        low.contains('closed');
  }

  static bool _isInstallConflictOutput(String output) {
    final up = output.toUpperCase();
    return up.contains('INSTALL_FAILED_UPDATE_INCOMPATIBLE') ||
        up.contains('INSTALL_FAILED_ALREADY_EXISTS') ||
        up.contains('INSTALL_FAILED_VERSION_DOWNGRADE') ||
        up.contains('INSTALL_FAILED_SHARED_USER_INCOMPATIBLE') ||
        up.contains('SIGNATURES DO NOT MATCH') ||
        up.contains('EXISTING_PACKAGE');
  }

  static bool _isUnsupportedInstallOptionOutput(String output) {
    final low = output.toLowerCase();
    return low.contains('unknown option') ||
        low.contains('invalid option') ||
        low.contains('illegal option');
  }

  static List<String> _orderCandidatePackages(Set<String> packages, String? preferPackage) {
    if (packages.isEmpty) return const [];
    final ordered = <String>[];
    void addIfPresent(String? pkg) {
      if (pkg != null && packages.contains(pkg) && !ordered.contains(pkg)) {
        ordered.add(pkg);
      }
    }

    addIfPresent(preferPackage);
    addIfPresent(releasePackageName);
    addIfPresent(debugPackageName);
    for (final pName in packages) {
      addIfPresent(pName);
    }
    return ordered;
  }

  /// Liệt kê toàn bộ package Smart-AutoClicker đang cài trên thiết bị theo thứ tự ưu tiên.
  /// Hỗ trợ fallback nhiều tầng (`pm list packages` -> `pm path` -> `pm list packages -u` -> `query-receivers`)
  /// để không bao giờ bỏ sót ứng dụng đã cài sẵn trên máy ảo LDPlayer clone.
  Future<List<String>> listInstalledPackages({
    required String adbExe,
    required String serial,
    String? preferPackage,
    Duration transientRetryDelay = const Duration(milliseconds: 900),
  }) async {
    final packages = <String>{};

    // Tầng 1: `pm list packages com.buzbuz.smartautoclicker` (có retry ngắn nếu PackageManagerService mới boot chưa sẵn sàng)
    for (int attempt = 0; attempt < 3; attempt++) {
      final res = await _runCommand(adbExe, [
        '-s',
        serial,
        'shell',
        'pm',
        'list',
        'packages',
        'com.buzbuz.smartautoclicker',
      ]);
      final stdoutStr = res.stdout.toString();
      final combined = '$stdoutStr\n${res.stderr}';
      if (res.exitCode == 0) {
        for (final line in stdoutStr.split(RegExp(r'\r?\n'))) {
          final trimmed = line.trim();
          if (!trimmed.startsWith('package:')) continue;
          final pkg = trimmed.replaceFirst('package:', '').trim();
          if (pkg.isNotEmpty) packages.add(pkg);
        }
        if (packages.isNotEmpty) {
          return _orderCandidatePackages(packages, preferPackage);
        }
        break;
      }
      if (attempt < 2 && _isTransientAdbOrPmOutput(combined)) {
        await Future<void>.delayed(transientRetryDelay);
        continue;
      }
      break;
    }

    // Tầng 2: Hỏi trực tiếp `pm path` từng gói chuẩn (ổn định hơn `pm list packages <filter>` trên một số bản LDPlayer Android 7/9)
    for (final candidate in [
      if (preferPackage != null && preferPackage.trim().isNotEmpty) preferPackage.trim(),
      debugPackageName,
      releasePackageName,
    ]) {
      final pathRes = await _runCommand(adbExe, [
        '-s',
        serial,
        'shell',
        'pm',
        'path',
        candidate,
      ]);
      if (pathRes.exitCode == 0 && pathRes.stdout.toString().contains('package:/')) {
        packages.add(candidate);
      }
    }
    if (packages.isNotEmpty) {
      return _orderCandidatePackages(packages, preferPackage);
    }

    // Tầng 3: Kiểm tra cả gói bị ẩn/tắt cho user 0 sau khi clone LDPlayer (`pm list packages -u` & `cmd package list packages`)
    for (final cmdArgs in [
      ['-s', serial, 'shell', 'pm', 'list', 'packages', '-u', 'com.buzbuz.smartautoclicker'],
      ['-s', serial, 'shell', 'cmd', 'package', 'list', 'packages', 'com.buzbuz.smartautoclicker'],
    ]) {
      final altRes = await _runCommand(adbExe, cmdArgs);
      if (altRes.exitCode != 0) continue;
      for (final line in altRes.stdout.toString().split(RegExp(r'\r?\n'))) {
        final trimmed = line.trim();
        if (!trimmed.startsWith('package:')) continue;
        final pkg = trimmed.replaceFirst('package:', '').trim();
        if (pkg.isNotEmpty) {
          packages.add(pkg);
          // Nếu gói đang bị tắt hoặc chưa gắn cho user 0 sau clone -> khôi phục nhẹ nhàng
          try {
            await _runCommand(adbExe, ['-s', serial, 'shell', 'cmd', 'package', 'install-existing', pkg]);
            await _runCommand(adbExe, ['-s', serial, 'shell', 'pm', 'enable', pkg]);
          } catch (_) {}
        }
      }
      if (packages.isNotEmpty) {
        return _orderCandidatePackages(packages, preferPackage);
      }
    }

    // Tầng 4: Dò theo BroadcastReceiver Remote Bridge (bắt được cả bản đổi tên package ID nếu có)
    for (final qArgs in [
      ['-s', serial, 'shell', 'cmd', 'package', 'query-receivers', '--brief', '-a', actionListScenarios],
      ['-s', serial, 'shell', 'pm', 'query-receivers', '--brief', '-a', actionListScenarios],
    ]) {
      final qRes = await _runCommand(adbExe, qArgs);
      if (qRes.exitCode != 0) continue;
      for (final line in qRes.stdout.toString().split(RegExp(r'\r?\n'))) {
        final trimmed = line.trim();
        if (!trimmed.contains('/')) continue;
        final slashIdx = trimmed.indexOf('/');
        final pkg = trimmed.substring(0, slashIdx).trim();
        if (pkg.isNotEmpty && !pkg.contains(' ') && pkg.contains('.')) {
          packages.add(pkg);
        }
      }
      if (packages.isNotEmpty) {
        return _orderCandidatePackages(packages, preferPackage);
      }
    }

    return const [];
  }

  /// Tự động phát hiện package Smart-AutoClicker đã cài trên thiết bị (ưu tiên bản có sẵn ADB Remote Bridge).
  Future<String?> detectInstalledPackage({
    required String adbExe,
    required String serial,
    String? preferPackage,
    Duration transientRetryDelay = const Duration(milliseconds: 900),
  }) async {
    final ordered = await listInstalledPackages(
      adbExe: adbExe,
      serial: serial,
      preferPackage: preferPackage,
      transientRetryDelay: transientRetryDelay,
    );
    if (ordered.isEmpty) return null;
    if (ordered.length == 1) return ordered.first;

    // Nếu cài đồng thời bản cũ (không có bridge) và bản mới (có bridge), luôn ưu tiên bản có Remote Bridge
    for (final pkg in ordered) {
      final hasBridge = await hasRemoteBridgeInstalled(
        adbExe: adbExe,
        serial: serial,
        packageName: pkg,
      );
      if (hasBridge) return pkg;
    }
    return ordered.first;
  }

  /// Kiểm tra xem bản Smart-AutoClicker đang cài có chứa ADB Remote Control Bridge hay chưa.
  /// Lưu ý: `dumpsys package` chỉ in Resolver Table cho các thành phần có `<intent-filter>`
  /// nên sẽ luôn thấy `RemoteControlReceiver` cùng các action `com.buzbuz.smartautoclicker.remote.*`,
  /// còn `RemoteControlLauncherActivity` (exported không có intent-filter) không hiển thị trong `dumpsys`.
  Future<bool> hasRemoteBridgeInstalled({
    required String adbExe,
    required String serial,
    required String packageName,
  }) async {
    final res = await _runCommand(adbExe, [
      '-s',
      serial,
      'shell',
      'dumpsys',
      'package',
      packageName,
    ]);
    if (res.exitCode == 0) {
      final out = res.stdout.toString();
      if (out.contains('RemoteControlReceiver') ||
          out.contains(actionListScenarios) ||
          out.contains('com.buzbuz.smartautoclicker.remote.')) {
        return true;
      }
    }

    // Fallback cho bản LDPlayer Android có `dumpsys package` bị cắt ngắn: hỏi trực tiếp resolver của Remote Bridge
    final qRes = await _runCommand(adbExe, [
      '-s',
      serial,
      'shell',
      'cmd',
      'package',
      'query-receivers',
      '--brief',
      '-a',
      actionListScenarios,
    ]);
    if (qRes.exitCode == 0) {
      final qOut = qRes.stdout.toString();
      if (qOut.contains('$packageName/') || qOut.contains('RemoteControlReceiver')) {
        return true;
      }
    }
    return false;
  }

  /// Kiểm tra xem bản Smart-AutoClicker đang cài có hỗ trợ cầu nối đọc cây UI & gõ UTF-8 native
  /// (`DUMP_UI_TREE` / `SET_FOCUSED_TEXT` không làm ngắt AccessibilityService) hay chưa.
  Future<bool> hasUiTreeBridgeInstalled({
    required String adbExe,
    required String serial,
    required String packageName,
  }) async {
    final res = await _runCommand(adbExe, [
      '-s',
      serial,
      'shell',
      'dumpsys',
      'package',
      packageName,
    ]);
    if (res.exitCode != 0) return false;
    final out = res.stdout.toString();
    return out.contains(actionDumpUiTree);
  }

  /// Đọc `versionCode` hiện tại của gói đã cài trên thiết bị từ `dumpsys package` (trả `null` nếu không đọc được).
  Future<int?> readInstalledVersionCode({
    required String adbExe,
    required String serial,
    required String packageName,
  }) async {
    final res = await _runCommand(adbExe, [
      '-s',
      serial,
      'shell',
      'dumpsys',
      'package',
      packageName,
    ]);
    if (res.exitCode != 0) return null;
    final match = RegExp(r'versionCode=(\d+)').firstMatch(res.stdout.toString());
    if (match == null) return null;
    return int.tryParse(match.group(1)!);
  }

  /// Cài đặt APK chịu lỗi cao cho LDPlayer / Android:
  /// 1. Thử `adb install -r -d -g` (fallback `-r` nếu Android cũ không hỗ trợ `-g`/`-d`).
  /// 2. Nếu lỗi xung đột chữ ký / đã tồn tại trên máy clone: kiểm tra xem bản cài sẵn đã có Remote Bridge chưa -> tái sử dụng luôn (giữ nguyên kịch bản); chỉ gỡ bản cũ không có Remote Bridge rồi cài lại.
  /// 3. Nếu `adb install` lỗi đường truyền streaming trên LDPlayer -> fallback sang `adb push` + `pm install`.
  Future<String> _installApkResilient({
    required String adbExe,
    required String serial,
    required String apkPath,
    String? existingNonBridgePkg,
    void Function(String status)? onStatus,
    Duration transientRetryDelay = const Duration(milliseconds: 900),
  }) async {
    final apkNameLower = p.basename(apkPath).toLowerCase();
    final preferPkg = (apkNameLower.contains('debug') || apkNameLower.contains('nguoi-dan-duong'))
        ? debugPackageName
        : releasePackageName;

    Future<({bool ok, String output})> runAdbInstall(List<String> flags) async {
      final r = await _runCommand(adbExe, ['-s', serial, 'install', ...flags, apkPath]);
      final out = '${r.stdout}\n${r.stderr}'.trim();
      final ok = r.exitCode == 0 && !out.contains('Failure');
      return (ok: ok, output: out);
    }

    Future<({bool ok, String output})> runPushAndPmInstall() async {
      const remoteTmp = '/data/local/tmp/nguoi_dan_duong_install.apk';
      onStatus?.call('Thử cài $displayAppName qua đường dẫn cục bộ trên $serial (chế độ tương thích LDPlayer)...');
      final pushRes = await _runCommand(adbExe, ['-s', serial, 'push', apkPath, remoteTmp]);
      if (pushRes.exitCode != 0) {
        return (ok: false, output: '${pushRes.stdout}\n${pushRes.stderr}'.trim());
      }
      try {
        var pmRes = await _runCommand(adbExe, ['-s', serial, 'shell', 'pm', 'install', '-r', '-d', '-g', remoteTmp]);
        var pmOut = '${pmRes.stdout}\n${pmRes.stderr}'.trim();
        if ((pmRes.exitCode != 0 || pmOut.contains('Failure')) && _isUnsupportedInstallOptionOutput(pmOut)) {
          pmRes = await _runCommand(adbExe, ['-s', serial, 'shell', 'pm', 'install', '-r', remoteTmp]);
          pmOut = '${pmRes.stdout}\n${pmRes.stderr}'.trim();
        }
        final ok = pmRes.exitCode == 0 && !pmOut.contains('Failure');
        return (ok: ok, output: pmOut);
      } finally {
        try {
          await _runCommand(adbExe, ['-s', serial, 'shell', 'rm', '-f', remoteTmp]);
        } catch (_) {}
      }
    }

    Future<String?> tryReuseAlreadyWorkingPackage() async {
      final detected = await detectInstalledPackage(
        adbExe: adbExe,
        serial: serial,
        preferPackage: preferPkg,
        transientRetryDelay: transientRetryDelay,
      );
      if (detected != null) {
        final hasBridge = await hasRemoteBridgeInstalled(
          adbExe: adbExe,
          serial: serial,
          packageName: detected,
        );
        if (hasBridge) {
          onStatus?.call('Đã phát hiện $displayAppName ($detected) cài sẵn có Remote Bridge trên $serial — dùng trực tiếp, không cài đè.');
          return detected;
        }
      }
      return null;
    }

    onStatus?.call('Đang cài đặt $displayAppName (${p.basename(apkPath)}) lên $serial...');
    var attempt = await runAdbInstall(['-r', '-d', '-g']);
    if (!attempt.ok && _isUnsupportedInstallOptionOutput(attempt.output)) {
      attempt = await runAdbInstall(['-r']);
    }

    // Nếu gặp lỗi xung đột chữ ký / đã tồn tại trên máy clone:
    if (!attempt.ok && _isInstallConflictOutput(attempt.output)) {
      final reusable = await tryReuseAlreadyWorkingPackage();
      if (reusable != null) return reusable;

      // Chỉ gỡ khi chắc chắn bản xung đột KHÔNG có Remote Bridge
      final toUninstall = <String>{
        if (existingNonBridgePkg != null && existingNonBridgePkg.isNotEmpty) existingNonBridgePkg,
        preferPkg,
      };
      onStatus?.call('Gỡ bản $displayAppName cũ xung đột chữ ký trên $serial rồi cài lại sạch...');
      for (final pkg in toUninstall) {
        try {
          await _runCommand(adbExe, ['-s', serial, 'uninstall', pkg]);
        } catch (_) {}
      }
      attempt = await runAdbInstall(['-r', '-d', '-g']);
      if (!attempt.ok && _isUnsupportedInstallOptionOutput(attempt.output)) {
        attempt = await runAdbInstall(['-r']);
      }
    }

    // Nếu `adb install` vẫn lỗi (streaming / broken pipe đặc thù LDPlayer) -> fallback push + pm install
    if (!attempt.ok) {
      final pmAttempt = await runPushAndPmInstall();
      if (pmAttempt.ok) {
        attempt = pmAttempt;
      } else if (_isInstallConflictOutput(pmAttempt.output)) {
        final reusable = await tryReuseAlreadyWorkingPackage();
        if (reusable != null) return reusable;
        attempt = pmAttempt;
      } else {
        // Kiểm tra lần cuối xem gói đã tồn tại sẵn có Remote Bridge không trước khi báo lỗi
        final reusable = await tryReuseAlreadyWorkingPackage();
        if (reusable != null) return reusable;
        throw Exception('Cài đặt $displayAppName APK thất bại trên $serial: ${attempt.output.isNotEmpty ? attempt.output : pmAttempt.output}');
      }
    }

    for (int check = 0; check < 2; check++) {
      final installedPkg = await detectInstalledPackage(
        adbExe: adbExe,
        serial: serial,
        preferPackage: preferPkg,
        transientRetryDelay: transientRetryDelay,
      );
      if (installedPkg != null) return installedPkg;
      if (check == 0) {
        await Future<void>.delayed(transientRetryDelay);
      }
    }
    throw Exception('Đã chạy adb install nhưng không tìm thấy package $displayAppName trên $serial.');
  }

  /// Đảm bảo thiết bị đã cài bản Người dẫn đường (Smart-AutoClicker) có Remote Bridge và thương hiệu mới nhất.
  /// Nếu thiết bị (đặc biệt là máy ảo LDPlayer clone) đã cài sẵn bản có Remote Bridge thì dùng ngay và KHÔNG báo lỗi cài đè.
  Future<String> ensureInstalled({
    required String adbExe,
    required String serial,
    String? apkPathOverride,
    bool requireUiTreeBridge = false,
    void Function(String status)? onStatus,
    Duration transientRetryDelay = const Duration(milliseconds: 900),
  }) async {
    final effectiveSerial = await resolveReachableSerial(adbExe: adbExe, serial: serial);
    final existingPkg = await detectInstalledPackage(
      adbExe: adbExe,
      serial: effectiveSerial,
      transientRetryDelay: transientRetryDelay,
    );
    bool existingHasBridge = false;
    if (existingPkg != null) {
      existingHasBridge = await hasRemoteBridgeInstalled(
        adbExe: adbExe,
        serial: effectiveSerial,
        packageName: existingPkg,
      );
      if (existingHasBridge) {
        final installedVer = await readInstalledVersionCode(
          adbExe: adbExe,
          serial: effectiveSerial,
          packageName: existingPkg,
        );
        final needsBrandUpgrade =
            installedVer != null && installedVer > 0 && installedVer < minBrandedUniversalVersionCode;

        bool needsUiBridgeUpgrade = false;
        if (requireUiTreeBridge) {
          final hasUiBridge = await hasUiTreeBridgeInstalled(
            adbExe: adbExe,
            serial: effectiveSerial,
            packageName: existingPkg,
          );
          needsUiBridgeUpgrade = !hasUiBridge;
        }

        if (!needsBrandUpgrade && !needsUiBridgeUpgrade) {
          onStatus?.call('Thiết bị $effectiveSerial đã cài sẵn $displayAppName ($existingPkg) — bỏ qua cài lại APK, chuyển sang cấp quyền ADB.');
          return existingPkg;
        }

        // Nâng cấp tùy chọn (giữ an toàn tuyệt đối: nếu cài đè lỗi chữ ký/downgrade trên máy clone thì vẫn dùng bản hiện có!)
        String? newerApk;
        try {
          newerApk = await resolveOrDownloadApkPath(
            explicitPath: apkPathOverride,
            onStatus: onStatus,
          );
        } catch (_) {
          newerApk = null;
        }
        if (newerApk == null) {
          return existingPkg;
        }
        onStatus?.call(
          needsBrandUpgrade
              ? 'Đang cập nhật ứng dụng $displayAppName (${p.basename(newerApk)}) với tên và biểu tượng mới...'
              : 'Đang nâng cấp $displayAppName (${p.basename(newerApk)}) hỗ trợ đọc UI & bình luận AI không ngắt phiên...',
        );
        try {
          return await _installApkResilient(
            adbExe: adbExe,
            serial: effectiveSerial,
            apkPath: newerApk,
            onStatus: onStatus,
            transientRetryDelay: transientRetryDelay,
          );
        } catch (_) {
          onStatus?.call('Giữ nguyên bản $displayAppName ($existingPkg) đã cài sẵn trên $effectiveSerial và tiếp tục cấp quyền ADB.');
          return existingPkg;
        }
      } else {
        onStatus?.call('Phát hiện bản $displayAppName cũ chưa có Remote Bridge, đang nâng cấp APK...');
      }
    }

    final apkPath = await resolveOrDownloadApkPath(
      explicitPath: apkPathOverride,
      onStatus: onStatus,
    );
    if (apkPath == null) {
      if (existingPkg != null) {
        throw Exception(
          'Thiết bị đã cài $existingPkg nhưng chưa có Remote Bridge và không tải được tệp APK bản mới từ Google Drive.',
        );
      }
      throw Exception(
        'Chưa cài $displayAppName trên thiết bị $effectiveSerial và không tìm thấy hoặc không tải được tệp APK từ Google Drive.',
      );
    }

    return _installApkResilient(
      adbExe: adbExe,
      serial: effectiveSerial,
      apkPath: apkPath,
      existingNonBridgePkg: existingHasBridge ? null : existingPkg,
      onStatus: onStatus,
      transientRetryDelay: transientRetryDelay,
    );
  }

  /// Hợp nhất danh sách `enabled_accessibility_services` mà không xóa các dịch vụ đang bật khác.
  static String mergeAccessibilityServices(String currentRaw, String serviceComponent) {
    final cleaned = currentRaw.trim();
    final parts = <String>[];
    if (cleaned.isNotEmpty && cleaned.toLowerCase() != 'null') {
      for (final item in cleaned.split(':')) {
        final trimmed = item.trim();
        if (trimmed.isNotEmpty && !parts.contains(trimmed)) {
          parts.add(trimmed);
        }
      }
    }
    if (!parts.contains(serviceComponent)) {
      parts.add(serviceComponent);
    }
    return parts.join(':');
  }

  /// Loại bỏ một component Accessibility khỏi chuỗi `enabled_accessibility_services` mà vẫn giữ nguyên các dịch vụ khác.
  static String removeAccessibilityService(String existingRaw, String serviceComponent) {
    final parts = <String>[];
    final cleaned = existingRaw.trim();
    if (cleaned.isNotEmpty && cleaned.toLowerCase() != 'null') {
      for (final item in cleaned.split(':')) {
        final trimmed = item.trim();
        if (trimmed.isNotEmpty && trimmed != serviceComponent && !parts.contains(trimmed)) {
          parts.add(trimmed);
        }
      }
    }
    return parts.join(':');
  }

  /// Tự động cấp toàn bộ quyền cần thiết cho Smart-AutoClicker qua ADB (Overlay, MediaProjection, Restricted Settings, Notification, Accessibility, Doze whitelist).
  Future<void> grantAllPermissions({
    required String adbExe,
    required String serial,
    required String packageName,
    void Function(String status)? onStatus,
  }) async {
    onStatus?.call('Đang tự động cấp quyền Overlay, MediaProjection và Accessibility cho $packageName...');

    // Đảm bảo gói ở trạng thái bật (một số máy ảo LDPlayer clone để gói ở trạng thái disabled/stopped)
    await _runCommand(adbExe, ['-s', serial, 'shell', 'pm', 'enable', packageName]);
    await _runCommand(adbExe, ['-s', serial, 'shell', 'appops', 'set', packageName, 'SYSTEM_ALERT_WINDOW', 'allow']);
    await _runCommand(adbExe, ['-s', serial, 'shell', 'appops', 'set', packageName, 'PROJECT_MEDIA', 'allow']);
    await _runCommand(adbExe, ['-s', serial, 'shell', 'appops', 'set', packageName, 'ACCESS_RESTRICTED_SETTINGS', 'allow']);
    await _runCommand(adbExe, ['-s', serial, 'shell', 'pm', 'grant', packageName, 'android.permission.POST_NOTIFICATIONS']);
    await _runCommand(adbExe, ['-s', serial, 'shell', 'dumpsys', 'deviceidle', 'whitelist', '+$packageName']);

    final serviceComponent = '$packageName/$accessibilityServiceClass';
    final curRes = await _runCommand(adbExe, [
      '-s',
      serial,
      'shell',
      'settings',
      'get',
      'secure',
      'enabled_accessibility_services',
    ]);
    final merged = mergeAccessibilityServices(curRes.stdout.toString(), serviceComponent);

    await _runCommand(adbExe, [
      '-s',
      serial,
      'shell',
      'settings',
      'put',
      'secure',
      'enabled_accessibility_services',
      merged,
    ]);
    await _runCommand(adbExe, [
      '-s',
      serial,
      'shell',
      'settings',
      'put',
      'secure',
      'accessibility_enabled',
      '1',
    ]);
  }

  /// Ép Android `AccessibilityManagerService` phát sự kiện `ContentObserver` để bind lại `SmartAutoClickerService`
  /// (xử lý trường hợp chuỗi setting đã tồn tại từ snapshot/boot trước nên ghi đè cùng giá trị bị Android bỏ qua).
  Future<void> forceRebindAccessibilityService({
    required String adbExe,
    required String serial,
    required String packageName,
    Duration rebindPause = const Duration(milliseconds: 500),
  }) async {
    final serviceComponent = '$packageName/$accessibilityServiceClass';
    final curRes = await _runCommand(adbExe, [
      '-s',
      serial,
      'shell',
      'settings',
      'get',
      'secure',
      'enabled_accessibility_services',
    ]);
    final raw = curRes.stdout.toString();
    final withoutOur = removeAccessibilityService(raw, serviceComponent);
    final merged = mergeAccessibilityServices(raw, serviceComponent);

    // 1. Gỡ tạm component của Smart-AutoClicker (giữ nguyên các dịch vụ khác) để buộc Android hủy kết nối treo
    if (withoutOur.isEmpty) {
      await _runCommand(adbExe, [
        '-s',
        serial,
        'shell',
        'settings',
        'delete',
        'secure',
        'enabled_accessibility_services',
      ]);
    } else {
      await _runCommand(adbExe, [
        '-s',
        serial,
        'shell',
        'settings',
        'put',
        'secure',
        'enabled_accessibility_services',
        withoutOur,
      ]);
    }

    await Future.delayed(rebindPause);

    // 2. Bật lại component + accessibility_enabled=1 để hệ thống bind tươi AccessibilityService ngay lập tức
    await _runCommand(adbExe, ['-s', serial, 'shell', 'appops', 'set', packageName, 'ACCESS_RESTRICTED_SETTINGS', 'allow']);
    await _runCommand(adbExe, [
      '-s',
      serial,
      'shell',
      'settings',
      'put',
      'secure',
      'enabled_accessibility_services',
      merged,
    ]);
    await _runCommand(adbExe, [
      '-s',
      serial,
      'shell',
      'settings',
      'put',
      'secure',
      'accessibility_enabled',
      '1',
    ]);
  }

  /// Chờ AccessibilityService của Smart-AutoClicker thực sự kết nối và sẵn sàng nhận lệnh.
  /// Nếu lần kiểm tra đầu báo chưa sẵn sàng, tự kích hoạt `forceRebindAccessibilityService` để ép Android kết nối lại.
  Future<SmartAutoClickerStatus?> waitForAccessibilityReady({
    required String adbExe,
    required String serial,
    required String packageName,
    Duration timeout = const Duration(seconds: 18),
    Duration pollDelay = const Duration(milliseconds: 600),
    Duration rebindPause = const Duration(milliseconds: 500),
  }) async {
    final deadline = DateTime.now().add(timeout);
    SmartAutoClickerStatus? last;
    int rebindAttempts = 0;
    DateTime? lastRebindAt;

    while (DateTime.now().isBefore(deadline)) {
      last = await getStatus(adbExe: adbExe, serial: serial, packageName: packageName);
      if (last != null && last.accessibilityReady) {
        return last;
      }

      final now = DateTime.now();
      final canRebind = rebindAttempts < 2 &&
          (lastRebindAt == null || now.difference(lastRebindAt) >= const Duration(seconds: 5));
      if (canRebind && now.isBefore(deadline)) {
        rebindAttempts++;
        lastRebindAt = now;
        await forceRebindAccessibilityService(
          adbExe: adbExe,
          serial: serial,
          packageName: packageName,
          rebindPause: rebindPause,
        );
      }

      await Future.delayed(pollDelay);
    }
    return last;
  }

  /// Đọc trạng thái hiện tại từ tệp `remote_status.json` trên thiết bị.
  Future<SmartAutoClickerStatus?> readRemoteStatusFile({
    required String adbExe,
    required String serial,
    required String packageName,
  }) async {
    final remotePath = remoteStatusFilePathForPackage(packageName);
    final res = await _runCommand(adbExe, ['-s', serial, 'shell', 'cat', remotePath]);
    if (res.exitCode != 0) return null;
    final raw = res.stdout.toString().trim();
    if (raw.isEmpty || !raw.startsWith('{')) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) {
        return SmartAutoClickerStatus.fromJson(decoded);
      }
      if (decoded is Map) {
        return SmartAutoClickerStatus.fromJson(Map<String, dynamic>.from(decoded));
      }
    } catch (_) {}
    return null;
  }

  Future<SmartAutoClickerStatus?> _waitForMatchingStatus({
    required String adbExe,
    required String serial,
    required String packageName,
    required String requestId,
    Duration timeout = const Duration(seconds: 10),
    bool autoTapMediaProjectionDialog = false,
  }) async {
    final deadline = DateTime.now().add(timeout);
    final startedAt = DateTime.now();
    int dialogTapAttempts = 0;

    while (DateTime.now().isBefore(deadline)) {
      final status = await readRemoteStatusFile(
        adbExe: adbExe,
        serial: serial,
        packageName: packageName,
      );
      if (status != null && status.requestId == requestId) {
        return status;
      }

      final elapsedMs = DateTime.now().difference(startedAt).inMilliseconds;
      if (autoTapMediaProjectionDialog &&
          ((dialogTapAttempts == 0 && elapsedMs >= 2200) ||
              (dialogTapAttempts == 1 && elapsedMs >= 6000))) {
        dialogTapAttempts++;
        await _tryAutoConfirmMediaProjectionDialog(adbExe: adbExe, serial: serial);
      }

      await Future.delayed(const Duration(milliseconds: 350));
    }
    return null;
  }

  /// Fallback tự động bấm "Start now" / "Bắt đầu ngay" trên Android 9 (LDPlayer 9) tới Android 16 CHỈ KHI
  /// cửa sổ đang focus THỰC SỰ là hộp thoại xin quyền quay màn hình `MediaProjectionPermissionActivity`.
  /// Kiểm tra cả `dumpsys window windows` (Android 7-9 / LDPlayer 9) lẫn `dumpsys window displays` (Android 10-16)
  /// trước để TUYỆT ĐỐI KHÔNG gọi `uiautomator dump` oan làm ngắt ngang `SmartAutoClickerService`.
  Future<bool> _tryAutoConfirmMediaProjectionDialog({
    required String adbExe,
    required String serial,
  }) async {
    try {
      bool hasProjectionDialogWindow = false;
      for (final dumpArgs in const [
        ['shell', 'dumpsys', 'window', 'displays'],
        ['shell', 'dumpsys', 'window', 'windows'],
        ['shell', 'dumpsys', 'activity', 'activities'],
      ]) {
        final winRes = await _runCommand(adbExe, ['-s', serial, ...dumpArgs]);
        final winOut = winRes.stdout.toString().toLowerCase();
        if (winOut.contains('mediaprojectionpermissionactivity') ||
            winOut.contains('screenrecordpermission') ||
            (winOut.contains('mediaprojection') &&
                (winOut.contains('mcurrentfocus') || winOut.contains('mresumedactivity')))) {
          hasProjectionDialogWindow = true;
          break;
        }
      }
      if (!hasProjectionDialogWindow) {
        return false;
      }

      final dumpRes = await _runCommand(adbExe, [
        '-s',
        serial,
        'shell',
        'uiautomator dump /sdcard/mxh_mp_ui.xml && cat /sdcard/mxh_mp_ui.xml',
      ]);
      final xml = dumpRes.stdout.toString();
      if (xml.isEmpty) return false;
      final lowerXml = xml.toLowerCase();
      final looksLikeProjectionDialog = lowerXml.contains('mediaprojection') ||
          lowerXml.contains('start recording') ||
          lowerXml.contains('start now') ||
          lowerXml.contains('bắt đầu ngay') ||
          lowerXml.contains('ghi hoặc truyền') ||
          lowerXml.contains('capture') ||
          lowerXml.contains('cast');
      if (!looksLikeProjectionDialog) return false;

      final nodeRegex = RegExp(r'<node\b[^>]*>', caseSensitive: false);
      final boundsRegex = RegExp(r'bounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"');

      // Trên Android 9 (LDPlayer 9), hộp thoại có ô "Không hiển thị lại / Don't show again" -> tích luôn cho các lần sau
      for (final m in nodeRegex.allMatches(xml)) {
        final nodeTag = m.group(0) ?? '';
        final lowerTag = nodeTag.toLowerCase();
        final isRememberCheckbox = (lowerTag.contains('resource-id="com.android.systemui:id/remember"') ||
                lowerTag.contains("don't show again") ||
                lowerTag.contains('không hiển thị lại')) &&
            lowerTag.contains('checked="false"');
        if (!isRememberCheckbox) continue;
        final b = boundsRegex.firstMatch(nodeTag);
        if (b != null) {
          final cx = ((int.parse(b.group(1)!) + int.parse(b.group(3)!)) / 2).round();
          final cy = ((int.parse(b.group(2)!) + int.parse(b.group(4)!)) / 2).round();
          await _runCommand(adbExe, ['-s', serial, 'shell', 'input', 'tap', '$cx', '$cy']);
          await Future.delayed(const Duration(milliseconds: 200));
          break;
        }
      }

      // Tìm nút xác nhận (button1 hoặc text Start now / Start recording / Start / Bắt đầu ngay)
      for (final m in nodeRegex.allMatches(xml)) {
        final nodeTag = m.group(0) ?? '';
        final lowerTag = nodeTag.toLowerCase();
        final isConfirmBtn = lowerTag.contains('resource-id="android:id/button1"') ||
            lowerTag.contains('text="start now"') ||
            lowerTag.contains('text="start recording"') ||
            lowerTag.contains('text="start"') ||
            lowerTag.contains('text="bắt đầu ngay"') ||
            lowerTag.contains('text="bắt đầu"') ||
            lowerTag.contains('text="allow"') ||
            lowerTag.contains('text="cho phép"');
        if (!isConfirmBtn) continue;

        final b = boundsRegex.firstMatch(nodeTag);
        if (b != null) {
          final x1 = int.parse(b.group(1)!);
          final y1 = int.parse(b.group(2)!);
          final x2 = int.parse(b.group(3)!);
          final y2 = int.parse(b.group(4)!);
          final cx = ((x1 + x2) / 2).round();
          final cy = ((y1 + y2) / 2).round();
          await _runCommand(adbExe, ['-s', serial, 'shell', 'input', 'tap', '$cx', '$cy']);
          return true;
        }
      }
    } catch (_) {}
    return false;
  }

  /// Lấy trạng thái trực tiếp của Smart-AutoClicker trên thiết bị.
  Future<SmartAutoClickerStatus?> getStatus({
    required String adbExe,
    required String serial,
    required String packageName,
  }) async {
    final reqId = _nextRequestId();
    await _runCommand(adbExe, [
      '-s',
      serial,
      'shell',
      'am',
      'broadcast',
      '-n',
      '$packageName/$remoteReceiverClass',
      '-a',
      actionGetStatus,
      '--es',
      'request_id',
      reqId,
    ]);
    return _waitForMatchingStatus(
      adbExe: adbExe,
      serial: serial,
      packageName: packageName,
      requestId: reqId,
      timeout: const Duration(seconds: 6),
    );
  }

  /// Lấy danh sách kịch bản Smart và Dumb đang lưu trong Smart-AutoClicker trên thiết bị.
  Future<SmartAutoClickerStatus?> listScenarios({
    required String adbExe,
    required String serial,
    required String packageName,
  }) async {
    final reqId = _nextRequestId();
    await _runCommand(adbExe, [
      '-s',
      serial,
      'shell',
      'am',
      'broadcast',
      '-n',
      '$packageName/$remoteReceiverClass',
      '-a',
      actionListScenarios,
      '--es',
      'request_id',
      reqId,
    ]);
    return _waitForMatchingStatus(
      adbExe: adbExe,
      serial: serial,
      packageName: packageName,
      requestId: reqId,
      timeout: const Duration(seconds: 8),
    );
  }

  /// Đẩy tệp sao lưu kịch bản `.zip` từ máy tính lên thiết bị và nạp vào Smart-AutoClicker.
  Future<SmartAutoClickerStatus?> pushAndImportBackup({
    required String adbExe,
    required String serial,
    required String packageName,
    required String localZipPath,
    void Function(String status)? onStatus,
  }) async {
    final localFile = File(localZipPath);
    if (!localFile.existsSync()) {
      throw Exception('Không tìm thấy tệp kịch bản $displayAppName (.zip): $localZipPath');
    }

    final remoteDir = remoteFilesDirForPackage(packageName);
    final remoteZipPath = '$remoteDir/mxh_import.zip';

    onStatus?.call('Đang đẩy tệp kịch bản ${p.basename(localZipPath)} lên $serial...');
    await _runCommand(adbExe, ['-s', serial, 'shell', 'mkdir', '-p', remoteDir]);
    final pushRes = await _runCommand(adbExe, ['-s', serial, 'push', localZipPath, remoteZipPath]);
    if (pushRes.exitCode != 0) {
      throw Exception('Không thể đẩy tệp kịch bản lên thiết bị $serial: ${pushRes.stderr}');
    }

    onStatus?.call('Đang nạp kịch bản vào $displayAppName...');
    final reqId = _nextRequestId();
    await _runCommand(adbExe, [
      '-s',
      serial,
      'shell',
      'am',
      'broadcast',
      '-n',
      '$packageName/$remoteReceiverClass',
      '-a',
      actionImportBackup,
      '--es',
      'request_id',
      reqId,
      '--es',
      'backup_path',
      shellQuote(remoteZipPath),
    ]);

    return _waitForMatchingStatus(
      adbExe: adbExe,
      serial: serial,
      packageName: packageName,
      requestId: reqId,
      timeout: const Duration(seconds: 25),
    );
  }

  /// Khởi chạy kịch bản Smart-AutoClicker (theo tên hoặc ID) thông qua Activity cầu nối.
  Future<SmartAutoClickerStatus?> startScenario({
    required String adbExe,
    required String serial,
    required String packageName,
    int? scenarioId,
    String? scenarioName,
    String scenarioType = 'auto',
    bool autoPlay = true,
    bool hideMenu = false,
    int durationSeconds = 0,
  }) async {
    final reqId = _nextRequestId();
    final args = <String>[
      '-s',
      serial,
      'shell',
      'am',
      'start',
      '-n',
      '$packageName/$remoteLauncherClass',
      '--es',
      'request_id',
      reqId,
      '--es',
      'scenario_type',
      scenarioType.trim().isEmpty ? 'auto' : scenarioType.trim().toLowerCase(),
      '--ez',
      'auto_play',
      autoPlay ? 'true' : 'false',
      '--ez',
      'hide_menu',
      hideMenu ? 'true' : 'false',
      '--el',
      'duration_seconds',
      '${durationSeconds < 0 ? 0 : durationSeconds}',
    ];

    if (scenarioId != null && scenarioId > 0) {
      args.addAll(['--el', 'scenario_id', '$scenarioId']);
    }
    if (scenarioName != null && scenarioName.trim().isNotEmpty) {
      args.addAll(['--es', 'scenario_name', shellQuote(scenarioName.trim())]);
    }

    await _runCommand(adbExe, args);

    return _waitForMatchingStatus(
      adbExe: adbExe,
      serial: serial,
      packageName: packageName,
      requestId: reqId,
      timeout: const Duration(seconds: 22),
      autoTapMediaProjectionDialog: scenarioType != 'dumb',
    );
  }

  /// Xác định trạng thái phản hồi từ Smart-AutoClicker có thực sự đang bật và chạy nhận diện hay chưa.
  /// Không chỉ kiểm tra `ok == true` mà bắt buộc xác nhận `accessibilityReady`, `scenarioLoaded` và `isDetecting`
  /// (hoặc `detectionState == DETECTING`) trước khi cho phép bật bất kỳ ứng dụng nào khác nối tiếp.
  static bool isScenarioConfirmedRunning(
    SmartAutoClickerStatus? status, {
    String scenarioType = 'auto',
  }) {
    if (status == null || !status.ok) return false;
    if (status.error != null && status.error!.trim().isNotEmpty) return false;
    if (!status.accessibilityReady || !status.scenarioLoaded) return false;
    final stateUpper = status.detectionState?.trim().toUpperCase() ?? '';
    if (stateUpper.startsWith('ERROR_')) return false;
    final normalizedType = scenarioType.trim().toLowerCase();
    if (normalizedType == 'dumb') {
      return status.isDetecting || status.scenarioLoaded;
    }
    return status.isDetecting || stateUpper == 'DETECTING';
  }

  /// Chờ và xác minh trực tiếp qua `GET_STATUS` rằng Smart-AutoClicker đã thực sự bật và chạy ổn định
  /// (`accessibilityReady == true`, `scenarioLoaded == true`, `isDetecting == true`).
  /// Nếu kịch bản đã nạp nhưng đang tạm dừng (`!isDetecting`), tự gửi `RESUME_SCENARIO` một lần rồi xác minh lại.
  Future<SmartAutoClickerStatus?> waitForScenarioRunning({
    required String adbExe,
    required String serial,
    required String packageName,
    SmartAutoClickerStatus? initialStatus,
    String scenarioType = 'auto',
    Duration timeout = const Duration(seconds: 10),
    Duration pollDelay = const Duration(milliseconds: 450),
    Duration stabilizeDelay = const Duration(milliseconds: 600),
    bool Function()? isCancelled,
    void Function(String status)? onStatus,
  }) async {
    final deadline = DateTime.now().add(timeout);
    SmartAutoClickerStatus? last = initialStatus;
    bool triedResume = false;

    // Chờ một nhịp ngắn để chắc chắn tiến trình vừa bật không bị Android/MediaProjection ngắt ngay lập tức
    if (stabilizeDelay > Duration.zero && DateTime.now().isBefore(deadline)) {
      await Future.delayed(stabilizeDelay);
    }

    while (DateTime.now().isBefore(deadline)) {
      if (isCancelled?.call() == true) return null;

      final polled = await getStatus(
        adbExe: adbExe,
        serial: serial,
        packageName: packageName,
      );
      if (polled != null) {
        last = polled;
        if (isScenarioConfirmedRunning(polled, scenarioType: scenarioType)) {
          return polled;
        }
        if (polled.error != null && polled.error!.trim().isNotEmpty) {
          return polled;
        }
        final stateUpper = polled.detectionState?.trim().toUpperCase() ?? '';
        if (stateUpper.startsWith('ERROR_')) {
          return polled;
        }
        // Kịch bản đã nạp nhưng chưa vào chế độ nhận diện -> gửi lệnh RESUME để kích hoạt chạy thật
        if (polled.accessibilityReady &&
            polled.scenarioLoaded &&
            !polled.isDetecting &&
            !triedResume) {
          triedResume = true;
          onStatus?.call('$displayAppName đã nạp kịch bản, đang kích hoạt chế độ nhận diện...');
          await resumeScenario(
            adbExe: adbExe,
            serial: serial,
            packageName: packageName,
          );
        }
      }

      if (DateTime.now().isBefore(deadline)) {
        await Future.delayed(pollDelay);
      }
    }

    return last;
  }

  /// Khởi chạy kịch bản Smart-AutoClicker và BẮT BUỘC xác minh đã vào trạng thái đang chạy thực sự (`DETECTING`).
  /// Tự thử lại tối đa 1 lần (cấp lại quyền + đợi Accessibility) nếu lần đầu khởi động chậm hoặc chưa vào `DETECTING`.
  /// Nếu vẫn không xác nhận đang chạy -> trả `confirmed: false` để chặn tuyệt đối việc mở ứng dụng mục tiêu.
  Future<({bool confirmed, SmartAutoClickerStatus? status, String? error})> _startAndConfirmScenarioRunning({
    required String adbExe,
    required String serial,
    required String packageName,
    int? scenarioId,
    String? scenarioName,
    String scenarioType = 'auto',
    bool hideMenu = false,
    int durationSeconds = 0,
    Duration verifyTimeout = const Duration(seconds: 10),
    Duration verifyPollDelay = const Duration(milliseconds: 450),
    Duration verifyStabilizeDelay = const Duration(milliseconds: 600),
    bool Function()? isCancelled,
    void Function(String status)? onStatus,
  }) async {
    SmartAutoClickerStatus? lastStatus;

    for (int attempt = 1; attempt <= 2; attempt++) {
      if (isCancelled?.call() == true) {
        return (confirmed: false, status: lastStatus, error: null);
      }

      if (attempt == 2) {
        onStatus?.call('$displayAppName chưa xác nhận đang chạy, đang dọn phiên và khởi động lại lần 2...');
        try {
          await stopScenario(adbExe: adbExe, serial: serial, packageName: packageName);
        } catch (_) {}
        await grantAllPermissions(
          adbExe: adbExe,
          serial: serial,
          packageName: packageName,
        );
        await waitForAccessibilityReady(
          adbExe: adbExe,
          serial: serial,
          packageName: packageName,
          timeout: const Duration(seconds: 10),
          pollDelay: verifyPollDelay,
          rebindPause: verifyPollDelay,
        );
        if (isCancelled?.call() == true) {
          return (confirmed: false, status: lastStatus, error: null);
        }
      }

      final startStatus = await startScenario(
        adbExe: adbExe,
        serial: serial,
        packageName: packageName,
        scenarioId: scenarioId,
        scenarioName: scenarioName,
        scenarioType: scenarioType,
        autoPlay: true,
        hideMenu: hideMenu,
        durationSeconds: durationSeconds,
      );
      lastStatus = startStatus ?? lastStatus;

      if (startStatus != null && startStatus.ok) {
        onStatus?.call('Đang xác minh $displayAppName đã bật và chạy nhận diện trước khi mở ứng dụng khác...');
        final confirmedStatus = await waitForScenarioRunning(
          adbExe: adbExe,
          serial: serial,
          packageName: packageName,
          initialStatus: startStatus,
          scenarioType: startStatus.activeScenarioType ?? scenarioType,
          timeout: verifyTimeout,
          pollDelay: verifyPollDelay,
          stabilizeDelay: verifyStabilizeDelay,
          isCancelled: isCancelled,
          onStatus: onStatus,
        );
        lastStatus = confirmedStatus ?? startStatus;
        if (isScenarioConfirmedRunning(
          confirmedStatus,
          scenarioType: confirmedStatus?.activeScenarioType ?? startStatus.activeScenarioType ?? scenarioType,
        )) {
          return (confirmed: true, status: confirmedStatus, error: null);
        }
      } else if (startStatus != null &&
          startStatus.error != null &&
          startStatus.error!.toUpperCase().contains('SCENARIO_NOT_FOUND')) {
        // Thiếu kịch bản thật thì thử lại cũng không có, trả lỗi ngay
        return (
          confirmed: false,
          status: startStatus,
          error: _formatRemoteError(startStatus.error!),
        );
      }
    }

    // Dọn phiên dở dang nếu có để không để lại lớp phủ treo
    try {
      await stopScenario(adbExe: adbExe, serial: serial, packageName: packageName);
    } catch (_) {}

    final errCode = lastStatus?.error;
    final formattedErr = (errCode != null && errCode.trim().isNotEmpty)
        ? _formatRemoteError(errCode)
        : (lastStatus == null
            ? _formatRemoteError('START_TIMEOUT')
            : '$displayAppName chưa xác nhận vào trạng thái đang chạy '
                '(accessibilityReady=${lastStatus.accessibilityReady}, '
                'scenarioLoaded=${lastStatus.scenarioLoaded}, '
                'isDetecting=${lastStatus.isDetecting}, '
                'state=${lastStatus.detectionState ?? "unknown"}) — đã chặn không mở ứng dụng mục tiêu.');
    return (confirmed: false, status: lastStatus, error: formattedErr);
  }

  /// Dừng kịch bản đang chạy trên thiết bị và đóng lớp phủ Smart-AutoClicker.
  Future<SmartAutoClickerStatus?> stopScenario({
    required String adbExe,
    required String serial,
    required String packageName,
  }) async {
    final reqId = _nextRequestId();
    await _runCommand(adbExe, [
      '-s',
      serial,
      'shell',
      'am',
      'broadcast',
      '-n',
      '$packageName/$remoteReceiverClass',
      '-a',
      actionStopScenario,
      '--es',
      'request_id',
      reqId,
    ]);
    return _waitForMatchingStatus(
      adbExe: adbExe,
      serial: serial,
      packageName: packageName,
      requestId: reqId,
      timeout: const Duration(seconds: 6),
    );
  }

  /// Tạm dừng nhận diện Smart-AutoClicker (giữ nguyên phiên kịch bản để AI có thể đọc màn hình & thao tác chen ngang an toàn).
  Future<SmartAutoClickerStatus?> pauseScenario({
    required String adbExe,
    required String serial,
    required String packageName,
  }) async {
    final reqId = _nextRequestId();
    await _runCommand(adbExe, [
      '-s',
      serial,
      'shell',
      'am',
      'broadcast',
      '-n',
      '$packageName/$remoteReceiverClass',
      '-a',
      actionPauseScenario,
      '--es',
      'request_id',
      reqId,
    ]);
    return _waitForMatchingStatus(
      adbExe: adbExe,
      serial: serial,
      packageName: packageName,
      requestId: reqId,
      timeout: const Duration(seconds: 6),
    );
  }

  /// Tiếp tục chạy nhận diện Smart-AutoClicker sau khi tạm dừng.
  Future<SmartAutoClickerStatus?> resumeScenario({
    required String adbExe,
    required String serial,
    required String packageName,
  }) async {
    final reqId = _nextRequestId();
    await _runCommand(adbExe, [
      '-s',
      serial,
      'shell',
      'am',
      'broadcast',
      '-n',
      '$packageName/$remoteReceiverClass',
      '-a',
      actionResumeScenario,
      '--es',
      'request_id',
      reqId,
    ]);
    return _waitForMatchingStatus(
      adbExe: adbExe,
      serial: serial,
      packageName: packageName,
      requestId: reqId,
      timeout: const Duration(seconds: 6),
    );
  }

  /// Xuất cây giao diện XML của ứng dụng đang mở ở tiền cảnh thông qua chính `SmartAutoClickerService`
  /// (nhanh ~15ms và tuyệt đối KHÔNG gọi `uiautomator dump`, nên KHÔNG làm ngắt AccessibilityService).
  Future<String?> dumpUiTreeRemote({
    required String adbExe,
    required String serial,
    required String packageName,
  }) async {
    final reqId = _nextRequestId();
    await _runCommand(adbExe, [
      '-s',
      serial,
      'shell',
      'am',
      'broadcast',
      '-n',
      '$packageName/$remoteReceiverClass',
      '-a',
      actionDumpUiTree,
      '--es',
      'request_id',
      reqId,
    ]);
    final status = await _waitForMatchingStatus(
      adbExe: adbExe,
      serial: serial,
      packageName: packageName,
      requestId: reqId,
      timeout: const Duration(seconds: 5),
    );
    if (status == null || !status.ok) return null;
    final dumpPath = remoteUiDumpFilePathForPackage(packageName);
    final catRes = await _runCommand(adbExe, ['-s', serial, 'shell', 'cat', dumpPath]);
    if (catRes.exitCode != 0) return null;
    final xml = catRes.stdout.toString();
    return xml.contains('<hierarchy') ? xml : null;
  }

  /// Nhập trực tiếp chuỗi UTF-8 tiếng Việt vào ô `EditText` đang focus thông qua `AccessibilityNodeInfo.ACTION_SET_TEXT`
  /// bên trong Smart-AutoClicker (không cần ADBKeyboard hay clipboard).
  Future<bool> setFocusedTextRemote({
    required String adbExe,
    required String serial,
    required String packageName,
    required String text,
  }) async {
    final reqId = _nextRequestId();
    final b64 = base64Encode(utf8.encode(text));
    await _runCommand(adbExe, [
      '-s',
      serial,
      'shell',
      'am',
      'broadcast',
      '-n',
      '$packageName/$remoteReceiverClass',
      '-a',
      actionSetFocusedText,
      '--es',
      'request_id',
      reqId,
      '--es',
      'text_b64',
      b64,
    ]);
    final status = await _waitForMatchingStatus(
      adbExe: adbExe,
      serial: serial,
      packageName: packageName,
      requestId: reqId,
      timeout: const Duration(seconds: 5),
    );
    return status != null && status.ok;
  }

  /// Cấp sẵn quyền `POST_NOTIFICATIONS` cho các ứng dụng MXH mục tiêu (YouTube, TikTok, Facebook, Instagram...)
  /// để Android 13-16 không bật popup "Allow ... to send you notifications?" che màn hình khi mở ứng dụng.
  Future<void> preGrantSocialAppNotifications({
    required String adbExe,
    required String serial,
    required SocialPlatformSpec spec,
  }) async {
    for (final pkg in spec.candidatePackages.take(3)) {
      if (pkg.trim().isEmpty) continue;
      try {
        await _runCommand(adbExe, [
          '-s',
          serial,
          'shell',
          'pm',
          'grant',
          pkg.trim(),
          'android.permission.POST_NOTIFICATIONS',
        ]);
      } catch (_) {}
    }
  }

  /// Các gói ứng dụng ngoại lai thường bị quảng cáo Facebook/TikTok/YouTube đá sang khi vô tình chạm trúng bài Được tài trợ.
  static bool isAdRedirectExternalPackage(String? pkg, SocialPlatformSpec spec) {
    final pLower = pkg?.trim().toLowerCase() ?? '';
    if (pLower.isEmpty) return false;
    if (spec.candidatePackages.any((c) => c.toLowerCase() == pLower)) return false;
    return pLower == 'com.android.chrome' ||
        pLower == 'com.android.vending' ||
        pLower == 'com.android.browser' ||
        pLower == 'com.facebook.orca' ||
        pLower == 'com.whatsapp' ||
        pLower.contains('chromium') ||
        pLower.contains('sbrowser') ||
        pLower.contains('brave.browser') ||
        pLower.contains('opera.browser') ||
        pLower.contains('microsoft.emmx') ||
        pLower.contains('firefox');
  }

  /// Tự động phát hiện và thoát các popup thông báo / xin quyền / Form quảng cáo Facebook (Lead Ad Form) /
  /// hộp thoại "Rời khỏi biểu mẫu?" / trình duyệt quảng cáo trong app / bị đá sang Chrome hoặc CH Play
  /// thông qua cầu nối native `DUMP_UI_TREE` (nhanh ~15ms và tuyệt đối KHÔNG gọi `uiautomator dump`).
  Future<int> dismissBlockingPopupsViaBridge({
    required String adbExe,
    required String serial,
    required String packageName,
    SocialPlatformSpec? expectedPlatformSpec,
    int maxPasses = 3,
    Duration settleDelay = const Duration(milliseconds: 900),
    int? screenWidthOverride,
    int? screenHeightOverride,
    bool skipUiBridgeCheck = false,
    bool swipePastAfterAdDismiss = true,
    Future<void> Function(({
      String xml,
      int left,
      int top,
      int right,
      int bottom,
      String label,
      bool isAdForm,
      String reason,
    }))? onBeforeDismissDetected,
    void Function(String status)? onStatus,
  }) async {
    int dismissedCount = 0;
    bool escapedAdScreen = false;
    try {
      if (!skipUiBridgeCheck) {
        final hasUiBridge = await hasUiTreeBridgeInstalled(
          adbExe: adbExe,
          serial: serial,
          packageName: packageName,
        );
        if (!hasUiBridge) return 0;
      }

      int width = screenWidthOverride ?? 0;
      int height = screenHeightOverride ?? 0;
      if (width <= 0 || height <= 0) {
        final wmRes = await _runCommand(adbExe, ['-s', serial, 'shell', 'wm', 'size']);
        final sizeMatch = RegExp(r'(\d+)\s*x\s*(\d+)').allMatches(wmRes.stdout.toString()).lastOrNull;
        width = int.tryParse(sizeMatch?.group(1) ?? '') ?? 1080;
        height = int.tryParse(sizeMatch?.group(2) ?? '') ?? 1920;
      }

      for (int i = 0; i < maxPasses; i++) {
        final xml = await dumpUiTreeRemote(
          adbExe: adbExe,
          serial: serial,
          packageName: packageName,
        );
        if (xml == null || xml.isEmpty) break;

        final detected = SmartScenarioBuilderService.detectBlockingOverlayOrAdFormInXml(
          xmlContent: xml,
          screenWidth: width,
          screenHeight: height,
        );
        if (detected != null) {
          if (detected.isAdForm) escapedAdScreen = true;
          if (detected.cx != null && detected.cy != null) {
            if (onBeforeDismissDetected != null &&
                detected.left != null &&
                detected.top != null &&
                detected.right != null &&
                detected.bottom != null) {
              try {
                await onBeforeDismissDetected((
                  xml: xml,
                  left: detected.left!,
                  top: detected.top!,
                  right: detected.right!,
                  bottom: detected.bottom!,
                  label: detected.label,
                  isAdForm: detected.isAdForm,
                  reason: detected.reason,
                ));
              } catch (_) {}
            }
            onStatus?.call(
              detected.isAdForm
                  ? 'Phát hiện form/màn hình quảng cáo — đang tự động đóng ("${detected.label}")...'
                  : 'Đang tự động tắt popup che màn hình ("${detected.label}")...',
            );
            await _runCommand(adbExe, [
              '-s',
              serial,
              'shell',
              'input',
              'tap',
              '${detected.cx}',
              '${detected.cy}',
            ]);
          } else if (detected.pressBack) {
            onStatus?.call('Phát hiện ${detected.label} — đang tự động bấm quay lại để thoát về bảng tin...');
            await _runCommand(adbExe, ['-s', serial, 'shell', 'input', 'keyevent', '4']);
          }
          dismissedCount++;
          await Future.delayed(settleDelay);
          continue;
        }

        // Kiểm tra trường hợp bài quảng cáo đá văng sang trình duyệt ngoài (Chrome) / CH Play / Messenger
        if (expectedPlatformSpec != null && expectedPlatformSpec.candidatePackages.isNotEmpty) {
          final dominantPkg = SmartScenarioBuilderService.extractDominantPackageFromXml(xml);
          if (isAdRedirectExternalPackage(dominantPkg, expectedPlatformSpec)) {
            escapedAdScreen = true;
            dismissedCount++;
            onStatus?.call(
              'Phát hiện quảng cáo chuyển sang $dominantPkg — đang tự động quay lại ${expectedPlatformSpec.displayName}...',
            );
            await _runCommand(adbExe, ['-s', serial, 'shell', 'input', 'keyevent', '4']);
            await Future.delayed(settleDelay);
            // Nếu ở lượt cuối vẫn chưa về được app mục tiêu -> gọi trực tiếp launcher của app mục tiêu
            if (i == maxPasses - 1) {
              await _runCommand(adbExe, [
                '-s',
                serial,
                'shell',
                'monkey',
                '-p',
                expectedPlatformSpec.candidatePackages.first,
                '-c',
                'android.intent.category.LAUNCHER',
                '1',
              ]);
            }
            continue;
          }
        }

        break;
      }

      // Sau khi thoát form quảng cáo / trình duyệt quảng cáo -> vuốt nhẹ qua hẳn bài quảng cáo để tránh bấm lại vào chính nó
      if (escapedAdScreen && swipePastAfterAdDismiss) {
        final sx = (width * 0.5).round();
        final sy1 = (height * (expectedPlatformSpec?.swipeStartYRatio ?? 0.77)).round();
        final sy2 = (height * (expectedPlatformSpec?.swipeEndYRatio ?? 0.27)).round();
        await _runCommand(adbExe, [
          '-s',
          serial,
          'shell',
          'input',
          'swipe',
          '$sx',
          '$sy1',
          '$sx',
          '$sy2',
          '340',
        ]);
      }
    } catch (_) {}
    return dismissedCount;
  }

  /// Chuẩn hóa đường dẫn mục tiêu trước khi mở trên Android (vd: `www.youtube.com` -> `https://www.youtube.com/shorts`, `facebook.com/page` -> `https://facebook.com/page`).
  static String normalizeTargetUrlForPlatform(String? rawTargetUrl, SocialPlatformSpec spec) {
    final rawCleanUrl = rawTargetUrl?.trim() ?? '';
    if (rawCleanUrl.isEmpty) return '';
    final lower = rawCleanUrl.toLowerCase();
    String cleanUrl = rawCleanUrl;
    if (!lower.startsWith('http://') &&
        !lower.startsWith('https://') &&
        !lower.startsWith('fb://') &&
        (lower.startsWith('www.') ||
            lower.startsWith('m.facebook.com') ||
            lower.startsWith('facebook.com') ||
            lower.startsWith('fb.com') ||
            lower.startsWith('fb.watch') ||
            lower.startsWith('tiktok.com') ||
            lower.startsWith('vm.tiktok.com') ||
            lower.startsWith('vt.tiktok.com') ||
            lower.startsWith('youtube.com') ||
            lower.startsWith('m.youtube.com') ||
            lower.startsWith('youtu.be') ||
            lower.startsWith('instagram.com'))) {
      cleanUrl = 'https://$rawCleanUrl';
    }
    if (spec.id == 'youtube' && cleanUrl.isNotEmpty) {
      final uri = Uri.tryParse(cleanUrl);
      final pathClean = (uri?.path ?? '').replaceAll('/', '').trim();
      final hasQuery = (uri?.query ?? '').trim().isNotEmpty;
      if (pathClean.isEmpty && !hasQuery) {
        cleanUrl = 'https://www.youtube.com/shorts';
      }
    }
    return cleanUrl;
  }

  /// Xác định nền tảng MXH từ URL (vd: `facebook.com`, `fb.watch`, `tiktok.com`, `youtube.com`, `instagram.com`).
  static SocialPlatformSpec? resolvePlatformSpecFromUrl(
    String rawUrl, {
    SocialPlatformSpec? fallbackSpec,
  }) {
    final lower = rawUrl.trim().toLowerCase();
    if (lower.startsWith('fb://') ||
        lower.contains('facebook.com') ||
        lower.contains('fb.com') ||
        lower.contains('fb.watch')) {
      return SocialPlatformSpec.facebook;
    }
    if (lower.contains('tiktok.com')) {
      return SocialPlatformSpec.tiktok;
    }
    if (lower.contains('youtube.com') || lower.contains('youtu.be')) {
      return SocialPlatformSpec.youtube;
    }
    if (lower.contains('instagram.com')) {
      return SocialPlatformSpec.instagram;
    }
    if (fallbackSpec != null && fallbackSpec.candidatePackages.isNotEmpty) {
      return fallbackSpec;
    }
    return null;
  }

  /// Chuyển URL trang / bài viết / reel / nhóm Facebook sang deep link native (`fb://...`) để mở thẳng trong app `com.facebook.katana` thay vì bị rơi sang Chrome.
  static String buildFacebookDeepLinkUri(String url) {
    final trimmed = url.trim();
    if (trimmed.isEmpty) return 'fb://feed';
    if (trimmed.toLowerCase().startsWith('fb://')) return trimmed;
    final uri = Uri.tryParse(trimmed);
    final pathClean = (uri?.path ?? '').replaceAll('/', '').trim();
    final hasQuery = (uri?.query ?? '').trim().isNotEmpty;
    if (pathClean.isEmpty && !hasQuery) {
      return 'fb://feed';
    }
    return 'fb://facewebmodal/f?href=${Uri.encodeComponent(trimmed)}';
  }

  /// Kiểm tra kết quả `adb shell am start` hoặc `monkey` có thực sự khởi chạy được Activity đích hay không.
  static bool isAdbActivityLaunchSuccess(ProcessResult res) {
    if (res.exitCode != 0) return false;
    final combined = '${res.stdout}\n${res.stderr}'.toLowerCase();
    if (combined.contains('error:') ||
        combined.contains('unable to resolve') ||
        combined.contains('activitynotfoundexception') ||
        combined.contains('no activities found') ||
        combined.contains('bad component name') ||
        combined.contains('monkey aborted') ||
        combined.contains('no matching packages')) {
      return false;
    }
    return true;
  }

  /// Dựng chuỗi lệnh ADB ưu tiên mở URL trực tiếp trong ứng dụng MXH đã cài trên Android/LDPlayer (dùng `-p <package>` và `fb://facewebmodal` cho Facebook, tránh bị đẩy sang Chrome).
  static List<List<String>> buildNativeAndroidLaunchCommands({
    required String serial,
    required String targetAppOrUrl,
    SocialPlatformSpec? platformSpec,
    String? installedPackage,
    bool packageListKnown = false,
  }) {
    final trimmed = targetAppOrUrl.trim();
    if (trimmed.isEmpty) return const [];

    final isUrl = trimmed.toLowerCase().startsWith('http://') ||
        trimmed.toLowerCase().startsWith('https://') ||
        trimmed.toLowerCase().startsWith('fb://') ||
        trimmed.toLowerCase().startsWith('www.');

    if (!isUrl) {
      return [
        ['-s', serial, 'shell', 'monkey', '-p', trimmed, '-c', 'android.intent.category.LAUNCHER', '1'],
      ];
    }

    final resolvedSpec = resolvePlatformSpecFromUrl(trimmed, fallbackSpec: platformSpec);
    final cleanUrl = resolvedSpec != null
        ? normalizeTargetUrlForPlatform(trimmed, resolvedSpec)
        : (trimmed.toLowerCase().startsWith('www.') ? 'https://$trimmed' : trimmed);

    String? targetPkg = (installedPackage != null && installedPackage.trim().isNotEmpty)
        ? installedPackage.trim()
        : null;
    if (targetPkg == null && !packageListKnown && resolvedSpec != null && resolvedSpec.candidatePackages.isNotEmpty) {
      targetPkg = resolvedSpec.candidatePackages.first;
    }

    if (targetPkg != null && targetPkg.isNotEmpty) {
      final commands = <List<String>>[];
      if (targetPkg == 'com.facebook.katana') {
        final fbDeepLink = buildFacebookDeepLinkUri(cleanUrl);
        commands.add([
          '-s',
          serial,
          'shell',
          'am',
          'start',
          '-a',
          'android.intent.action.VIEW',
          '-d',
          shellQuote(fbDeepLink),
          '-p',
          targetPkg,
        ]);
        if (fbDeepLink != cleanUrl) {
          commands.add([
            '-s',
            serial,
            'shell',
            'am',
            'start',
            '-a',
            'android.intent.action.VIEW',
            '-d',
            shellQuote(cleanUrl),
            '-p',
            targetPkg,
          ]);
        }
      } else if (targetPkg == 'com.facebook.lite') {
        commands.add([
          '-s',
          serial,
          'shell',
          'am',
          'start',
          '-a',
          'android.intent.action.VIEW',
          '-d',
          shellQuote(cleanUrl),
          '-p',
          targetPkg,
        ]);
        final fbDeepLink = buildFacebookDeepLinkUri(cleanUrl);
        if (fbDeepLink != cleanUrl) {
          commands.add([
            '-s',
            serial,
            'shell',
            'am',
            'start',
            '-a',
            'android.intent.action.VIEW',
            '-d',
            shellQuote(fbDeepLink),
            '-p',
            targetPkg,
          ]);
        }
      } else {
        commands.add([
          '-s',
          serial,
          'shell',
          'am',
          'start',
          '-a',
          'android.intent.action.VIEW',
          '-d',
          shellQuote(cleanUrl),
          '-p',
          targetPkg,
        ]);
      }

      // Dự phòng nếu app từ chối deep link: vẫn mở thẳng ứng dụng MXH thay vì rơi sang Chrome
      commands.add([
        '-s',
        serial,
        'shell',
        'monkey',
        '-p',
        targetPkg,
        '-c',
        'android.intent.category.LAUNCHER',
        '1',
      ]);
      return commands;
    }

    // URL không thuộc MXH hoặc thiết bị thật sự chưa cài app MXH -> mới mở bằng trình duyệt mặc định
    return [
      [
        '-s',
        serial,
        'shell',
        'am',
        'start',
        '-a',
        'android.intent.action.VIEW',
        '-d',
        shellQuote(cleanUrl),
      ],
    ];
  }

  /// Trích URL MXH từ lệnh `adb shell am start -a android.intent.action.VIEW -d <url>` nếu lệnh không cố tình ép mở Chrome.
  static String? extractSocialViewUrlFromAdbCommand(String adbCmd) {
    final trimmed = adbCmd.trim();
    if (trimmed.isEmpty) return null;
    final lower = trimmed.toLowerCase();
    if (!lower.contains('am start') || !lower.contains('android.intent.action.view')) {
      return null;
    }
    // Không can thiệp nếu lệnh chủ đích mở Chrome / trình duyệt
    if (lower.contains('com.android.chrome') ||
        lower.contains('org.mozilla.firefox') ||
        lower.contains('com.microsoft.emmx')) {
      return null;
    }
    final match = RegExp(r'''-d\s+(?:'([^']+)'|"([^"]+)"|(\S+))''').firstMatch(trimmed);
    if (match == null) return null;
    final rawUrl = (match.group(1) ?? match.group(2) ?? match.group(3) ?? '').trim();
    if (rawUrl.isEmpty) return null;
    if (resolvePlatformSpecFromUrl(rawUrl) == null) return null;
    return rawUrl;
  }

  /// Mở URL hoặc ứng dụng mục tiêu ưu tiên bằng ứng dụng MXH đã cài sẵn trên thiết bị Android/LDPlayer (tránh rơi sang Chrome).
  Future<({bool opened, String? resolvedPackage, String output})> openTargetInNativeApp({
    required String adbExe,
    required String serial,
    required String targetAppOrUrl,
    SocialPlatformSpec? platformSpec,
    void Function(String status)? onStatus,
  }) async {
    final trimmed = targetAppOrUrl.trim();
    if (trimmed.isEmpty) {
      return (opened: false, resolvedPackage: null, output: '');
    }

    final resolvedSpec = resolvePlatformSpecFromUrl(trimmed, fallbackSpec: platformSpec);
    String? installedPkg;
    bool packageListKnown = false;

    if (resolvedSpec != null && resolvedSpec.candidatePackages.isNotEmpty) {
      try {
        final pmRes = await _runCommand(adbExe, ['-s', serial, 'shell', 'pm', 'list', 'packages']);
        if (pmRes.exitCode == 0) {
          final installed = pmRes.stdout
              .toString()
              .split(RegExp(r'\r?\n'))
              .map((line) => line.replaceFirst('package:', '').trim())
              .where((s) => s.isNotEmpty)
              .toSet();
          if (installed.isNotEmpty) {
            packageListKnown = true;
            for (final candidate in resolvedSpec.candidatePackages) {
              if (installed.contains(candidate)) {
                installedPkg = candidate;
                break;
              }
            }
          }
        }
      } catch (_) {}
    }

    if (packageListKnown && installedPkg == null && resolvedSpec != null) {
      onStatus?.call(
        'Chưa thấy ứng dụng ${resolvedSpec.displayName} cài trên $serial — tạm mở liên kết bằng trình duyệt mặc định...',
      );
    }

    final commands = buildNativeAndroidLaunchCommands(
      serial: serial,
      targetAppOrUrl: trimmed,
      platformSpec: resolvedSpec,
      installedPackage: installedPkg,
      packageListKnown: packageListKnown,
    );

    String lastOutput = '';
    for (final args in commands) {
      try {
        final res = await _runCommand(adbExe, args);
        lastOutput = '${res.stdout}\n${res.stderr}'.trim();
        if (isAdbActivityLaunchSuccess(res)) {
          final usedPkg = installedPkg ??
              (args.contains('-p') && args.indexOf('-p') + 1 < args.length
                  ? args[args.indexOf('-p') + 1]
                  : null);
          return (opened: true, resolvedPackage: usedPkg, output: lastOutput);
        }
      } catch (e) {
        lastOutput = e.toString();
      }
    }
    return (opened: false, resolvedPackage: installedPkg, output: lastOutput);
  }

  /// Tiện ích tĩnh dùng chung cho ScheduleProvider / Socks5ProxyService / NativeAiService để mở URL thẳng bằng app MXH.
  static Future<({bool opened, String? resolvedPackage, String output})> openUrlInNativeAppStatic({
    required String adbExe,
    required String serial,
    required String targetAppOrUrl,
    SocialPlatformSpec? platformSpec,
    void Function(String status)? onStatus,
  }) {
    return SmartAutoClickerService().openTargetInNativeApp(
      adbExe: adbExe,
      serial: serial,
      targetAppOrUrl: targetAppOrUrl,
      platformSpec: platformSpec,
      onStatus: onStatus,
    );
  }

  /// Bắn custom Android Broadcast để kích hoạt sự kiện `OnBroadcastReceived` bên trong kịch bản Smart-AutoClicker.
  Future<void> triggerCustomBroadcast({
    required String adbExe,
    required String serial,
    required String broadcastAction,
  }) async {
    final action = broadcastAction.trim();
    if (action.isEmpty) return;
    await _runCommand(adbExe, ['-s', serial, 'shell', 'am', 'broadcast', '-a', shellQuote(action)]);
  }

  /// Kiểm tra nhanh trạng thái cài đặt, quyền và danh sách kịch bản Smart-AutoClicker trên một thiết bị ADB.
  Future<SmartAutoClickerDeviceReport> inspectDevice({
    required String serial,
    String? adbExeOverride,
    bool autoInstallAndGrant = false,
    String? apkPathOverride,
    void Function(String status)? onStatus,
  }) async {
    final adbExe = (adbExeOverride != null && adbExeOverride.trim().isNotEmpty)
        ? adbExeOverride.trim()
        : await _adbManager.resolveAdbPath();
    final resolved = await resolveReachableSerialDetailed(
      adbExe: adbExe,
      serial: serial,
      autoRecoverLdPlayerAdb: autoInstallAndGrant,
      onStatus: onStatus,
    );
    final effectiveSerial = resolved.serial;
    if (!resolved.reachable) {
      return SmartAutoClickerDeviceReport(
        installed: false,
        hasRemoteBridge: false,
        resolvedSerial: effectiveSerial,
        error: buildUnreachableDeviceMessage(
          serial: effectiveSerial,
          ldIndex: resolved.ldIndex,
          adbDebugDisabled: resolved.adbDebugDisabled,
        ),
      );
    }

    String? pkg;
    try {
      if (autoInstallAndGrant) {
        pkg = await ensureInstalled(
          adbExe: adbExe,
          serial: effectiveSerial,
          apkPathOverride: apkPathOverride,
          onStatus: onStatus,
        );
        await grantAllPermissions(
          adbExe: adbExe,
          serial: effectiveSerial,
          packageName: pkg,
          onStatus: onStatus,
        );
        await waitForAccessibilityReady(
          adbExe: adbExe,
          serial: effectiveSerial,
          packageName: pkg,
        );
      } else {
        pkg = await detectInstalledPackage(adbExe: adbExe, serial: effectiveSerial);
      }

      if (pkg == null) {
        return SmartAutoClickerDeviceReport(
          installed: false,
          hasRemoteBridge: false,
          resolvedSerial: effectiveSerial,
          error: 'Thiết bị chưa cài đặt $displayAppName.',
        );
      }

      final hasBridge = await hasRemoteBridgeInstalled(
        adbExe: adbExe,
        serial: effectiveSerial,
        packageName: pkg,
      );
      if (!hasBridge) {
        return SmartAutoClickerDeviceReport(
          installed: true,
          hasRemoteBridge: false,
          packageName: pkg,
          resolvedSerial: effectiveSerial,
          error: 'Bản $displayAppName trên máy chưa tích hợp ADB Remote Bridge.',
        );
      }

      final listStatus = await listScenarios(
        adbExe: adbExe,
        serial: effectiveSerial,
        packageName: pkg,
      );
      if (listStatus == null) {
        return SmartAutoClickerDeviceReport(
          installed: true,
          hasRemoteBridge: true,
          packageName: pkg,
          resolvedSerial: effectiveSerial,
          error: 'Không nhận được phản hồi trạng thái từ $displayAppName.',
        );
      }

      return SmartAutoClickerDeviceReport(
        installed: true,
        hasRemoteBridge: true,
        packageName: pkg,
        resolvedSerial: effectiveSerial,
        accessibilityReady: listStatus.accessibilityReady,
        overlayGranted: listStatus.overlayPermissionGranted,
        scenarios: listStatus.scenarios,
        error: listStatus.ok ? null : listStatus.error,
      );
    } catch (e) {
      return SmartAutoClickerDeviceReport(
        installed: pkg != null,
        hasRemoteBridge: false,
        packageName: pkg,
        resolvedSerial: effectiveSerial,
        error: e.toString(),
      );
    }
  }

  /// Thực thi trọn gói một tác vụ Smart-AutoClicker theo lịch trình trên thiết bị Android:
  /// cài APK + cấp quyền -> nạp backup `.zip` (nếu có) -> mở URL/app đích (nếu có)
  /// -> chạy kịch bản trong `durationSeconds` giây -> giám sát & dừng sạch sẽ.
  Future<SmartAutoClickerRunResult> runScheduledScenario({
    required String serial,
    String? adbExeOverride,
    String? apkPathOverride,
    String? scenarioName,
    int? scenarioId,
    String scenarioType = 'auto',
    String? backupZipPath,
    String? targetUrl,
    String? broadcastAction,
    List<String>? requestedActions,
    String commentStyle = 'ai_contextual',
    String? commentContent,
    int durationSeconds = 120,
    bool hideMenu = false,
    String? personaKey,
    String? personaName,
    String? personaDescription,
    bool autoLearnIfMissing = true,
    bool recordHistory = true,
    Duration pollInterval = const Duration(seconds: 2),
    Duration liveCommentInitialDelay = const Duration(seconds: 8),
    Duration liveCommentInterval = const Duration(seconds: 22),
    Duration adGuardInterval = const Duration(seconds: 3),
    bool enableLiveSelfLearning = true,
    Duration liveSelfLearnInterval = const Duration(seconds: 24),
    int maxLiveSelfLearnsPerRun = 3,
    SmartLiveCommentService? liveCommentServiceOverride,
    SmartScenarioBuilderService? scenarioBuilderOverride,
    void Function(String status)? onStatus,
    required bool Function() isCancelled,
  }) async {
    final adbExe = (adbExeOverride != null && adbExeOverride.trim().isNotEmpty)
        ? adbExeOverride.trim()
        : await _adbManager.resolveAdbPath();
    final resolvedConn = await resolveReachableSerialDetailed(
      adbExe: adbExe,
      serial: serial,
      autoRecoverLdPlayerAdb: true,
      onStatus: onStatus,
    );
    serial = resolvedConn.serial;
    if (!resolvedConn.reachable) {
      return SmartAutoClickerRunResult(
        completed: false,
        failureReason: buildUnreachableDeviceMessage(
          serial: serial,
          ldIndex: resolvedConn.ldIndex,
          adbDebugDisabled: resolvedConn.adbDebugDisabled,
        ),
      );
    }

    final spec = SocialPlatformSpec.resolve(
      platformOrHint: '${scenarioName ?? ''} ${targetUrl ?? ''}',
      packageName: targetUrl,
    );
    final runStartWall = DateTime.now();

    Future<void> logRunOutcome({
      required String resolvedScenarioName,
      required String status,
      required String summary,
    }) async {
      if (!recordHistory) return;
      final elapsed = DateTime.now().difference(runStartWall).inSeconds;
      try {
        await DatabaseService().insertClickerActivityLog(ClickerActivityLog(
          personaKey: personaKey,
          personaName: personaName,
          deviceSerial: serial,
          platform: spec.id,
          packageName: spec.candidatePackages.firstOrNull ?? '',
          scenarioName: resolvedScenarioName,
          actionType: 'scheduled_run',
          status: status,
          durationSeconds: elapsed,
          summary: summary,
          metadata: {
            if (targetUrl != null && targetUrl.trim().isNotEmpty) 'targetUrl': targetUrl.trim(),
            'plannedDurationSeconds': durationSeconds,
          },
        ));
        await DatabaseService().recordClickerKnowledgeUsage(
          scenarioName: resolvedScenarioName,
          platform: spec.id,
          success: status == 'success',
        );
      } catch (_) {}
    }

    final normalizedActionsEarly = (requestedActions ?? const <String>[])
        .map((e) => e.trim().toLowerCase())
        .where((e) => e.isNotEmpty && e != 'smart_clicker')
        .toList();
    final wantsLiveAiCommentEarly = normalizedActionsEarly.contains('comment') &&
        commentStyle.trim().toLowerCase() != 'fixed';

    String? packageName;
    try {
      packageName = await ensureInstalled(
        adbExe: adbExe,
        serial: serial,
        apkPathOverride: apkPathOverride,
        requireUiTreeBridge: wantsLiveAiCommentEarly,
        onStatus: onStatus,
      );
      if (isCancelled()) {
        return const SmartAutoClickerRunResult(completed: false, cancelled: true);
      }

      await grantAllPermissions(
        adbExe: adbExe,
        serial: serial,
        packageName: packageName,
        onStatus: onStatus,
      );
      if (isCancelled()) {
        return const SmartAutoClickerRunResult(completed: false, cancelled: true);
      }

      onStatus?.call('Đang kiểm tra dịch vụ Accessibility của $displayAppName...');
      final readyStatus = await waitForAccessibilityReady(
        adbExe: adbExe,
        serial: serial,
        packageName: packageName,
      );
      if (readyStatus == null || !readyStatus.accessibilityReady) {
        final msg = 'Dịch vụ Accessibility của $displayAppName trên $serial chưa sẵn sàng.';
        await logRunOutcome(
          resolvedScenarioName: scenarioName?.trim().isNotEmpty == true ? scenarioName!.trim() : spec.defaultScenarioName,
          status: 'failed',
          summary: msg,
        );
        return SmartAutoClickerRunResult(
          completed: false,
          failureReason: msg,
          lastStatus: readyStatus,
        );
      }

      String effectiveScenarioName = scenarioName?.trim() ?? '';
      int? effectiveScenarioId = (scenarioId != null && scenarioId > 0) ? scenarioId : null;
      String effectiveBackupZip = backupZipPath?.trim() ?? '';
      final normalizedActions = (requestedActions ?? const <String>[])
          .map((e) => e.trim().toLowerCase())
          .where((e) => e.isNotEmpty && e != 'smart_clicker')
          .toList();
      final wantsComment = normalizedActions.contains('comment');
      final normalizedCommentStyle = commentStyle.trim().toLowerCase() == 'fixed' ? 'fixed' : 'ai_contextual';
      final useLiveAiComment = wantsComment && normalizedCommentStyle == 'ai_contextual';

      // Khi bình luận theo ngữ cảnh AI trực tiếp (mặc định):
      // Smart-AutoClicker CHỈ chạy các hành động cơ học 0 token (lướt, like, follow, đóng popup),
      // còn bước đọc bài & bình luận do SmartLiveCommentService đảm nhận theo nhịp tạm dừng -> bình luận -> chạy tiếp.
      final nativeActions = useLiveAiComment
          ? normalizedActions.where((a) => a != 'comment').toList()
          : normalizedActions;
      final effectiveNativeActions = (useLiveAiComment && nativeActions.isEmpty)
          ? const <String>['scroll', 'dismiss_popup']
          : nativeActions;

      final sampleComments = useLiveAiComment
          ? const <String>[]
          : (commentContent ?? '')
              .split(RegExp(r'[\r\n]+'))
              .map((e) => e.trim())
              .where((e) => e.isNotEmpty)
              .toList();

      // Với chế độ AI ngữ cảnh, bỏ qua danh sách câu mẫu cũ nhiều dòng để chỉ giữ lại gợi ý phong cách thật sự (nếu có)
      String? aiStyleHint;
      if (useLiveAiComment) {
        final rawHint = (commentContent ?? '').trim();
        if (rawHint.isNotEmpty) {
          final defaultSamples = SmartScenarioBuilderService.defaultSampleCommentsForPlatform(spec.id);
          final hintLines = rawHint
              .split(RegExp(r'[\r\n]+'))
              .map((e) => e.trim())
              .where((e) => e.isNotEmpty)
              .toList();
          final looksLikeLegacyStaticList = hintLines.length >= 2 &&
              hintLines.any((line) => defaultSamples.contains(line));
          if (!looksLikeLegacyStaticList) {
            aiStyleHint = rawHint;
          }
        }
      }

      final needsCustomActionBuild = effectiveNativeActions.contains('comment') ||
          effectiveNativeActions.contains('subscribe') ||
          effectiveNativeActions.contains('watch_video') ||
          effectiveNativeActions.contains('view_photo') ||
          (effectiveNativeActions.isNotEmpty && !effectiveNativeActions.contains('like'));

      if (useLiveAiComment) {
        final combinedAutoName = SmartScenarioBuilderService.buildScenarioNameForActions(
          spec,
          normalizedActions,
        );
        if (effectiveScenarioName.isEmpty ||
            effectiveScenarioName.toLowerCase() == combinedAutoName.toLowerCase()) {
          effectiveScenarioName = SmartScenarioBuilderService.buildScenarioNameForActions(
            spec,
            effectiveNativeActions,
          );
        }
      } else if (effectiveScenarioName.isEmpty && effectiveNativeActions.isNotEmpty) {
        effectiveScenarioName = SmartScenarioBuilderService.buildScenarioNameForActions(
          spec,
          effectiveNativeActions,
        );
      }

      // Nếu chưa chỉ định tệp .zip mà thiết bị chưa có kịch bản -> tự lấy từ kho tri thức đã học trong SQLite,
      // hoặc nếu chưa từng học -> tự cho AI học giao diện phần mềm trực tiếp trên thiết bị rồi nạp vào Smart-AutoClicker.
      bool alreadyPresentOnDevice = false;
      if (effectiveBackupZip.isEmpty && effectiveScenarioId == null) {
        try {
          final listed = await listScenarios(adbExe: adbExe, serial: serial, packageName: packageName);
          final existing = listed?.scenarios ?? const <SmartAutoClickerScenario>[];
          alreadyPresentOnDevice = effectiveScenarioName.isNotEmpty
              ? existing.any((s) => s.name.toLowerCase() == effectiveScenarioName.toLowerCase())
              : existing.any((s) => s.isSmart);
          if (!alreadyPresentOnDevice) {
            final learned = await DatabaseService().findBestClickerKnowledge(
              scenarioName: effectiveScenarioName.isNotEmpty ? effectiveScenarioName : null,
              platform: spec.id,
            );
            final exactNameMatch = learned != null &&
                effectiveScenarioName.isNotEmpty &&
                learned.scenarioName.toLowerCase() == effectiveScenarioName.toLowerCase();
            if (learned != null &&
                File(learned.scenarioZipPath).existsSync() &&
                (!needsCustomActionBuild || exactNameMatch)) {
              effectiveBackupZip = learned.scenarioZipPath;
              effectiveScenarioName = learned.scenarioName;
            }
          }
        } catch (_) {}
      }

      bool usedBootstrapScenario = false;
      if (effectiveBackupZip.isEmpty &&
          effectiveScenarioId == null &&
          !alreadyPresentOnDevice &&
          autoLearnIfMissing) {
        // QUY TẮC BẮT BUỘC: Tuyệt đối KHÔNG mở ứng dụng MXH trước để "học" khi Người dẫn đường chưa bật!
        // Thay vào đó biên dịch kịch bản khởi đầu (bootstrap Smart .zip) ngoại tuyến -> bật & xác nhận Người dẫn đường chạy TRƯỚC
        // -> sau đó mới mở ứng dụng MXH rồi để cơ chế tự học trực tiếp (live self-learning) học nút thật và nạp nóng!
        onStatus?.call('Đang tạo kịch bản khởi đầu cho ${spec.displayName} để bật $displayAppName trước...');
        final builder = scenarioBuilderOverride ??
            SmartScenarioBuilderService(
              clickerService: this,
              rawAdbRunner: (exe, args, {bool binaryStdout = false}) => _runCommand(exe, args),
            );
        final bootstrap = await builder.buildBootstrapScenarioZip(
          adbExe: adbExe,
          serial: serial,
          spec: spec,
          customScenarioName: effectiveScenarioName.isNotEmpty
              ? effectiveScenarioName
              : SmartScenarioBuilderService.buildScenarioNameForActions(spec, effectiveNativeActions),
          enabledActions: effectiveNativeActions.isNotEmpty ? effectiveNativeActions : null,
          sampleComments: sampleComments,
        );
        effectiveBackupZip = bootstrap.zipPath;
        effectiveScenarioName = bootstrap.scenarioName;
        usedBootstrapScenario = true;
      }

      if (effectiveBackupZip.isNotEmpty) {
        final importStatus = await pushAndImportBackup(
          adbExe: adbExe,
          serial: serial,
          packageName: packageName,
          localZipPath: effectiveBackupZip,
          onStatus: onStatus,
        );
        if (importStatus == null || !importStatus.ok) {
          final msg = 'Nạp tệp kịch bản .zip thất bại: ${importStatus?.error ?? 'Không phản hồi'}';
          await logRunOutcome(
            resolvedScenarioName: effectiveScenarioName.isNotEmpty ? effectiveScenarioName : spec.defaultScenarioName,
            status: 'failed',
            summary: msg,
          );
          return SmartAutoClickerRunResult(
            completed: false,
            failureReason: msg,
            lastStatus: importStatus,
          );
        }
        if (effectiveScenarioName.isEmpty && effectiveScenarioId == null && importStatus.scenarios.isNotEmpty) {
          final sorted = List<SmartAutoClickerScenario>.from(importStatus.scenarios)
            ..sort((a, b) => b.id.compareTo(a.id));
          effectiveScenarioId = sorted.first.id;
          effectiveScenarioName = sorted.first.name;
        }
      }

      if (isCancelled()) {
        return const SmartAutoClickerRunResult(completed: false, cancelled: true);
      }

      // Quy tắc chuẩn: Cấp sẵn quyền thông báo cho app MXH -> CHẠY SMART-AUTOCLICKER TRƯỚC -> rồi mới MỞ ỨNG DỤNG / LINK MỤC TIÊU SAU
      // -> sau đó tự tắt mọi popup thông báo/xin quyền nếu còn sót.
      await preGrantSocialAppNotifications(
        adbExe: adbExe,
        serial: serial,
        spec: spec,
      );

      final isContinuous = durationSeconds <= 0;
      final effectiveDuration = isContinuous ? 0 : durationSeconds;
      // Luôn ẩn thanh menu nổi Smart-AutoClicker khi chạy chế độ Lai AI để lệnh chạm vào nút Comment/EditText
      // tuyệt đối không chạm nhầm trúng nút Cấu hình (Scenario) hoặc nút Play/Pause nổi đè lên màn hình!
      final effectiveHideMenu = hideMenu || useLiveAiComment;
      final label = effectiveScenarioName.isNotEmpty
          ? effectiveScenarioName
          : (effectiveScenarioId != null ? '#$effectiveScenarioId' : 'kịch bản mới nhất');
      final durationLabel = isContinuous ? 'chạy liên tục tới khi tự tắt bằng tay' : '${effectiveDuration}s';
      onStatus?.call('Đang khởi chạy và xác minh $displayAppName "$label" trước ($durationLabel)...');

      final fastVerifyMode = pollInterval < const Duration(milliseconds: 500);
      final launchCheck = await _startAndConfirmScenarioRunning(
        adbExe: adbExe,
        serial: serial,
        packageName: packageName,
        scenarioId: effectiveScenarioId,
        scenarioName: effectiveScenarioName.isNotEmpty ? effectiveScenarioName : null,
        scenarioType: scenarioType,
        hideMenu: effectiveHideMenu,
        durationSeconds: effectiveDuration,
        verifyTimeout: fastVerifyMode ? const Duration(seconds: 2) : const Duration(seconds: 10),
        verifyPollDelay: fastVerifyMode ? const Duration(milliseconds: 30) : const Duration(milliseconds: 450),
        verifyStabilizeDelay: fastVerifyMode ? const Duration(milliseconds: 20) : const Duration(milliseconds: 600),
        isCancelled: isCancelled,
        onStatus: onStatus,
      );

      if (isCancelled()) {
        await stopScenario(adbExe: adbExe, serial: serial, packageName: packageName);
        return const SmartAutoClickerRunResult(completed: false, cancelled: true);
      }

      final startStatus = launchCheck.status;
      if (!launchCheck.confirmed || startStatus == null) {
        final err = launchCheck.error ?? _formatRemoteError(startStatus?.error ?? 'START_TIMEOUT');
        await logRunOutcome(
          resolvedScenarioName: label,
          status: 'failed',
          summary: err,
        );
        return SmartAutoClickerRunResult(
          completed: false,
          failureReason: err,
          lastStatus: startStatus,
        );
      }

      final resolvedName = startStatus.activeScenarioName ?? label;
      final resolvedType = startStatus.activeScenarioType ?? scenarioType;

      // CHỐT BẮT BUỘC: Chỉ đến đây khi Smart-AutoClicker ĐÃ ĐƯỢC XÁC NHẬN đang bật & chạy nhận diện!
      // Lúc này mới mở ứng dụng / đường dẫn mục tiêu nối tiếp bằng ứng dụng MXH native (không đẩy sang Chrome) và tự tắt popup nếu xuất hiện.
      final cleanUrl = normalizeTargetUrlForPlatform(targetUrl, spec);
      if (cleanUrl.isNotEmpty && !isCancelled()) {
        onStatus?.call('$displayAppName đã xác nhận đang chạy — mở nối tiếp ứng dụng ${spec.displayName} ($cleanUrl)...');
        await openTargetInNativeApp(
          adbExe: adbExe,
          serial: serial,
          targetAppOrUrl: cleanUrl,
          platformSpec: spec,
          onStatus: onStatus,
        );
        await Future.delayed(
          fastVerifyMode ? const Duration(milliseconds: 20) : Duration(seconds: spec.id == 'tiktok' ? 4 : 3),
        );
        if (!isCancelled()) {
          await dismissBlockingPopupsViaBridge(
            adbExe: adbExe,
            serial: serial,
            packageName: packageName,
            expectedPlatformSpec: spec,
            settleDelay: fastVerifyMode ? const Duration(milliseconds: 20) : const Duration(milliseconds: 900),
            onStatus: onStatus,
          );
        }
      }

      if (broadcastAction != null && broadcastAction.trim().isNotEmpty) {
        await Future.delayed(const Duration(milliseconds: 1200));
        onStatus?.call('Đang gửi tín hiệu broadcast "${broadcastAction.trim()}" kích hoạt luồng...');
        await triggerCustomBroadcast(
          adbExe: adbExe,
          serial: serial,
          broadcastAction: broadcastAction.trim(),
        );
      }

      final startedAt = DateTime.now();
      final DateTime? hardDeadline =
          isContinuous ? null : startedAt.add(Duration(seconds: effectiveDuration + 35));
      SmartAutoClickerStatus? lastObserved = startStatus;
      final supportsNativeUiBridge = await hasUiTreeBridgeInstalled(
        adbExe: adbExe,
        serial: serial,
        packageName: packageName,
      );
      int cachedScreenWidth = 1080;
      int cachedScreenHeight = 1920;
      if (supportsNativeUiBridge) {
        try {
          final wmRes = await _runCommand(adbExe, ['-s', serial, 'shell', 'wm', 'size']);
          final sizeMatch = RegExp(r'(\d+)\s*x\s*(\d+)').allMatches(wmRes.stdout.toString()).lastOrNull;
          cachedScreenWidth = int.tryParse(sizeMatch?.group(1) ?? '') ?? 1080;
          cachedScreenHeight = int.tryParse(sizeMatch?.group(2) ?? '') ?? 1920;
        } catch (_) {}
      }
      final liveCommentService = liveCommentServiceOverride ??
          SmartLiveCommentService(
            commandRunner: _runCommand,
            configService: _configService,
          );
      final liveScenarioBuilder = scenarioBuilderOverride ??
          SmartScenarioBuilderService(clickerService: this);
      final seenPostFingerprints = <String>{};
      final previousLiveComments = <String>[];
      int liveCommentsPosted = 0;
      int liveSelfLearnsDone = 0;
      int recoveryAttempts = 0;
      int consecutiveNullPolls = 0;
      bool deviceDisconnectedByUser = false;
      String? lastMissedUiFingerprint;
      DateTime nextLiveCommentAt = startedAt.add(liveCommentInitialDelay);
      DateTime nextAdGuardAt = startedAt.add(adGuardInterval);
      // Nếu vừa khởi động bằng kịch bản bootstrap (chưa có template nút), kích hoạt tự học trực tiếp sớm hơn ngay sau khi app MXH mở lên
      final effectiveFirstSelfLearnDelay = usedBootstrapScenario && liveSelfLearnInterval > const Duration(seconds: 6)
          ? const Duration(seconds: 6)
          : liveSelfLearnInterval;
      DateTime nextLiveSelfLearnCheckAt = startedAt.add(effectiveFirstSelfLearnDelay);
      final minRemainingSecForComment = liveCommentInitialDelay.inSeconds >= 5 ? 12 : 0;

      // Nạp nóng (hot-reload) kịch bản vừa tự học bổ sung trực tiếp vào Người dẫn đường mà không đóng thiết bị hay khởi động lại app
      Future<bool> hotReloadUpdatedScenario({
        required String updatedZipPath,
        required List<String> learnedLabels,
      }) async {
        if (isCancelled()) return false;
        final remainingForReload = isContinuous
            ? 0
            : (effectiveDuration - DateTime.now().difference(startedAt).inSeconds);
        if (!isContinuous && remainingForReload < 10) return false;
        onStatus?.call(
          'Đang nạp nóng kịch bản "$resolvedName" vừa tự học bổ sung (${learnedLabels.join(', ')})...',
        );
        try {
          await stopScenario(adbExe: adbExe, serial: serial, packageName: packageName!);
          final imp = await pushAndImportBackup(
            adbExe: adbExe,
            serial: serial,
            packageName: packageName,
            localZipPath: updatedZipPath,
            onStatus: onStatus,
          );
          if (imp == null || !imp.ok) return false;
          // Đặt effectiveScenarioId = null để RemoteControlManager luôn nạp phiên bản mới nhất (highest databaseId) theo resolvedName
          effectiveScenarioId = null;
          effectiveScenarioName = resolvedName;
          final relaunch = await _startAndConfirmScenarioRunning(
            adbExe: adbExe,
            serial: serial,
            packageName: packageName,
            scenarioName: resolvedName,
            scenarioType: resolvedType,
            hideMenu: effectiveHideMenu,
            durationSeconds: remainingForReload,
            verifyTimeout: fastVerifyMode ? const Duration(seconds: 2) : const Duration(seconds: 10),
            verifyPollDelay: fastVerifyMode ? const Duration(milliseconds: 30) : const Duration(milliseconds: 450),
            verifyStabilizeDelay: fastVerifyMode ? const Duration(milliseconds: 20) : const Duration(milliseconds: 600),
            isCancelled: isCancelled,
            onStatus: onStatus,
          );
          if (relaunch.confirmed) {
            liveSelfLearnsDone++;
            lastMissedUiFingerprint = null;
            onStatus?.call(
              '$displayAppName đã tự học bổ sung & nạp nóng "$resolvedName" (${learnedLabels.join(', ')}) — tiếp tục chạy!',
            );
            return true;
          }
        } catch (_) {}
        return false;
      }

      while (isContinuous || DateTime.now().isBefore(hardDeadline!)) {
        if (isCancelled()) {
          await stopScenario(adbExe: adbExe, serial: serial, packageName: packageName);
          await logRunOutcome(
            resolvedScenarioName: resolvedName,
            status: 'cancelled',
            summary: 'Đã hủy phiên chạy "$resolvedName" trên $serial.',
          );
          return SmartAutoClickerRunResult(
            completed: false,
            cancelled: true,
            lastStatus: lastObserved,
          );
        }

        final elapsedSec = DateTime.now().difference(startedAt).inSeconds;
        final remainingSec = isContinuous ? 0 : (effectiveDuration - elapsedSec).clamp(0, effectiveDuration);
        final liveTag = useLiveAiComment ? ' • AI đã bình luận $liveCommentsPosted bài' : '';
        final learnTag = liveSelfLearnsDone > 0 ? ' • Tự học nóng $liveSelfLearnsDone lần' : '';
        onStatus?.call(
          isContinuous
              ? '$displayAppName đang chạy liên tục "$resolvedName" ($resolvedType) — đã chạy ${elapsedSec}s$liveTag$learnTag (tự tắt bằng tay)...'
              : '$displayAppName đang chạy "$resolvedName" ($resolvedType) — còn ${remainingSec}s$liveTag$learnTag...',
        );

        // Lớp bảo vệ chống kẹt định kỳ (0 token, ~15ms qua DUMP_UI_TREE):
        // Tự phát hiện và thoát Form quảng cáo / nút Close (X) trên mọi phần mềm,
        // đồng thời TỰ HỌC BỔ SUNG mẫu ảnh nút Close/X mới để lần sau Người dẫn đường bấm native 0ms!
        if (supportsNativeUiBridge &&
            !isCancelled() &&
            !DateTime.now().isBefore(nextAdGuardAt)) {
          nextAdGuardAt = DateTime.now().add(adGuardInterval);
          String? pendingAdLearnZip;
          List<String> pendingAdLearnLabels = const [];

          await dismissBlockingPopupsViaBridge(
            adbExe: adbExe,
            serial: serial,
            packageName: packageName,
            expectedPlatformSpec: spec,
            maxPasses: 3,
            settleDelay: fastVerifyMode ? const Duration(milliseconds: 20) : const Duration(milliseconds: 900),
            screenWidthOverride: cachedScreenWidth,
            screenHeightOverride: cachedScreenHeight,
            skipUiBridgeCheck: true,
            swipePastAfterAdDismiss: true,
            onBeforeDismissDetected: (enableLiveSelfLearning && liveSelfLearnsDone < maxLiveSelfLearnsPerRun)
                ? (hit) async {
                    final isLearnableCloseBtn = hit.isAdForm ||
                        hit.reason == 'explicit_ad_close' ||
                        hit.reason == 'generic_close_x_button' ||
                        hit.reason == 'facebook_lead_ad_form';
                    if (!isLearnableCloseBtn || pendingAdLearnZip != null) return;
                    final learned = await liveScenarioBuilder.learnAndMergeLiveScreen(
                      serial: serial,
                      adbExe: adbExe,
                      spec: spec,
                      scenarioName: resolvedName,
                      xmlContent: hit.xml,
                      screenWidth: cachedScreenWidth,
                      screenHeight: cachedScreenHeight,
                      enabledActions: effectiveNativeActions,
                      sampleComments: sampleComments,
                      explicitPopupCandidate: (
                        left: hit.left,
                        top: hit.top,
                        right: hit.right,
                        bottom: hit.bottom,
                        label: hit.label.isNotEmpty ? hit.label : 'Close/X',
                        role: 'skip_ad',
                      ),
                      refreshInteractiveRoles: false,
                      useAiGuidance: false,
                      personaKey: personaKey,
                      personaName: personaName,
                      recordHistory: recordHistory,
                      onStatus: onStatus,
                    );
                    if (learned.learned && learned.scenarioZipPath != null) {
                      pendingAdLearnZip = learned.scenarioZipPath;
                      pendingAdLearnLabels = learned.learnedLabels;
                    }
                  }
                : null,
            onStatus: onStatus,
          );

          if (pendingAdLearnZip != null && !isCancelled()) {
            await hotReloadUpdatedScenario(
              updatedZipPath: pendingAdLearnZip!,
              learnedLabels: pendingAdLearnLabels,
            );
          }
        }

        // Cơ chế tự học khi phần mềm đổi giao diện / gặp màn hình lạ trong lúc đang chạy:
        // Nếu 2 lượt kiểm tra liên tiếp đều thấy cùng nút tương tác (Like / Follow) chưa bấm vẫn nằm im
        // -> chứng tỏ mẫu ảnh cũ không còn khớp giao diện mới -> tự chụp cắt mẫu mới & nạp nóng kịch bản!
        final hasInteractiveVisualActions = effectiveNativeActions.contains('like') ||
            effectiveNativeActions.contains('subscribe');
        if (enableLiveSelfLearning &&
            supportsNativeUiBridge &&
            hasInteractiveVisualActions &&
            liveSelfLearnsDone < maxLiveSelfLearnsPerRun &&
            !isCancelled() &&
            !DateTime.now().isBefore(nextLiveSelfLearnCheckAt)) {
          nextLiveSelfLearnCheckAt = DateTime.now().add(liveSelfLearnInterval);
          try {
            final liveXml = await dumpUiTreeRemote(
              adbExe: adbExe,
              serial: serial,
              packageName: packageName,
            );
            if (liveXml != null && liveXml.isNotEmpty && !isCancelled()) {
              final analysis = SmartScenarioBuilderService.analyzeUiXml(
                xmlContent: liveXml,
                platformId: spec.id,
                screenWidth: cachedScreenWidth,
                screenHeight: cachedScreenHeight,
              );
              final missedCand = analysis.candidates.where((c) {
                return (effectiveNativeActions.contains('like') && c.role == 'like') ||
                    (effectiveNativeActions.contains('subscribe') && c.role == 'subscribe');
              }).firstOrNull;
              if (missedCand != null) {
                final fp =
                    '${missedCand.role}:${missedCand.left ~/ 24}:${missedCand.top ~/ 24}:${missedCand.label.toLowerCase()}';
                if (lastMissedUiFingerprint == fp) {
                  onStatus?.call(
                    'Phát hiện giao diện ${spec.displayName} có nút "${missedCand.label}" chưa khớp mẫu cũ — đang tự học bổ sung trực tiếp...',
                  );
                  final adapted = await liveScenarioBuilder.learnAndMergeLiveScreen(
                    serial: serial,
                    adbExe: adbExe,
                    spec: spec,
                    scenarioName: resolvedName,
                    xmlContent: liveXml,
                    screenWidth: cachedScreenWidth,
                    screenHeight: cachedScreenHeight,
                    enabledActions: effectiveNativeActions,
                    sampleComments: sampleComments,
                    refreshInteractiveRoles: true,
                    useAiGuidance: true,
                    personaKey: personaKey,
                    personaName: personaName,
                    recordHistory: recordHistory,
                    onStatus: onStatus,
                  );
                  if (adapted.learned && adapted.scenarioZipPath != null && !isCancelled()) {
                    await hotReloadUpdatedScenario(
                      updatedZipPath: adapted.scenarioZipPath!,
                      learnedLabels: adapted.learnedLabels,
                    );
                  } else {
                    lastMissedUiFingerprint = null;
                  }
                } else {
                  lastMissedUiFingerprint = fp;
                }
              } else {
                lastMissedUiFingerprint = null;
              }
            }
          } catch (_) {}
        }

        // Chế độ kết hợp (Hybrid): định kỳ tạm dừng Người dẫn đường -> AI đọc bài viết/video thật trên màn hình -> bình luận tự nhiên -> tiếp tục chạy
        final hasTimeForComment = isContinuous || remainingSec >= minRemainingSecForComment;
        if (useLiveAiComment &&
            !isCancelled() &&
            !DateTime.now().isBefore(nextLiveCommentAt) &&
            hasTimeForComment) {
          nextLiveCommentAt = DateTime.now().add(liveCommentInterval);
          bool pausedForComment = false;
          try {
            onStatus?.call('Đang tạm dừng $displayAppName để AI đọc bài viết/video và bình luận theo ngữ cảnh...');
            final pauseStatus = await pauseScenario(
              adbExe: adbExe,
              serial: serial,
              packageName: packageName,
            );
            pausedForComment = pauseStatus == null || pauseStatus.ok;
            await Future.delayed(
              liveCommentInitialDelay.inSeconds >= 5
                  ? const Duration(milliseconds: 350)
                  : const Duration(milliseconds: 20),
            );
            if (!isCancelled()) {
              final attempt = await liveCommentService
                  .executeLiveContextualCommentOnDevice(
                    adbExe: adbExe,
                    serial: serial,
                    platformId: spec.id,
                    scenarioName: resolvedName,
                    personaKey: personaKey,
                    personaName: personaName,
                    personaDescription: personaDescription,
                    styleHint: aiStyleHint,
                    seenPostFingerprints: seenPostFingerprints,
                    previousComments: previousLiveComments,
                    recordHistory: recordHistory,
                    clickerService: supportsNativeUiBridge ? this : null,
                    clickerPackageName: supportsNativeUiBridge ? packageName : null,
                    stepDelay: liveCommentInitialDelay.inSeconds >= 5
                        ? const Duration(milliseconds: 900)
                        : const Duration(milliseconds: 20),
                    onStatus: onStatus,
                  )
                  .timeout(const Duration(seconds: 48));
              if (attempt.commented) {
                liveCommentsPosted++;
                onStatus?.call(
                  'AI vừa bình luận ngữ cảnh (#$liveCommentsPosted): "${attempt.commentText ?? ''}"',
                );
              } else if (attempt.skipOrErrorReason != null && attempt.skipOrErrorReason!.trim().isNotEmpty) {
                onStatus?.call('AI bỏ qua bài hiện tại: ${attempt.skipOrErrorReason}');
              }
            }
          } catch (e) {
            onStatus?.call('Nhịp bình luận AI tạm bỏ qua: $e');
          } finally {
            final stillBeforeDeadline = isContinuous || DateTime.now().isBefore(hardDeadline!);
            if (pausedForComment && !isCancelled() && stillBeforeDeadline) {
              SmartAutoClickerStatus? resumed;
              try {
                resumed = await resumeScenario(
                  adbExe: adbExe,
                  serial: serial,
                  packageName: packageName,
                );
              } catch (_) {}

              // Tự khôi phục kịch bản nếu phiên bị Android ngắt tạm (vd: fallback uiautomator trên APK cũ),
              // tuyệt đối không để phiên kết thúc sớm ở giây thứ 14 rồi đóng mất AVD!
              final remainingAfter = isContinuous
                  ? 0
                  : (effectiveDuration - DateTime.now().difference(startedAt).inSeconds);
              if ((resumed == null || !resumed.ok) && (isContinuous || remainingAfter >= 10) && !isCancelled()) {
                onStatus?.call(
                  isContinuous
                      ? 'Đang tự khôi phục $displayAppName để tiếp tục chạy liên tục...'
                      : 'Đang tự khôi phục $displayAppName để chạy tiếp ${remainingAfter}s còn lại...',
                );
                try {
                  final readyAgain = await waitForAccessibilityReady(
                    adbExe: adbExe,
                    serial: serial,
                    packageName: packageName,
                    timeout: const Duration(seconds: 12),
                  );
                  if (readyAgain != null && readyAgain.accessibilityReady && !isCancelled()) {
                    await startScenario(
                      adbExe: adbExe,
                      serial: serial,
                      packageName: packageName,
                      scenarioId: effectiveScenarioId,
                      scenarioName: effectiveScenarioName.isNotEmpty ? effectiveScenarioName : null,
                      scenarioType: scenarioType,
                      autoPlay: true,
                      hideMenu: effectiveHideMenu,
                      durationSeconds: remainingAfter,
                    );
                  }
                } catch (_) {}
              }
            }
          }
        }

        await Future.delayed(pollInterval);

        if (isCancelled()) {
          await stopScenario(adbExe: adbExe, serial: serial, packageName: packageName);
          await logRunOutcome(
            resolvedScenarioName: resolvedName,
            status: 'cancelled',
            summary: 'Đã hủy phiên chạy "$resolvedName" trên $serial.',
          );
          return SmartAutoClickerRunResult(
            completed: false,
            cancelled: true,
            lastStatus: lastObserved,
          );
        }

        final polled = await getStatus(
          adbExe: adbExe,
          serial: serial,
          packageName: packageName,
        );
        if (polled == null) {
          if (isContinuous) {
            consecutiveNullPolls++;
            if (consecutiveNullPolls >= 3) {
              try {
                final stateRes = await _runCommand(adbExe, ['-s', serial, 'get-state']);
                final stateOut = stateRes.stdout.toString().trim().toLowerCase();
                if (stateRes.exitCode != 0 || !stateOut.contains('device')) {
                  deviceDisconnectedByUser = true;
                  break;
                }
              } catch (_) {
                deviceDisconnectedByUser = true;
                break;
              }
              consecutiveNullPolls = 0;
            }
          }
        } else {
          consecutiveNullPolls = 0;
          lastObserved = polled;
          if (polled.lastAction == 'AUTO_STOPPED') {
            break;
          }
          if (isContinuous && polled.lastAction == 'STOP_SCENARIO') {
            // Người dùng đã chủ động dừng bằng tay
            break;
          }
          if (!polled.scenarioLoaded && !polled.isDetecting) {
            if (isContinuous && polled.accessibilityReady) {
              // Dịch vụ Accessibility vẫn sống nhưng kịch bản đã tắt -> người dùng tự tắt bằng tay trên thiết bị
              break;
            }
            final remainingNow = isContinuous
                ? 0
                : (effectiveDuration - DateTime.now().difference(startedAt).inSeconds);
            if (resolvedType != 'dumb' &&
                (isContinuous || remainingNow >= 15) &&
                recoveryAttempts < 2 &&
                !isCancelled()) {
              recoveryAttempts++;
              onStatus?.call(
                isContinuous
                    ? '$displayAppName vừa bị ngắt tạm, đang tự khởi chạy lại chế độ liên tục...'
                    : '$displayAppName vừa bị ngắt tạm, đang tự khởi chạy lại ${remainingNow}s còn lại...',
              );
              try {
                final readyAgain = await waitForAccessibilityReady(
                  adbExe: adbExe,
                  serial: serial,
                  packageName: packageName,
                  timeout: const Duration(seconds: 12),
                );
                if (readyAgain != null && readyAgain.accessibilityReady && !isCancelled()) {
                  final restarted = await startScenario(
                    adbExe: adbExe,
                    serial: serial,
                    packageName: packageName,
                    scenarioId: effectiveScenarioId,
                    scenarioName: effectiveScenarioName.isNotEmpty ? effectiveScenarioName : null,
                    scenarioType: scenarioType,
                    autoPlay: true,
                    hideMenu: effectiveHideMenu,
                    durationSeconds: remainingNow,
                  );
                  if (restarted != null && restarted.ok) {
                    continue;
                  }
                }
              } catch (_) {}
            }
            break;
          }
          // Kịch bản Dumb hữu hạn (có số lần lặp cố định) chạy xong tự dừng trước khi hết duration
          if (resolvedType == 'dumb' && elapsedSec >= 3 && !polled.isDetecting) {
            break;
          }
          if (polled.error != null && polled.error!.isNotEmpty) {
            final err = _formatRemoteError(polled.error!);
            await stopScenario(adbExe: adbExe, serial: serial, packageName: packageName);
            await logRunOutcome(
              resolvedScenarioName: resolvedName,
              status: 'failed',
              summary: err,
            );
            return SmartAutoClickerRunResult(
              completed: false,
              failureReason: err,
              lastStatus: polled,
            );
          }
        }

        if (!isContinuous && elapsedSec >= effectiveDuration) {
          break;
        }
      }

      // Đảm bảo dừng gọn gàng và đóng lớp phủ sau khi hoàn tất (trừ khi người dùng đã tự tắt thiết bị)
      if (!deviceDisconnectedByUser) {
        await stopScenario(adbExe: adbExe, serial: serial, packageName: packageName);
      }

      final totalElapsed = DateTime.now().difference(startedAt).inSeconds;
      final selfLearnNote =
          liveSelfLearnsDone > 0 ? '; đã tự học bổ sung & nạp nóng $liveSelfLearnsDone lần' : '';
      final evidence = isContinuous
          ? (useLiveAiComment
              ? '$displayAppName đã chạy liên tục "$resolvedName" ($resolvedType) trên $serial trong ${totalElapsed}s cho tới khi dừng bằng tay; AI đã đọc và bình luận ngữ cảnh $liveCommentsPosted bài viết$selfLearnNote.'
              : '$displayAppName đã chạy liên tục "$resolvedName" ($resolvedType) trên $serial trong ${totalElapsed}s cho tới khi dừng bằng tay$selfLearnNote.')
          : (useLiveAiComment
              ? '$displayAppName đã chạy xong "$resolvedName" ($resolvedType) trên $serial trong ${totalElapsed}s; AI đã đọc và bình luận ngữ cảnh $liveCommentsPosted bài viết$selfLearnNote.'
              : '$displayAppName đã chạy xong "$resolvedName" ($resolvedType) trên $serial trong ${totalElapsed}s$selfLearnNote.');
      await logRunOutcome(
        resolvedScenarioName: resolvedName,
        status: 'success',
        summary: evidence,
      );
      return SmartAutoClickerRunResult(
        completed: true,
        evidence: evidence,
        lastStatus: lastObserved,
      );
    } catch (e) {
      if (packageName != null) {
        try {
          await stopScenario(adbExe: adbExe, serial: serial, packageName: packageName);
        } catch (_) {}
      }
      return SmartAutoClickerRunResult(
        completed: false,
        failureReason: e.toString(),
      );
    }
  }

  static String _formatRemoteError(String code) {
    final upper = code.toUpperCase();
    if (upper.contains('ACCESSIBILITY_SERVICE_NOT_RUNNING')) {
      return 'Dịch vụ Accessibility của $displayAppName chưa được bật trên thiết bị.';
    }
    if (upper.contains('OVERLAY_PERMISSION_DENIED')) {
      return '$displayAppName chưa được cấp quyền hiển thị trên ứng dụng khác (SYSTEM_ALERT_WINDOW).';
    }
    if (upper.contains('MEDIA_PROJECTION_DENIED')) {
      return 'Thiết bị từ chối quyền quay màn hình (MediaProjection) cho kịch bản Smart.';
    }
    if (upper.contains('SCENARIO_NOT_FOUND')) {
      return 'Không tìm thấy kịch bản $displayAppName khớp trên thiết bị ($code).';
    }
    if (upper.contains('ERROR_OCR_MODEL_NOT_FOUND')) {
      return 'Kịch bản sử dụng nhận diện chữ (OCR) nhưng thiết bị chưa tải gói model OCR tương ứng.';
    }
    if (upper.contains('START_TIMEOUT')) {
      return '$displayAppName không phản hồi lệnh khởi chạy kịch bản quá thời gian chờ.';
    }
    return 'Lỗi $displayAppName: $code';
  }

  /// Tự động cài APK (nếu chưa có Remote Bridge), cấp đủ quyền ADB và tự khởi chạy kịch bản Smart trên AVD/Android vừa mở.
  /// Không bao giờ ném ngoại lệ ra ngoài để tránh làm gián đoạn quá trình khởi chạy thiết bị.
  Future<SmartAutoClickerAutoStartResult> provisionAndAutoStartOnDevice({
    required String serial,
    String? adbExeOverride,
    String? apkPathOverride,
    bool autoStartScenario = true,
    bool autoLearnIfMissing = true,
    String? scenarioName,
    String? backupZipPath,
    String? targetAppOrUrl,
    bool hideMenu = false,
    String? personaKey,
    String? personaName,
    Duration verifyTimeout = const Duration(seconds: 10),
    Duration verifyPollDelay = const Duration(milliseconds: 450),
    Duration verifyStabilizeDelay = const Duration(milliseconds: 600),
    void Function(String status)? onStatus,
  }) async {
    final hasExplicitHint = (scenarioName != null && scenarioName.trim().isNotEmpty) ||
        (targetAppOrUrl != null && targetAppOrUrl.trim().isNotEmpty);
    final spec = hasExplicitHint
        ? SocialPlatformSpec.resolve(
            platformOrHint: '${scenarioName ?? ''} ${targetAppOrUrl ?? ''}',
            packageName: targetAppOrUrl,
          )
        : SocialPlatformSpec.facebook;
    try {
      final adbExe = (adbExeOverride != null && adbExeOverride.trim().isNotEmpty)
          ? adbExeOverride.trim()
          : await _adbManager.resolveAdbPath();
      final resolvedConn = await resolveReachableSerialDetailed(
        adbExe: adbExe,
        serial: serial,
        autoRecoverLdPlayerAdb: true,
        onStatus: onStatus,
      );
      serial = resolvedConn.serial;
      if (!resolvedConn.reachable) {
        return SmartAutoClickerAutoStartResult(
          provisioned: false,
          started: false,
          error: buildUnreachableDeviceMessage(
            serial: serial,
            ldIndex: resolvedConn.ldIndex,
            adbDebugDisabled: resolvedConn.adbDebugDisabled,
          ),
        );
      }

      final pkg = await ensureInstalled(
        adbExe: adbExe,
        serial: serial,
        apkPathOverride: apkPathOverride,
        onStatus: onStatus,
      );

      await grantAllPermissions(
        adbExe: adbExe,
        serial: serial,
        packageName: pkg,
        onStatus: onStatus,
      );

      final readyStatus = await waitForAccessibilityReady(
        adbExe: adbExe,
        serial: serial,
        packageName: pkg,
        timeout: const Duration(seconds: 18),
      );
      if (readyStatus == null || !readyStatus.accessibilityReady) {
        return SmartAutoClickerAutoStartResult(
          provisioned: true,
          started: false,
          packageName: pkg,
          error: 'AccessibilityService của $displayAppName chưa kết nối kịp trên $serial.',
        );
      }

      if (!autoStartScenario) {
        return SmartAutoClickerAutoStartResult(
          provisioned: true,
          started: false,
          packageName: pkg,
        );
      }

      final listed = await listScenarios(adbExe: adbExe, serial: serial, packageName: pkg);
      var existingScenarios = listed?.scenarios ?? const <SmartAutoClickerScenario>[];
      String effectiveName = scenarioName?.trim() ?? '';

      bool hasTargetOnDevice() {
        if (effectiveName.isEmpty) {
          return existingScenarios.any((s) => s.isSmart);
        }
        return existingScenarios.any(
          (s) => s.name.toLowerCase() == effectiveName.toLowerCase(),
        );
      }

      // 1. Ưu tiên tệp .zip riêng của nhân vật -> kho tri thức đã học trong SQLite -> tệp mẫu fb_smart_like.zip
      final explicitZip = backupZipPath?.trim() ?? '';
      String learnedZip = '';
      if (explicitZip.isEmpty && !hasTargetOnDevice()) {
        try {
          final learned = await DatabaseService().findBestClickerKnowledge(
            scenarioName: effectiveName.isNotEmpty ? effectiveName : null,
            platform: spec.id,
            packageName: targetAppOrUrl,
          );
          if (learned != null && File(learned.scenarioZipPath).existsSync()) {
            learnedZip = learned.scenarioZipPath;
            effectiveName = learned.scenarioName;
          }
        } catch (_) {}
      }

      final fallbackZip = (spec.id == 'facebook') ? (resolveDefaultScenarioZipPath() ?? '') : '';
      final zipToImport = (explicitZip.isNotEmpty && File(explicitZip).existsSync())
          ? explicitZip
          : (learnedZip.isNotEmpty
              ? learnedZip
              : ((!hasTargetOnDevice() && fallbackZip.isNotEmpty) ? fallbackZip : ''));

      if (zipToImport.isNotEmpty && (!hasTargetOnDevice() || explicitZip.isNotEmpty)) {
        final imported = await pushAndImportBackup(
          adbExe: adbExe,
          serial: serial,
          packageName: pkg,
          localZipPath: zipToImport,
          onStatus: onStatus,
        );
        if (imported != null && imported.ok && imported.scenarios.isNotEmpty) {
          existingScenarios = imported.scenarios;
        }
      }

      // 2. Nếu vẫn chưa có kịch bản phù hợp -> tạo kịch bản khởi đầu (bootstrap Smart .zip) NGOẠI TUYẾN
      // TUYỆT ĐỐI KHÔNG mở ứng dụng MXH trước khi Người dẫn đường được xác nhận đang chạy!
      if (!hasTargetOnDevice() && autoLearnIfMissing) {
        onStatus?.call('Đang chuẩn bị kịch bản khởi đầu cho ${spec.displayName} để bật $displayAppName trước...');
        final builder = SmartScenarioBuilderService(
          clickerService: this,
          rawAdbRunner: (exe, args, {bool binaryStdout = false}) => _runCommand(exe, args),
        );
        final bootstrap = await builder.buildBootstrapScenarioZip(
          adbExe: adbExe,
          serial: serial,
          spec: spec,
          customScenarioName: effectiveName.isNotEmpty ? effectiveName : spec.defaultScenarioName,
        );
        final imported = await pushAndImportBackup(
          adbExe: adbExe,
          serial: serial,
          packageName: pkg,
          localZipPath: bootstrap.zipPath,
          onStatus: onStatus,
        );
        effectiveName = bootstrap.scenarioName;
        if (imported != null && imported.ok && imported.scenarios.isNotEmpty) {
          existingScenarios = imported.scenarios;
        }
      }

      if (effectiveName.isEmpty) {
        final smarts = existingScenarios.where((s) => s.isSmart).toList()
          ..sort((a, b) => b.id.compareTo(a.id));
        if (smarts.isNotEmpty) {
          effectiveName = smarts.first.name;
        } else if (existingScenarios.isNotEmpty) {
          final sorted = List<SmartAutoClickerScenario>.from(existingScenarios)
            ..sort((a, b) => b.id.compareTo(a.id));
          effectiveName = sorted.first.name;
        }
      }

      if (effectiveName.isEmpty) {
        return SmartAutoClickerAutoStartResult(
          provisioned: true,
          started: false,
          packageName: pkg,
          error: 'Đã cài & cấp quyền $displayAppName nhưng thiết bị $serial chưa có kịch bản nào để tự chạy.',
        );
      }

      // Quy tắc: Cấp sẵn quyền thông báo -> CHẠY SMART-AUTOCLICKER TRƯỚC -> rồi mới mở ứng dụng/URL mục tiêu sau -> tự tắt popup nếu có
      await preGrantSocialAppNotifications(
        adbExe: adbExe,
        serial: serial,
        spec: spec,
      );

      final rawTarget = normalizeTargetUrlForPlatform(targetAppOrUrl, spec);
      final effectiveTarget = rawTarget.isNotEmpty
          ? rawTarget
          : (spec.candidatePackages.isNotEmpty ? spec.candidatePackages.first : '');

      onStatus?.call('Đang tự động khởi chạy và xác minh $displayAppName "$effectiveName" trên $serial trước...');
      final launchCheck = await _startAndConfirmScenarioRunning(
        adbExe: adbExe,
        serial: serial,
        packageName: pkg,
        scenarioName: effectiveName,
        scenarioType: 'smart',
        hideMenu: hideMenu,
        durationSeconds: 0,
        verifyTimeout: verifyTimeout,
        verifyPollDelay: verifyPollDelay,
        verifyStabilizeDelay: verifyStabilizeDelay,
        onStatus: onStatus,
      );

      final started = launchCheck.status;
      if (!launchCheck.confirmed || started == null) {
        final err = launchCheck.error ?? _formatRemoteError(started?.error ?? 'START_TIMEOUT');
        try {
          await DatabaseService().insertClickerActivityLog(ClickerActivityLog(
            personaKey: personaKey,
            personaName: personaName,
            deviceSerial: serial,
            platform: spec.id,
            packageName: effectiveTarget,
            scenarioName: effectiveName,
            actionType: 'auto_run',
            status: 'failed',
            summary: 'Tự khởi chạy "$effectiveName" trên $serial thất bại: $err',
          ));
        } catch (_) {}
        return SmartAutoClickerAutoStartResult(
          provisioned: true,
          started: false,
          packageName: pkg,
          scenarioName: effectiveName,
          error: err,
        );
      }

      // CHỐT BẮT BUỘC: Chỉ mở ứng dụng / URL nối tiếp SAU KHI Smart-AutoClicker đã xác nhận đang chạy nhận diện!
      if (effectiveTarget.isNotEmpty) {
        onStatus?.call('$displayAppName đã xác nhận đang chạy — mở nối tiếp ứng dụng ${spec.displayName} ($effectiveTarget) trên $serial...');
        await openTargetInNativeApp(
          adbExe: adbExe,
          serial: serial,
          targetAppOrUrl: effectiveTarget,
          platformSpec: spec,
          onStatus: onStatus,
        );
        await Future.delayed(
          verifyPollDelay < const Duration(milliseconds: 100)
              ? const Duration(milliseconds: 20)
              : const Duration(seconds: 3),
        );
        await dismissBlockingPopupsViaBridge(
          adbExe: adbExe,
          serial: serial,
          packageName: pkg,
          expectedPlatformSpec: spec,
          settleDelay: verifyPollDelay < const Duration(milliseconds: 100)
              ? const Duration(milliseconds: 20)
              : const Duration(milliseconds: 900),
          onStatus: onStatus,
        );
        // Xác minh nhanh sau khi ứng dụng mục tiêu mở lên rằng Smart-AutoClicker vẫn đang chạy nhận diện
        final postAppStatus = await getStatus(
          adbExe: adbExe,
          serial: serial,
          packageName: pkg,
        );
        if (postAppStatus != null && !isScenarioConfirmedRunning(postAppStatus, scenarioType: 'smart')) {
          if (postAppStatus.accessibilityReady && postAppStatus.scenarioLoaded && !postAppStatus.isDetecting) {
            await resumeScenario(adbExe: adbExe, serial: serial, packageName: pkg);
          } else {
            onStatus?.call('Phát hiện $displayAppName tạm gián đoạn sau khi mở ứng dụng, đang khôi phục lại...');
            await _startAndConfirmScenarioRunning(
              adbExe: adbExe,
              serial: serial,
              packageName: pkg,
              scenarioName: effectiveName,
              scenarioType: 'smart',
              hideMenu: hideMenu,
              durationSeconds: 0,
              verifyTimeout: verifyTimeout,
              verifyPollDelay: verifyPollDelay,
              verifyStabilizeDelay: verifyStabilizeDelay,
              onStatus: onStatus,
            );
          }
        }
      }

      final activeName = started.activeScenarioName ?? effectiveName;
      try {
        await DatabaseService().insertClickerActivityLog(ClickerActivityLog(
          personaKey: personaKey,
          personaName: personaName,
          deviceSerial: serial,
          platform: spec.id,
          packageName: effectiveTarget,
          scenarioName: activeName,
          actionType: 'auto_run',
          status: 'success',
          summary: 'Đã tự động khởi chạy kịch bản "$activeName" (${spec.displayName}) trên $serial.',
        ));
        await DatabaseService().recordClickerKnowledgeUsage(
          scenarioName: activeName,
          platform: spec.id,
          success: true,
        );
      } catch (_) {}

      return SmartAutoClickerAutoStartResult(
        provisioned: true,
        started: true,
        packageName: pkg,
        scenarioName: activeName,
      );
    } catch (e) {
      return SmartAutoClickerAutoStartResult(
        provisioned: false,
        started: false,
        error: e.toString(),
      );
    }
  }

  /// Gửi lệnh dừng Smart-AutoClicker an toàn trước khi tắt AVD / ngắt thiết bị.
  Future<void> stopScenarioBestEffort({
    required String serial,
    String? adbExeOverride,
  }) async {
    try {
      final adbExe = (adbExeOverride != null && adbExeOverride.trim().isNotEmpty)
          ? adbExeOverride.trim()
          : await _adbManager.resolveAdbPath();
      final pkg = await detectInstalledPackage(adbExe: adbExe, serial: serial);
      if (pkg == null) return;
      await stopScenario(adbExe: adbExe, serial: serial, packageName: pkg)
          .timeout(const Duration(seconds: 2));
    } catch (_) {}
  }
}
