import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import '../../models/persona_profile_model.dart';
import '../../models/video_upload_log_model.dart';
import 'adb_manager_service.dart';
import 'browser_cdp_service.dart';
import 'database_service.dart';
import 'native_ai_service.dart';
import 'persona_service.dart';
import 'smart_autoclicker_service.dart';
import 'smart_scenario_builder_service.dart';
import 'socks5_proxy_service.dart';

/// Callback thực thi bước đăng video (có thể mock trong unit test).
typedef VideoUploadTaskExecutor = Future<({bool ok, String? evidence, String? error})> Function({
  required PersonaProfile persona,
  required String executionMode, // 'device' | 'browser'
  required String platform,
  required File localVideoFile,
  String? deviceSerial,
  String? remoteDeviceVideoPath,
  required String caption,
  required void Function(String status) onStatus,
});

class AutoVideoUploadRunSummary {
  final bool ok;
  final String executionMode;
  final int foundCount;
  final int postedCount;
  final int skippedCount;
  final int failedCount;
  final String summary;
  final String? error;

  const AutoVideoUploadRunSummary({
    required this.ok,
    required this.executionMode,
    this.foundCount = 0,
    this.postedCount = 0,
    this.skippedCount = 0,
    this.failedCount = 0,
    required this.summary,
    this.error,
  });
}

class AutoVideoPersonaState {
  final bool isWatching;
  final bool isUploading;
  final String statusMessage;
  final String? currentFileName;
  final DateTime? lastScanAt;
  final int sessionPostedCount;
  final String? lastError;

  const AutoVideoPersonaState({
    this.isWatching = false,
    this.isUploading = false,
    this.statusMessage = 'Chưa bật theo dõi thư mục',
    this.currentFileName,
    this.lastScanAt,
    this.sessionPostedCount = 0,
    this.lastError,
  });

  AutoVideoPersonaState copyWith({
    bool? isWatching,
    bool? isUploading,
    String? statusMessage,
    String? currentFileName,
    bool clearCurrentFileName = false,
    DateTime? lastScanAt,
    int? sessionPostedCount,
    String? lastError,
    bool clearLastError = false,
  }) {
    return AutoVideoPersonaState(
      isWatching: isWatching ?? this.isWatching,
      isUploading: isUploading ?? this.isUploading,
      statusMessage: statusMessage ?? this.statusMessage,
      currentFileName: clearCurrentFileName ? null : (currentFileName ?? this.currentFileName),
      lastScanAt: lastScanAt ?? this.lastScanAt,
      sessionPostedCount: sessionPostedCount ?? this.sessionPostedCount,
      lastError: clearLastError ? null : (lastError ?? this.lastError),
    );
  }
}

/// Dịch vụ theo dõi thư mục thả video riêng cho từng Profile:
/// - Khi người dùng chép video mới (.mp4, .mov, .mkv, .avi, .webm, .m4v) vào thư mục của 1 nick ảo:
///   1. Tự đợi tệp chép xong hoàn toàn (không tăng kích thước).
///   2. Nếu đang chạy trên LDPlayer/Android: tự tạm dừng Người dẫn đường trên ĐÚNG con máy đó ->
///      đẩy video qua ADB vào `/sdcard/DCIM/Camera/` + quét MediaScanner -> mở app MXH native ->
///      giao AI đăng video kèm caption -> tự bật lại Người dẫn đường chạy tiếp (các nick khác không bị ảnh hưởng).
///   3. Nếu chạy trên Trình duyệt Profile (Browser CDP): nạp thẳng tệp local qua `browser_upload_file` và đăng.
///   4. Đăng xong tự chuyển tệp vào thư mục con `da_dang/` và lưu lịch sử chống trùng vào SQLite `video_upload_logs`.
class AutoVideoUploadService extends ChangeNotifier {
  static final AutoVideoUploadService _instance = AutoVideoUploadService._internal();
  factory AutoVideoUploadService() => _instance;

  AutoVideoUploadService._internal({
    DatabaseService? dbService,
    BrowserCdpService? cdpService,
    AdbManagerService? adbManager,
    AdbCommandRunner? adbRunner,
    VideoUploadTaskExecutor? publisherOverride,
  })  : _dbService = dbService ?? DatabaseService(),
        _cdpService = cdpService ?? BrowserCdpService(),
        _adbManager = adbManager ?? AdbManagerService(),
        _adbRunner = adbRunner ?? _defaultAdbRunner,
        _publisherOverride = publisherOverride;

  @visibleForTesting
  AutoVideoUploadService.forTest({
    DatabaseService? dbService,
    BrowserCdpService? cdpService,
    AdbManagerService? adbManager,
    AdbCommandRunner? adbRunner,
    VideoUploadTaskExecutor? publisherOverride,
  })  : _dbService = dbService ?? DatabaseService(),
        _cdpService = cdpService ?? BrowserCdpService(),
        _adbManager = adbManager ?? AdbManagerService(),
        _adbRunner = adbRunner ?? _defaultAdbRunner,
        _publisherOverride = publisherOverride;

  static Future<ProcessResult> _defaultAdbRunner(String exe, List<String> args) => Process.run(exe, args);

  static const Set<String> supportedVideoExtensions = {
    '.mp4',
    '.mov',
    '.mkv',
    '.avi',
    '.webm',
    '.m4v',
  };

