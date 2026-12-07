import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:archive/archive_io.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'local_config_service.dart';

class DriveFolderFileEntry {
  final String fileId;
  final String name;

  const DriveFolderFileEntry({
    required this.fileId,
    required this.name,
  });

  String get directDownloadUrl =>
      'https://drive.usercontent.google.com/download?id=$fileId&export=download&confirm=t';

  String get viewUrl => 'https://drive.google.com/file/d/$fileId/view';
}

class AppUpdateDownloadProgress {
  final int receivedBytes;
  final int? totalBytes;
  final String status;

  const AppUpdateDownloadProgress({
    required this.receivedBytes,
    this.totalBytes,
    required this.status,
  });

  double? get fraction {
    if (totalBytes == null || totalBytes! <= 0) return null;
    return (receivedBytes / totalBytes!).clamp(0.0, 1.0);
  }

  String get formattedSize {
    String fmt(int bytes) {
      if (bytes >= 1024 * 1024) {
        return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
      }
      if (bytes >= 1024) {
        return '${(bytes / 1024).toStringAsFixed(0)} KB';
      }
      return '$bytes B';
    }

    if (totalBytes != null && totalBytes! > 0) {
      return '${fmt(receivedBytes)} / ${fmt(totalBytes!)}';
    }
    return fmt(receivedBytes);
  }
}

class AppUpdateCheckResult {
  final bool hasUpdate;
  final String currentVersion;
  final int currentBuildNumber;
  final String? latestVersion;
  final int? latestBuildNumber;
  final String? releaseDate;
  final String? releaseNotes;
  final bool mandatory;
  final String? assetFileName;
  final String? assetFileId;
  final String? downloadUrl;
  final String? packageKind; // 'windows_setup' | 'windows_portable' | 'linux_deb' | 'linux_tar' | 'macos_dmg' | 'macos_zip'
  final String? expectedSha256;
  final String driveFolderUrl;
  final bool isEmptyFolder;
  final bool detectedFromManifest;
  final String? error;
  final DateTime checkedAt;

  AppUpdateCheckResult({
    required this.hasUpdate,
    required this.currentVersion,
    required this.currentBuildNumber,
    this.latestVersion,
    this.latestBuildNumber,
    this.releaseDate,
    this.releaseNotes,
    this.mandatory = false,
    this.assetFileName,
    this.assetFileId,
    this.downloadUrl,
    this.packageKind,
    this.expectedSha256,
    required this.driveFolderUrl,
    this.isEmptyFolder = false,
    this.detectedFromManifest = false,
    this.error,
    DateTime? checkedAt,
  }) : checkedAt = checkedAt ?? DateTime.now();

  String get displayCurrentVersion => 'v$currentVersion';
  String get displayLatestVersion =>
      latestVersion != null && latestVersion!.isNotEmpty ? 'v$latestVersion' : displayCurrentVersion;
}

class AppUpdateInstallResult {
  final bool started;
  final bool shouldExitApp;
  final String message;

  const AppUpdateInstallResult({
    required this.started,
    required this.shouldExitApp,
    required this.message,
  });
}

typedef UpdateTextFetcher = Future<({int statusCode, String body, Map<String, String> headers})> Function(
  Uri uri,
);

/// Dịch vụ kiểm tra phiên bản mới, tải gói cài đặt từ thư mục Google Drive công khai
/// (có tự xử lý cảnh báo virus scan với tệp lớn, xác thực chữ ký tệp & SHA-256) và tự động cài đặt cập nhật.
class AppUpdateService extends ChangeNotifier {
  static final AppUpdateService _instance = AppUpdateService._internal();
  factory AppUpdateService() => _instance;

  AppUpdateService._internal({
    LocalConfigService? configService,
    UpdateTextFetcher? textFetcherOverride,
  })  : _configService = configService ?? LocalConfigService(),
        _textFetcherOverride = textFetcherOverride;

  @visibleForTesting
  AppUpdateService.forTest({
    LocalConfigService? configService,
    UpdateTextFetcher? textFetcherOverride,
  })  : _configService = configService ?? LocalConfigService(),
        _textFetcherOverride = textFetcherOverride;

  /// Phiên bản ứng dụng hiện tại (tự động đồng bộ từ `pubspec.yaml` qua `--dart-define` khi build release).
  static const String currentVersion =
      String.fromEnvironment('APP_VERSION', defaultValue: '1.3.1');
  static const int currentBuildNumber =
      int.fromEnvironment('APP_BUILD_NUMBER', defaultValue: 4);

  /// Thư mục Google Drive công khai mặc định chứa các bản phát hành của phần mềm.
  static const String defaultDriveFolderId = '1-q0TufuSBqKLPPz8vj8kfHrXSjB8_Sng';
  static const String defaultDriveFolderUrl =
      'https://drive.google.com/drive/folders/$defaultDriveFolderId?usp=sharing';

  static const String configKeyFolderUrl = 'auto_update_folder_url';
  static const String configKeyAutoCheck = 'auto_update_enabled';
  static const String configKeySkippedVersion = 'auto_update_skipped_version';

  final LocalConfigService _configService;
  final UpdateTextFetcher? _textFetcherOverride;

  AppUpdateCheckResult? _lastCheckResult;
  bool _isChecking = false;
  bool _isDownloading = false;
  AppUpdateDownloadProgress? _downloadProgress;

  AppUpdateCheckResult? get lastCheckResult => _lastCheckResult;
  bool get isChecking => _isChecking;
  bool get isDownloading => _isDownloading;
  AppUpdateDownloadProgress? get downloadProgress => _downloadProgress;
  bool get hasPendingUpdate => _lastCheckResult?.hasUpdate == true;

  /// Trích xuất Google Drive Folder ID từ đường dẫn chia sẻ hoặc chuỗi ID trực tiếp.
  static String? extractGoogleDriveFolderId(String? rawInput) {
    final trimmed = rawInput?.trim() ?? '';
    if (trimmed.isEmpty) return null;

    final folderMatch = RegExp(r'/folders/([a-zA-Z0-9_-]{10,})').firstMatch(trimmed);
    if (folderMatch != null) return folderMatch.group(1);

    final idParamMatch = RegExp(r'[?&]id=([a-zA-Z0-9_-]{10,})').firstMatch(trimmed);
    if (idParamMatch != null) return idParamMatch.group(1);

    if (RegExp(r'^[a-zA-Z0-9_-]{15,}$').hasMatch(trimmed)) {
      return trimmed;
    }
    return null;
  }

  /// Trích xuất Google Drive File ID từ URL tệp Google Drive (nếu có).
  static String? extractGoogleDriveFileId(String? rawInput) {
    final trimmed = rawInput?.trim() ?? '';
    if (trimmed.isEmpty) return null;

    final fileMatch = RegExp(r'/file/d/([a-zA-Z0-9_-]{10,})').firstMatch(trimmed);
    if (fileMatch != null) return fileMatch.group(1);

    final idParamMatch = RegExp(r'[?&]id=([a-zA-Z0-9_-]{10,})').firstMatch(trimmed);
    if (idParamMatch != null) return idParamMatch.group(1);

    if (RegExp(r'^[a-zA-Z0-9_-]{20,}$').hasMatch(trimmed)) {
      return trimmed;
    }
    return null;
  }

