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
      String.fromEnvironment('APP_VERSION', defaultValue: '1.3.10');
  static const int currentBuildNumber =
      int.fromEnvironment('APP_BUILD_NUMBER', defaultValue: 13);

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

  static String _shQuote(String s) => "'${s.replaceAll("'", "'\\''")}'";

  static String _vbsStringLiteral(String s) {
    final clean = s.replaceAll(RegExp(r'[\r\n]+'), ' ').replaceAll('"', '""');
    return '"$clean"';
  }

  static String _cmdSetEscape(String s) {
    return s.replaceAll(RegExp(r'[\r\n]+'), ' ').replaceAll('%', '%%');
  }

  /// Mã AppId của Inno Setup (`scripts/installer_windows.iss`) dùng để xác minh `DisplayVersion` trong Registry.
  static const String windowsInnoUninstallKey = '{C8E24D9F-5D5B-4F8A-9A2E-4F3D6F2C1A9E}_is1';

  /// Ghi tệp VBScript với UTF-16 LE có BOM (0xFF 0xFE) và CRLF để `wscript.exe` đọc chuẩn đường dẫn tiếng Việt Unicode ("Diễn viên MXH").
  @visibleForTesting
  static Future<void> writeUtf16LeBomFile(File file, String content) async {
    final normalized = content.replaceAll('\r\n', '\n').replaceAll('\n', '\r\n');
    final units = normalized.codeUnits;
    final bytes = Uint8List(2 + units.length * 2);
    bytes[0] = 0xFF;
    bytes[1] = 0xFE;
    for (int i = 0; i < units.length; i++) {
      final cu = units[i];
      bytes[2 + i * 2] = cu & 0xFF;
      bytes[2 + i * 2 + 1] = (cu >> 8) & 0xFF;
    }
    await file.writeAsBytes(bytes, flush: true);
  }

  /// Ghi tệp văn bản với UTF-8 BOM (0xEF 0xBB 0xBF) và CRLF.
  @visibleForTesting
  static Future<void> writeUtf8BomFile(File file, String content) async {
    final normalized = content.replaceAll('\r\n', '\n').replaceAll('\n', '\r\n');
    final bytes = <int>[0xEF, 0xBB, 0xBF, ...utf8.encode(normalized)];
    await file.writeAsBytes(bytes, flush: true);
  }

  /// Ghi tệp Windows CMD (.cmd) với UTF-8 không BOM + CRLF (dùng chung `chcp 65001`).
  @visibleForTesting
  static Future<void> writeUtf8CrlfFile(File file, String content) async {
    final normalized = content.replaceAll('\r\n', '\n').replaceAll('\n', '\r\n');
    await file.writeAsBytes(utf8.encode(normalized), flush: true);
  }

  static String _winBasename(String pathStr, String fallback) {
    final b = p.windows.basename(pathStr).trim();
    return b.isNotEmpty ? b : fallback;
  }

  static String _winTrimTrailingSlash(String pathStr) {
    return pathStr.trim().replaceAll(RegExp(r'[\\/]+$'), '');
  }

  static String _deriveInnoTmpProcessName(String installerFileName) {
    final lower = installerFileName.toLowerCase();
    if (lower.endsWith('.exe')) {
      return '${installerFileName.substring(0, installerFileName.length - 4)}.tmp';
    }
    return '';
  }

  /// Tầng 1 Windows Setup (Ưu tiên tuyệt đối — KHÔNG dùng PowerShell ẩn):
  /// VBScript (.vbs, UTF-16 LE BOM) chạy bằng `C:\Windows\System32\wscript.exe //B //Nologo`:
  /// - `wscript.exe` là binary GUI chuẩn của Windows: không bật cửa sổ terminal, không bị Windows Defender/ASR chặn như `powershell -ExecutionPolicy Bypass -WindowStyle Hidden`.
  /// - Tạo tệp cờ `readyMarkerPath` ngay khi khởi động để ứng dụng xác nhận kịch bản thật sự đang chạy trước khi `exit(0)`.
  /// - Đợi tiến trình chính thoát, dọn sạch tiến trình con đang khóa tệp trong thư mục cài đặt, chạy Inno Setup (`/SILENT ... /DIR="..."`) qua UAC `ShellExecute "runas"`, theo dõi cả tiến trình `.exe` và tiến trình con giải nén `.tmp` của Inno Setup.
  /// - Xác minh thực tế bản mới qua Registry `DisplayVersion` (`{C8E24D9F-5D5B-4F8A-9A2E-4F3D6F2C1A9E}_is1`) và chữ ký `data\app.so` / `agent_mxh_auto.exe`.
  /// - Nếu không xác minh được bản mới: giữ nguyên bộ cài và mở giao diện cài đặt tương tác; nếu thành công: tự mở lại `agent_mxh_auto.exe` trong phiên user thường.
  @visibleForTesting
  static String buildWindowsSetupVbsScript({
    required int targetPid,
    required String installerPath,
    required String exePath,
    required String installDir,
    required String logFilePath,
    required String readyMarkerPath,
    String expectedVersion = '',
    String currentVersionStr = '',
  }) {
    final cleanInstallDir = _winTrimTrailingSlash(installDir);
    final exeName = _winBasename(exePath, 'agent_mxh_auto.exe');
    final installerName = _winBasename(installerPath, 'MXH-Tu-Dong-Setup.exe');
    final installerTmpName = _deriveInnoTmpProcessName(installerName);

    return [
      'Option Explicit',
      '',
      'Const HKCU = &H80000001',
      'Const HKLM = &H80000002',
      'Const INNO_APP_KEY = "$windowsInnoUninstallKey"',
      '',
      'Dim fso, sh, shellApp, wmi, regObj',
      'Set fso = CreateObject("Scripting.FileSystemObject")',
      'Set sh = CreateObject("WScript.Shell")',
      'Set shellApp = CreateObject("Shell.Application")',
      'On Error Resume Next',
      'Set wmi = GetObject("winmgmts:\\\\.\\root\\cimv2")',
      'Set regObj = GetObject("winmgmts:\\\\.\\root\\default:StdRegProv")',
      'Err.Clear',
      '',
      'Dim targetPid, installer, installerName, installerTmpName, installDir, exePath, exeName, expectedVer, currentVer, logFile, readyMarker',
      'targetPid = $targetPid',
      'installer = ${_vbsStringLiteral(installerPath)}',
      'installerName = ${_vbsStringLiteral(installerName)}',
      'installerTmpName = ${_vbsStringLiteral(installerTmpName)}',
      'installDir = ${_vbsStringLiteral(cleanInstallDir)}',
      'exePath = ${_vbsStringLiteral(exePath)}',
      'exeName = ${_vbsStringLiteral(exeName)}',
      'expectedVer = ${_vbsStringLiteral(expectedVersion.trim())}',
      'currentVer = ${_vbsStringLiteral(currentVersionStr.trim())}',
      'logFile = ${_vbsStringLiteral(logFilePath)}',
      'readyMarker = ${_vbsStringLiteral(readyMarkerPath)}',
      '',
      'Function SafeStr(v)',
      '    If IsNull(v) Or IsEmpty(v) Then',
      '        SafeStr = ""',
      '    Else',
      '        SafeStr = CStr(v)',
      '    End If',
      'End Function',
      '',
      'Function SanitizeAscii(text)',
      '    Dim i, ch, code, outStr',
      '    outStr = ""',
      '    For i = 1 To Len(text)',
      '        ch = Mid(text, i, 1)',
      '        code = AscW(ch)',
      '        If code >= 32 And code <= 126 Then',
      '            outStr = outStr & ch',
      '        ElseIf code = 9 Then',
      '            outStr = outStr & " "',
      '        Else',
      '            outStr = outStr & "?"',
      '        End If',
      '    Next',
      '    SanitizeAscii = outStr',
      'End Function',
      '',
      'Sub EnsureDir(dirPath)',
      '    On Error Resume Next',
      '    If dirPath = "" Then Exit Sub',
      '    If fso.FolderExists(dirPath) Then Exit Sub',
      '    Dim parentDir',
      '    parentDir = fso.GetParentFolderName(dirPath)',
      '    If parentDir <> "" And parentDir <> dirPath And Not fso.FolderExists(parentDir) Then',
      '        EnsureDir parentDir',
      '    End If',
      '    fso.CreateFolder dirPath',
      '    Err.Clear',
      'End Sub',
      '',
      'Sub WriteReadyMarker()',
      '    On Error Resume Next',
      '    If readyMarker = "" Then Exit Sub',
      '    EnsureDir fso.GetParentFolderName(readyMarker)',
      '    Dim ts',
      '    Set ts = fso.CreateTextFile(readyMarker, True)',
      '    If Err.Number = 0 Then',
      '        ts.WriteLine "ready"',
      '        ts.Close',
      '    End If',
      '    Err.Clear',
      'End Sub',
      '',
      'Sub LogMsg(msg)',
      '    On Error Resume Next',
      '    If logFile = "" Then Exit Sub',
      '    EnsureDir fso.GetParentFolderName(logFile)',
      '    Dim ts',
      '    Set ts = fso.OpenTextFile(logFile, 8, True, 0)',
      '    If Err.Number = 0 Then',
      '        ts.WriteLine "[" & CStr(Now) & "] " & SanitizeAscii(CStr(msg))',
      '        ts.Close',
      '    End If',
      '    Err.Clear',
      'End Sub',
      '',
      'Function GetFileSig(p)',
      '    On Error Resume Next',
      '    GetFileSig = ""',
      '    If p = "" Then Exit Function',
      '    If Not fso.FileExists(p) Then Exit Function',
      '    Dim f',
      '    Set f = fso.GetFile(p)',
      '    If Err.Number = 0 Then',
      '        GetFileSig = CStr(f.DateLastModified) & "|" & CStr(f.Size)',
      '    End If',
      '    Err.Clear',
      'End Function',
      '',
      'Function IsPidRunning(pidNum)',
      '    On Error Resume Next',
      '    IsPidRunning = False',
      '    If pidNum <= 0 Or wmi Is Nothing Then Exit Function',
      '    Dim col, proc',
      '    Set col = wmi.ExecQuery("SELECT ProcessId FROM Win32_Process WHERE ProcessId=" & CStr(pidNum))',
      '    If Err.Number <> 0 Then',
      '        Err.Clear',
      '        Exit Function',
      '    End If',
      '    For Each proc In col',
      '        IsPidRunning = True',
      '        Exit For',
      '    Next',
      '    Err.Clear',
      'End Function',
      '',
      'Sub KillPid(pidNum)',
      '    On Error Resume Next',
      '    If pidNum <= 0 Or wmi Is Nothing Then Exit Sub',
      '    Dim col, proc',
      '    Set col = wmi.ExecQuery("SELECT * FROM Win32_Process WHERE ProcessId=" & CStr(pidNum))',
      '    If Err.Number <> 0 Then',
      '        Err.Clear',
      '        Exit Sub',
      '    End If',
      '    For Each proc In col',
      '        proc.Terminate',
      '    Next',
      '    Err.Clear',
      'End Sub',
      '',
      'Function IsNameRunning(procName)',
      '    On Error Resume Next',
      '    IsNameRunning = False',
      '    If procName = "" Or wmi Is Nothing Then Exit Function',
      '    Dim safeName, col, proc',
      '    safeName = Replace(procName, "\'", "\'\'")',
      '    Set col = wmi.ExecQuery("SELECT ProcessId FROM Win32_Process WHERE Name=\'" & safeName & "\'")',
      '    If Err.Number <> 0 Then',
      '        Err.Clear',
      '        Exit Function',
      '    End If',
      '    For Each proc In col',
      '        IsNameRunning = True',
      '        Exit For',
      '    Next',
      '    Err.Clear',
      'End Function',
      '',
      'Function IsInstallerRunning()',
      '    On Error Resume Next',
      '    IsInstallerRunning = False',
      '    If IsNameRunning(installerName) Then',
      '        IsInstallerRunning = True',
      '        Exit Function',
      '    End If',
      '    If installerTmpName <> "" And IsNameRunning(installerTmpName) Then',
      '        IsInstallerRunning = True',
      '        Exit Function',
      '    End If',
      '    Err.Clear',
      'End Function',
      '',
      'Sub KillByName(procName)',
      '    On Error Resume Next',
      '    If procName = "" Or wmi Is Nothing Then Exit Sub',
      '    Dim safeName, col, proc',
      '    safeName = Replace(procName, "\'", "\'\'")',
      '    Set col = wmi.ExecQuery("SELECT * FROM Win32_Process WHERE Name=\'" & safeName & "\'")',
      '    If Err.Number <> 0 Then',
      '        Err.Clear',
      '        Exit Sub',
      '    End If',
      '    For Each proc In col',
      '        proc.Terminate',
      '    Next',
      '    Err.Clear',
      'End Sub',
      '',
      'Sub KillProcessesInDir(dirPath)',
      '    On Error Resume Next',
      '    If dirPath = "" Or wmi Is Nothing Then Exit Sub',
      '    Dim normDir, col, proc, ep',
      '    normDir = LCase(dirPath)',
      '    If Right(normDir, 1) <> "\\" Then normDir = normDir & "\\"',
      '    Set col = wmi.ExecQuery("SELECT ProcessId, ExecutablePath FROM Win32_Process WHERE ExecutablePath IS NOT NULL")',
      '    If Err.Number <> 0 Then',
      '        Err.Clear',
      '        Exit Sub',
      '    End If',
      '    For Each proc In col',
      '        ep = LCase(SafeStr(proc.ExecutablePath))',
      '        If ep <> "" And Left(ep, Len(normDir)) = normDir Then',
      '            proc.Terminate',
      '        End If',
      '    Next',
      '    Err.Clear',
      'End Sub',
      '',
      'Function HasUninstallVersion(hive, ver)',
      '    On Error Resume Next',
      '    HasUninstallVersion = False',
      '    If ver = "" Or regObj Is Nothing Then Exit Function',
      '    Dim roots, rIdx, basePath, directKey, dispVer, subKeys, subKey, fullKey, dispName, instLoc',
      '    roots = Array( _',
      '        "SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\Uninstall", _',
      '        "SOFTWARE\\WOW6432Node\\Microsoft\\Windows\\CurrentVersion\\Uninstall" _',
      '    )',
      '    For rIdx = 0 To UBound(roots)',
      '        basePath = roots(rIdx)',
      '        directKey = basePath & "\\" & INNO_APP_KEY',
      '        dispVer = ""',
      '        regObj.GetStringValue hive, directKey, "DisplayVersion", dispVer',
      '        If Err.Number = 0 And LCase(Trim(SafeStr(dispVer))) = LCase(Trim(ver)) Then',
      '            HasUninstallVersion = True',
      '            Exit Function',
      '        End If',
      '        Err.Clear',
      '        subKeys = Null',
      '        regObj.EnumKey hive, basePath, subKeys',
      '        If Err.Number = 0 And IsArray(subKeys) Then',
      '            For Each subKey In subKeys',
      '                fullKey = basePath & "\\" & subKey',
      '                dispName = ""',
      '                instLoc = ""',
      '                dispVer = ""',
      '                regObj.GetStringValue hive, fullKey, "DisplayName", dispName',
      '                regObj.GetStringValue hive, fullKey, "InstallLocation", instLoc',
      '                If (InStr(1, SafeStr(dispName), "Diễn viên MXH", 1) > 0) Or (InStr(1, SafeStr(dispName), "MXH", 1) > 0 And InStr(1, SafeStr(instLoc), installDir, 1) > 0) Then',
      '                    regObj.GetStringValue hive, fullKey, "DisplayVersion", dispVer',
      '                    If LCase(Trim(SafeStr(dispVer))) = LCase(Trim(ver)) Then',
      '                        HasUninstallVersion = True',
      '                        Exit Function',
      '                    End If',
      '                End If',
      '            Next',
      '        End If',
      '        Err.Clear',
      '    Next',
      '    Err.Clear',
      'End Function',
      '',
      'Function ResolveInstalledExe()',
      '    On Error Resume Next',
      '    ResolveInstalledExe = ""',
      '    Dim localApp, progFiles, candidates, i',
      '    localApp = sh.ExpandEnvironmentStrings("%LOCALAPPDATA%")',
      '    progFiles = sh.ExpandEnvironmentStrings("%ProgramFiles%")',
      '    candidates = Array( _',
      '        exePath, _',
      '        installDir & "\\" & exeName, _',
      '        progFiles & "\\Diễn viên MXH\\" & exeName, _',
      '        localApp & "\\Programs\\Diễn viên MXH\\" & exeName _',
      '    )',
      '    For i = 0 To UBound(candidates)',
      '        If candidates(i) <> "" And fso.FileExists(candidates(i)) Then',
      '            ResolveInstalledExe = candidates(i)',
      '            Exit Function',
      '        End If',
      '    Next',
      '    Err.Clear',
      'End Function',
      '',
      'Function VerifyInstalled(beforeExeSig, beforeAppSoSig, beforeRegMatched, innoExit)',
      '    On Error Resume Next',
      '    VerifyInstalled = False',
      '    Dim checkExe, checkDir, afterAppSoSig, afterExeSig',
      '    checkExe = ResolveInstalledExe()',
      '    If checkExe = "" Then',
      '        LogMsg "Verify: executable not found after Inno Setup!"',
      '        Exit Function',
      '    End If',
      '    If expectedVer <> "" And Not beforeRegMatched Then',
      '        If HasUninstallVersion(HKLM, expectedVer) Or HasUninstallVersion(HKCU, expectedVer) Then',
      '            LogMsg "Verify: DisplayVersion " & expectedVer & " confirmed in Registry."',
      '            VerifyInstalled = True',
      '            Exit Function',
      '        End If',
      '    End If',
      '    checkDir = fso.GetParentFolderName(checkExe)',
      '    afterAppSoSig = GetFileSig(checkDir & "\\data\\app.so")',
      '    If afterAppSoSig = "" Then afterAppSoSig = GetFileSig(installDir & "\\data\\app.so")',
      '    afterExeSig = GetFileSig(checkExe)',
      '    LogMsg "Verify signatures: exe=[" & afterExeSig & "] appSo=[" & afterAppSoSig & "] innoExit=" & CStr(innoExit)',
      '    If innoExit = 0 Then',
      '        If afterAppSoSig <> "" And afterAppSoSig <> beforeAppSoSig Then',
      '            VerifyInstalled = True',
      '            Exit Function',
      '        End If',
      '        If afterExeSig <> "" And afterExeSig <> beforeExeSig Then',
      '            VerifyInstalled = True',
      '            Exit Function',
      '        End If',
      '    End If',
      '    Err.Clear',
      'End Function',
      '',
      'Sub CleanupSelf()',
      '    On Error Resume Next',
      '    If readyMarker <> "" And fso.FileExists(readyMarker) Then',
      '        fso.DeleteFile readyMarker, True',
      '    End If',
      '    If fso.FileExists(WScript.ScriptFullName) Then',
      '        fso.DeleteFile WScript.ScriptFullName, True',
      '    End If',
      '    Err.Clear',
      'End Sub',
      '',
      'WriteReadyMarker',
      'LogMsg "========================================"',
      'LogMsg "Start Windows Setup auto-update (VBS): PID=" & CStr(targetPid) & " current=" & currentVer & " expected=" & expectedVer',
      'LogMsg "installer=" & installer & " installDir=" & installDir & " exePath=" & exePath',
      '',
      'If Not fso.FileExists(installer) Then',
      '    LogMsg "ERROR: Installer file not found: " & installer',
      '    CleanupSelf',
      '    WScript.Quit 0',
      'End If',
      '',
      'Dim beforeExeSig, beforeAppSoSig, beforeRegMatched',
      'beforeExeSig = GetFileSig(exePath)',
      'beforeAppSoSig = GetFileSig(installDir & "\\data\\app.so")',
      'beforeRegMatched = False',
      'If expectedVer <> "" Then',
      '    If HasUninstallVersion(HKLM, expectedVer) Or HasUninstallVersion(HKCU, expectedVer) Then',
      '        beforeRegMatched = True',
      '    End If',
      'End If',
      'LogMsg "Before signatures: exe=[" & beforeExeSig & "] appSo=[" & beforeAppSoSig & "] regMatched=" & CStr(beforeRegMatched)',
      '',
      '\' 1. Wait for main app PID to exit (max 12s, force-terminate PID at 6s)',
      'Dim waitStep',
      'If wmi Is Nothing Then',
      '    WScript.Sleep 2500',
      'Else',
      '    For waitStep = 1 To 24',
      '        If Not IsPidRunning(targetPid) Then Exit For',
      '        If waitStep = 12 Then',
      '            LogMsg "Main PID " & CStr(targetPid) & " still alive after 6s -> terminating via WMI"',
      '            KillPid targetPid',
      '        End If',
      '        WScript.Sleep 500',
      '    Next',
      'End If',
      '',
      '\' 2. Terminate lingering app/helper processes locking files in installDir',
      'LogMsg "Terminating lingering app processes..."',
      'KillByName exeName',
      'KillProcessesInDir installDir',
      'WScript.Sleep 1200',
      '',
      '\' 3. Check write permission on installDir',
      'Dim canWrite, probeFile, probeTs',
      'canWrite = False',
      'Randomize',
      'probeFile = installDir & "\\.mxh_write_probe_" & CStr(Int(Rnd * 99999)) & ".tmp"',
      'On Error Resume Next',
      'Set probeTs = fso.CreateTextFile(probeFile, True)',
      'If Err.Number = 0 Then',
      '    probeTs.WriteLine "ok"',
      '    probeTs.Close',
      '    fso.DeleteFile probeFile, True',
      '    canWrite = True',
      'End If',
      'Err.Clear',
      'LogMsg "Write check: canWrite=" & CStr(canWrite)',
      '',
      '\' 4. Run Inno Setup installer silently and verify actual installed version/files',
      'Dim innoArgs, installedOk, innoExit, seenInstaller, sec',
      'innoArgs = "/SILENT /SUPPRESSMSGBOXES /NORESTART /SP- /CLOSEAPPLICATIONS /FORCECLOSEAPPLICATIONS /DIR=""" & installDir & """"',
      'installedOk = False',
      'innoExit = -1',
      '',
      'If canWrite Then',
      '    LogMsg "Attempting direct Inno Setup install: " & installer & " " & innoArgs',
      '    On Error Resume Next',
      '    innoExit = sh.Run("""" & installer & """ " & innoArgs, 1, True)',
      '    If Err.Number <> 0 Then',
      '        LogMsg "Direct sh.Run failed/requires UAC (" & CStr(Err.Number) & "): " & Err.Description',
      '        innoExit = -1',
      '        Err.Clear',
      '    Else',
      '        LogMsg "Direct Inno Setup exit code: " & CStr(innoExit)',
      '        WScript.Sleep 1000',
      '        installedOk = VerifyInstalled(beforeExeSig, beforeAppSoSig, beforeRegMatched, innoExit)',
      '    End If',
      'End If',
      '',
      'If Not installedOk Then',
      '    LogMsg "Attempting elevated Inno Setup silent install via ShellExecute runas..."',
      '    On Error Resume Next',
      '    shellApp.ShellExecute installer, innoArgs, "", "runas", 1',
      '    If Err.Number <> 0 Then',
      '        LogMsg "Elevated ShellExecute error (" & CStr(Err.Number) & "): " & Err.Description',
      '        Err.Clear',
      '    Else',
      '        seenInstaller = False',
      '        If wmi Is Nothing Then',
      '            For sec = 1 To 45',
      '                If VerifyInstalled(beforeExeSig, beforeAppSoSig, beforeRegMatched, 0) Then',
      '                    installedOk = True',
      '                    WScript.Sleep 2000',
      '                    Exit For',
      '                End If',
      '                WScript.Sleep 1000',
      '            Next',
      '        Else',
      '            For sec = 1 To 120',
      '                If IsInstallerRunning() Then',
      '                    seenInstaller = True',
      '                    LogMsg "Detected elevated Inno Setup running."',
      '                    Exit For',
      '                End If',
      '                If VerifyInstalled(beforeExeSig, beforeAppSoSig, beforeRegMatched, 0) Then',
      '                    installedOk = True',
      '                    Exit For',
      '                End If',
      '                WScript.Sleep 500',
      '            Next',
      '            If seenInstaller And Not installedOk Then',
      '                For sec = 1 To 240',
      '                    If Not IsInstallerRunning() Then Exit For',
      '                    WScript.Sleep 1000',
      '                Next',
      '                LogMsg "Elevated Inno Setup finished."',
      '                WScript.Sleep 1500',
      '            End If',
      '        End If',
      '        If Not installedOk Then',
      '            installedOk = VerifyInstalled(beforeExeSig, beforeAppSoSig, beforeRegMatched, 0)',
      '        End If',
      '    End If',
      'End If',
      '',
      'If Not installedOk Then',
      '    LogMsg "Silent install did not verify (exit=" & CStr(innoExit) & ", expected=" & expectedVer & ") -> launching interactive installer UI and preserving installer file"',
      '    On Error Resume Next',
      '    shellApp.ShellExecute installer, "", "", "open", 1',
      '    Err.Clear',
      '    CleanupSelf',
      '    WScript.Quit 0',
      'End If',
      '',
      '\' 5. Verified updated installation -> wait 3s for Inno [Run]; if not running, relaunch app in user session',
      'LogMsg "Verified updated installation -> checking if app relaunched..."',
      'WScript.Sleep 3000',
      'Dim launchExe, launchDir, relaunchErr',
      'If Not IsNameRunning(exeName) Then',
      '    launchExe = ResolveInstalledExe()',
      '    If launchExe <> "" Then',
      '        launchDir = fso.GetParentFolderName(launchExe)',
      '        LogMsg "Relaunching updated app via ShellExecute: " & launchExe',
      '        relaunchErr = 0',
      '        On Error Resume Next',
      '        shellApp.ShellExecute launchExe, "", launchDir, "open", 1',
      '        relaunchErr = Err.Number',
      '        If relaunchErr <> 0 Then',
      '            LogMsg "ShellExecute relaunch error: " & Err.Description',
      '            Err.Clear',
      '        End If',
      '        WScript.Sleep 2500',
      '        If relaunchErr <> 0 Or ((Not (wmi Is Nothing)) And (Not IsNameRunning(exeName))) Then',
      '            LogMsg "App not visible after ShellExecute -> retrying via WScript.Shell Run"',
      '            sh.Run """" & launchExe & """", 1, False',
      '            Err.Clear',
      '        End If',
      '    Else',
      '        LogMsg "WARNING: Could not find updated executable to relaunch!"',
      '    End If',
      'Else',
      '    LogMsg "Updated app is already running."',
      'End If',
      '',
      'WScript.Sleep 2000',
      'On Error Resume Next',
      'If fso.FileExists(installer) Then fso.DeleteFile installer, True',
      'Err.Clear',
      'CleanupSelf',
      'WScript.Quit 0',
    ].join('\r\n');
  }

  /// Tầng 2 Windows Setup (Dự phòng khi máy doanh nghiệp tắt WSH / `wscript.exe`):
  /// CMD (.cmd, UTF-8 không BOM + `chcp 65001`) chạy qua `conhost.exe --headless cmd.exe /d /c call ...` (KHÔNG dùng PowerShell!).
  @visibleForTesting
  static String buildWindowsSetupCmdScript({
    required int targetPid,
    required String installerPath,
    required String exePath,
    required String installDir,
    required String logFilePath,
    required String readyMarkerPath,
    String expectedVersion = '',
    String currentVersionStr = '',
  }) {
    final cleanInstallDir = _winTrimTrailingSlash(installDir);
    final exeName = _winBasename(exePath, 'agent_mxh_auto.exe');
    final installerName = _winBasename(installerPath, 'MXH-Tu-Dong-Setup.exe');
    final installerTmpName = _deriveInnoTmpProcessName(installerName);

    return [
      '@echo off',
      'chcp 65001 >nul 2>&1',
      'setlocal EnableExtensions DisableDelayedExpansion',
      '',
      'set "TARGET_PID=$targetPid"',
      'set "INSTALLER=${_cmdSetEscape(installerPath)}"',
      'set "INSTALLER_TMP=${_cmdSetEscape(installerTmpName)}"',
      'set "INSTALL_DIR=${_cmdSetEscape(cleanInstallDir)}"',
      'set "EXE_PATH=${_cmdSetEscape(exePath)}"',
      'set "EXE_NAME=${_cmdSetEscape(exeName)}"',
      'set "EXPECTED_VER=${_cmdSetEscape(expectedVersion.trim())}"',
      'set "CURRENT_VER=${_cmdSetEscape(currentVersionStr.trim())}"',
      'set "LOG_FILE=${_cmdSetEscape(logFilePath)}"',
      'set "READY_MARKER=${_cmdSetEscape(readyMarkerPath)}"',
      'set "INNO_KEY=$windowsInnoUninstallKey"',
      '',
      'for %%I in ("%LOG_FILE%") do if not exist "%%~dpI" mkdir "%%~dpI" >nul 2>&1',
      'for %%I in ("%READY_MARKER%") do if not exist "%%~dpI" mkdir "%%~dpI" >nul 2>&1',
      '(echo ready) > "%READY_MARKER%" 2>nul',
      '',
      'call :LOG "========================================"',
      'call :LOG "Start Windows Setup auto-update (CMD): PID=%TARGET_PID% current=%CURRENT_VER% expected=%EXPECTED_VER%"',
      'call :LOG "installer=%INSTALLER% installDir=%INSTALL_DIR% exePath=%EXE_PATH%"',
      '',
      'if not exist "%INSTALLER%" (',
      '  call :LOG "ERROR: Installer file not found: %INSTALLER%"',
      '  goto END_CLEANUP_SCRIPT',
      ')',
      '',
      'set "SYS32=%SystemRoot%\\System32"',
      'set "TASKLIST_BIN=%SYS32%\\tasklist.exe"',
      'set "TASKKILL_BIN=%SYS32%\\taskkill.exe"',
      'set "FIND_BIN=%SYS32%\\find.exe"',
      'set "PING_BIN=%SYS32%\\ping.exe"',
      'set "REG_BIN=%SYS32%\\reg.exe"',
      '',
      'set "BEFORE_EXE_SIG="',
      'if exist "%EXE_PATH%" for %%F in ("%EXE_PATH%") do set "BEFORE_EXE_SIG=%%~tF|%%~zF"',
      'set "BEFORE_APPSO_SIG="',
      'if exist "%INSTALL_DIR%\\data\\app.so" for %%F in ("%INSTALL_DIR%\\data\\app.so") do set "BEFORE_APPSO_SIG=%%~tF|%%~zF"',
      'set "BEFORE_REG_MATCHED=0"',
      'if not "%EXPECTED_VER%"=="" call :CHECK_REG_BEFORE',
      'call :LOG "Before signatures: exe=[%BEFORE_EXE_SIG%] appSo=[%BEFORE_APPSO_SIG%] regMatched=%BEFORE_REG_MATCHED%"',
      '',
      'rem 1. Wait for main PID to exit (max 12s, force-kill at 6s)',
      'set /a WAIT_COUNT=0',
      ':WAIT_MAIN',
      'if "%TARGET_PID%"=="0" goto CLEAN_CHILDREN',
      '"%TASKLIST_BIN%" /FI "PID eq %TARGET_PID%" /FO CSV /NH 2>nul | "%FIND_BIN%" /I """%TARGET_PID%""" >nul',
      'if not "%ERRORLEVEL%"=="0" goto CLEAN_CHILDREN',
      'set /a WAIT_COUNT+=1',
      'if %WAIT_COUNT% EQU 6 call :FORCE_KILL_MAIN',
      'if %WAIT_COUNT% GEQ 12 goto CLEAN_CHILDREN',
      '"%PING_BIN%" -n 2 127.0.0.1 >nul',
      'goto WAIT_MAIN',
      '',
      ':CLEAN_CHILDREN',
      'call :LOG "Terminating lingering app processes..."',
      '"%TASKKILL_BIN%" /F /IM "%EXE_NAME%" >nul 2>&1',
      '"%PING_BIN%" -n 3 127.0.0.1 >nul',
      '',
      'rem 2. Run Inno Setup via start /wait (ShellExecuteEx handles UAC natively)',
      'call :LOG "Running Inno Setup silent install..."',
      'start "" /wait "%INSTALLER%" /SILENT /SUPPRESSMSGBOXES /NORESTART /SP- /CLOSEAPPLICATIONS /FORCECLOSEAPPLICATIONS /DIR="%INSTALL_DIR%"',
      'set "INNO_EXIT=%ERRORLEVEL%"',
      'call :LOG "Inno Setup start /wait returned: %INNO_EXIT%"',
      '',
      'rem Wait for any lingering Inno Setup .tmp child process',
      'set /a TMP_WAIT=0',
      ':WAIT_INNO_TMP',
      'if "%INSTALLER_TMP%"=="" goto AFTER_INNO_WAIT',
      '"%TASKLIST_BIN%" /FI "IMAGENAME eq %INSTALLER_TMP%" /FO CSV /NH 2>nul | "%FIND_BIN%" /I """%INSTALLER_TMP%""" >nul',
      'if not "%ERRORLEVEL%"=="0" goto AFTER_INNO_WAIT',
      'set /a TMP_WAIT+=1',
      'if %TMP_WAIT% GEQ 180 goto AFTER_INNO_WAIT',
      '"%PING_BIN%" -n 2 127.0.0.1 >nul',
      'goto WAIT_INNO_TMP',
      '',
      ':AFTER_INNO_WAIT',
      '"%PING_BIN%" -n 3 127.0.0.1 >nul',
      'set "INSTALLED_OK=0"',
      'call :VERIFY_INSTALLED',
      'if "%INSTALLED_OK%"=="0" goto FALLBACK_INTERACTIVE',
      '',
      'rem 3. Verified updated installation -> check if app relaunched; otherwise launch it',
      'call :LOG "Verified updated installation -> checking if app relaunched..."',
      '"%PING_BIN%" -n 4 127.0.0.1 >nul',
      '"%TASKLIST_BIN%" /FI "IMAGENAME eq %EXE_NAME%" /FO CSV /NH 2>nul | "%FIND_BIN%" /I """%EXE_NAME%""" >nul',
      'if not "%ERRORLEVEL%"=="0" call :RELAUNCH_APP',
      '"%PING_BIN%" -n 2 127.0.0.1 >nul',
      'del /f /q "%INSTALLER%" >nul 2>&1',
      'goto END_CLEANUP_SCRIPT',
      '',
      ':FALLBACK_INTERACTIVE',
      'call :LOG "Silent install did not verify (exit=%INNO_EXIT%, expected=%EXPECTED_VER%) -> launching interactive installer UI"',
      'start "" "%INSTALLER%"',
      'if errorlevel 1 explorer.exe "%INSTALLER%"',
      '',
      ':END_CLEANUP_SCRIPT',
      'if exist "%READY_MARKER%" del /f /q "%READY_MARKER%" >nul 2>&1',
      'del /f /q "%~f0" >nul 2>&1',
      'exit /b 0',
      '',
      ':FORCE_KILL_MAIN',
      'call :LOG "Main PID %TARGET_PID% still alive after 6s -> taskkill /F /PID"',
      '"%TASKKILL_BIN%" /F /PID %TARGET_PID% >nul 2>&1',
      'goto :eof',
      '',
      ':CHECK_REG_BEFORE',
      '"%REG_BIN%" query "HKLM\\SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\Uninstall\\%INNO_KEY%" /v DisplayVersion 2>nul | "%FIND_BIN%" /I "%EXPECTED_VER%" >nul && set "BEFORE_REG_MATCHED=1"',
      '"%REG_BIN%" query "HKCU\\SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\Uninstall\\%INNO_KEY%" /v DisplayVersion 2>nul | "%FIND_BIN%" /I "%EXPECTED_VER%" >nul && set "BEFORE_REG_MATCHED=1"',
      'goto :eof',
      '',
      ':VERIFY_INSTALLED',
      'set "INSTALLED_OK=0"',
      'set "CHECK_EXE="',
      'if exist "%EXE_PATH%" set "CHECK_EXE=%EXE_PATH%"',
      'if not defined CHECK_EXE if exist "%INSTALL_DIR%\\%EXE_NAME%" set "CHECK_EXE=%INSTALL_DIR%\\%EXE_NAME%"',
      'if not defined CHECK_EXE if exist "%ProgramFiles%\\Diễn viên MXH\\%EXE_NAME%" set "CHECK_EXE=%ProgramFiles%\\Diễn viên MXH\\%EXE_NAME%"',
      'if not defined CHECK_EXE if exist "%LOCALAPPDATA%\\Programs\\Diễn viên MXH\\%EXE_NAME%" set "CHECK_EXE=%LOCALAPPDATA%\\Programs\\Diễn viên MXH\\%EXE_NAME%"',
      'if not defined CHECK_EXE (',
      '  call :LOG "Verify: executable not found after Inno Setup!"',
      '  goto :eof',
      ')',
      'if "%EXPECTED_VER%"=="" goto VERIFY_BY_SIG',
      'if "%BEFORE_REG_MATCHED%"=="1" goto VERIFY_BY_SIG',
      '"%REG_BIN%" query "HKLM\\SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\Uninstall\\%INNO_KEY%" /v DisplayVersion 2>nul | "%FIND_BIN%" /I "%EXPECTED_VER%" >nul && set "INSTALLED_OK=1"',
      '"%REG_BIN%" query "HKCU\\SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\Uninstall\\%INNO_KEY%" /v DisplayVersion 2>nul | "%FIND_BIN%" /I "%EXPECTED_VER%" >nul && set "INSTALLED_OK=1"',
      'if "%INSTALLED_OK%"=="1" (',
      '  call :LOG "Verify: DisplayVersion %EXPECTED_VER% confirmed in Registry."',
      '  goto :eof',
      ')',
      ':VERIFY_BY_SIG',
      'set "AFTER_APPSO_SIG="',
      'if exist "%INSTALL_DIR%\\data\\app.so" for %%F in ("%INSTALL_DIR%\\data\\app.so") do set "AFTER_APPSO_SIG=%%~tF|%%~zF"',
      'set "AFTER_EXE_SIG="',
      'if exist "%CHECK_EXE%" for %%F in ("%CHECK_EXE%") do set "AFTER_EXE_SIG=%%~tF|%%~zF"',
      'call :LOG "Verify signatures: exe=[%AFTER_EXE_SIG%] appSo=[%AFTER_APPSO_SIG%] innoExit=%INNO_EXIT%"',
      'if not "%INNO_EXIT%"=="0" goto :eof',
      'if not "%AFTER_APPSO_SIG%"=="" if not "%AFTER_APPSO_SIG%"=="%BEFORE_APPSO_SIG%" set "INSTALLED_OK=1"',
      'if not "%AFTER_EXE_SIG%"=="" if not "%AFTER_EXE_SIG%"=="%BEFORE_EXE_SIG%" set "INSTALLED_OK=1"',
      'goto :eof',
      '',
      ':RELAUNCH_APP',
      'set "LAUNCH_EXE="',
      'if exist "%EXE_PATH%" set "LAUNCH_EXE=%EXE_PATH%"',
      'if not defined LAUNCH_EXE if exist "%INSTALL_DIR%\\%EXE_NAME%" set "LAUNCH_EXE=%INSTALL_DIR%\\%EXE_NAME%"',
      'if not defined LAUNCH_EXE if exist "%ProgramFiles%\\Diễn viên MXH\\%EXE_NAME%" set "LAUNCH_EXE=%ProgramFiles%\\Diễn viên MXH\\%EXE_NAME%"',
      'if not defined LAUNCH_EXE if exist "%LOCALAPPDATA%\\Programs\\Diễn viên MXH\\%EXE_NAME%" set "LAUNCH_EXE=%LOCALAPPDATA%\\Programs\\Diễn viên MXH\\%EXE_NAME%"',
      'if not defined LAUNCH_EXE (',
      '  call :LOG "WARNING: Could not find updated executable to relaunch!"',
      '  goto :eof',
      ')',
      'for %%F in ("%LAUNCH_EXE%") do set "LAUNCH_DIR=%%~dpF"',
      'call :LOG "Relaunching updated app via start: %LAUNCH_EXE%"',
      'start "" /D "%LAUNCH_DIR%" "%LAUNCH_EXE%"',
      '"%PING_BIN%" -n 3 127.0.0.1 >nul',
      '"%TASKLIST_BIN%" /FI "IMAGENAME eq %EXE_NAME%" /FO CSV /NH 2>nul | "%FIND_BIN%" /I """%EXE_NAME%""" >nul',
      'if not "%ERRORLEVEL%"=="0" explorer.exe "%LAUNCH_EXE%"',
      'goto :eof',
      '',
      ':LOG',
      'setlocal EnableDelayedExpansion',
      'set "LOG_MSG=%~1"',
      '>> "!LOG_FILE!" echo [!DATE! !TIME!] !LOG_MSG!',
      'endlocal',
      'goto :eof',
    ].join('\r\n');
  }

  /// Tầng 1 Windows Portable ZIP (VBScript UTF-16 LE BOM chạy bằng `wscript.exe //B //Nologo`, KHÔNG dùng PowerShell ẩn).
  @visibleForTesting
  static String buildWindowsPortableVbsScript({
    required int targetPid,
    required String sourceRootPath,
    required String stagingDirPath,
    required String currentAppDir,
    required String exePath,
    required String logFilePath,
    required String readyMarkerPath,
  }) {
    final cleanSourceRoot = _winTrimTrailingSlash(sourceRootPath);
    final cleanStagingDir = _winTrimTrailingSlash(stagingDirPath);
    final cleanAppDir = _winTrimTrailingSlash(currentAppDir);
    final exeName = _winBasename(exePath, 'agent_mxh_auto.exe');

    return [
      'Option Explicit',
      '',
      'Dim fso, sh, shellApp, wmi',
      'Set fso = CreateObject("Scripting.FileSystemObject")',
      'Set sh = CreateObject("WScript.Shell")',
      'Set shellApp = CreateObject("Shell.Application")',
      'On Error Resume Next',
      'Set wmi = GetObject("winmgmts:\\\\.\\root\\cimv2")',
      'Err.Clear',
      '',
      'Dim targetPid, sourceRoot, stagingDir, currentAppDir, exePath, exeName, logFile, readyMarker, copyErrors',
      'targetPid = $targetPid',
      'sourceRoot = ${_vbsStringLiteral(cleanSourceRoot)}',
      'stagingDir = ${_vbsStringLiteral(cleanStagingDir)}',
      'currentAppDir = ${_vbsStringLiteral(cleanAppDir)}',
      'exePath = ${_vbsStringLiteral(exePath)}',
      'exeName = ${_vbsStringLiteral(exeName)}',
      'logFile = ${_vbsStringLiteral(logFilePath)}',
      'readyMarker = ${_vbsStringLiteral(readyMarkerPath)}',
      'copyErrors = 0',
      '',
      'Function SafeStr(v)',
      '    If IsNull(v) Or IsEmpty(v) Then',
      '        SafeStr = ""',
      '    Else',
      '        SafeStr = CStr(v)',
      '    End If',
      'End Function',
      '',
      'Function SanitizeAscii(text)',
      '    Dim i, ch, code, outStr',
      '    outStr = ""',
      '    For i = 1 To Len(text)',
      '        ch = Mid(text, i, 1)',
      '        code = AscW(ch)',
      '        If code >= 32 And code <= 126 Then',
      '            outStr = outStr & ch',
      '        ElseIf code = 9 Then',
      '            outStr = outStr & " "',
      '        Else',
      '            outStr = outStr & "?"',
      '        End If',
      '    Next',
      '    SanitizeAscii = outStr',
      'End Function',
      '',
      'Sub EnsureDir(dirPath)',
      '    On Error Resume Next',
      '    If dirPath = "" Then Exit Sub',
      '    If fso.FolderExists(dirPath) Then Exit Sub',
      '    Dim parentDir',
      '    parentDir = fso.GetParentFolderName(dirPath)',
      '    If parentDir <> "" And parentDir <> dirPath And Not fso.FolderExists(parentDir) Then',
      '        EnsureDir parentDir',
      '    End If',
      '    fso.CreateFolder dirPath',
      '    Err.Clear',
      'End Sub',
      '',
      'Sub WriteReadyMarker()',
      '    On Error Resume Next',
      '    If readyMarker = "" Then Exit Sub',
      '    EnsureDir fso.GetParentFolderName(readyMarker)',
      '    Dim ts',
      '    Set ts = fso.CreateTextFile(readyMarker, True)',
      '    If Err.Number = 0 Then',
      '        ts.WriteLine "ready"',
      '        ts.Close',
      '    End If',
      '    Err.Clear',
      'End Sub',
      '',
      'Sub LogMsg(msg)',
      '    On Error Resume Next',
      '    If logFile = "" Then Exit Sub',
      '    EnsureDir fso.GetParentFolderName(logFile)',
      '    Dim ts',
      '    Set ts = fso.OpenTextFile(logFile, 8, True, 0)',
      '    If Err.Number = 0 Then',
      '        ts.WriteLine "[" & CStr(Now) & "] " & SanitizeAscii(CStr(msg))',
      '        ts.Close',
      '    End If',
      '    Err.Clear',
      'End Sub',
      '',
      'Function IsPidRunning(pidNum)',
      '    On Error Resume Next',
      '    IsPidRunning = False',
      '    If pidNum <= 0 Or wmi Is Nothing Then Exit Function',
      '    Dim col, proc',
      '    Set col = wmi.ExecQuery("SELECT ProcessId FROM Win32_Process WHERE ProcessId=" & CStr(pidNum))',
      '    If Err.Number <> 0 Then',
      '        Err.Clear',
      '        Exit Function',
      '    End If',
      '    For Each proc In col',
      '        IsPidRunning = True',
      '        Exit For',
      '    Next',
      '    Err.Clear',
      'End Function',
      '',
      'Sub KillPid(pidNum)',
      '    On Error Resume Next',
      '    If pidNum <= 0 Or wmi Is Nothing Then Exit Sub',
      '    Dim col, proc',
      '    Set col = wmi.ExecQuery("SELECT * FROM Win32_Process WHERE ProcessId=" & CStr(pidNum))',
      '    If Err.Number <> 0 Then',
      '        Err.Clear',
      '        Exit Sub',
      '    End If',
      '    For Each proc In col',
      '        proc.Terminate',
      '    Next',
      '    Err.Clear',
      'End Sub',
      '',
      'Function IsNameRunning(procName)',
      '    On Error Resume Next',
      '    IsNameRunning = False',
      '    If procName = "" Or wmi Is Nothing Then Exit Function',
      '    Dim safeName, col, proc',
      '    safeName = Replace(procName, "\'", "\'\'")',
      '    Set col = wmi.ExecQuery("SELECT ProcessId FROM Win32_Process WHERE Name=\'" & safeName & "\'")',
      '    If Err.Number <> 0 Then',
      '        Err.Clear',
      '        Exit Function',
      '    End If',
      '    For Each proc In col',
      '        IsNameRunning = True',
      '        Exit For',
      '    Next',
      '    Err.Clear',
      'End Function',
      '',
      'Sub KillByName(procName)',
      '    On Error Resume Next',
      '    If procName = "" Or wmi Is Nothing Then Exit Sub',
      '    Dim safeName, col, proc',
      '    safeName = Replace(procName, "\'", "\'\'")',
      '    Set col = wmi.ExecQuery("SELECT * FROM Win32_Process WHERE Name=\'" & safeName & "\'")',
      '    If Err.Number <> 0 Then',
      '        Err.Clear',
      '        Exit Sub',
      '    End If',
      '    For Each proc In col',
      '        proc.Terminate',
      '    Next',
      '    Err.Clear',
      'End Sub',
      '',
      'Sub KillProcessesInDir(dirPath)',
      '    On Error Resume Next',
      '    If dirPath = "" Or wmi Is Nothing Then Exit Sub',
      '    Dim normDir, col, proc, ep',
      '    normDir = LCase(dirPath)',
      '    If Right(normDir, 1) <> "\\" Then normDir = normDir & "\\"',
      '    Set col = wmi.ExecQuery("SELECT ProcessId, ExecutablePath FROM Win32_Process WHERE ExecutablePath IS NOT NULL")',
      '    If Err.Number <> 0 Then',
      '        Err.Clear',
      '        Exit Sub',
      '    End If',
      '    For Each proc In col',
      '        ep = LCase(SafeStr(proc.ExecutablePath))',
      '        If ep <> "" And Left(ep, Len(normDir)) = normDir Then',
      '            proc.Terminate',
      '        End If',
      '    Next',
      '    Err.Clear',
      'End Sub',
      '',
      'Sub CopyTree(srcDir, dstDir)',
      '    On Error Resume Next',
      '    EnsureDir dstDir',
      '    Dim srcFolder, f, subF, dstFile, attempt, copied',
      '    Set srcFolder = fso.GetFolder(srcDir)',
      '    If Err.Number <> 0 Then',
      '        LogMsg "CopyTree GetFolder error: " & Err.Description',
      '        copyErrors = copyErrors + 1',
      '        Err.Clear',
      '        Exit Sub',
      '    End If',
      '    For Each f In srcFolder.Files',
      '        dstFile = dstDir & "\\" & f.Name',
      '        copied = False',
      '        For attempt = 1 To 6',
      '            Err.Clear',
      '            fso.CopyFile f.Path, dstFile, True',
      '            If Err.Number = 0 Then',
      '                copied = True',
      '                Exit For',
      '            End If',
      '            WScript.Sleep 400',
      '        Next',
      '        If Not copied Then',
      '            LogMsg "CopyFile failed: " & f.Name & " (" & Err.Description & ")"',
      '            copyErrors = copyErrors + 1',
      '            Err.Clear',
      '        End If',
      '    Next',
      '    For Each subF In srcFolder.SubFolders',
      '        CopyTree subF.Path, dstDir & "\\" & subF.Name',
      '    Next',
      'End Sub',
      '',
      'Sub CleanupSelf()',
      '    On Error Resume Next',
      '    If readyMarker <> "" And fso.FileExists(readyMarker) Then fso.DeleteFile readyMarker, True',
      '    If stagingDir <> "" And fso.FolderExists(stagingDir) Then fso.DeleteFolder stagingDir, True',
      '    If fso.FileExists(WScript.ScriptFullName) Then fso.DeleteFile WScript.ScriptFullName, True',
      '    Err.Clear',
      'End Sub',
      '',
      'WriteReadyMarker',
      'LogMsg "========================================"',
      'LogMsg "Start Windows Portable auto-update (VBS): PID=" & CStr(targetPid)',
      'LogMsg "sourceRoot=" & sourceRoot & " currentAppDir=" & currentAppDir',
      '',
      'Dim waitStep',
      'If wmi Is Nothing Then',
      '    WScript.Sleep 2500',
      'Else',
      '    For waitStep = 1 To 24',
      '        If Not IsPidRunning(targetPid) Then Exit For',
      '        If waitStep = 12 Then KillPid targetPid',
      '        WScript.Sleep 500',
      '    Next',
      'End If',
      '',
      'KillByName exeName',
      'KillProcessesInDir currentAppDir',
      'WScript.Sleep 1200',
      '',
      'CopyTree sourceRoot, currentAppDir',
      'LogMsg "Portable copy completed with copyErrors=" & CStr(copyErrors)',
      '',
      'Dim relaunchErr',
      'If fso.FileExists(exePath) Then',
      '    LogMsg "Relaunching Portable app via ShellExecute: " & exePath',
      '    relaunchErr = 0',
      '    On Error Resume Next',
      '    shellApp.ShellExecute exePath, "", currentAppDir, "open", 1',
      '    relaunchErr = Err.Number',
      '    If relaunchErr <> 0 Then Err.Clear',
      '    WScript.Sleep 2500',
      '    If relaunchErr <> 0 Or ((Not (wmi Is Nothing)) And (Not IsNameRunning(exeName))) Then',
      '        sh.Run """" & exePath & """", 1, False',
      '        Err.Clear',
      '    End If',
      'Else',
      '    LogMsg "WARNING: Portable executable not found: " & exePath',
      'End If',
      '',
      'WScript.Sleep 1500',
      'CleanupSelf',
      'WScript.Quit 0',
    ].join('\r\n');
  }

  /// Tầng 2 Windows Portable ZIP (CMD chạy qua `conhost.exe --headless cmd.exe`, KHÔNG dùng PowerShell).
  @visibleForTesting
  static String buildWindowsPortableCmdScript({
    required int targetPid,
    required String sourceRootPath,
    required String stagingDirPath,
    required String currentAppDir,
    required String exePath,
    required String logFilePath,
    required String readyMarkerPath,
  }) {
    final cleanSourceRoot = _winTrimTrailingSlash(sourceRootPath);
    final cleanStagingDir = _winTrimTrailingSlash(stagingDirPath);
    final cleanAppDir = _winTrimTrailingSlash(currentAppDir);
    final exeName = _winBasename(exePath, 'agent_mxh_auto.exe');

    return [
      '@echo off',
      'chcp 65001 >nul 2>&1',
      'setlocal EnableExtensions DisableDelayedExpansion',
      '',
      'set "TARGET_PID=$targetPid"',
      'set "SOURCE_ROOT=${_cmdSetEscape(cleanSourceRoot)}"',
      'set "STAGING_DIR=${_cmdSetEscape(cleanStagingDir)}"',
      'set "CURRENT_APP_DIR=${_cmdSetEscape(cleanAppDir)}"',
      'set "EXE_PATH=${_cmdSetEscape(exePath)}"',
      'set "EXE_NAME=${_cmdSetEscape(exeName)}"',
      'set "LOG_FILE=${_cmdSetEscape(logFilePath)}"',
      'set "READY_MARKER=${_cmdSetEscape(readyMarkerPath)}"',
      '',
      'for %%I in ("%LOG_FILE%") do if not exist "%%~dpI" mkdir "%%~dpI" >nul 2>&1',
      'for %%I in ("%READY_MARKER%") do if not exist "%%~dpI" mkdir "%%~dpI" >nul 2>&1',
      '(echo ready) > "%READY_MARKER%" 2>nul',
      '',
      'set "SYS32=%SystemRoot%\\System32"',
      'set "TASKLIST_BIN=%SYS32%\\tasklist.exe"',
      'set "TASKKILL_BIN=%SYS32%\\taskkill.exe"',
      'set "FIND_BIN=%SYS32%\\find.exe"',
      'set "PING_BIN=%SYS32%\\ping.exe"',
      'set "ROBOCOPY_BIN=%SYS32%\\robocopy.exe"',
      'set "XCOPY_BIN=%SYS32%\\xcopy.exe"',
      '',
      'set /a WAIT_COUNT=0',
      ':WAIT_MAIN',
      'if "%TARGET_PID%"=="0" goto DO_COPY',
      '"%TASKLIST_BIN%" /FI "PID eq %TARGET_PID%" /FO CSV /NH 2>nul | "%FIND_BIN%" /I """%TARGET_PID%""" >nul',
      'if not "%ERRORLEVEL%"=="0" goto DO_COPY',
      'set /a WAIT_COUNT+=1',
      'if %WAIT_COUNT% EQU 6 "%TASKKILL_BIN%" /F /PID %TARGET_PID% >nul 2>&1',
      'if %WAIT_COUNT% GEQ 12 goto DO_COPY',
      '"%PING_BIN%" -n 2 127.0.0.1 >nul',
      'goto WAIT_MAIN',
      '',
      ':DO_COPY',
      '"%TASKKILL_BIN%" /F /IM "%EXE_NAME%" >nul 2>&1',
      '"%PING_BIN%" -n 3 127.0.0.1 >nul',
      'if exist "%ROBOCOPY_BIN%" (',
      '  "%ROBOCOPY_BIN%" "%SOURCE_ROOT%" "%CURRENT_APP_DIR%" /E /IS /IT /R:5 /W:1 >nul 2>&1',
      ') else (',
      '  "%XCOPY_BIN%" "%SOURCE_ROOT%\\*" "%CURRENT_APP_DIR%\\" /E /Y /I /H /R >nul 2>&1',
      ')',
      'if exist "%EXE_PATH%" (',
      '  start "" /D "%CURRENT_APP_DIR%" "%EXE_PATH%"',
      '  "%PING_BIN%" -n 3 127.0.0.1 >nul',
      '  "%TASKLIST_BIN%" /FI "IMAGENAME eq %EXE_NAME%" /FO CSV /NH 2>nul | "%FIND_BIN%" /I """%EXE_NAME%""" >nul',
      '  if not "%ERRORLEVEL%"=="0" explorer.exe "%EXE_PATH%"',
      ')',
      'if exist "%STAGING_DIR%" rmdir /s /q "%STAGING_DIR%" >nul 2>&1',
      'if exist "%READY_MARKER%" del /f /q "%READY_MARKER%" >nul 2>&1',
      'del /f /q "%~f0" >nul 2>&1',
      'exit /b 0',
    ].join('\r\n');
  }

  void _appendWindowsUpdateLog(File logFile, String message) {
    try {
      if (!logFile.parent.existsSync()) {
        logFile.parent.createSync(recursive: true);
      }
      final ts = DateTime.now().toIso8601String();
      logFile.writeAsStringSync('[$ts] [Dart] $message\r\n', mode: FileMode.append, flush: true);
    } catch (_) {}
  }

  /// Khởi chạy tiến trình hỗ trợ tách biệt trên Windows và xác nhận tệp cờ `readyMarkerFile` xuất hiện
  /// (chống trường hợp Windows Defender hoặc Group Policy chặn âm thầm khiến app tự tắt mà không cài).
  Future<bool> _spawnWindowsHelperAndConfirmReady({
    required String executable,
    required List<String> arguments,
    required File readyMarkerFile,
    required File logFile,
    required String tierLabel,
    Duration timeout = const Duration(milliseconds: 1600),
  }) async {
    try {
      if (readyMarkerFile.existsSync()) {
        try {
          readyMarkerFile.deleteSync();
        } catch (_) {}
      }
      final proc = await Process.start(
        executable,
        arguments,
        mode: ProcessStartMode.detached,
      );
      _appendWindowsUpdateLog(logFile, '$tierLabel spawned (pid=${proc.pid}): $executable');

      final deadline = DateTime.now().add(timeout);
      while (DateTime.now().isBefore(deadline)) {
        if (readyMarkerFile.existsSync()) {
          _appendWindowsUpdateLog(logFile, '$tierLabel confirmed active via ready marker.');
          return true;
        }
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      _appendWindowsUpdateLog(
        logFile,
        '$tierLabel did not confirm ready within ${timeout.inMilliseconds}ms -> falling back to next tier.',
      );
      return false;
    } catch (e) {
      _appendWindowsUpdateLog(logFile, '$tierLabel spawn failed: $e');
      return false;
    }
  }

  /// Tạo cặp script cập nhật `.deb` trên Ubuntu/Debian:
  /// - Script ngoài chạy bằng phiên người dùng desktop hiện tại (giữ nguyên Polkit auth subject + DISPLAY/XAUTHORITY/WAYLAND_DISPLAY/DBUS).
  /// - Chỉ gọi `pkexec` cho đúng phần cài `dpkg -i` bên trong script root, xong tự mở lại GUI sạch bằng chính tài khoản user.
  @visibleForTesting
  static ({String userScript, String rootScript}) buildLinuxDebUpdateScripts({
    required int targetPid,
    required String debPath,
    required String rootScriptPath,
    required String currentHome,
    required String fallbackExecPath,
    required String logFilePath,
  }) {
    final rootScript = '''#!/bin/bash
set -e
DEB_FILE=${_shQuote(debPath)}
USER_HOME=${_shQuote(currentHome)}
dpkg -i "\$DEB_FILE" || apt-get install -f -y
# Bao ve truong hop nang cap tu goi .deb cu co postrm xoa /opt/mxh-tu-dong khi upgrade
if [ ! -x /opt/mxh-tu-dong/agent_mxh_auto ]; then
  dpkg -i "\$DEB_FILE" || apt-get install -f -y
fi
if [ -n "\$USER_HOME" ] && [ -d "\$USER_HOME/.local/share/mxh-tu-dong" ] && [ -d /opt/mxh-tu-dong ]; then
  cp -af /opt/mxh-tu-dong/. "\$USER_HOME/.local/share/mxh-tu-dong/" 2>/dev/null || true
fi
''';

    final userScript = '''#!/bin/bash
set -u
TARGET_PID=$targetPid
ROOT_SH=${_shQuote(rootScriptPath)}
DEB_FILE=${_shQuote(debPath)}
FALLBACK_EXEC=${_shQuote(fallbackExecPath)}
LOG_FILE=${_shQuote(logFilePath)}

exec >>"\$LOG_FILE" 2>&1
echo "========================================"
echo "[AutoUpdate] \$(date -u '+%Y-%m-%dT%H:%M:%SZ') Start Linux .deb update (PID=\$TARGET_PID)"

# 1. Đợi tiến trình cũ thoát hẳn
for i in \$(seq 1 50); do
  if [ "\$TARGET_PID" -le 0 ] || ! kill -0 "\$TARGET_PID" 2>/dev/null; then break; fi
  if [ "\$i" -eq 30 ]; then kill -TERM "\$TARGET_PID" 2>/dev/null || true; fi
  sleep 0.3
done

# 2. Chỉ nâng quyền đúng bước dpkg -i (chạy từ phiên user nên Polkit giữ nguyên cửa sổ nhập mật khẩu)
INSTALL_OK=0
if [ "\$(id -u)" -eq 0 ]; then
  bash "\$ROOT_SH" && INSTALL_OK=1
elif command -v pkexec >/dev/null 2>&1; then
  pkexec bash "\$ROOT_SH" && INSTALL_OK=1
else
  echo "[AutoUpdate] pkexec not found -> opening folder for manual sudo dpkg -i"
  xdg-open "\$(dirname "\$DEB_FILE")" >/dev/null 2>&1 &
fi

if [ "\$INSTALL_OK" -eq 1 ]; then
  echo "[AutoUpdate] .deb installed successfully -> relaunching GUI in user session"
  sleep 0.5
  if [ -x /usr/bin/mxh-tu-dong ]; then
    nohup /usr/bin/mxh-tu-dong </dev/null >/dev/null 2>&1 &
  elif [ -x /opt/mxh-tu-dong/agent_mxh_auto ]; then
    nohup /opt/mxh-tu-dong/agent_mxh_auto </dev/null >/dev/null 2>&1 &
  elif [ -x "\$FALLBACK_EXEC" ]; then
    nohup "\$FALLBACK_EXEC" </dev/null >/dev/null 2>&1 &
  fi
else
  echo "[AutoUpdate] .deb installation cancelled or failed."
fi
''';
    return (userScript: userScript, rootScript: rootScript);
  }

  /// Tạo cặp script thay thế atomic `.app` trên macOS (chuẩn `ai.type`: `ditto` atomic + `xattr -cr` + `codesign` + `osascript` admin fallback + `launchctl asuser open -n`).
  @visibleForTesting
  static ({String userScript, String rootScript}) buildMacOsUpdateScripts({
    required int targetPid,
    required String runningAppPath,
    required String targetAppPath,
    required String extractedAppPath,
    required String stageDirPath,
    required String archivePath,
    required String rootScriptPath,
    required String expectedVersion,
    required String logFilePath,
  }) {
    final rootScript = '''#!/bin/bash
set -u
TARGET_APP=${_shQuote(targetAppPath)}
NEW_APP=${_shQuote(extractedAppPath)}
EXPECTED_VER=${_shQuote(expectedVersion)}
ORIG_OWNER="\${1:-}"
TARGET_PARENT="\$(dirname "\$TARGET_APP")"
STAGE_SIBLING="\${TARGET_APP}.new_update"
BAK_APP="\${TARGET_APP}.old_update"

mkdir -p "\$TARGET_PARENT" || exit 1
rm -rf "\$STAGE_SIBLING" "\$BAK_APP" 2>/dev/null || true
/usr/bin/ditto "\$NEW_APP" "\$STAGE_SIBLING" || { rm -rf "\$STAGE_SIBLING" 2>/dev/null || true; exit 2; }

if [ -e "\$TARGET_APP" ]; then
  mv "\$TARGET_APP" "\$BAK_APP" || { rm -rf "\$STAGE_SIBLING" 2>/dev/null || true; exit 3; }
fi

if ! mv "\$STAGE_SIBLING" "\$TARGET_APP"; then
  if [ ! -e "\$TARGET_APP" ] && [ -e "\$BAK_APP" ]; then
    mv "\$BAK_APP" "\$TARGET_APP" 2>/dev/null || true
  fi
  rm -rf "\$STAGE_SIBLING" 2>/dev/null || true
  exit 4
fi

if [ -n "\$ORIG_OWNER" ]; then
  chown -R "\$ORIG_OWNER" "\$TARGET_APP" 2>/dev/null || true
fi
/usr/bin/xattr -cr "\$TARGET_APP" 2>/dev/null || true
if ! /usr/bin/codesign --verify --deep --strict "\$TARGET_APP" >/dev/null 2>&1; then
  /usr/bin/codesign --force --deep --sign - "\$TARGET_APP" >/dev/null 2>&1 || true
fi
rm -rf "\$BAK_APP" 2>/dev/null || true

if [ -n "\$EXPECTED_VER" ]; then
  ACTUAL_VER="\$(/usr/bin/plutil -extract CFBundleShortVersionString raw "\$TARGET_APP/Contents/Info.plist" 2>/dev/null || true)"
  if [ "\$ACTUAL_VER" != "\$EXPECTED_VER" ]; then
    echo "[AutoUpdate][root] Version mismatch: actual='\$ACTUAL_VER' expected='\$EXPECTED_VER'" >&2
    exit 5
  fi
fi
exit 0
''';

    final userScript = '''#!/bin/bash
set -u
PID=$targetPid
RUNNING_APP=${_shQuote(runningAppPath)}
TARGET_APP=${_shQuote(targetAppPath)}
NEW_APP=${_shQuote(extractedAppPath)}
STAGE_DIR=${_shQuote(stageDirPath)}
ARCHIVE=${_shQuote(archivePath)}
ROOT_SH=${_shQuote(rootScriptPath)}
EXPECTED_VER=${_shQuote(expectedVersion)}
LOG_FILE=${_shQuote(logFilePath)}
TARGET_PARENT="\$(dirname "\$TARGET_APP")"
STAGE_SIBLING="\${TARGET_APP}.new_update"
BAK_APP="\${TARGET_APP}.old_update"
UID_NUM="\$(id -u)"

exec >>"\$LOG_FILE" 2>&1
echo "========================================"
echo "[AutoUpdate] \$(date -u '+%Y-%m-%dT%H:%M:%SZ') Start macOS update"
echo "[AutoUpdate] PID=\$PID UID=\$UID_NUM RUNNING_APP=\$RUNNING_APP TARGET_APP=\$TARGET_APP EXPECTED_VER=\$EXPECTED_VER"

for i in \$(seq 1 30); do
  if [ "\$PID" -le 0 ] || ! kill -0 "\$PID" 2>/dev/null; then break; fi
  if [ "\$i" -eq 20 ]; then kill -TERM "\$PID" 2>/dev/null || true; fi
  sleep 0.5
done
if [ "\$PID" -gt 0 ] && kill -0 "\$PID" 2>/dev/null; then
  kill -KILL "\$PID" 2>/dev/null || true
  sleep 1
fi

ORIG_OWNER="\$(id -un):\$(id -gn)"
if [ -e "\$TARGET_APP" ]; then
  FOUND_OWNER="\$(stat -f '%Su:%Sg' "\$TARGET_APP" 2>/dev/null || true)"
  if [ -n "\$FOUND_OWNER" ] && [ "\$FOUND_OWNER" != "root:wheel" ]; then
    ORIG_OWNER="\$FOUND_OWNER"
  fi
fi

run_in_gui_session() {
  if command -v launchctl >/dev/null 2>&1 && [ -n "\$UID_NUM" ]; then
    /bin/launchctl asuser "\$UID_NUM" "\$@"
    return \$?
  fi
  "\$@"
  return \$?
}

verify_installed_version() {
  [ -f "\$TARGET_APP/Contents/Info.plist" ] || return 1
  local cur_ver
  cur_ver="\$(/usr/bin/plutil -extract CFBundleShortVersionString raw "\$TARGET_APP/Contents/Info.plist" 2>/dev/null || true)"
  echo "[AutoUpdate] Verify Info.plist: actual='\$cur_ver' expected='\$EXPECTED_VER'"
  if [ -n "\$EXPECTED_VER" ]; then
    [ "\$cur_ver" = "\$EXPECTED_VER" ]
    return \$?
  fi
  return 0
}

do_atomic_replace() {
  mkdir -p "\$TARGET_PARENT" || return 1
  rm -rf "\$STAGE_SIBLING" "\$BAK_APP" 2>/dev/null || true
  /usr/bin/ditto "\$NEW_APP" "\$STAGE_SIBLING" || { rm -rf "\$STAGE_SIBLING" 2>/dev/null || true; return 1; }
  if [ -e "\$TARGET_APP" ]; then
    mv "\$TARGET_APP" "\$BAK_APP" || { rm -rf "\$STAGE_SIBLING" 2>/dev/null || true; return 1; }
  fi
  if ! mv "\$STAGE_SIBLING" "\$TARGET_APP"; then
    if [ ! -e "\$TARGET_APP" ] && [ -e "\$BAK_APP" ]; then
      mv "\$BAK_APP" "\$TARGET_APP" 2>/dev/null || true
    fi
    rm -rf "\$STAGE_SIBLING" 2>/dev/null || true
    return 1
  fi
  /usr/bin/xattr -cr "\$TARGET_APP" 2>/dev/null || true
  if ! /usr/bin/codesign --verify --deep --strict "\$TARGET_APP" >/dev/null 2>&1; then
    /usr/bin/codesign --force --deep --sign - "\$TARGET_APP" >/dev/null 2>&1 || true
  fi
  rm -rf "\$BAK_APP" 2>/dev/null || true
  return 0
}

REPLACED=0
if do_atomic_replace && verify_installed_version; then
  echo "[AutoUpdate] Non-privileged atomic replace succeeded."
  REPLACED=1
else
  echo "[AutoUpdate] Non-privileged replace failed -> escalating via osascript admin dialog..."
  if [ ! -e "\$TARGET_APP" ] && [ -e "\$BAK_APP" ]; then
    mv "\$BAK_APP" "\$TARGET_APP" 2>/dev/null || true
  fi
  rm -rf "\$STAGE_SIBLING" 2>/dev/null || true
  if run_in_gui_session /usr/bin/osascript - "\$ROOT_SH" "\$ORIG_OWNER" <<'APPLESCRIPT'
on run argv
  set scriptPath to item 1 of argv
  set ownerArg to item 2 of argv
  do shell script "/bin/bash " & quoted form of scriptPath & " " & quoted form of ownerArg with administrator privileges
end run
APPLESCRIPT
  then
    if verify_installed_version; then
      echo "[AutoUpdate] Privileged atomic replace succeeded."
      REPLACED=1
    fi
  else
    echo "[AutoUpdate] osascript admin escalation failed or cancelled."
  fi
fi

if [ "\$REPLACED" -eq 1 ]; then
  /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "\$TARGET_APP" 2>/dev/null || true
  touch "\$TARGET_APP" 2>/dev/null || true
  rm -rf "\$STAGE_DIR" "\$ARCHIVE" "\$ROOT_SH" 2>/dev/null || true
  sleep 1
  echo "[AutoUpdate] Launching updated app: \$TARGET_APP"
  run_in_gui_session /usr/bin/open -n "\$TARGET_APP" || /usr/bin/open -n "\$TARGET_APP" || true
  LAUNCHED=0
  for i in \$(seq 1 12); do
    if pgrep -f "\$TARGET_APP/Contents/MacOS/" >/dev/null 2>&1; then
      LAUNCHED=1
      break
    fi
    sleep 0.5
  done
  if [ "\$LAUNCHED" -eq 0 ]; then
    run_in_gui_session /usr/bin/open "\$TARGET_APP" || /usr/bin/open "\$TARGET_APP" || true
    sleep 2
    if ! pgrep -f "\$TARGET_APP/Contents/MacOS/" >/dev/null 2>&1; then
      BIN_PATH="\$TARGET_APP/Contents/MacOS/agent_mxh_auto"
      if [ ! -x "\$BIN_PATH" ]; then
        BIN_PATH="\$(find "\$TARGET_APP/Contents/MacOS" -maxdepth 1 -type f -perm +111 | head -n 1)"
      fi
      if [ -n "\$BIN_PATH" ] && [ -x "\$BIN_PATH" ]; then
        nohup "\$BIN_PATH" >/dev/null 2>&1 &
      fi
    fi
  fi
else
  echo "[AutoUpdate] FAILED to replace \$TARGET_APP -> opening staging folder."
  run_in_gui_session /usr/bin/open "\$STAGE_DIR" || /usr/bin/open "\$STAGE_DIR" || true
fi
''';
    return (userScript: userScript, rootScript: rootScript);
  }

  String? _findRunningMacAppBundle(String executablePath) {
    String cur = executablePath;
    for (int i = 0; i < 8; i++) {
      final parent = p.dirname(cur);
      if (parent == cur) break;
      if (parent.toLowerCase().endsWith('.app')) return parent;
      cur = parent;
    }
    return null;
  }

  Directory? _findAppBundleInDir(Directory dir) {
    if (!dir.existsSync()) return null;
    for (final entity in dir.listSync()) {
      if (entity is Directory && entity.path.toLowerCase().endsWith('.app')) {
        return entity;
      }
    }
    for (final entity in dir.listSync()) {
      if (entity is Directory) {
        for (final sub in entity.listSync()) {
          if (sub is Directory && sub.path.toLowerCase().endsWith('.app')) {
            return sub;
          }
        }
      }
    }
    return null;
  }

  /// Khởi chạy quy trình cài đặt gói cập nhật đã tải xuống và tự khởi động lại ứng dụng.
  Future<AppUpdateInstallResult> installDownloadedUpdate(
    File downloadedFile, {
    String? packageKind,
    String? expectedVersion,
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
    final updatesRoot = resolveUpdatesDirectory();

    // 1. WINDOWS (3 tầng không phụ thuộc PowerShell ẩn: wscript.exe UTF-16 LE BOM -> conhost.exe --headless cmd.exe -> chạy trực tiếp bộ cài)
    if (Platform.isWindows) {
      final exePath = Platform.resolvedExecutable;
      final currentAppDir = p.dirname(exePath);
      final logFile = File(p.join(updatesRoot.path, 'update-windows.log'));
      final resolvedExpectedVer = (expectedVersion != null && expectedVersion.trim().isNotEmpty)
          ? expectedVersion.trim()
          : (extractVersionFromFileName(p.basename(downloadedFile.path))?.version ?? '');
      final ts = DateTime.now().millisecondsSinceEpoch;
      final sysRoot = Platform.environment['SystemRoot'] ?? r'C:\Windows';
      final sys32 = p.join(sysRoot, 'System32');
      final wscriptExe = p.join(sys32, 'wscript.exe');
      final conhostExe = p.join(sys32, 'conhost.exe');
      final fullCmdExe = p.join(sys32, 'cmd.exe');
      final comSpec = Platform.environment['ComSpec'];
      final cmdBin = (comSpec != null && comSpec.trim().isNotEmpty && File(comSpec).existsSync())
          ? comSpec
          : (File(fullCmdExe).existsSync() ? fullCmdExe : 'cmd.exe');

      if (kind == 'windows_setup' || lower.endsWith('.exe')) {
        _appendWindowsUpdateLog(
          logFile,
          'Preparing Windows Setup update: file=${downloadedFile.path} current=$currentVersion expected=$resolvedExpectedVer',
        );
        bool helperLaunched = false;

        // Tầng 1 (Ưu tiên tuyệt đối): wscript.exe + VBScript UTF-16 LE BOM (COM/WMI thuần, không terminal, không PowerShell)
        if (File(wscriptExe).existsSync()) {
          final vbsFile = File(p.join(downloadedFile.parent.path, 'apply_setup_update_$ts.vbs'));
          final readyFile = File(p.join(downloadedFile.parent.path, 'vbs_ready_$ts.ok'));
          final vbsScript = buildWindowsSetupVbsScript(
            targetPid: pid,
            installerPath: downloadedFile.path,
            exePath: exePath,
            installDir: currentAppDir,
            logFilePath: logFile.path,
            readyMarkerPath: readyFile.path,
            expectedVersion: resolvedExpectedVer,
            currentVersionStr: currentVersion,
          );
          await writeUtf16LeBomFile(vbsFile, vbsScript);
          helperLaunched = await _spawnWindowsHelperAndConfirmReady(
            executable: wscriptExe,
            arguments: ['//B', '//Nologo', vbsFile.path],
            readyMarkerFile: readyFile,
            logFile: logFile,
            tierLabel: 'Tier 1 (wscript.exe VBS)',
          );
          if (!helperLaunched) {
            try {
              if (vbsFile.existsSync()) vbsFile.deleteSync();
              if (readyFile.existsSync()) readyFile.deleteSync();
            } catch (_) {}
          }
        }

        // Tầng 2 (Dự phòng khi WSH bị tắt bởi GPO): conhost.exe --headless cmd.exe (KHÔNG PowerShell)
        if (!helperLaunched && File(conhostExe).existsSync()) {
          final cmdFile = File(p.join(downloadedFile.parent.path, 'apply_setup_update_$ts.cmd'));
          final readyFile = File(p.join(downloadedFile.parent.path, 'cmd_ready_$ts.ok'));
          final cmdScript = buildWindowsSetupCmdScript(
            targetPid: pid,
            installerPath: downloadedFile.path,
            exePath: exePath,
            installDir: currentAppDir,
            logFilePath: logFile.path,
            readyMarkerPath: readyFile.path,
            expectedVersion: resolvedExpectedVer,
            currentVersionStr: currentVersion,
          );
          await writeUtf8CrlfFile(cmdFile, cmdScript);
          helperLaunched = await _spawnWindowsHelperAndConfirmReady(
            executable: conhostExe,
            arguments: ['--headless', cmdBin, '/d', '/c', 'call', cmdFile.path],
            readyMarkerFile: readyFile,
            logFile: logFile,
            tierLabel: 'Tier 2 (conhost.exe --headless cmd.exe)',
          );
          if (!helperLaunched) {
            try {
              if (cmdFile.existsSync()) cmdFile.deleteSync();
              if (readyFile.existsSync()) readyFile.deleteSync();
            } catch (_) {}
          }
        }

        // Tầng 3 (Dự phòng tối hậu): mở thẳng bộ cài Inno Setup (có tiến trình GUI / UAC trực tiếp)
        if (!helperLaunched) {
          _appendWindowsUpdateLog(logFile, 'Tier 3 fallback: launching installer directly via shell/explorer.');
          try {
            await Process.start(
              downloadedFile.path,
              [
                '/SILENT',
                '/SUPPRESSMSGBOXES',
                '/NORESTART',
                '/SP-',
                '/CLOSEAPPLICATIONS',
                '/FORCECLOSEAPPLICATIONS',
                '/DIR=$currentAppDir',
              ],
              mode: ProcessStartMode.detached,
              runInShell: true,
            );
            helperLaunched = true;
          } catch (e) {
            _appendWindowsUpdateLog(logFile, 'Tier 3 direct shell launch failed: $e -> trying explorer.exe');
            try {
              await Process.start(
                'explorer.exe',
                [downloadedFile.path],
                mode: ProcessStartMode.detached,
              );
              helperLaunched = true;
            } catch (e2) {
              _appendWindowsUpdateLog(logFile, 'Tier 3 explorer.exe failed: $e2');
              return AppUpdateInstallResult(
                started: false,
                shouldExitApp: false,
                message: 'Không thể tự khởi chạy bộ cài đặt Windows. Hãy mở thủ công tệp đã tải tại: ${downloadedFile.path}',
              );
            }
          }
        }

        return const AppUpdateInstallResult(
          started: true,
          shouldExitApp: true,
          message: 'Đang chạy trình cài đặt phiên bản mới (chọn Yes nếu Windows hỏi UAC), ứng dụng sẽ tự mở lại sau ít giây...',
        );
      }

      if (kind == 'windows_portable' || lower.endsWith('.zip')) {
        _appendWindowsUpdateLog(logFile, 'Preparing Windows Portable update: file=${downloadedFile.path}');
        final stagingDir = Directory(p.join(downloadedFile.parent.path, 'staging_win_$ts'));
        if (stagingDir.existsSync()) stagingDir.deleteSync(recursive: true);
        stagingDir.createSync(recursive: true);

        await extractFileToDisk(downloadedFile.path, stagingDir.path);
        final sourceRoot = _resolveExtractedBundleRoot(stagingDir, 'agent_mxh_auto.exe');
        bool helperLaunched = false;

        if (File(wscriptExe).existsSync()) {
          final vbsFile = File(p.join(downloadedFile.parent.path, 'apply_portable_update_$ts.vbs'));
          final readyFile = File(p.join(downloadedFile.parent.path, 'vbs_port_ready_$ts.ok'));
          final vbsScript = buildWindowsPortableVbsScript(
            targetPid: pid,
            sourceRootPath: sourceRoot.path,
            stagingDirPath: stagingDir.path,
            currentAppDir: currentAppDir,
            exePath: exePath,
            logFilePath: logFile.path,
            readyMarkerPath: readyFile.path,
          );
          await writeUtf16LeBomFile(vbsFile, vbsScript);
          helperLaunched = await _spawnWindowsHelperAndConfirmReady(
            executable: wscriptExe,
            arguments: ['//B', '//Nologo', vbsFile.path],
            readyMarkerFile: readyFile,
            logFile: logFile,
            tierLabel: 'Tier 1 Portable (wscript.exe VBS)',
          );
          if (!helperLaunched) {
            try {
              if (vbsFile.existsSync()) vbsFile.deleteSync();
              if (readyFile.existsSync()) readyFile.deleteSync();
            } catch (_) {}
          }
        }

        if (!helperLaunched && File(conhostExe).existsSync()) {
          final cmdFile = File(p.join(downloadedFile.parent.path, 'apply_portable_update_$ts.cmd'));
          final readyFile = File(p.join(downloadedFile.parent.path, 'cmd_port_ready_$ts.ok'));
          final cmdScript = buildWindowsPortableCmdScript(
            targetPid: pid,
            sourceRootPath: sourceRoot.path,
            stagingDirPath: stagingDir.path,
            currentAppDir: currentAppDir,
            exePath: exePath,
            logFilePath: logFile.path,
            readyMarkerPath: readyFile.path,
          );
          await writeUtf8CrlfFile(cmdFile, cmdScript);
          helperLaunched = await _spawnWindowsHelperAndConfirmReady(
            executable: conhostExe,
            arguments: ['--headless', cmdBin, '/d', '/c', 'call', cmdFile.path],
            readyMarkerFile: readyFile,
            logFile: logFile,
            tierLabel: 'Tier 2 Portable (conhost.exe --headless cmd.exe)',
          );
          if (!helperLaunched) {
            try {
              if (cmdFile.existsSync()) cmdFile.deleteSync();
              if (readyFile.existsSync()) readyFile.deleteSync();
            } catch (_) {}
          }
        }

        if (!helperLaunched) {
          try {
            await Process.start('explorer.exe', [sourceRoot.path], mode: ProcessStartMode.detached);
          } catch (_) {}
          return AppUpdateInstallResult(
            started: false,
            shouldExitApp: false,
            message: 'Đã giải nén bản Portable mới tại ${sourceRoot.path}. Hãy tắt ứng dụng rồi chép đè vào $currentAppDir.',
          );
        }

        return const AppUpdateInstallResult(
          started: true,
          shouldExitApp: true,
          message: 'Đã giải nén bản cập nhật Portable, ứng dụng đang tự cập nhật và mở lại...',
        );
      }
    }

    // 2. LINUX (Ubuntu / Debian)
    if (Platform.isLinux) {
      final currentHome = Platform.environment['HOME'] ?? '';
      final logPath = p.join(updatesRoot.path, 'update-linux.log');

      if (kind == 'linux_deb' || lower.endsWith('.deb')) {
        final rootScriptFile = File(p.join(downloadedFile.parent.path, 'apply_deb_root.sh'));
        final userScriptFile = File(p.join(downloadedFile.parent.path, 'apply_deb_update.sh'));
        final scripts = buildLinuxDebUpdateScripts(
          targetPid: pid,
          debPath: downloadedFile.path,
          rootScriptPath: rootScriptFile.path,
          currentHome: currentHome,
          fallbackExecPath: Platform.resolvedExecutable,
          logFilePath: logPath,
        );
        await rootScriptFile.writeAsString(scripts.rootScript, flush: true);
        await userScriptFile.writeAsString(scripts.userScript, flush: true);
        await Process.run('chmod', ['+x', rootScriptFile.path, userScriptFile.path]);

        // Chạy script ở phiên desktop user hiện tại (KHÔNG chạy pkexec trực tiếp khi app sắp exit(0))
        await Process.start(
          'bash',
          [userScriptFile.path],
          mode: ProcessStartMode.detached,
        );
        return const AppUpdateInstallResult(
          started: true,
          shouldExitApp: true,
          message: 'Hệ thống sẽ hỏi mật khẩu Ubuntu để cài gói .deb mới và tự khởi động lại Diễn viên MXH.',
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

        final rootCopyFile = File(p.join(downloadedFile.parent.path, 'apply_linux_portable_root.sh'));
        final userScriptFile = File(p.join(downloadedFile.parent.path, 'apply_linux_portable.sh'));
        final rootCopyScript = '''#!/bin/bash
set -e
cp -af ${_shQuote('${sourceRoot.path}/.')} ${_shQuote('$currentAppDir/')}
chmod +x ${_shQuote(exePath)} 2>/dev/null || true
''';
        final copyCmd = needsRoot
            ? 'if command -v pkexec >/dev/null 2>&1; then pkexec bash ${_shQuote(rootCopyFile.path)}; else bash ${_shQuote(rootCopyFile.path)}; fi'
            : 'bash ${_shQuote(rootCopyFile.path)}';
        final userScript = '''#!/bin/bash
set -u
TARGET_PID=$pid
LOG_FILE=${_shQuote(logPath)}
exec >>"\$LOG_FILE" 2>&1
for i in \$(seq 1 50); do
  if ! kill -0 "\$TARGET_PID" 2>/dev/null; then break; fi
  sleep 0.3
done
$copyCmd
rm -rf ${_shQuote(stagingDir.path)}
nohup ${_shQuote(exePath)} </dev/null >/dev/null 2>&1 &
''';
        await rootCopyFile.writeAsString(rootCopyScript, flush: true);
        await userScriptFile.writeAsString(userScript, flush: true);
        await Process.run('chmod', ['+x', rootCopyFile.path, userScriptFile.path]);

        await Process.start('bash', [userScriptFile.path], mode: ProcessStartMode.detached);
        return const AppUpdateInstallResult(
          started: true,
          shouldExitApp: true,
          message: 'Đang áp dụng bản cập nhật Linux mới và tự khởi động lại ứng dụng...',
        );
      }
    }

    // 3. MACOS (.dmg / .zip -> giải nén, thay thế atomic .app, gỡ quarantine xattr, ký ad-hoc & mở lại qua Aqua session)
    if (Platform.isMacOS) {
      final stagingDir = Directory(p.join(downloadedFile.parent.path, 'staging_macos'));
      if (stagingDir.existsSync()) stagingDir.deleteSync(recursive: true);
      stagingDir.createSync(recursive: true);

      Directory? extractedApp;
      if (lower.endsWith('.dmg')) {
        final mountDir = Directory(p.join(stagingDir.path, 'mnt'));
        mountDir.createSync(recursive: true);
        final attachRes = await Process.run('hdiutil', [
          'attach',
          '-nobrowse',
          '-readonly',
          '-mountpoint',
          mountDir.path,
          downloadedFile.path,
        ]);
        if (attachRes.exitCode != 0) {
          throw Exception('Không thể gắn tệp DMG cập nhật: ${attachRes.stderr}');
        }
        try {
          final mountedApp = _findAppBundleInDir(mountDir);
          if (mountedApp == null) {
            throw Exception('Không tìm thấy gói .app bên trong tệp DMG vừa tải.');
          }
          final copiedAppPath = p.join(stagingDir.path, p.basename(mountedApp.path));
          final copyRes = await Process.run('/usr/bin/ditto', [mountedApp.path, copiedAppPath]);
          if (copyRes.exitCode != 0) {
            throw Exception('Không thể sao chép gói .app từ DMG: ${copyRes.stderr}');
          }
          extractedApp = Directory(copiedAppPath);
        } finally {
          await Process.run('hdiutil', ['detach', mountDir.path, '-force']);
        }
      } else if (lower.endsWith('.zip')) {
        final unzipRes = await Process.run('/usr/bin/ditto', ['-xk', downloadedFile.path, stagingDir.path]);
        if (unzipRes.exitCode != 0) {
          throw Exception('Giải nén gói cập nhật macOS ZIP thất bại: ${unzipRes.stderr}');
        }
        extractedApp = _findAppBundleInDir(stagingDir);
      }

      if (extractedApp == null || !extractedApp.existsSync()) {
        await Process.start('open', [downloadedFile.path], mode: ProcessStartMode.detached);
        return AppUpdateInstallResult(
          started: true,
          shouldExitApp: false,
          message: 'Đã mở tệp cài đặt macOS: ${p.basename(downloadedFile.path)}',
        );
      }

      await Process.run('/usr/bin/xattr', ['-cr', extractedApp.path]);

      final runningApp = _findRunningMacAppBundle(Platform.resolvedExecutable);
      final isReadOnlyOrTranslocated = runningApp != null &&
          (runningApp.startsWith('/Volumes/') || runningApp.contains('/AppTranslocation/'));
      final targetAppPath = (runningApp == null || isReadOnlyOrTranslocated)
          ? '/Applications/Diễn viên MXH.app'
          : runningApp;
      final normalizedVer = (expectedVersion ?? '')
          .trim()
          .replaceFirst(RegExp(r'^[vV]'), '')
          .split('+')
          .first
          .trim();
      final rootScriptFile = File(p.join(downloadedFile.parent.path, 'apply_mac_root.sh'));
      final userScriptFile = File(p.join(downloadedFile.parent.path, 'apply_mac_update.sh'));
      final logPath = p.join(updatesRoot.path, 'update-macos.log');

      final scripts = buildMacOsUpdateScripts(
        targetPid: pid,
        runningAppPath: runningApp ?? targetAppPath,
        targetAppPath: targetAppPath,
        extractedAppPath: extractedApp.path,
        stageDirPath: stagingDir.path,
        archivePath: downloadedFile.path,
        rootScriptPath: rootScriptFile.path,
        expectedVersion: normalizedVer,
        logFilePath: logPath,
      );
      await rootScriptFile.writeAsString(scripts.rootScript, flush: true);
      await userScriptFile.writeAsString(scripts.userScript, flush: true);
      await Process.run('chmod', ['+x', rootScriptFile.path, userScriptFile.path]);

      await Process.start('/bin/bash', [userScriptFile.path], mode: ProcessStartMode.detached);
      return const AppUpdateInstallResult(
        started: true,
        shouldExitApp: true,
        message: 'Đã chuẩn bị bản macOS mới, ứng dụng sẽ tự thay thế và khởi động lại ngay bây giờ...',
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