  static const Set<String> ignoredSubfolders = {
    'da_dang',
    'posted',
    'done',
    'loi',
    'failed',
  };

  final DatabaseService _dbService;
  final BrowserCdpService _cdpService;
  final AdbManagerService _adbManager;
  final AdbCommandRunner _adbRunner;
  final VideoUploadTaskExecutor? _publisherOverride;

  final Map<String, StreamSubscription<FileSystemEvent>> _dirSubs = {};
  final Map<String, Timer> _pollTimers = {};
  final Map<String, Timer> _debounceTimers = {};
  final Map<String, AutoVideoPersonaState> _states = {};
  final Set<String> _busyKeys = {};
  final Map<String, Set<String>> _failedFingerprintsInSession = {};

  AutoVideoPersonaState stateFor(String entryKey) {
    return _states[entryKey] ?? const AutoVideoPersonaState();
  }

  bool isWatching(String entryKey) => _states[entryKey]?.isWatching == true;
  bool isUploading(String entryKey) => _states[entryKey]?.isUploading == true;
  int get activeWatcherCount => _states.values.where((s) => s.isWatching).length;

  void _updateState(String entryKey, AutoVideoPersonaState next) {
    _states[entryKey] = next;
    notifyListeners();
  }

  /// Hủy sạch toàn bộ watcher khi chuyển tài khoản hoặc đăng xuất.
  void resetForUserSwitch() {
    for (final s in _dirSubs.values) {
      unawaited(s.cancel());
    }
    for (final t in _pollTimers.values) {
      t.cancel();
    }
    for (final t in _debounceTimers.values) {
      t.cancel();
    }
    _dirSubs.clear();
    _pollTimers.clear();
    _debounceTimers.clear();
    _states.clear();
    _busyKeys.clear();
    _failedFingerprintsInSession.clear();
    notifyListeners();
  }

  // ==================== PURE / STATIC HELPERS ====================

  static String? _cachedDocumentsDirPath;

  /// Ghi đè thư mục gốc Documents (dùng cho unit test để không tạo rác trong Documents thật).
  @visibleForTesting
  static void setDocumentsBaseDirForTest(String? dirPath) {
    _cachedDocumentsDirPath = dirPath;
  }

  /// Lấy đúng thư mục `Documents` thật của hệ điều hành (hỗ trợ cả Windows có OneDrive Documents redirection).
  static Future<String> initDocumentsBaseDir() async {
    try {
      final docDir = await getApplicationDocumentsDirectory();
      if (docDir.path.trim().isNotEmpty) {
        _cachedDocumentsDirPath = p.normalize(docDir.path.trim());
        return _cachedDocumentsDirPath!;
      }
    } catch (_) {
      // Môi trường unit test không có plugin platform -> dùng fallback bên dưới
    }
    final fallback = _resolveFallbackDocumentsDir();
    _cachedDocumentsDirPath = fallback;
    return fallback;
  }

  static String _resolveFallbackDocumentsDir() {
    final userProfile = Platform.environment['USERPROFILE']?.trim() ?? '';
    final homeEnv = Platform.environment['HOME']?.trim() ?? '';
    final home = userProfile.isNotEmpty
        ? userProfile
        : (homeEnv.isNotEmpty ? homeEnv : Directory.systemTemp.path);

    if (Platform.isWindows) {
      // Trên Windows 10/11 bật sao lưu OneDrive, thư mục Documents mà người dùng mở trong Explorer là OneDrive\Documents
      final oneDriveDocs = p.join(home, 'OneDrive', 'Documents');
      final stdDocs = p.join(home, 'Documents');
      if (Directory(oneDriveDocs).existsSync() && !Directory(stdDocs).existsSync()) {
        return p.normalize(oneDriveDocs);
      }
      return p.normalize(stdDocs);
    }
    return p.normalize(p.join(home, 'Documents'));
  }

  /// Thư mục gốc chứa toàn bộ thư mục thả video của các nick ảo (`<Documents>/DienVienMXH_Videos`).
  static String resolveRootWatchFolder() {
    final baseDocs = (_cachedDocumentsDirPath != null && _cachedDocumentsDirPath!.trim().isNotEmpty)
        ? _cachedDocumentsDirPath!.trim()
        : _resolveFallbackDocumentsDir();
    return p.normalize(p.join(baseDocs, 'DienVienMXH_Videos'));
  }

  /// Tạo sẵn thư mục gốc `DienVienMXH_Videos` trên máy tính nếu chưa tồn tại.
  static Directory ensureRootWatchFolderExists() {
    final rootDir = Directory(resolveRootWatchFolder());
    if (!rootDir.existsSync()) {
      rootDir.createSync(recursive: true);
    }
    return rootDir;
  }

  /// Tạo sẵn thư mục gốc và toàn bộ thư mục con riêng cho từng profile trong [personas].
  static List<Directory> ensureAllWatchFoldersExist(Map<String, PersonaProfile> personas) {
    ensureRootWatchFolderExists();
    final created = <Directory>[];
    for (final pItem in personas.values) {
      try {
        created.add(ensureWatchFolderExists(pItem));
      } catch (_) {}
    }
    return created;
  }