  /// Giải mã các thực thể HTML cơ bản khi trích xuất tên tệp từ trang Google Drive.
  static String _htmlUnescape(String input) {
    return input
        .replaceAll('&amp;', '&')
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&quot;', '"')
        .replaceAll('&#39;', "'")
        .replaceAll('&#x27;', "'")
        .replaceAll('&nbsp;', ' ');
  }

  /// Phân tích HTML của `drive.google.com/embeddedfolderview?id=<ID>#list` thành danh sách tệp trong thư mục.
  static List<DriveFolderFileEntry> parseGoogleDriveEmbeddedFolderHtml(String html) {
    final entries = <DriveFolderFileEntry>[];
    final seenIds = <String>{};

    // Mẫu chuẩn của Google Drive embeddedfolderview:
    // <div class="flip-entry" id="entry-FILE_ID">...<div class="flip-entry-title">FILENAME</div>
    final entryBlockRegex = RegExp(
      r'id="entry-([a-zA-Z0-9_-]{10,})"[\s\S]*?<div[^>]*class="[^"]*flip-entry-title[^"]*"[^>]*>([\s\S]*?)</div>',
      caseSensitive: false,
    );
    for (final m in entryBlockRegex.allMatches(html)) {
      final id = m.group(1)!.trim();
      final rawName = m.group(2)!.replaceAll(RegExp(r'<[^>]+>'), '').trim();
      final name = _htmlUnescape(rawName);
      if (id.isNotEmpty && name.isNotEmpty && seenIds.add(id)) {
        entries.add(DriveFolderFileEntry(fileId: id, name: name));
      }
    }

    // Fallback: thẻ <a> trỏ tới /file/d/<ID>/view có chứa flip-entry-title hoặc text bên trong
    if (entries.isEmpty) {
      final anchorRegex = RegExp(
        r'href="[^"]*/file/d/([a-zA-Z0-9_-]{10,})/[^"]*"[^>]*>([\s\S]*?)</a>',
        caseSensitive: false,
      );
      for (final m in anchorRegex.allMatches(html)) {
        final id = m.group(1)!.trim();
        final inner = _htmlUnescape(m.group(2)!.replaceAll(RegExp(r'<[^>]+>'), '').trim());
        if (id.isNotEmpty && inner.isNotEmpty && seenIds.add(id)) {
          entries.add(DriveFolderFileEntry(fileId: id, name: inner));
        }
      }
    }

    return entries;
  }

  /// So sánh 2 chuỗi phiên bản SemVer (vd: `1.3.0`, `1.3.1+4`, `v1.10.0`).
  /// Trả về `> 0` nếu `a > b`, `0` nếu bằng nhau, `< 0` nếu `a < b`.
  static int compareVersions(
    String a,
    String b, {
    int? buildA,
    int? buildB,
  }) {
    ({List<int> nums, int? build}) parseVer(String raw, int? explicitBuild) {
      final clean = raw.trim().replaceFirst(RegExp(r'^[vV]'), '');
      final plusParts = clean.split('+');
      final corePart = plusParts.first.split('-').first;
      final nums = corePart
          .split('.')
          .map((s) => int.tryParse(s.replaceAll(RegExp(r'[^0-9]'), '')) ?? 0)
          .toList();
      while (nums.length < 3) {
        nums.add(0);
      }
      final parsedBuild = plusParts.length > 1
          ? int.tryParse(plusParts[1].replaceAll(RegExp(r'[^0-9]'), ''))
          : null;
      return (nums: nums, build: explicitBuild ?? parsedBuild);
    }

    final va = parseVer(a, buildA);
    final vb = parseVer(b, buildB);
    final maxLen = va.nums.length > vb.nums.length ? va.nums.length : vb.nums.length;
    for (int i = 0; i < maxLen; i++) {
      final na = i < va.nums.length ? va.nums[i] : 0;
      final nb = i < vb.nums.length ? vb.nums[i] : 0;
      if (na != nb) return na.compareTo(nb);
    }
    if (va.build != null && vb.build != null && va.build != vb.build) {
      return va.build!.compareTo(vb.build!);
    }
    return 0;
  }

  /// Trích xuất số phiên bản `(version, buildNumber)` từ tên tệp cài đặt (vd: `mxh-tu-dong_1.3.2_amd64.deb` -> `1.3.2`).
  static ({String version, int? buildNumber})? extractVersionFromFileName(String fileName) {
    final m = RegExp(
      r'(?:^|[^0-9])v?(\d+\.\d+\.\d+)(?:\+(\d+))?(?:$|[^0-9])',
      caseSensitive: false,
    ).firstMatch(fileName);
    if (m == null) return null;
    final ver = m.group(1)!;
    final build = m.group(2) != null ? int.tryParse(m.group(2)!) : null;
    return (version: ver, buildNumber: build);
  }

  /// Phân loại tệp cài đặt theo hệ điều hành mục tiêu (`windows` | `linux` | `macos`).
  /// Trả về `null` nếu tệp không tương thích hệ điều hành đang chạy.
  static ({String kind, int priority})? classifyAssetForPlatform(
    String fileName,
    String targetOs,
  ) {
    final lower = fileName.trim().toLowerCase();
    if (lower.isEmpty || lower.endsWith('.json') || lower.endsWith('.txt') || lower.endsWith('.md')) {
      return null;
    }

    if (targetOs == 'windows') {
      if (lower.endsWith('.exe') || lower.endsWith('.msi')) {
        return (kind: 'windows_setup', priority: 100);
      }
      if (lower.endsWith('.zip') &&
          !lower.contains('linux') &&
          !lower.contains('macos') &&
          !lower.contains('darwin') &&
          !lower.contains('android') &&
          !lower.contains('apk')) {
        return (kind: 'windows_portable', priority: 85);
      }
      return null;
    }

    if (targetOs == 'linux') {
      if (lower.endsWith('.tar.gz') || lower.endsWith('.tgz')) {
        return (kind: 'linux_tar', priority: 95);
      }
      if (lower.endsWith('.deb')) {
        return (kind: 'linux_deb', priority: 100);
      }
      if (lower.endsWith('.appimage')) {
        return (kind: 'linux_appimage', priority: 90);
      }
      if (lower.endsWith('.zip') && (lower.contains('linux') || lower.contains('ubuntu') || lower.contains('amd64'))) {
        return (kind: 'linux_zip', priority: 80);
      }
      return null;
    }

    if (targetOs == 'macos') {
      if (lower.endsWith('.dmg')) {
        return (kind: 'macos_dmg', priority: 100);
      }
      if (lower.endsWith('.pkg')) {
        return (kind: 'macos_pkg', priority: 95);
      }
      if (lower.endsWith('.zip') && (lower.contains('mac') || lower.contains('darwin') || lower.contains('osx'))) {
        return (kind: 'macos_zip', priority: 85);
      }
      return null;
    }

    return null;
  }

  /// Kiểm tra nhanh magic bytes của tệp tải về để chắc chắn không tải nhầm trang HTML lỗi của Google Drive.
  static bool verifyDownloadedPackageMagicBytes(String filePath, List<int> headerBytes) {
    if (headerBytes.length < 4) return false;
    final lower = filePath.toLowerCase();

    // Kiểm tra xem có bị dính trang HTML không
    final preview = utf8.decode(headerBytes.take(64).toList(), allowMalformed: true).trimLeft().toLowerCase();
    if (preview.startsWith('<!doctype html') || preview.startsWith('<html') || preview.startsWith('<head')) {
      return false;
    }

    if (lower.endsWith('.exe')) {
      return headerBytes[0] == 0x4D && headerBytes[1] == 0x5A; // MZ
    }
    if (lower.endsWith('.zip') || lower.endsWith('.apk')) {
      return headerBytes[0] == 0x50 && headerBytes[1] == 0x4B; // PK
    }
    if (lower.endsWith('.tar.gz') || lower.endsWith('.tgz')) {
      return headerBytes[0] == 0x1F && headerBytes[1] == 0x8B; // GZIP
    }
    if (lower.endsWith('.deb')) {
      final sig = ascii.decode(headerBytes.take(7).toList(), allowInvalid: true);
      return sig == '!<arch>';
    }
    return true;
  }

  /// Trích xuất URL tải xác nhận từ trang HTML "Google Drive can't scan this file for viruses".
  static Uri? extractGoogleDriveVirusConfirmUri(String html, Uri fallbackBase) {
    final formMatch = RegExp(
      r'<form[^>]*id="download-form"[^>]*action="([^"]+)"[^>]*>([\s\S]*?)</form>',
      caseSensitive: false,
    ).firstMatch(html);
    if (formMatch != null) {
      final action = _htmlUnescape(formMatch.group(1)!).trim();
      final body = formMatch.group(2)!;
      final params = <String, String>{};
      final inputRegex = RegExp(r'<input[^>]*>', caseSensitive: false);
      for (final m in inputRegex.allMatches(body)) {
        final tag = m.group(0)!;
        final nameM = RegExp(r'name="([^"]+)"', caseSensitive: false).firstMatch(tag);
        final valM = RegExp(r'value="([^"]*)"', caseSensitive: false).firstMatch(tag);
        if (nameM != null && valM != null) {
          params[nameM.group(1)!] = _htmlUnescape(valM.group(1)!);
        }
      }
      final baseUri = Uri.tryParse(action);
      if (baseUri != null) {
        final resolved = baseUri.hasScheme ? baseUri : fallbackBase.resolveUri(baseUri);
        final merged = <String, String>{...resolved.queryParameters, ...params};
        return resolved.replace(queryParameters: merged);
      }
    }

    // Fallback kiểu link confirm cũ
    final hrefMatch = RegExp(
      r'href="([^"]*export=download[^"]*confirm=[^"]+)"',
      caseSensitive: false,
    ).firstMatch(html);
    if (hrefMatch != null) {
      final raw = _htmlUnescape(hrefMatch.group(1)!);
      final u = Uri.tryParse(raw);
      if (u != null) return u.hasScheme ? u : fallbackBase.resolveUri(u);
    }

    return null;
  }

  Future<Map<String, dynamic>> loadUpdateSettings() async {
    try {
      final cfg = await _configService.loadConfig();
      final rawUrl = cfg[configKeyFolderUrl]?.toString().trim() ?? '';
      final autoCheck = cfg[configKeyAutoCheck] == null ? true : cfg[configKeyAutoCheck] == true;
      final skipped = cfg[configKeySkippedVersion]?.toString().trim() ?? '';
      return {
        configKeyFolderUrl: rawUrl.isNotEmpty ? rawUrl : defaultDriveFolderUrl,
        configKeyAutoCheck: autoCheck,
        configKeySkippedVersion: skipped,
      };
    } catch (_) {
      return {
        configKeyFolderUrl: defaultDriveFolderUrl,
        configKeyAutoCheck: true,
        configKeySkippedVersion: '',
      };
    }
  }

  Future<bool> saveUpdateSettings({
    String? driveFolderUrl,
    bool? autoCheckEnabled,
    String? skippedVersion,
  }) async {
    final updates = <String, dynamic>{};
    if (driveFolderUrl != null) {
      final cleaned = driveFolderUrl.trim();
      updates[configKeyFolderUrl] = cleaned.isNotEmpty ? cleaned : defaultDriveFolderUrl;
    }
    if (autoCheckEnabled != null) {
      updates[configKeyAutoCheck] = autoCheckEnabled;
    }
    if (skippedVersion != null) {
      updates[configKeySkippedVersion] = skippedVersion.trim();
    }
    return _configService.saveConfig(updates);
  }