  /// Sinh đường dẫn thư mục thả video mặc định riêng cho từng Profile trong `<Documents>/DienVienMXH_Videos/`.
  static String resolveDefaultWatchFolder(PersonaProfile persona) {
    final rawName = removeVietnameseDiacritics(persona.name.trim())
        .replaceAll(RegExp(r'[^a-zA-Z0-9_-]+'), '_')
        .replaceAll(RegExp(r'_+'), '_')
        .replaceAll(RegExp(r'^_|_$'), '');
    final safeKey = persona.effectiveEntryKey
        .replaceAll(RegExp(r'[^a-zA-Z0-9_-]+'), '_')
        .replaceAll(RegExp(r'_+'), '_')
        .replaceAll(RegExp(r'^_|_$'), '');
    final folderName = rawName.isNotEmpty ? '${rawName}_$safeKey' : 'profile_$safeKey';
    return p.normalize(p.join(resolveRootWatchFolder(), folderName));
  }

  static String resolveEffectiveWatchFolder(PersonaProfile persona) {
    final custom = persona.videoWatchFolder?.trim() ?? '';
    return custom.isNotEmpty ? p.normalize(custom) : resolveDefaultWatchFolder(persona);
  }

  /// Tạo sẵn thư mục thả video (nếu chưa có) và trả về [Directory].
  static Directory ensureWatchFolderExists(PersonaProfile persona) {
    final dir = Directory(resolveEffectiveWatchFolder(persona));
    if (!dir.existsSync()) {
      dir.createSync(recursive: true);
    }
    return dir;
  }

  /// Mở thư mục thả video trực tiếp bằng trình quản lý tệp hệ điều hành (Explorer / Finder / xdg-open).
  static Future<bool> openFolderInSystemExplorer(String folderPath) async {
    try {
      final dir = Directory(p.normalize(folderPath));
      if (!dir.existsSync()) {
        dir.createSync(recursive: true);
      }
      if (Platform.isWindows) {
        await Process.start('explorer.exe', [dir.path], mode: ProcessStartMode.detached);
        return true;
      }
      if (Platform.isMacOS) {
        await Process.start('open', [dir.path], mode: ProcessStartMode.detached);
        return true;
      }
      await Process.start('xdg-open', [dir.path], mode: ProcessStartMode.detached);
      return true;
    } catch (_) {
      return false;
    }
  }

  static bool isSupportedVideoFile(String filePath) {
    final name = p.basename(filePath).trim();
    if (name.isEmpty || name.startsWith('.')) return false;
    final lower = name.toLowerCase();
    if (lower.endsWith('.part') || lower.endsWith('.tmp') || lower.endsWith('.crdownload')) {
      return false;
    }
    final ext = p.extension(lower);
    return supportedVideoExtensions.contains(ext);
  }

  /// Quét các tệp video đang chờ trong thư mục gốc của profile (bỏ qua thư mục con `da_dang/`, `loi/`), xếp cũ -> mới.
  static List<File> scanPendingVideoFiles(Directory watchDir) {
    if (!watchDir.existsSync()) return const [];
    final videos = <({File file, DateTime modified})>[];
    try {
      for (final entity in watchDir.listSync(recursive: false, followLinks: false)) {
        if (entity is! File) continue;
        if (!isSupportedVideoFile(entity.path)) continue;
        try {
          final stat = entity.statSync();
          if (stat.size <= 0) continue;
          videos.add((file: entity, modified: stat.modified));
        } catch (_) {}
      }
    } catch (_) {}
    videos.sort((a, b) => a.modified.compareTo(b.modified));
    return videos.map((e) => e.file).toList();
  }

  static String computeFileFingerprint({
    required String personaKey,
    required File videoFile,
  }) {
    final stat = videoFile.statSync();
    final base = p.basename(videoFile.path).trim().toLowerCase();
    final raw = '${personaKey.trim().toLowerCase()}|$base|${stat.size}|${stat.modified.millisecondsSinceEpoch}';
    return sha256.convert(utf8.encode(raw)).toString();
  }

  static String cleanFileNameForCaption(String filePath) {
    final baseNoExt = p.basenameWithoutExtension(filePath).trim();
    return baseNoExt.replaceAll(RegExp(r'[_-]+'), ' ').replaceAll(RegExp(r'\s+'), ' ').trim();
  }

  /// Xác định caption cho video theo thứ tự ưu tiên:
  /// 1) Tệp `.txt` cùng tên nằm cạnh video (vd `clip1.mp4` + `clip1.txt`).
  /// 2) Mẫu `autoPostVideoCaptionTemplate` của profile (hỗ trợ `{filename}` / `{ten_file}`).
  /// 3) Tên tệp video đã làm sạch.
  static String resolveCaptionForVideo({
    required File videoFile,
    required PersonaProfile persona,
  }) {
    final sidecarPath = '${p.withoutExtension(videoFile.path)}.txt';
    final sidecar = File(sidecarPath);
    if (sidecar.existsSync()) {
      try {
        final content = sidecar.readAsStringSync().trim();
        if (content.isNotEmpty) return content;
      } catch (_) {}
    }

    final cleanName = cleanFileNameForCaption(videoFile.path);
    final tmpl = persona.autoPostVideoCaptionTemplate?.trim() ?? '';
    if (tmpl.isNotEmpty) {
      return tmpl
          .replaceAll('{filename}', cleanName)
          .replaceAll('{FILENAME}', cleanName)
          .replaceAll('{ten_file}', cleanName)
          .replaceAll('{TEN_FILE}', cleanName)
          .trim();
    }
    return cleanName.isNotEmpty ? cleanName : 'Video mới từ ${persona.name}';
  }

  /// Chuyển tệp video (và tệp `.txt` đi kèm nếu có) sang thư mục con `da_dang/` sau khi đăng xong.
  static Future<File?> moveFileToDoneFolder(File videoFile, {String subfolderName = 'da_dang'}) async {
    try {
      if (!videoFile.existsSync()) return null;
      final doneDir = Directory(p.join(videoFile.parent.path, subfolderName));
      if (!doneDir.existsSync()) {
        doneDir.createSync(recursive: true);
      }

      String destPath = p.join(doneDir.path, p.basename(videoFile.path));
      if (File(destPath).existsSync()) {
        final ts = DateTime.now().millisecondsSinceEpoch;
        final stem = p.basenameWithoutExtension(videoFile.path);
        final ext = p.extension(videoFile.path);
        destPath = p.join(doneDir.path, '${stem}_$ts$ext');
      }

      File moved;
      try {
        moved = await videoFile.rename(destPath);
      } catch (_) {
        moved = await videoFile.copy(destPath);
        await videoFile.delete();
      }

      // Di chuyển luôn tệp caption .txt đi kèm nếu có
      final sidecar = File('${p.withoutExtension(videoFile.path)}.txt');
      if (sidecar.existsSync()) {
        try {
          final destTxt = '${p.withoutExtension(moved.path)}.txt';
          await sidecar.rename(destTxt);
        } catch (_) {}
      }
      return moved;
    } catch (_) {
      return null;
    }
  }

  /// Kiểm tra tệp đã copy xong chưa (kích thước ổn định giữa 2 lần đo và mở đọc được).
  static Future<bool> waitForFileStable(
    File file, {
    Duration checkDelay = const Duration(milliseconds: 1400),
  }) async {
    try {
      if (!file.existsSync()) return false;
      final size1 = await file.length();
      if (size1 <= 0) return false;
      await Future<void>.delayed(checkDelay);
      if (!file.existsSync()) return false;
      final size2 = await file.length();
      if (size1 != size2 || size2 <= 0) return false;
      final raf = file.openSync(mode: FileMode.read);
      raf.closeSync();
      return true;
    } catch (_) {
      return false;
    }
  }

  // ==================== WATCHER LIFECYCLE ====================

  /// Đồng bộ thư mục thả video và watcher tự động với toàn bộ danh sách profiles đã lưu.
  /// Luôn tạo sẵn thư mục gốc + thư mục riêng cho MỌI profile trên đĩa ngay lập tức để người dùng thấy sẵn.
  void syncWatchersWithPersonas(Map<String, PersonaProfile> personas) {
    try {
      ensureRootWatchFolderExists();
    } catch (_) {}

    final activeKeys = <String>{};
    for (final entry in personas.entries) {
      final pItem = entry.value;
      final key = pItem.effectiveEntryKey;
      try {
        ensureWatchFolderExists(pItem);
      } catch (_) {}
      if (pItem.autoPostVideoEnabled) {
        activeKeys.add(key);
        if (!isWatching(key)) {
          startWatchingForPersona(pItem, scanImmediately: false);
        }
      }
    }
    for (final watchedKey in _states.keys.toList()) {
      if (isWatching(watchedKey) && !activeKeys.contains(watchedKey)) {
        stopWatchingForPersona(watchedKey);
      }
    }
  }

  /// Bật theo dõi thư mục thả video cho 1 profile (kết hợp `Directory.watch` tức thì + quét dự phòng 10 giây).
  void startWatchingForPersona(
    PersonaProfile persona, {
    bool scanImmediately = true,
    Duration pollInterval = const Duration(seconds: 10),
  }) {
    final key = persona.effectiveEntryKey;
    _cancelWatcherHandlesOnly(key);

    final dir = ensureWatchFolderExists(persona);
    _failedFingerprintsInSession.remove(key);

    final cur = stateFor(key);
    _updateState(
      key,
      cur.copyWith(
        isWatching: true,
        statusMessage: 'Đang theo dõi thư mục video (${p.basename(dir.path)})...',
        clearLastError: true,
      ),
    );

    try {
      _dirSubs[key] = dir.watch(events: FileSystemEvent.create | FileSystemEvent.move | FileSystemEvent.modify).listen(
        (event) {
          if (!isSupportedVideoFile(event.path)) return;
          _debounceTimers[key]?.cancel();
          _debounceTimers[key] = Timer(const Duration(milliseconds: 1200), () {
            unawaited(_triggerWatchedScan(key));
          });
        },
        onError: (_) {},
      );
    } catch (_) {
      // Nếu hệ điều hành giới hạn inotify -> vẫn chạy bình thường nhờ timer quét định kỳ
    }

    _pollTimers[key] = Timer.periodic(pollInterval, (_) {
      unawaited(_triggerWatchedScan(key));
    });

    if (scanImmediately) {
      unawaited(_triggerWatchedScan(key));
    }
  }

  void stopWatchingForPersona(String entryKey) {
    _cancelWatcherHandlesOnly(entryKey);
    final cur = stateFor(entryKey);
    _updateState(
      entryKey,
      cur.copyWith(
        isWatching: false,
        statusMessage: 'Đã dừng theo dõi thư mục video',
      ),
    );
  }