  Future<({int statusCode, String body, Map<String, String> headers})> _fetchText(Uri uri) async {
    final override = _textFetcherOverride;
    if (override != null) {
      return override(uri);
    }
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 15);
    try {
      final req = await client.getUrl(uri).timeout(const Duration(seconds: 15));
      req.headers.set(
        HttpHeaders.userAgentHeader,
        'Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36',
      );
      final res = await req.close().timeout(const Duration(seconds: 20));
      final body = await utf8.decodeStream(res);
      final headers = <String, String>{};
      res.headers.forEach((name, values) {
        headers[name.toLowerCase()] = values.join('; ');
      });
      return (statusCode: res.statusCode, body: body, headers: headers);
    } finally {
      client.close(force: true);
    }
  }

  /// Liệt kê toàn bộ tệp hiện có trong thư mục Google Drive công khai.
  Future<List<DriveFolderFileEntry>> listDriveFolderFiles(String folderId) async {
    final embeddedUri = Uri.parse('https://drive.google.com/embeddedfolderview?id=$folderId#list');
    final res = await _fetchText(embeddedUri);
    if (res.statusCode < 200 || res.statusCode >= 400) {
      throw Exception('Google Drive trả về mã lỗi HTTP ${res.statusCode}. Hãy kiểm tra thư mục đã bật quyền chia sẻ công khai.');
    }
    if (res.body.toLowerCase().contains('accounts.google.com/servicelogin')) {
      throw Exception('Thư mục Google Drive đang ở chế độ riêng tư (yêu cầu đăng nhập). Hãy bật chia sẻ "Bất kỳ ai có đường liên kết".');
    }
    return parseGoogleDriveEmbeddedFolderHtml(res.body);
  }

  String _resolvePlatformKey([String? overrideOs]) {
    if (overrideOs != null && overrideOs.trim().isNotEmpty) {
      return overrideOs.trim().toLowerCase();
    }
    if (Platform.isWindows) return 'windows';
    if (Platform.isMacOS) return 'macos';
    return 'linux';
  }

  /// Kiểm tra phiên bản mới nhất trên thư mục Google Drive.
  /// - Ưu tiên đọc tệp `version.json` / `latest.json` / `update.json` nếu có.
  /// - Tự động nhận diện trực tiếp từ tên tệp cài đặt (`.exe`, `.zip`, `.deb`, `.tar.gz`, `.dmg`) nếu không có `version.json`.
  Future<AppUpdateCheckResult> checkForUpdate({
    String? folderUrlOverride,
    String? currentVersionOverride,
    int? currentBuildOverride,
    String? targetPlatformOverride,
  }) async {
    _isChecking = true;
    notifyListeners();

    final curVer = currentVersionOverride ?? currentVersion;
    final curBuild = currentBuildOverride ?? currentBuildNumber;
    final targetOs = _resolvePlatformKey(targetPlatformOverride);

    try {
      final settings = await loadUpdateSettings();
      final effectiveFolderUrl = (folderUrlOverride != null && folderUrlOverride.trim().isNotEmpty)
          ? folderUrlOverride.trim()
          : (settings[configKeyFolderUrl]?.toString() ?? defaultDriveFolderUrl);
      final folderId = extractGoogleDriveFolderId(effectiveFolderUrl);
      if (folderId == null || folderId.isEmpty) {
        final errRes = AppUpdateCheckResult(
          hasUpdate: false,
          currentVersion: curVer,
          currentBuildNumber: curBuild,
          driveFolderUrl: effectiveFolderUrl,
          error: 'Đường dẫn thư mục Google Drive không hợp lệ.',
        );
        _lastCheckResult = errRes;
        return errRes;
      }

      final files = await listDriveFolderFiles(folderId);
      if (files.isEmpty) {
        final emptyRes = AppUpdateCheckResult(
          hasUpdate: false,
          currentVersion: curVer,
          currentBuildNumber: curBuild,
          latestVersion: curVer,
          latestBuildNumber: curBuild,
          driveFolderUrl: effectiveFolderUrl,
          isEmptyFolder: true,
        );
        _lastCheckResult = emptyRes;
        return emptyRes;
      }

      // 1. Ưu tiên đọc manifest JSON (version.json / latest.json / update.json) nếu có trong thư mục Drive
      DriveFolderFileEntry? manifestEntry;
      for (final f in files) {
        final low = f.name.trim().toLowerCase();
        if (low == 'version.json' || low == 'latest.json' || low == 'update.json') {
          manifestEntry = f;
          break;
        }
      }

      if (manifestEntry != null) {
        final manifestRes = await _fetchText(Uri.parse(manifestEntry.directDownloadUrl));
        if (manifestRes.statusCode >= 200 && manifestRes.statusCode < 300) {
          try {
            final decoded = jsonDecode(manifestRes.body);
            if (decoded is Map) {
              final map = Map<String, dynamic>.from(decoded);
              final remoteVer = map['version']?.toString().trim() ?? '';
              final remoteBuild = int.tryParse(map['buildNumber']?.toString() ?? '') ??
                  int.tryParse(map['build_number']?.toString() ?? '');
              final releaseDate = map['releaseDate']?.toString().trim() ?? map['release_date']?.toString().trim();
              final releaseNotes = map['notes']?.toString().trim() ??
                  map['releaseNotes']?.toString().trim() ??
                  map['changelog']?.toString().trim();
              final mandatory = map['mandatory'] == true;

              if (remoteVer.isNotEmpty) {
                final resolvedAsset = _resolveManifestAssetForPlatform(
                  manifest: map,
                  folderFiles: files,
                  targetOs: targetOs,
                );
                final isNewer = compareVersions(
                      remoteVer,
                      curVer,
                      buildA: remoteBuild,
                      buildB: curBuild,
                    ) >
                    0;

                final result = AppUpdateCheckResult(
                  hasUpdate: isNewer && (resolvedAsset.downloadUrl != null || resolvedAsset.fileId != null),
                  currentVersion: curVer,
                  currentBuildNumber: curBuild,
                  latestVersion: remoteVer,
                  latestBuildNumber: remoteBuild,
                  releaseDate: releaseDate,
                  releaseNotes: releaseNotes,
                  mandatory: mandatory,
                  assetFileName: resolvedAsset.fileName,
                  assetFileId: resolvedAsset.fileId,
                  downloadUrl: resolvedAsset.downloadUrl,
                  packageKind: resolvedAsset.kind,
                  expectedSha256: resolvedAsset.sha256,
                  driveFolderUrl: effectiveFolderUrl,
                  detectedFromManifest: true,
                  error: (isNewer && resolvedAsset.downloadUrl == null && resolvedAsset.fileId == null)
                      ? 'Đã có phiên bản v$remoteVer nhưng chưa có gói cài đặt dành cho hệ điều hành $targetOs trong thư mục Drive.'
                      : null,
                );
                _lastCheckResult = result;
                return result;
              }
            }
          } catch (_) {
            // Nếu version.json bị hỏng định dạng -> tiếp tục fallback quét trực tiếp tệp cài đặt trong thư mục
          }
        }
      }

      // 2. Fallback thông minh: quét trực tiếp các gói cài đặt trong thư mục Drive và đọc phiên bản từ tên tệp
      ({
        DriveFolderFileEntry entry,
        String version,
        int? buildNumber,
        String kind,
        int priority,
      })? bestCandidate;

      for (final f in files) {
        final classified = classifyAssetForPlatform(f.name, targetOs);
        if (classified == null) continue;
        final verInfo = extractVersionFromFileName(f.name);
        if (verInfo == null) continue;

        if (bestCandidate == null) {
          bestCandidate = (
            entry: f,
            version: verInfo.version,
            buildNumber: verInfo.buildNumber,
            kind: classified.kind,
            priority: classified.priority,
          );
        } else {
          final cmp = compareVersions(
            verInfo.version,
            bestCandidate.version,
            buildA: verInfo.buildNumber,
            buildB: bestCandidate.buildNumber,
          );
          if (cmp > 0 || (cmp == 0 && classified.priority > bestCandidate.priority)) {
            bestCandidate = (
              entry: f,
              version: verInfo.version,
              buildNumber: verInfo.buildNumber,
              kind: classified.kind,
              priority: classified.priority,
            );
          }
        }
      }

      if (bestCandidate == null) {
        final noMatchRes = AppUpdateCheckResult(
          hasUpdate: false,
          currentVersion: curVer,
          currentBuildNumber: curBuild,
          latestVersion: curVer,
          latestBuildNumber: curBuild,
          driveFolderUrl: effectiveFolderUrl,
        );
        _lastCheckResult = noMatchRes;
        return noMatchRes;
      }

      final isNewer = compareVersions(
            bestCandidate.version,
            curVer,
            buildA: bestCandidate.buildNumber,
            buildB: curBuild,
          ) >
          0;
      final scannedRes = AppUpdateCheckResult(
        hasUpdate: isNewer,
        currentVersion: curVer,
        currentBuildNumber: curBuild,
        latestVersion: bestCandidate.version,
        latestBuildNumber: bestCandidate.buildNumber,
        assetFileName: bestCandidate.entry.name,
        assetFileId: bestCandidate.entry.fileId,
        downloadUrl: bestCandidate.entry.directDownloadUrl,
        packageKind: bestCandidate.kind,
        driveFolderUrl: effectiveFolderUrl,
        detectedFromManifest: false,
      );
      _lastCheckResult = scannedRes;
      return scannedRes;
    } catch (e) {
      final errRes = AppUpdateCheckResult(
        hasUpdate: false,
        currentVersion: curVer,
        currentBuildNumber: curBuild,
        driveFolderUrl: folderUrlOverride ?? defaultDriveFolderUrl,
        error: 'Không thể kiểm tra cập nhật: $e',
      );
      _lastCheckResult = errRes;
      return errRes;
    } finally {
      _isChecking = false;
      notifyListeners();
    }
  }

  ({
    String? fileName,
    String? fileId,
    String? downloadUrl,
    String? kind,
    String? sha256,
  }) _resolveManifestAssetForPlatform({
    required Map<String, dynamic> manifest,
    required List<DriveFolderFileEntry> folderFiles,
    required String targetOs,
  }) {
    final preferredKeys = switch (targetOs) {
      'windows' => const ['windows_setup', 'windows_portable', 'windows', 'win64', 'win'],
      'linux' => const ['linux_deb', 'linux_tar', 'linux_appimage', 'linux_zip', 'linux'],
      'macos' => const ['macos_dmg', 'macos_pkg', 'macos_zip', 'macos', 'darwin'],
      _ => const <String>[],
    };

    final rawAssets = manifest['assets'];
    final shaMap = manifest['sha256'] is Map ? Map<String, dynamic>.from(manifest['sha256'] as Map) : const <String, dynamic>{};

    DriveFolderFileEntry? findByName(String name) {
      final target = name.trim().toLowerCase();
      for (final f in folderFiles) {
        if (f.name.trim().toLowerCase() == target) return f;
      }
      return null;
    }

    if (rawAssets is Map) {
      final assetsMap = Map<String, dynamic>.from(rawAssets);
      for (final key in preferredKeys) {
        final rawVal = assetsMap[key];
        if (rawVal == null) continue;

        String? fileName;
        String? explicitUrl;
        String? explicitFileId;
        String? sha256 = shaMap[key]?.toString().trim();

        if (rawVal is String && rawVal.trim().isNotEmpty) {
          final v = rawVal.trim();
          if (v.startsWith('http://') || v.startsWith('https://')) {
            explicitUrl = v;
            explicitFileId = extractGoogleDriveFileId(v);
          } else {
            fileName = v;
          }
        } else if (rawVal is Map) {
          final entryMap = Map<String, dynamic>.from(rawVal);
          fileName = entryMap['fileName']?.toString().trim() ?? entryMap['file']?.toString().trim();
          explicitUrl = entryMap['url']?.toString().trim();
          explicitFileId = entryMap['fileId']?.toString().trim() ?? extractGoogleDriveFileId(explicitUrl);
          sha256 = entryMap['sha256']?.toString().trim() ?? sha256;
        }

        if (fileName != null && fileName.isNotEmpty) {
          final matched = findByName(fileName);
          if (matched != null) {
            final classified = classifyAssetForPlatform(matched.name, targetOs);
            return (
              fileName: matched.name,
              fileId: matched.fileId,
              downloadUrl: matched.directDownloadUrl,
              kind: classified?.kind ?? key,
              sha256: (sha256 != null && sha256.isNotEmpty) ? sha256 : null,
            );
          }
        }

        if (explicitFileId != null && explicitFileId.isNotEmpty) {
          final matched = folderFiles.where((f) => f.fileId == explicitFileId).firstOrNull;
          final resolvedName = fileName ?? matched?.name ?? 'update_$key';
          final classified = classifyAssetForPlatform(resolvedName, targetOs);
          return (
            fileName: resolvedName,
            fileId: explicitFileId,
            downloadUrl: 'https://drive.usercontent.google.com/download?id=$explicitFileId&export=download&confirm=t',
            kind: classified?.kind ?? key,
            sha256: (sha256 != null && sha256.isNotEmpty) ? sha256 : null,
          );
        }

        if (explicitUrl != null && explicitUrl.isNotEmpty) {
          final resolvedName = fileName ?? Uri.tryParse(explicitUrl)?.pathSegments.lastOrNull ?? 'update_$key';
          final classified = classifyAssetForPlatform(resolvedName, targetOs);
          return (
            fileName: resolvedName,
            fileId: null,
            downloadUrl: explicitUrl,
            kind: classified?.kind ?? key,
            sha256: (sha256 != null && sha256.isNotEmpty) ? sha256 : null,
          );
        }
      }
    }

    // Fallback: tìm tệp cài đặt tương thích trong thư mục Drive ngay cả khi assets không liệt kê khớp tên
    DriveFolderFileEntry? bestFile;
    ({String kind, int priority})? bestMeta;
    for (final f in folderFiles) {
      final meta = classifyAssetForPlatform(f.name, targetOs);
      if (meta == null) continue;
      if (bestMeta == null || meta.priority > bestMeta.priority) {
        bestFile = f;
        bestMeta = meta;
      }
    }
    if (bestFile != null && bestMeta != null) {
      return (
        fileName: bestFile.name,
        fileId: bestFile.fileId,
        downloadUrl: bestFile.directDownloadUrl,
        kind: bestMeta.kind,
        sha256: null,
      );
    }

    return (fileName: null, fileId: null, downloadUrl: null, kind: null, sha256: null);
  }

  /// Thư mục lưu tệp tải về của trình cập nhật (`~/.agent_mxh_auto/updates`).
  Directory resolveUpdatesDirectory() {
    final home = Platform.environment['USERPROFILE'] ??
        Platform.environment['HOME'] ??
        Directory.systemTemp.path;
    final dir = Directory(p.join(home, '.agent_mxh_auto', 'updates'));
    if (!dir.existsSync()) {
      dir.createSync(recursive: true);
    }
    return dir;
  }

  /// Thư mục lưu bộ nhớ đệm tệp APK Người dẫn đường tải từ Google Drive (`~/.agent_mxh_auto/apk`).
  Directory resolveApkCacheDirectory() {
    final home = Platform.environment['USERPROFILE'] ??
        Platform.environment['HOME'] ??
        Directory.systemTemp.path;
    final dir = Directory(p.join(home, '.agent_mxh_auto', 'apk'));
    if (!dir.existsSync()) {
      dir.createSync(recursive: true);
    }
    return dir;
  }

  /// Tải tệp APK Người dẫn đường mới nhất từ thư mục Google Drive phát hành (có tự kiểm tra cache + SHA-256).
  Future<File> downloadNguoiDanDuongApk({
    String? folderUrlOverride,
    void Function(AppUpdateDownloadProgress progress)? onProgress,
    Directory? targetDirectoryOverride,
    bool forceRedownload = false,
  }) async {
    final settings = await loadUpdateSettings();
    final effectiveFolderUrl = (folderUrlOverride != null && folderUrlOverride.trim().isNotEmpty)
        ? folderUrlOverride.trim()
        : (settings[configKeyFolderUrl]?.toString() ?? defaultDriveFolderUrl);
    final folderId = extractGoogleDriveFolderId(effectiveFolderUrl);
    if (folderId == null || folderId.isEmpty) {
      throw Exception('Đường dẫn thư mục Google Drive không hợp lệ.');
    }

    onProgress?.call(const AppUpdateDownloadProgress(
      receivedBytes: 0,
      status: 'Đang kiểm tra tệp APK Người dẫn đường trên Google Drive...',
    ));

    final files = await listDriveFolderFiles(folderId);
    if (files.isEmpty) {
      throw Exception('Thư mục Google Drive hiện đang trống, chưa có tệp APK Người dẫn đường.');
    }

    String? apkFileName;
    String? apkDownloadUrl;
    String? expectedSha256;

    // 1. Ưu tiên đọc thông tin android_clicker_apk + SHA-256 trong version.json nếu có
    DriveFolderFileEntry? manifestEntry;
    for (final f in files) {
      final low = f.name.trim().toLowerCase();
      if (low == 'version.json' || low == 'latest.json' || low == 'update.json') {
        manifestEntry = f;
        break;
      }
    }

    if (manifestEntry != null) {
      try {
        final manifestRes = await _fetchText(Uri.parse(manifestEntry.directDownloadUrl));
        if (manifestRes.statusCode >= 200 && manifestRes.statusCode < 300) {
          final decoded = jsonDecode(manifestRes.body);
          if (decoded is Map && decoded['assets'] is Map) {
            final assetsMap = Map<String, dynamic>.from(decoded['assets'] as Map);
            final rawApk = assetsMap['android_clicker_apk'] ?? assetsMap['clicker_apk'] ?? assetsMap['apk'];
            String? manifestFileName;
            String? explicitUrl;
            String? explicitFileId;
            if (rawApk is String && rawApk.trim().isNotEmpty) {
              final v = rawApk.trim();
              if (v.startsWith('http://') || v.startsWith('https://')) {
                explicitUrl = v;
                explicitFileId = extractGoogleDriveFileId(v);
              } else {
                manifestFileName = v;
              }
            } else if (rawApk is Map) {
              final m = Map<String, dynamic>.from(rawApk);
              manifestFileName = m['fileName']?.toString().trim() ?? m['file']?.toString().trim();
              explicitUrl = m['url']?.toString().trim();
              explicitFileId = m['fileId']?.toString().trim() ?? extractGoogleDriveFileId(explicitUrl);
              expectedSha256 = m['sha256']?.toString().trim();
            }

            if (manifestFileName != null && manifestFileName.isNotEmpty) {
              final matched = files
                  .where((f) => f.name.trim().toLowerCase() == manifestFileName!.toLowerCase())
                  .firstOrNull;
              if (matched != null) {
                apkFileName = matched.name;
                apkDownloadUrl = matched.directDownloadUrl;
              }
            }
            if (apkDownloadUrl == null && explicitFileId != null && explicitFileId.isNotEmpty) {
              apkFileName = manifestFileName ?? 'nguoi-dan-duong-universal.apk';
              apkDownloadUrl =
                  'https://drive.usercontent.google.com/download?id=$explicitFileId&export=download&confirm=t';
            } else if (apkDownloadUrl == null && explicitUrl != null && explicitUrl.isNotEmpty) {
              apkFileName = manifestFileName ?? 'nguoi-dan-duong-universal.apk';
              apkDownloadUrl = explicitUrl;
            }
          }
        }
      } catch (_) {}
    }

    // 2. Fallback: quét trực tiếp tệp .apk trong thư mục Google Drive
    if (apkDownloadUrl == null) {
      DriveFolderFileEntry? bestApk;
      int bestScore = -1;
      for (final f in files) {
        final low = f.name.trim().toLowerCase();
        if (!low.endsWith('.apk')) continue;
        int score = 10;
        if (low.contains('nguoi-dan-duong')) score += 50;
        if (low.contains('smartautoclicker')) score += 40;
        if (low.contains('universal')) score += 20;
        if (score > bestScore) {
          bestScore = score;
          bestApk = f;
        }
      }
      if (bestApk != null) {
        apkFileName = bestApk.name;
        apkDownloadUrl = bestApk.directDownloadUrl;
      }
    }

    if (apkDownloadUrl == null || apkFileName == null) {
      throw Exception('Không tìm thấy tệp APK Người dẫn đường trong thư mục Google Drive phát hành.');
    }

    final cacheDir = targetDirectoryOverride ?? resolveApkCacheDirectory();
    if (!cacheDir.existsSync()) cacheDir.createSync(recursive: true);
    final destFile = File(p.join(cacheDir.path, apkFileName));

    // Tái sử dụng bản APK đã tải sẵn trong cache nếu còn hợp lệ & khớp SHA-256
    if (!forceRedownload && destFile.existsSync() && destFile.lengthSync() > 1024) {
      try {
        final raf = destFile.openSync(mode: FileMode.read);
        final header = raf.readSync(16);
        raf.closeSync();
        if (verifyDownloadedPackageMagicBytes(destFile.path, header)) {
          final wantHash = expectedSha256?.trim().toLowerCase() ?? '';
          if (wantHash.isEmpty) {
            return destFile;
          }
          final cachedHash = (await sha256.bind(destFile.openRead()).first).toString().toLowerCase();
          if (cachedHash == wantHash) {
            return destFile;
          }
        }
      } catch (_) {}
    }

    return _downloadFileWithDriveBypass(
      downloadUrl: apkDownloadUrl,
      destFile: destFile,
      fileName: apkFileName,
      expectedSha256: expectedSha256,
      onProgress: onProgress,
      trackGlobalDownloadState: false,
    );
  }

  /// Tải tệp cài đặt bản mới về ổ đĩa (tự động xử lý redirect + xác nhận quét virus Google Drive + kiểm tra chữ ký & SHA-256).
  Future<File> downloadUpdatePackage(
    AppUpdateCheckResult checkResult, {
    void Function(AppUpdateDownloadProgress progress)? onProgress,
    Directory? targetDirectoryOverride,
  }) async {
    final downloadUrl = checkResult.downloadUrl ??
        (checkResult.assetFileId != null
            ? 'https://drive.usercontent.google.com/download?id=${checkResult.assetFileId}&export=download&confirm=t'
            : null);
    if (downloadUrl == null || downloadUrl.isEmpty) {
      throw Exception('Không tìm thấy liên kết tải gói cập nhật cho hệ điều hành này.');
    }

    final safeVer = (checkResult.latestVersion ?? 'latest').replaceAll(RegExp(r'[^a-zA-Z0-9._-]+'), '_');
    final fileName = (checkResult.assetFileName?.trim().isNotEmpty == true)
        ? checkResult.assetFileName!.trim()
        : 'dien_vien_mxh_update_$safeVer';
    final baseUpdatesDir = targetDirectoryOverride ?? resolveUpdatesDirectory();
    final verDir = Directory(p.join(baseUpdatesDir.path, safeVer));
    if (!verDir.existsSync()) verDir.createSync(recursive: true);
    final destFile = File(p.join(verDir.path, fileName));

    return _downloadFileWithDriveBypass(
      downloadUrl: downloadUrl,
      destFile: destFile,
      fileName: fileName,
      expectedSha256: checkResult.expectedSha256,
      onProgress: onProgress,
      trackGlobalDownloadState: true,
    );
  }

  Future<File> _downloadFileWithDriveBypass({
    required String downloadUrl,
    required File destFile,
    required String fileName,
    String? expectedSha256,
    void Function(AppUpdateDownloadProgress progress)? onProgress,
    required bool trackGlobalDownloadState,
  }) async {
    final partFile = File('${destFile.path}.part');

    if (trackGlobalDownloadState) {
      _isDownloading = true;
    }
    void emitProgress(int received, int? total, String status) {
      final prog = AppUpdateDownloadProgress(
        receivedBytes: received,
        totalBytes: total,
        status: status,
      );
      if (trackGlobalDownloadState) {
        _downloadProgress = prog;
        notifyListeners();
      }
      onProgress?.call(prog);
    }

    emitProgress(0, null, 'Đang kết nối Google Drive để tải $fileName...');

    final client = HttpClient()..connectionTimeout = const Duration(seconds: 25);
    final cookies = <Cookie>[];
    try {
      Future<HttpClientResponse> sendFollowingRedirects(Uri startUri, {int maxRedirects = 8}) async {
        Uri currentUri = startUri;
        for (int hop = 0; hop <= maxRedirects; hop++) {
          final req = await client.getUrl(currentUri).timeout(const Duration(seconds: 25));
          req.followRedirects = false;
          req.headers.set(
            HttpHeaders.userAgentHeader,
            'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36',
          );
          if (cookies.isNotEmpty) {
            req.cookies.addAll(cookies);
          }
          final res = await req.close().timeout(const Duration(seconds: 35));
          if (res.cookies.isNotEmpty) {
            for (final c in res.cookies) {
              cookies.removeWhere((old) => old.name == c.name);
              cookies.add(c);
            }
          }
          if (res.isRedirect && res.headers.value(HttpHeaders.locationHeader) != null) {
            final loc = res.headers.value(HttpHeaders.locationHeader)!;
            await res.drain<void>();
            currentUri = currentUri.resolve(loc);
            continue;
          }
          return res;
        }
        throw Exception('Quá số lần chuyển hướng khi tải tệp từ Google Drive.');
      }

      Uri targetUri = Uri.parse(downloadUrl);
      HttpClientResponse response = await sendFollowingRedirects(targetUri);

      final contentType = response.headers.contentType?.mimeType.toLowerCase() ?? '';
      if (contentType.contains('text/html')) {
        final htmlBody = await utf8.decodeStream(response);
        final confirmUri = extractGoogleDriveVirusConfirmUri(htmlBody, targetUri);
        if (confirmUri == null) {
          throw Exception(
            'Google Drive trả về trang HTML thay vì tệp cài đặt. Hãy kiểm tra quyền chia sẻ công khai của tệp "$fileName".',
          );
        }
        emitProgress(0, null, 'Đang xác nhận tải tệp lớn từ Google Drive...');
        response = await sendFollowingRedirects(confirmUri);
      }

      if (response.statusCode < 200 || response.statusCode >= 300) {
        await response.drain<void>();
        throw Exception('Tải tệp thất bại (HTTP ${response.statusCode}).');
      }

      final totalBytes = response.contentLength > 0 ? response.contentLength : null;
      if (partFile.existsSync()) partFile.deleteSync();
      final sink = partFile.openWrite();
      int received = 0;
      DateTime lastEmit = DateTime.fromMillisecondsSinceEpoch(0);
      final headerSample = <int>[];

      try {
        await for (final chunk in response) {
          if (headerSample.length < 128) {
            headerSample.addAll(chunk.take(128 - headerSample.length));
          }
          sink.add(chunk);
          received += chunk.length;
          final now = DateTime.now();
          if (now.difference(lastEmit) >= const Duration(milliseconds: 180)) {
            lastEmit = now;
            emitProgress(received, totalBytes, 'Đang tải $fileName...');
          }
        }
        await sink.flush();
      } finally {
        await sink.close();
      }

      if (received < 1024 || !verifyDownloadedPackageMagicBytes(destFile.path, headerSample)) {
        try {
          if (partFile.existsSync()) partFile.deleteSync();
        } catch (_) {}
        throw Exception(
          'Tệp tải về không đúng định dạng hợp lệ ($fileName). Có thể Google Drive giới hạn lượt tải hoặc tệp chưa bật chia sẻ công khai.',
        );
      }

      // Kiểm tra mã băm SHA-256 nếu manifest có cung cấp
      final expectedHash = expectedSha256?.trim().toLowerCase() ?? '';
      if (expectedHash.isNotEmpty) {
        emitProgress(received, totalBytes ?? received, 'Đang kiểm tra toàn vẹn SHA-256...');
        final actualHash = (await sha256.bind(partFile.openRead()).first).toString().toLowerCase();
        if (actualHash != expectedHash) {
          try {
            if (partFile.existsSync()) partFile.deleteSync();
          } catch (_) {}
          throw Exception('Kiểm tra mã toàn vẹn SHA-256 không khớp. Đã hủy cài đặt để đảm bảo an toàn.');
        }
      }

      if (destFile.existsSync()) destFile.deleteSync();
      await partFile.rename(destFile.path);
      emitProgress(received, totalBytes ?? received, 'Tải xong $fileName! Đang chuẩn bị cài đặt...');
      return destFile;
    } finally {
      client.close(force: true);
      if (trackGlobalDownloadState) {
        _isDownloading = false;
        notifyListeners();
      }
    }
  }

  /// Khởi chạy quy trình cài đặt gói cập nhật đã tải xuống và tự khởi động lại ứng dụng.
  Future<AppUpdateInstallResult> installDownloadedUpdate(
    File downloadedFile, {
    String? packageKind,
  }) async {
    if (!downloadedFile.existsSync()) {
      return const AppUpdateInstallResult(
        started: false,
        shouldExitApp: false,
        message: 'Không tìm thấy tệp gói cập nhật vừa tải.',
      );
    }

    final lower = downloadedFile.path.toLowerCase();
    final kind = packageKind ?? classifyAssetForPlatform(p.basename(downloadedFile.path), _resolvePlatformKey())?.kind;

    // 1. WINDOWS
    if (Platform.isWindows) {
      if (kind == 'windows_setup' || lower.endsWith('.exe')) {
        final exePath = Platform.resolvedExecutable;
        final scriptFile = File(p.join(downloadedFile.parent.path, 'apply_setup_update.ps1'));
        final psScript = '''
\$ErrorActionPreference = 'SilentlyContinue'
\$targetPid = $pid
for (\$i = 0; \$i -lt 40; \$i++) {
  if (-not (Get-Process -Id \$targetPid -ErrorAction SilentlyContinue)) { break }
  Start-Sleep -Milliseconds 400
}
\$proc = Start-Process -FilePath "${downloadedFile.path}" -ArgumentList '/SILENT','/SUPPRESSMSGBOXES','/NORESTART','/SP-','/CLOSEAPPLICATIONS' -Wait -PassThru
Start-Sleep -Milliseconds 1200
if (\$proc.ExitCode -eq 0 -and -not (Get-Process -Name 'agent_mxh_auto' -ErrorAction SilentlyContinue)) {
  if (Test-Path "$exePath") {
    Start-Process -FilePath "$exePath"
  }
}
''';
        await scriptFile.writeAsString(psScript, flush: true);
        await Process.start(
          'powershell',
          ['-NoProfile', '-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Hidden', '-File', scriptFile.path],
          mode: ProcessStartMode.detached,
        );
        return const AppUpdateInstallResult(
          started: true,
          shouldExitApp: true,
          message: 'Đang chạy trình cài đặt phiên bản mới, ứng dụng sẽ tự khởi động lại sau ít giây...',
        );
      }

      if (kind == 'windows_portable' || lower.endsWith('.zip')) {
        final stagingDir = Directory(p.join(downloadedFile.parent.path, 'staging_win'));
        if (stagingDir.existsSync()) stagingDir.deleteSync(recursive: true);
        stagingDir.createSync(recursive: true);

        await extractFileToDisk(downloadedFile.path, stagingDir.path);
        final sourceRoot = _resolveExtractedBundleRoot(stagingDir, 'agent_mxh_auto.exe');
        final currentAppDir = p.dirname(Platform.resolvedExecutable);
        final exePath = Platform.resolvedExecutable;
        final scriptFile = File(p.join(downloadedFile.parent.path, 'apply_update.ps1'));
        final psScript = '''
\$ErrorActionPreference = 'SilentlyContinue'
\$targetPid = $pid
for (\$i = 0; \$i -lt 60; \$i++) {
  if (-not (Get-Process -Id \$targetPid -ErrorAction SilentlyContinue)) { break }
  Start-Sleep -Milliseconds 500
}
Start-Sleep -Milliseconds 600
Copy-Item -Path "${sourceRoot.path}\\*" -Destination "$currentAppDir" -Recurse -Force
Start-Process -FilePath "$exePath"
Remove-Item -Path "${stagingDir.path}" -Recurse -Force
''';
        await scriptFile.writeAsString(psScript, flush: true);
        await Process.start(
          'powershell',
          ['-NoProfile', '-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Hidden', '-File', scriptFile.path],
          mode: ProcessStartMode.detached,
        );
        return const AppUpdateInstallResult(
          started: true,
          shouldExitApp: true,
          message: 'Đã giải nén bản cập nhật Portable, ứng dụng đang tự cập nhật và mở lại...',
        );
      }
    }

    // 2. LINUX (Ubuntu / Debian)
    if (Platform.isLinux) {
      final currentUser = Platform.environment['USER'] ?? '';
      final currentHome = Platform.environment['HOME'] ?? '';
      final display = Platform.environment['DISPLAY'] ?? ':0';
      if (kind == 'linux_deb' || lower.endsWith('.deb')) {
        final scriptFile = File(p.join(downloadedFile.parent.path, 'apply_deb_update.sh'));
        final shScript = '''#!/bin/bash
set -e
TARGET_PID=$pid
for i in \$(seq 1 40); do
  if ! kill -0 "\$TARGET_PID" 2>/dev/null; then break; fi
  sleep 0.3
done
dpkg -i "${downloadedFile.path}" || apt-get install -f -y
# Bao ve truong hop nang cap tu goi .deb cu co postrm xoa /opt/mxh-tu-dong khi upgrade
if [ ! -x /opt/mxh-tu-dong/agent_mxh_auto ]; then
  dpkg -i "${downloadedFile.path}" || apt-get install -f -y
fi
if [ -n "$currentHome" ] && [ -d "$currentHome/.local/share/mxh-tu-dong" ] && [ -d /opt/mxh-tu-dong ]; then
  cp -af /opt/mxh-tu-dong/. "$currentHome/.local/share/mxh-tu-dong/" 2>/dev/null || true
fi
if [ -n "$currentUser" ] && [ -x /usr/bin/mxh-tu-dong ]; then
  su - "$currentUser" -c "DISPLAY=$display nohup /usr/bin/mxh-tu-dong >/dev/null 2>&1 &" || true
fi
''';
        await scriptFile.writeAsString(shScript, flush: true);
        await Process.run('chmod', ['+x', scriptFile.path]);

        final hasPkexec = (await Process.run('which', ['pkexec'])).exitCode == 0;
        if (hasPkexec) {
          await Process.start(
            'pkexec',
            ['bash', scriptFile.path],
            mode: ProcessStartMode.detached,
          );
          return const AppUpdateInstallResult(
            started: true,
            shouldExitApp: true,
            message: 'Hệ thống sẽ hỏi mật khẩu Ubuntu để cài gói .deb mới và tự mở lại Diễn viên MXH.',
          );
        }
        await Process.start(
          'xdg-open',
          [downloadedFile.parent.path],
          mode: ProcessStartMode.detached,
        );
        return AppUpdateInstallResult(
          started: true,
          shouldExitApp: false,
          message: 'Đã tải xong gói cập nhật tại ${downloadedFile.path}. Hãy chạy: sudo dpkg -i "${downloadedFile.path}"',
        );
      }

      if (kind == 'linux_tar' || kind == 'linux_zip' || lower.endsWith('.tar.gz') || lower.endsWith('.tgz') || lower.endsWith('.zip')) {
        final stagingDir = Directory(p.join(downloadedFile.parent.path, 'staging_linux'));
        if (stagingDir.existsSync()) stagingDir.deleteSync(recursive: true);
        stagingDir.createSync(recursive: true);

        if (lower.endsWith('.zip')) {
          await extractFileToDisk(downloadedFile.path, stagingDir.path);
        } else {
          final tarRes = await Process.run('tar', ['-xzf', downloadedFile.path, '-C', stagingDir.path]);
          if (tarRes.exitCode != 0) {
            throw Exception('Giải nén gói cập nhật Linux thất bại: ${tarRes.stderr}');
          }
        }

        final sourceRoot = _resolveExtractedBundleRoot(stagingDir, 'agent_mxh_auto');
        final currentAppDir = p.dirname(Platform.resolvedExecutable);
        final exePath = Platform.resolvedExecutable;
        final needsRoot = !_isDirectoryWritable(currentAppDir);

        final launchCmd = (needsRoot && currentUser.isNotEmpty)
            ? 'su - "$currentUser" -c "DISPLAY=$display nohup \\"$exePath\\" >/dev/null 2>&1 &" || true'
            : 'nohup "$exePath" >/dev/null 2>&1 &';
        final scriptFile = File(p.join(downloadedFile.parent.path, 'apply_linux_portable.sh'));
        final shScript = '''#!/bin/bash
set -e
TARGET_PID=$pid
for i in \$(seq 1 40); do
  if ! kill -0 "\$TARGET_PID" 2>/dev/null; then break; fi
  sleep 0.3
done
cp -af "${sourceRoot.path}/." "$currentAppDir/"
chmod +x "$exePath" 2>/dev/null || true
rm -rf "${stagingDir.path}"
$launchCmd
''';
        await scriptFile.writeAsString(shScript, flush: true);
        await Process.run('chmod', ['+x', scriptFile.path]);

        if (needsRoot && (await Process.run('which', ['pkexec'])).exitCode == 0) {
          await Process.start('pkexec', ['bash', scriptFile.path], mode: ProcessStartMode.detached);
        } else {
          await Process.start('bash', [scriptFile.path], mode: ProcessStartMode.detached);
        }
        return const AppUpdateInstallResult(
          started: true,
          shouldExitApp: true,
          message: 'Đang áp dụng bản cập nhật Linux mới và tự khởi động lại ứng dụng...',
        );
      }
    }

    // 3. MACOS hoặc fallback mở thư mục chứa tệp vừa tải
    if (Platform.isMacOS) {
      await Process.start('open', [downloadedFile.path], mode: ProcessStartMode.detached);
      return AppUpdateInstallResult(
        started: true,
        shouldExitApp: false,
        message: 'Đã tải xong và mở tệp cài đặt macOS: ${p.basename(downloadedFile.path)}',
      );
    }

    return AppUpdateInstallResult(
      started: false,
      shouldExitApp: false,
      message: 'Đã tải bản cập nhật tại ${downloadedFile.path}, vui lòng mở tệp để cài đặt thủ công.',
    );
  }

  /// Mở đường dẫn thư mục Google Drive trong trình duyệt mặc định của hệ thống.
  Future<void> openDriveFolderInBrowser([String? folderUrl]) async {
    final url = (folderUrl != null && folderUrl.trim().isNotEmpty)
        ? folderUrl.trim()
        : ((await loadUpdateSettings())[configKeyFolderUrl]?.toString() ?? defaultDriveFolderUrl);
    if (Platform.isWindows) {
      await Process.start('cmd', ['/c', 'start', '', url], mode: ProcessStartMode.detached);
    } else if (Platform.isMacOS) {
      await Process.start('open', [url], mode: ProcessStartMode.detached);
    } else {
      await Process.start('xdg-open', [url], mode: ProcessStartMode.detached);
    }
  }

  Directory _resolveExtractedBundleRoot(Directory stagingDir, String expectedExeName) {
    if (File(p.join(stagingDir.path, expectedExeName)).existsSync()) {
      return stagingDir;
    }
    for (final entity in stagingDir.listSync()) {
      if (entity is Directory && File(p.join(entity.path, expectedExeName)).existsSync()) {
        return entity;
      }
    }
    return stagingDir;
  }

  bool _isDirectoryWritable(String dirPath) {
    try {
      final probe = File(p.join(dirPath, '.mxh_write_probe_${DateTime.now().millisecondsSinceEpoch}'));
      probe.writeAsStringSync('ok');
      probe.deleteSync();
      return true;
    } catch (_) {
      return false;
    }
  }
}