  void _cancelWatcherHandlesOnly(String entryKey) {
    final sub = _dirSubs.remove(entryKey);
    if (sub != null) {
      unawaited(sub.cancel());
    }
    _pollTimers.remove(entryKey)?.cancel();
    _debounceTimers.remove(entryKey)?.cancel();
  }

  Future<void> _triggerWatchedScan(String entryKey) async {
    if (!isWatching(entryKey) || _busyKeys.contains(entryKey)) return;
    final personas = await PersonaService().loadSavedPersonas();
    final latest = personas[entryKey];
    if (latest == null) {
      stopWatchingForPersona(entryKey);
      return;
    }
    final watchDir = ensureWatchFolderExists(latest);
    final pending = scanPendingVideoFiles(watchDir);
    if (pending.isEmpty) return;
    await scanAndUploadPendingVideos(persona: latest, skipFailedInSession: true);
  }

  // ==================== UPLOAD EXECUTION ENGINE ====================

  /// Quét thư mục thả video của 1 profile và lần lượt đăng mọi video mới phát hiện.
  Future<AutoVideoUploadRunSummary> scanAndUploadPendingVideos({
    required PersonaProfile persona,
    String? adbExeOverride,
    String? deviceSerialOverride,
    Duration fileStabilityDelay = const Duration(milliseconds: 1400),
    Duration stepDelay = const Duration(milliseconds: 600),
    bool skipFailedInSession = false,
    void Function(String status)? onStatus,
  }) async {
    final key = persona.effectiveEntryKey;
    if (_busyKeys.contains(key)) {
      return const AutoVideoUploadRunSummary(
        ok: false,
        executionMode: 'device',
        summary: 'Profile này đang xử lý đăng một video khác.',
        error: 'Đang bận đăng video',
      );
    }

    _busyKeys.add(key);
    void emit(String msg, {String? fileName}) {
      onStatus?.call(msg);
      _updateState(
        key,
        stateFor(key).copyWith(
          isUploading: true,
          statusMessage: msg,
          currentFileName: fileName,
          clearCurrentFileName: fileName == null,
        ),
      );
    }

    int foundCount = 0;
    int postedCount = 0;
    int skippedCount = 0;
    int failedCount = 0;
    String resolvedMode = persona.autoPostVideoExecutionTarget == 'browser' ? 'browser' : 'device';

    try {
      final watchDir = ensureWatchFolderExists(persona);
      final videos = scanPendingVideoFiles(watchDir);
      foundCount = videos.length;

      if (videos.isEmpty) {
        final msg = 'Thư mục "${p.basename(watchDir.path)}" chưa có video mới nào.';
        _updateState(
          key,
          stateFor(key).copyWith(
            isUploading: false,
            lastScanAt: DateTime.now(),
            statusMessage: stateFor(key).isWatching ? 'Đang theo dõi thư mục (${p.basename(watchDir.path)}) — chưa có video mới' : msg,
            clearCurrentFileName: true,
            clearLastError: true,
          ),
        );
        return AutoVideoUploadRunSummary(
          ok: true,
          executionMode: resolvedMode,
          foundCount: 0,
          summary: msg,
        );
      }

      // Lọc các tệp chưa từng đăng thành công trong SQLite (và bỏ qua file vừa lỗi nếu đang chạy nền)
      final queued = <({File file, String fingerprint})>[];
      final failedSet = _failedFingerprintsInSession.putIfAbsent(key, () => <String>{});
      for (final f in videos) {
        final fp = computeFileFingerprint(personaKey: key, videoFile: f);
        if (await _dbService.hasUploadedVideo(key, fp)) {
          skippedCount++;
          continue;
        }
        if (skipFailedInSession && failedSet.contains(fp)) {
          skippedCount++;
          continue;
        }
        queued.add((file: f, fingerprint: fp));
      }

      if (queued.isEmpty) {
        final msg = 'Tất cả $foundCount video trong thư mục đã được xử lý trước đó.';
        _updateState(
          key,
          stateFor(key).copyWith(
            isUploading: false,
            lastScanAt: DateTime.now(),
            statusMessage: msg,
            clearCurrentFileName: true,
          ),
        );
        return AutoVideoUploadRunSummary(
          ok: true,
          executionMode: resolvedMode,
          foundCount: foundCount,
          skippedCount: skippedCount,
          summary: msg,
        );
      }

      final mode = await _resolveExecutionMode(
        persona: persona,
        deviceSerialOverride: deviceSerialOverride,
      );
      if (mode == null) {
        const err =
            'Phát hiện video mới nhưng LDPlayer/Android hoặc Trình duyệt của profile này chưa mở. Hãy bấm "Mở device" hoặc "Mở browser" trước!';
        _updateState(
          key,
          stateFor(key).copyWith(
            isUploading: false,
            lastScanAt: DateTime.now(),
            statusMessage: err,
            lastError: err,
            clearCurrentFileName: true,
          ),
        );
        return AutoVideoUploadRunSummary(
          ok: false,
          executionMode: resolvedMode,
          foundCount: foundCount,
          skippedCount: skippedCount,
          summary: err,
          error: err,
        );
      }
      resolvedMode = mode;

      for (final item in queued) {
        final videoFile = item.file;
        final fileName = p.basename(videoFile.path);
        emit('Phát hiện video mới "$fileName" — đang chờ tệp ghi ổn định...', fileName: fileName);

        final stable = await waitForFileStable(videoFile, checkDelay: fileStabilityDelay);
        if (!stable) {
          skippedCount++;
          continue;
        }

        final caption = resolveCaptionForVideo(videoFile: videoFile, persona: persona);
        final platform = persona.autoPostVideoPlatform;

        ({bool ok, String? evidence, String? error}) outcome;
        if (resolvedMode == 'device') {
          outcome = await _uploadSingleVideoOnDevice(
            persona: persona,
            platform: platform,
            videoFile: videoFile,
            caption: caption,
            adbExeOverride: adbExeOverride,
            deviceSerialOverride: deviceSerialOverride,
            stepDelay: stepDelay,
            onStatus: (m) => emit(m, fileName: fileName),
          );
        } else {
          outcome = await _uploadSingleVideoOnBrowser(
            persona: persona,
            platform: platform,
            videoFile: videoFile,
            caption: caption,
            onStatus: (m) => emit(m, fileName: fileName),
          );
        }

        if (outcome.ok) {
          postedCount++;
          failedSet.remove(item.fingerprint);
          String loggedPath = videoFile.path;
          if (persona.autoPostVideoMoveDone) {
            final moved = await moveFileToDoneFolder(videoFile);
            if (moved != null) loggedPath = moved.path;
          }
          await _dbService.insertVideoUploadLog(VideoUploadLog(
            personaKey: key,
            personaName: persona.name,
            platform: platform,
            executionMode: resolvedMode,
            filePath: loggedPath,
            fileName: fileName,
            fileFingerprint: item.fingerprint,
            caption: caption,
            status: 'posted',
            evidence: outcome.evidence,
          ));
        } else {
          failedCount++;
          failedSet.add(item.fingerprint);
          await _dbService.insertVideoUploadLog(VideoUploadLog(
            personaKey: key,
            personaName: persona.name,
            platform: platform,
            executionMode: resolvedMode,
            filePath: videoFile.path,
            fileName: fileName,
            fileFingerprint: item.fingerprint,
            caption: caption,
            status: 'failed',
            errorNote: outcome.error ?? 'Đăng video chưa thành công.',
          ));
        }
      }

      final summaryMsg = postedCount > 0
          ? 'Đã tự động đăng $postedCount video lên ${persona.autoPostVideoPlatform} (${resolvedMode == 'device' ? 'LDPlayer/Android' : 'Trình duyệt'})${failedCount > 0 ? ', lỗi $failedCount' : ''}.'
          : (failedCount > 0
              ? 'Đăng thất bại $failedCount video (xem tab Lịch sử để biết lý do).'
              : 'Đã quét thư mục, chưa có video mới cần đăng.');

      final cur = stateFor(key);
      _updateState(
        key,
        cur.copyWith(
          isUploading: false,
          lastScanAt: DateTime.now(),
          sessionPostedCount: cur.sessionPostedCount + postedCount,
          statusMessage: summaryMsg,
          clearCurrentFileName: true,
          lastError: failedCount > 0 ? summaryMsg : null,
          clearLastError: failedCount == 0,
        ),
      );

      return AutoVideoUploadRunSummary(
        ok: failedCount == 0,
        executionMode: resolvedMode,
        foundCount: foundCount,
        postedCount: postedCount,
        skippedCount: skippedCount,
        failedCount: failedCount,
        summary: summaryMsg,
        error: failedCount > 0 ? summaryMsg : null,
      );
    } catch (e) {
      final err = 'Lỗi tự động đăng video: $e';
      _updateState(
        key,
        stateFor(key).copyWith(
          isUploading: false,
          lastScanAt: DateTime.now(),
          statusMessage: err,
          lastError: err,
          clearCurrentFileName: true,
        ),
      );
      return AutoVideoUploadRunSummary(
        ok: false,
        executionMode: resolvedMode,
        foundCount: foundCount,
        postedCount: postedCount,
        skippedCount: skippedCount,
        failedCount: failedCount + 1,
        summary: err,
        error: err,
      );
    } finally {
      _busyKeys.remove(key);
    }
  }

  Future<String?> _resolveExecutionMode({
    required PersonaProfile persona,
    String? deviceSerialOverride,
  }) async {
    final pref = persona.autoPostVideoExecutionTarget.trim().toLowerCase();
    final key = persona.effectiveEntryKey;

    if (pref == 'device') {
      if (deviceSerialOverride != null && deviceSerialOverride.trim().isNotEmpty) return 'device';
      final serial = await Socks5ProxyService().getRunningDeviceSerialForIp(persona.ip, entryKey: key);
      return (serial != null && serial.trim().isNotEmpty) ? 'device' : null;
    }

    if (pref == 'browser') {
      final port = await _cdpService.getDebugPort(key);
      return port != null ? 'browser' : null;
    }

    // Mặc định 'auto': ưu tiên LDPlayer/Android đang mở, sau đó tới Browser CDP
    if (deviceSerialOverride != null && deviceSerialOverride.trim().isNotEmpty) return 'device';
    final serial = await Socks5ProxyService().getRunningDeviceSerialForIp(persona.ip, entryKey: key);
    if (serial != null && serial.trim().isNotEmpty) return 'device';
    final port = await _cdpService.getDebugPort(key);
    if (port != null) return 'browser';
    return null;
  }

  /// Quy trình an toàn trên LDPlayer / Android:
  /// Tạm dừng Người dẫn đường trên ĐÚNG thiết bị đó -> đẩy video qua ADB + MediaScanner -> mở app MXH native -> đăng video -> tự chạy lại Người dẫn đường.
  Future<({bool ok, String? evidence, String? error})> _uploadSingleVideoOnDevice({
    required PersonaProfile persona,
    required String platform,
    required File videoFile,
    required String caption,
    String? adbExeOverride,
    String? deviceSerialOverride,
    required Duration stepDelay,
    required void Function(String status) onStatus,
  }) async {
    final key = persona.effectiveEntryKey;
    final adbExe = (adbExeOverride != null && adbExeOverride.trim().isNotEmpty)
        ? adbExeOverride.trim()
        : await _adbManager.resolveAdbPath();
    final serial = (deviceSerialOverride != null && deviceSerialOverride.trim().isNotEmpty)
        ? deviceSerialOverride.trim()
        : await Socks5ProxyService().getRunningDeviceSerialForIp(persona.ip, entryKey: key);

    if (serial == null || serial.trim().isEmpty) {
      return (ok: false, evidence: null, error: 'Không tìm thấy thiết bị Android/LDPlayer đang kết nối.');
    }

    final clickerService = SmartAutoClickerService(commandRunner: _adbRunner);
    String? clickerPkg;
    bool pausedClicker = false;

    try {
      // 1. Tạm dừng Người dẫn đường trên ĐÚNG con máy ảo này (không ảnh hưởng các nick khác!)
      try {
        final detectedPkg = await clickerService.detectInstalledPackage(adbExe: adbExe, serial: serial);
        if (detectedPkg != null && detectedPkg.toLowerCase().contains('smartautoclicker')) {
          clickerPkg = detectedPkg;
          final st = await clickerService.getStatus(adbExe: adbExe, serial: serial, packageName: clickerPkg);
          if (st != null && st.isDetecting) {
            onStatus('Đang tạm dừng Người dẫn đường trên $serial để không tranh thao tác đăng video...');
            await clickerService.pauseScenario(adbExe: adbExe, serial: serial, packageName: clickerPkg);
            pausedClicker = true;
            await Future<void>.delayed(stepDelay);
          }
        }
      } catch (_) {}

      // 2. Đẩy tệp video thẳng vào thư viện ảnh (/sdcard/DCIM/Camera/) của LDPlayer và kích hoạt MediaScanner
      final safeBase = p.basename(videoFile.path).replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
      final remotePath = '/sdcard/DCIM/Camera/mxh_${DateTime.now().millisecondsSinceEpoch}_$safeBase';
      onStatus('Đang chép video "${p.basename(videoFile.path)}" vào LDPlayer ($serial)...');
      await _adbRunner(adbExe, ['-s', serial, 'shell', 'mkdir', '-p', '/sdcard/DCIM/Camera']);
      final pushRes = await _adbRunner(adbExe, ['-s', serial, 'push', videoFile.path, remotePath]);
      if (pushRes.exitCode != 0) {
        return (
          ok: false,
          evidence: null,
          error: 'Đẩy video vào $serial thất bại: ${pushRes.stderr.toString().trim()}',
        );
      }

      await _adbRunner(adbExe, [
        '-s',
        serial,
        'shell',
        'am',
        'broadcast',
        '-a',
        'android.intent.action.MEDIA_SCANNER_SCAN_FILE',
        '-d',
        'file://$remotePath',
      ]);
      await Future<void>.delayed(stepDelay * 2);

      // 3. Mở ứng dụng MXH đích native (Facebook / TikTok / YouTube / Instagram — không rơi sang Chrome)
      final spec = SocialPlatformSpec.resolve(platformOrHint: platform);
      final defaultUrl = switch (spec.id) {
        'tiktok' => 'https://www.tiktok.com',
        'youtube' => 'https://www.youtube.com',
        'instagram' => 'https://www.instagram.com',
        _ => 'https://www.facebook.com',
      };
      onStatus('Đang mở ứng dụng ${spec.displayName} trên $serial để đăng video...');
      await clickerService.openTargetInNativeApp(
        adbExe: adbExe,
        serial: serial,
        targetAppOrUrl: defaultUrl,
        platformSpec: spec,
        onStatus: onStatus,
      );
      await Future<void>.delayed(stepDelay * 2);

      // 4. Thực thi bước đăng video (qua AI Agent hoặc executor mock)
      if (_publisherOverride != null) {
        return await _publisherOverride!(
          persona: persona,
          executionMode: 'device',
          platform: spec.id,
          localVideoFile: videoFile,
          deviceSerial: serial,
          remoteDeviceVideoPath: remotePath,
          caption: caption,
          onStatus: onStatus,
        );
      }

      return await _runAiVideoUploadTask(
        persona: persona,
        executionMode: 'device',
        platform: spec.id,
        localVideoFile: videoFile,
        deviceSerial: serial,
        remoteDeviceVideoPath: remotePath,
        caption: caption,
        onStatus: onStatus,
      );
    } finally {
      // 5. LUÔN LUÔN tự bật lại Người dẫn đường để nick quay lại nuôi tự động bình thường!
      if (pausedClicker && clickerPkg != null) {
        try {
          onStatus('Đăng xong — đang bật lại Người dẫn đường trên $serial tiếp tục nuôi nick...');
          await clickerService.resumeScenario(adbExe: adbExe, serial: serial, packageName: clickerPkg);
        } catch (_) {}
      }
    }
  }

  Future<({bool ok, String? evidence, String? error})> _uploadSingleVideoOnBrowser({
    required PersonaProfile persona,
    required String platform,
    required File videoFile,
    required String caption,
    required void Function(String status) onStatus,
  }) async {
    if (_publisherOverride != null) {
      return await _publisherOverride!(
        persona: persona,
        executionMode: 'browser',
        platform: platform,
        localVideoFile: videoFile,
        caption: caption,
        onStatus: onStatus,
      );
    }
    return await _runAiVideoUploadTask(
      persona: persona,
      executionMode: 'browser',
      platform: platform,
      localVideoFile: videoFile,
      caption: caption,
      onStatus: onStatus,
    );
  }

  Future<({bool ok, String? evidence, String? error})> _runAiVideoUploadTask({
    required PersonaProfile persona,
    required String executionMode,
    required String platform,
    required File localVideoFile,
    String? deviceSerial,
    String? remoteDeviceVideoPath,
    required String caption,
    required void Function(String status) onStatus,
  }) async {
    final spec = SocialPlatformSpec.resolve(platformOrHint: platform);
    final key = persona.effectiveEntryKey;
    final scopeHeader = executionMode == 'device'
        ? '=== DANH SÁCH NHÂN VẬT ĐƯỢC CHỈ ĐỊNH (THIẾT BỊ / DEVICE) ===\n'
            '👤 Nhân vật: ${persona.name} | ProfileKey: $key | IP: ${persona.ip} | Serial ADB: ${deviceSerial ?? ''}'
        : '=== DANH SÁCH NHÂN VẬT ĐƯỢC CHỈ ĐỊNH (TRÌNH DUYỆT / BROWSER) ===\n'
            '👤 Nhân vật: ${persona.name} | ProfileKey: $key | IP: ${persona.ip}';

    final prompt = executionMode == 'device'
        ? 'Hãy đăng video mới lên ứng dụng ${spec.displayName} trên thiết bị Android/LDPlayer (serial: $deviceSerial) của nhân vật ${persona.name} (ProfileKey: $key).\n'
            '- Tệp video đã được đẩy sẵn vào Thư viện/Gallery của thiết bị tại: $remoteDeviceVideoPath (là video mới nhất đầu tiên trong Thư viện).\n'
            '- Nội dung/caption cần đăng nguyên văn: "$caption"\n'
            'QUY TRÌNH BẮT BUỘC:\n'
            '1. Đọc màn hình bằng uiautomator dump / ui-dump trên $deviceSerial.\n'
            '2. Mở trình tạo bài viết / Reels / Video mới (nút `+` hoặc "Ảnh/video" / "Bạn đang nghĩ gì?"), chọn video mới nhất đầu tiên trong thư viện.\n'
            '3. Bấm Tiếp/Next -> nhập đúng caption "$caption" -> bấm Đăng/Post.\n'
            '4. Đợi quá trình tải lên hoàn tất (kiểm chứng qua ui-dump đã rời màn hình soạn bài hoặc hiện thông báo đã đăng/đang xử lý), KHÔNG đóng thiết bị.\n'
            '5. Gọi report_task_result(status="completed", evidence=...) hoặc failed nếu chưa đăng nhập/bị chặn.'
        : 'Hãy đăng video local "${localVideoFile.path}" lên ${spec.displayName} bằng trình duyệt của nhân vật ${persona.name} (ProfileKey: $key).\n'
            '- Nội dung/caption cần đăng nguyên văn: "$caption"\n'
            'QUY TRÌNH BẮT BUỘC:\n'
            '1. Điều hướng tới ${spec.displayName} trên trình duyệt profile $key -> browser_snapshot kiểm tra đã đăng nhập.\n'
            '2. Mở khung đăng bài/video -> dùng browser_upload_file gắn tệp "${localVideoFile.path}" -> browser_wait chờ video xử lý xong.\n'
            '3. Nhập caption "$caption" -> bấm Tiếp/Next nếu có -> bấm Đăng/Post -> kiểm chứng bài đã đăng + chụp browser_screenshot.\n'
            '4. Gọi report_task_result(status="completed", evidence=...) hoặc failed nếu có lỗi.';

    onStatus('AI đang đăng video "${p.basename(localVideoFile.path)}" lên ${spec.displayName}...');
    final res = await NativeAiService().runAutomatedTask(
      sessionId: 'auto_video_${key.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_')}_${DateTime.now().millisecondsSinceEpoch}',
      prompt: prompt,
      workingDir: scopeHeader,
      persistToChatDb: false,
      suppressFailureNotification: true,
      tracePersonaKey: key,
      tracePersonaName: persona.name,
      onStatus: onStatus,
    );

    if (res.isCompleted) {
      return (ok: true, evidence: res.evidence ?? res.reply, error: null);
    }
    return (ok: false, evidence: res.evidence, error: res.failureReason ?? res.reply);
  }
}
