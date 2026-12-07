import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:agent_mxh_auto/core/services/app_update_service.dart';

void main() {
  group('AppUpdateService - Google Drive URL & HTML Parsing', () {
    test('extractGoogleDriveFolderId hỗ trợ URL chuẩn của người dùng, tham số ?id= và ID thô', () {
      expect(
        AppUpdateService.extractGoogleDriveFolderId(
          'https://drive.google.com/drive/folders/1-q0TufuSBqKLPPz8vj8kfHrXSjB8_Sng?usp=sharing',
        ),
        '1-q0TufuSBqKLPPz8vj8kfHrXSjB8_Sng',
      );
      expect(
        AppUpdateService.extractGoogleDriveFolderId(
          'https://drive.google.com/embeddedfolderview?id=1-q0TufuSBqKLPPz8vj8kfHrXSjB8_Sng#list',
        ),
        '1-q0TufuSBqKLPPz8vj8kfHrXSjB8_Sng',
      );
      expect(
        AppUpdateService.extractGoogleDriveFolderId('1-q0TufuSBqKLPPz8vj8kfHrXSjB8_Sng'),
        '1-q0TufuSBqKLPPz8vj8kfHrXSjB8_Sng',
      );
      expect(AppUpdateService.extractGoogleDriveFolderId('https://example.com/nope'), isNull);
      expect(AppUpdateService.extractGoogleDriveFolderId(''), isNull);
    });

    test('parseGoogleDriveEmbeddedFolderHtml đọc chính xác danh sách tệp trong flip-entries', () {
      const sampleHtml = '''
      <div class="flip-entries">
        <div class="flip-entry" id="entry-1AbCdEfGhIjKlMnOpQr">
          <div class="flip-entry-info">
            <a href="https://drive.google.com/file/d/1AbCdEfGhIjKlMnOpQr/view?usp=drive_web">
              <div class="flip-entry-title">version.json</div>
            </a>
          </div>
        </div>
        <div class="flip-entry" id="entry-2XyZaBcDeFgHiJkLmNo">
          <div class="flip-entry-info">
            <a href="https://drive.google.com/file/d/2XyZaBcDeFgHiJkLmNo/view?usp=drive_web">
              <div class="flip-entry-title">MXH-Tu-Dong-Setup-x64-1.4.0.exe</div>
            </a>
          </div>
        </div>
        <div class="flip-entry" id="entry-3MnOpQrStUvWxYzAbCd">
          <div class="flip-entry-info">
            <a href="https://drive.google.com/file/d/3MnOpQrStUvWxYzAbCd/view?usp=drive_web">
              <div class="flip-entry-title">mxh-tu-dong_1.4.0_amd64.deb</div>
            </a>
          </div>
        </div>
      </div>
      ''';

      final files = AppUpdateService.parseGoogleDriveEmbeddedFolderHtml(sampleHtml);
      expect(files.length, 3);
      expect(files[0].fileId, '1AbCdEfGhIjKlMnOpQr');
      expect(files[0].name, 'version.json');
      expect(files[1].fileId, '2XyZaBcDeFgHiJkLmNo');
      expect(files[1].name, 'MXH-Tu-Dong-Setup-x64-1.4.0.exe');
      expect(files[2].fileId, '3MnOpQrStUvWxYzAbCd');
      expect(files[2].name, 'mxh-tu-dong_1.4.0_amd64.deb');
    });

    test('compareVersions & extractVersionFromFileName xử lý đúng SemVer và buildNumber', () {
      expect(AppUpdateService.compareVersions('1.4.0', '1.3.0'), greaterThan(0));
      expect(AppUpdateService.compareVersions('1.10.0', '1.3.9'), greaterThan(0));
      expect(AppUpdateService.compareVersions('v1.3.0', '1.3.0'), 0);
      expect(AppUpdateService.compareVersions('1.3.0', '1.3.0', buildA: 4, buildB: 3), greaterThan(0));
      expect(AppUpdateService.compareVersions('1.2.9', '1.3.0'), lessThan(0));

      final vDeb = AppUpdateService.extractVersionFromFileName('mxh-tu-dong_1.4.2_amd64.deb');
      expect(vDeb?.version, '1.4.2');

      final vExe = AppUpdateService.extractVersionFromFileName('MXH-Tu-Dong-Setup-x64-2.0.1.exe');
      expect(vExe?.version, '2.0.1');

      final vWithBuild = AppUpdateService.extractVersionFromFileName('dien_vien_mxh_v1.5.0+12_linux.tar.gz');
      expect(vWithBuild?.version, '1.5.0');
      expect(vWithBuild?.buildNumber, 12);
    });
  });

  group('AppUpdateService - checkForUpdate (Manifest & Direct Filename Fallback)', () {
    const folderId = AppUpdateService.defaultDriveFolderId;
    const embeddedUrl = 'https://drive.google.com/embeddedfolderview?id=$folderId#list';

    test('Mode 1: đọc version.json -> chọn đúng gói Windows .exe hoặc Linux .deb kèm SHA-256', () async {
      const folderHtml = '''
      <div class="flip-entries">
        <div class="flip-entry" id="entry-FILE_MANIFEST_00001"><div class="flip-entry-title">version.json</div></div>
        <div class="flip-entry" id="entry-FILE_WIN_SETUP_0002"><div class="flip-entry-title">MXH-Tu-Dong-Setup-x64-1.4.0.exe</div></div>
        <div class="flip-entry" id="entry-FILE_WIN_ZIP_000003"><div class="flip-entry-title">MXH-Tu-Dong-Portable-Windows-x64-1.4.0.zip</div></div>
        <div class="flip-entry" id="entry-FILE_LIN_DEB_000004"><div class="flip-entry-title">mxh-tu-dong_1.4.0_amd64.deb</div></div>
        <div class="flip-entry" id="entry-FILE_LIN_TAR_000005"><div class="flip-entry-title">mxh-tu-dong_1.4.0_linux_x64.tar.gz</div></div>
      </div>
      ''';

      final manifestJson = jsonEncode({
        'version': '1.4.0',
        'buildNumber': 4,
        'releaseDate': '2026-12-08',
        'mandatory': true,
        'notes': '- Hỗ trợ tự cập nhật từ Google Drive\n- Tối ưu Người dẫn đường',
        'assets': {
          'windows_setup': {
            'fileName': 'MXH-Tu-Dong-Setup-x64-1.4.0.exe',
            'sha256': 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
          },
          'windows_portable': {
            'fileName': 'MXH-Tu-Dong-Portable-Windows-x64-1.4.0.zip',
            'sha256': 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb',
          },
          'linux_deb': {
            'fileName': 'mxh-tu-dong_1.4.0_amd64.deb',
            'sha256': 'cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc',
          },
        },
      });

      final service = AppUpdateService.forTest(
        textFetcherOverride: (uri) async {
          if (uri.toString() == embeddedUrl) {
            return (statusCode: 200, body: folderHtml, headers: <String, String>{});
          }
          if (uri.toString().contains('FILE_MANIFEST_00001')) {
            return (statusCode: 200, body: manifestJson, headers: <String, String>{});
          }
          return (statusCode: 404, body: 'not found', headers: <String, String>{});
        },
      );

      final winRes = await service.checkForUpdate(
        folderUrlOverride: AppUpdateService.defaultDriveFolderUrl,
        currentVersionOverride: '1.3.0',
        currentBuildOverride: 3,
        targetPlatformOverride: 'windows',
      );
      expect(winRes.error, isNull);
      expect(winRes.hasUpdate, isTrue);
      expect(winRes.detectedFromManifest, isTrue);
      expect(winRes.latestVersion, '1.4.0');
      expect(winRes.latestBuildNumber, 4);
      expect(winRes.mandatory, isTrue);
      expect(winRes.assetFileName, 'MXH-Tu-Dong-Setup-x64-1.4.0.exe');
      expect(winRes.assetFileId, 'FILE_WIN_SETUP_0002');
      expect(winRes.packageKind, 'windows_setup');
      expect(winRes.expectedSha256, 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa');

      final linuxRes = await service.checkForUpdate(
        folderUrlOverride: AppUpdateService.defaultDriveFolderUrl,
        currentVersionOverride: '1.3.0',
        currentBuildOverride: 3,
        targetPlatformOverride: 'linux',
      );
      expect(linuxRes.hasUpdate, isTrue);
      expect(linuxRes.assetFileName, 'mxh-tu-dong_1.4.0_amd64.deb');
      expect(linuxRes.assetFileId, 'FILE_LIN_DEB_000004');
      expect(linuxRes.packageKind, 'linux_deb');
      expect(linuxRes.expectedSha256, 'cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc');

      // Đã ở bản mới nhất hoặc mới hơn -> hasUpdate == false
      final upToDate = await service.checkForUpdate(
        folderUrlOverride: AppUpdateService.defaultDriveFolderUrl,
        currentVersionOverride: '1.4.0',
        currentBuildOverride: 4,
        targetPlatformOverride: 'linux',
      );
      expect(upToDate.hasUpdate, isFalse);
      expect(upToDate.error, isNull);
    });

    test('Mode 2: không có version.json -> tự quét tên tệp SemVer cao nhất theo HĐH', () async {
      const folderHtml = '''
      <div class="flip-entries">
        <div class="flip-entry" id="entry-OLD_LIN_0000000001"><div class="flip-entry-title">mxh-tu-dong_1.3.1_amd64.deb</div></div>
        <div class="flip-entry" id="entry-NEW_LIN_TAR_000002"><div class="flip-entry-title">mxh-tu-dong_1.5.0_linux_x64.tar.gz</div></div>
        <div class="flip-entry" id="entry-NEW_LIN_DEB_000003"><div class="flip-entry-title">mxh-tu-dong_1.5.0_amd64.deb</div></div>
        <div class="flip-entry" id="entry-NEW_WIN_ZIP_000004"><div class="flip-entry-title">MXH-Tu-Dong-Portable-Windows-x64-1.5.2.zip</div></div>
      </div>
      ''';

      final service = AppUpdateService.forTest(
        textFetcherOverride: (uri) async => (statusCode: 200, body: folderHtml, headers: <String, String>{}),
      );

      final linuxRes = await service.checkForUpdate(
        folderUrlOverride: AppUpdateService.defaultDriveFolderUrl,
        currentVersionOverride: '1.3.0',
        currentBuildOverride: 3,
        targetPlatformOverride: 'linux',
      );
      expect(linuxRes.hasUpdate, isTrue);
      expect(linuxRes.detectedFromManifest, isFalse);
      expect(linuxRes.latestVersion, '1.5.0');
      expect(linuxRes.assetFileName, 'mxh-tu-dong_1.5.0_amd64.deb');
      expect(linuxRes.packageKind, 'linux_deb');

      final winRes = await service.checkForUpdate(
        folderUrlOverride: AppUpdateService.defaultDriveFolderUrl,
        currentVersionOverride: '1.3.0',
        currentBuildOverride: 3,
        targetPlatformOverride: 'windows',
      );
      expect(winRes.hasUpdate, isTrue);
      expect(winRes.latestVersion, '1.5.2');
      expect(winRes.assetFileName, 'MXH-Tu-Dong-Portable-Windows-x64-1.5.2.zip');
      expect(winRes.packageKind, 'windows_portable');
    });

    test('Thư mục Google Drive trống trả về isEmptyFolder = true và không báo lỗi', () async {
      final service = AppUpdateService.forTest(
        textFetcherOverride: (uri) async => (
          statusCode: 200,
          body: '<html><body><div class="flip-entries"></div></body></html>',
          headers: <String, String>{},
        ),
      );

      final res = await service.checkForUpdate(
        folderUrlOverride: AppUpdateService.defaultDriveFolderUrl,
        currentVersionOverride: '1.3.0',
        currentBuildOverride: 3,
        targetPlatformOverride: 'linux',
      );
      expect(res.hasUpdate, isFalse);
      expect(res.isEmptyFolder, isTrue);
      expect(res.error, isNull);
    });
  });

  group('AppUpdateService - Google Drive Virus Scan Bypass & Streaming Download', () {
    test('extractGoogleDriveVirusConfirmUri và verifyDownloadedPackageMagicBytes hoạt động chính xác', () {
      const virusHtml = '''
      <html><body>
      <form id="download-form" action="https://drive.usercontent.google.com/download" method="get">
        <input type="hidden" name="id" value="1FileIdTest12345">
        <input type="hidden" name="export" value="download">
        <input type="hidden" name="confirm" value="t">
        <input type="hidden" name="uuid" value="abcd-1234-efgh">
      </form>
      </body></html>
      ''';

      final uri = AppUpdateService.extractGoogleDriveVirusConfirmUri(
        virusHtml,
        Uri.parse('https://drive.google.com/uc?id=1FileIdTest12345'),
      );
      expect(uri, isNotNull);
      expect(uri!.host, 'drive.usercontent.google.com');
      expect(uri.queryParameters['id'], '1FileIdTest12345');
      expect(uri.queryParameters['confirm'], 't');
      expect(uri.queryParameters['uuid'], 'abcd-1234-efgh');

      expect(AppUpdateService.verifyDownloadedPackageMagicBytes('app.exe', [0x4D, 0x5A, 0x90, 0x00]), isTrue);
      expect(AppUpdateService.verifyDownloadedPackageMagicBytes('app.zip', [0x50, 0x4B, 0x03, 0x04]), isTrue);
      expect(AppUpdateService.verifyDownloadedPackageMagicBytes('app.tar.gz', [0x1F, 0x8B, 0x08, 0x00]), isTrue);
      expect(
        AppUpdateService.verifyDownloadedPackageMagicBytes('app.deb', ascii.encode('!<arch>\ndebian-binary')),
        isTrue,
      );
      expect(
        AppUpdateService.verifyDownloadedPackageMagicBytes('app.exe', utf8.encode('<!DOCTYPE html><html>')),
        isFalse,
      );
    });

    test('downloadUpdatePackage vượt qua redirect + form cảnh báo virus + xác thực SHA-256 thành công', () async {
      // Tạo payload giả lập gói ZIP hợp lệ > 2KB
      final fakeZipBytes = <int>[0x50, 0x4B, 0x03, 0x04, ...List<int>.filled(4096, 0x42)];
      final expectedSha = sha256.convert(fakeZipBytes).toString();

      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));

      bool cookieSeenOnFinalStep = false;
      server.listen((HttpRequest req) async {
        if (req.uri.path == '/start') {
          req.response
            ..statusCode = HttpStatus.found
            ..cookies.add(Cookie('gd_token', 'verified_cookie_123'))
            ..headers.set(HttpHeaders.locationHeader, '/virus-warning')
            ..close();
          return;
        }
        if (req.uri.path == '/virus-warning') {
          final html = '''
          <html><body>
          <form id="download-form" action="http://127.0.0.1:${server.port}/actual-file" method="get">
            <input type="hidden" name="confirm" value="t">
            <input type="hidden" name="uuid" value="token-999">
          </form>
          </body></html>
          ''';
          req.response
            ..statusCode = HttpStatus.ok
            ..headers.contentType = ContentType.html
            ..write(html);
          await req.response.close();
          return;
        }
        if (req.uri.path == '/actual-file') {
          cookieSeenOnFinalStep = req.cookies.any((c) => c.name == 'gd_token' && c.value == 'verified_cookie_123');
          expect(req.uri.queryParameters['confirm'], 't');
          expect(req.uri.queryParameters['uuid'], 'token-999');
          req.response
            ..statusCode = HttpStatus.ok
            ..headers.contentType = ContentType('application', 'zip')
            ..contentLength = fakeZipBytes.length
            ..add(fakeZipBytes);
          await req.response.close();
          return;
        }
        req.response.statusCode = HttpStatus.notFound;
        await req.response.close();
      });

      final tempDir = await Directory.systemTemp.createTemp('mxh_update_test_');
      addTearDown(() {
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      });

      final service = AppUpdateService.forTest();
      final checkResult = AppUpdateCheckResult(
        hasUpdate: true,
        currentVersion: '1.3.0',
        currentBuildNumber: 3,
        latestVersion: '1.4.0',
        assetFileName: 'MXH-Tu-Dong-Portable-Windows-x64-1.4.0.zip',
        downloadUrl: 'http://127.0.0.1:${server.port}/start',
        packageKind: 'windows_portable',
        expectedSha256: expectedSha,
        driveFolderUrl: AppUpdateService.defaultDriveFolderUrl,
      );

      final progressEvents = <AppUpdateDownloadProgress>[];
      final file = await service.downloadUpdatePackage(
        checkResult,
        onProgress: progressEvents.add,
        targetDirectoryOverride: tempDir,
      );

      expect(cookieSeenOnFinalStep, isTrue);
      expect(file.existsSync(), isTrue);
      expect(await file.length(), fakeZipBytes.length);
      expect(progressEvents.isNotEmpty, isTrue);

      // Kiểm tra trường hợp SHA-256 sai -> phải hủy bỏ và ném lỗi
      final badShaResult = AppUpdateCheckResult(
        hasUpdate: true,
        currentVersion: '1.3.0',
        currentBuildNumber: 3,
        latestVersion: '1.4.1',
        assetFileName: 'MXH-Tu-Dong-Portable-Windows-x64-1.4.1.zip',
        downloadUrl: 'http://127.0.0.1:${server.port}/start',
        packageKind: 'windows_portable',
        expectedSha256: '0000000000000000000000000000000000000000000000000000000000000000',
        driveFolderUrl: AppUpdateService.defaultDriveFolderUrl,
      );
      await expectLater(
        () => service.downloadUpdatePackage(badShaResult, targetDirectoryOverride: tempDir),
        throwsA(isA<Exception>()),
      );
    });

    test('downloadNguoiDanDuongApk tải APK theo version.json, xác thực PK/SHA-256 và dùng lại cache', () async {
      final fakeApkBytes = <int>[0x50, 0x4B, 0x03, 0x04, ...List<int>.filled(4096, 0x55)];
      final expectedSha = sha256.convert(fakeApkBytes).toString();
      expect(AppUpdateService.verifyDownloadedPackageMagicBytes('nguoi-dan-duong-universal.apk', fakeApkBytes), isTrue);

      int downloadHits = 0;
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));

      server.listen((HttpRequest req) async {
        if (req.uri.path == '/apk') {
          downloadHits++;
          req.response
            ..statusCode = HttpStatus.ok
            ..headers.contentType = ContentType('application', 'vnd.android.package-archive')
            ..contentLength = fakeApkBytes.length
            ..add(fakeApkBytes);
          await req.response.close();
          return;
        }
        req.response.statusCode = HttpStatus.notFound;
        await req.response.close();
      });

      final folderHtml = '''
      <div class="flip-entries">
        <div class="flip-entry" id="entry-FILE_MANIFEST_APK01"><div class="flip-entry-title">version.json</div></div>
      </div>
      ''';
      final manifestJson = jsonEncode({
        'version': '1.3.1',
        'buildNumber': 4,
        'assets': {
          'android_clicker_apk': {
            'fileName': 'nguoi-dan-duong-universal.apk',
            'url': 'http://127.0.0.1:${server.port}/apk',
            'sha256': expectedSha,
          },
        },
      });

      final service = AppUpdateService.forTest(
        textFetcherOverride: (uri) async {
          if (uri.toString().contains('embeddedfolderview')) {
            return (statusCode: 200, body: folderHtml, headers: <String, String>{});
          }
          return (statusCode: 200, body: manifestJson, headers: <String, String>{});
        },
      );

      final cacheDir = await Directory.systemTemp.createTemp('mxh_apk_cache_test_');
      addTearDown(() {
        if (cacheDir.existsSync()) cacheDir.deleteSync(recursive: true);
      });

      final first = await service.downloadNguoiDanDuongApk(
        folderUrlOverride: AppUpdateService.defaultDriveFolderUrl,
        targetDirectoryOverride: cacheDir,
      );
      expect(first.existsSync(), isTrue);
      expect(await first.length(), fakeApkBytes.length);
      expect(downloadHits, 1);

      // Gọi lần 2 -> khớp SHA-256 trong cache -> không tải lại
      final second = await service.downloadNguoiDanDuongApk(
        folderUrlOverride: AppUpdateService.defaultDriveFolderUrl,
        targetDirectoryOverride: cacheDir,
      );
      expect(second.path, first.path);
      expect(downloadHits, 1);
    });
  });

  group('AppUpdateService - OS Install & Relaunch Scripts (Windows / Linux / macOS)', () {
    test('Windows 3-tier Setup & Portable scripts dùng UTF-16 LE BOM VBScript + CMD không PowerShell ẩn', () async {
      final tempDir = await Directory.systemTemp.createTemp('mxh_win_script_test_');
      addTearDown(() {
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      });

      final setupVbs = AppUpdateService.buildWindowsSetupVbsScript(
        targetPid: 4321,
        installerPath: r'C:\Users\Admin\.agent_mxh_auto\updates\1.3.4\MXH-Tu-Dong-Setup-x64-1.3.4.exe',
        exePath: r'C:\Program Files\Diễn viên MXH\agent_mxh_auto.exe',
        installDir: r'C:\Program Files\Diễn viên MXH',
        logFilePath: r'C:\Users\Admin\.agent_mxh_auto\updates\update-windows.log',
        readyMarkerPath: r'C:\Users\Admin\.agent_mxh_auto\updates\1.3.4\vbs_ready.ok',
        expectedVersion: '1.3.4',
        currentVersionStr: '1.3.3',
      );
      final vbsFile = File('${tempDir.path}/apply_setup_update.vbs');
      await AppUpdateService.writeUtf16LeBomFile(vbsFile, setupVbs);

      // Xác minh BOM UTF-16 LE (0xFF 0xFE) và giải mã đúng tiếng Việt Unicode + CRLF
      final rawBytes = await vbsFile.readAsBytes();
      expect(rawBytes.take(2).toList(), [0xFF, 0xFE]);
      final codeUnits = <int>[];
      for (int i = 2; i + 1 < rawBytes.length; i += 2) {
        codeUnits.add(rawBytes[i] | (rawBytes[i + 1] << 8));
      }
      final decoded = String.fromCharCodes(codeUnits);
      expect(decoded, contains('Option Explicit'));
      expect(decoded, contains(r'C:\Program Files\Diễn viên MXH'));
      expect(decoded, contains(AppUpdateService.windowsInnoUninstallKey));
      expect(decoded, contains('installerTmpName = "MXH-Tu-Dong-Setup-x64-1.3.4.tmp"'));
      expect(decoded, contains('exeName = "agent_mxh_auto.exe"'));
      expect(decoded, contains('WriteReadyMarker'));
      expect(decoded, contains(r'\data\app.so'));
      expect(decoded, contains('shellApp.ShellExecute installer, innoArgs, "", "runas", 1'));
      expect(decoded, contains('shellApp.ShellExecute installer, "", "", "open", 1'));
      expect(decoded, contains('shellApp.ShellExecute launchExe, "", launchDir, "open", 1'));
      expect(decoded.toLowerCase(), isNot(contains('powershell')));
      expect(decoded, contains('\r\n'));

      // Kiểm tra cân bằng khối lệnh VBScript cơ bản
      expect(RegExp(r'^\s*Sub\s+\w+', multiLine: true).allMatches(decoded).length,
          RegExp(r'^\s*End Sub\s*$', multiLine: true).allMatches(decoded).length);
      expect(RegExp(r'^\s*Function\s+\w+', multiLine: true).allMatches(decoded).length,
          RegExp(r'^\s*End Function\s*$', multiLine: true).allMatches(decoded).length);

      // Kiểm tra Tầng 2 CMD (conhost.exe --headless cmd.exe, KHÔNG PowerShell)
      final setupCmd = AppUpdateService.buildWindowsSetupCmdScript(
        targetPid: 4321,
        installerPath: r'C:\Users\Admin\.agent_mxh_auto\updates\1.3.4\MXH-Tu-Dong-Setup-x64-1.3.4.exe',
        exePath: r'C:\Program Files\Diễn viên MXH\agent_mxh_auto.exe',
        installDir: r'C:\Program Files\Diễn viên MXH',
        logFilePath: r'C:\Users\Admin\.agent_mxh_auto\updates\update-windows.log',
        readyMarkerPath: r'C:\Users\Admin\.agent_mxh_auto\updates\1.3.4\cmd_ready.ok',
        expectedVersion: '1.3.4',
        currentVersionStr: '1.3.3',
      );
      expect(setupCmd, contains('chcp 65001'));
      expect(setupCmd, contains('set "INSTALLER_TMP=MXH-Tu-Dong-Setup-x64-1.3.4.tmp"'));
      expect(setupCmd, contains('set "INNO_KEY=${AppUpdateService.windowsInnoUninstallKey}"'));
      expect(setupCmd, contains('start "" /wait "%INSTALLER%" /SILENT'));
      expect(setupCmd, contains(r'\data\app.so'));
      expect(setupCmd, contains('explorer.exe "%LAUNCH_EXE%"'));
      expect(setupCmd.toLowerCase(), isNot(contains('powershell')));

      // Kiểm tra Portable ZIP Tầng 1 (VBScript) và Tầng 2 (CMD)
      final portableVbs = AppUpdateService.buildWindowsPortableVbsScript(
        targetPid: 4321,
        sourceRootPath: r'C:\Users\Admin\.agent_mxh_auto\updates\1.3.4\staging_win',
        stagingDirPath: r'C:\Users\Admin\.agent_mxh_auto\updates\1.3.4\staging_win',
        currentAppDir: r'D:\Tools\Diễn viên MXH',
        exePath: r'D:\Tools\Diễn viên MXH\agent_mxh_auto.exe',
        logFilePath: r'C:\Users\Admin\.agent_mxh_auto\updates\update-windows.log',
        readyMarkerPath: r'C:\Users\Admin\.agent_mxh_auto\updates\1.3.4\vbs_port_ready.ok',
      );
      expect(portableVbs, contains('Option Explicit'));
      expect(portableVbs, contains(r'D:\Tools\Diễn viên MXH'));
      expect(portableVbs, contains('Sub CopyTree(srcDir, dstDir)'));
      expect(portableVbs, contains('WriteReadyMarker'));
      expect(portableVbs, contains('shellApp.ShellExecute exePath, "", currentAppDir, "open", 1'));
      expect(portableVbs.toLowerCase(), isNot(contains('powershell')));
      expect(RegExp(r'^\s*Sub\s+\w+', multiLine: true).allMatches(portableVbs).length,
          RegExp(r'^\s*End Sub\s*$', multiLine: true).allMatches(portableVbs).length);
      expect(RegExp(r'^\s*Function\s+\w+', multiLine: true).allMatches(portableVbs).length,
          RegExp(r'^\s*End Function\s*$', multiLine: true).allMatches(portableVbs).length);

      final portableCmd = AppUpdateService.buildWindowsPortableCmdScript(
        targetPid: 4321,
        sourceRootPath: r'C:\Users\Admin\.agent_mxh_auto\updates\1.3.4\staging_win',
        stagingDirPath: r'C:\Users\Admin\.agent_mxh_auto\updates\1.3.4\staging_win',
        currentAppDir: r'D:\Tools\Diễn viên MXH',
        exePath: r'D:\Tools\Diễn viên MXH\agent_mxh_auto.exe',
        logFilePath: r'C:\Users\Admin\.agent_mxh_auto\updates\update-windows.log',
        readyMarkerPath: r'C:\Users\Admin\.agent_mxh_auto\updates\1.3.4\cmd_port_ready.ok',
      );
      expect(portableCmd, contains('robocopy.exe'));
      expect(portableCmd, contains(r'D:\Tools\Diễn viên MXH'));
      expect(portableCmd.toLowerCase(), isNot(contains('powershell')));
    });

    test('Linux .deb và macOS .dmg/.zip update scripts hợp lệ cú pháp bash -n và giữ đúng phiên GUI', () async {
      final tempDir = await Directory.systemTemp.createTemp('mxh_unix_script_test_');
      addTearDown(() {
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      });

      final linuxScripts = AppUpdateService.buildLinuxDebUpdateScripts(
        targetPid: 9999,
        debPath: '/home/user/.agent_mxh_auto/updates/1.3.2/mxh-tu-dong_1.3.2_amd64.deb',
        rootScriptPath: '${tempDir.path}/apply_deb_root.sh',
        currentHome: '/home/user',
        fallbackExecPath: '/opt/mxh-tu-dong/agent_mxh_auto',
        logFilePath: '${tempDir.path}/update-linux.log',
      );
      final linRoot = File('${tempDir.path}/apply_deb_root.sh')..writeAsStringSync(linuxScripts.rootScript);
      final linUser = File('${tempDir.path}/apply_deb_update.sh')..writeAsStringSync(linuxScripts.userScript);

      expect(linuxScripts.userScript, contains('pkexec bash "\$ROOT_SH"'));
      expect(linuxScripts.userScript, contains('nohup /usr/bin/mxh-tu-dong'));
      expect(linuxScripts.userScript, isNot(contains('su - ')));

      final macScripts = AppUpdateService.buildMacOsUpdateScripts(
        targetPid: 8888,
        runningAppPath: '/Applications/Diễn viên MXH.app',
        targetAppPath: '/Applications/Diễn viên MXH.app',
        extractedAppPath: '/Users/u/.agent_mxh_auto/updates/1.3.2/staging_macos/Diễn viên MXH.app',
        stageDirPath: '/Users/u/.agent_mxh_auto/updates/1.3.2/staging_macos',
        archivePath: '/Users/u/.agent_mxh_auto/updates/1.3.2/MXH-Tu-Dong-macOS-1.3.2.dmg',
        rootScriptPath: '${tempDir.path}/apply_mac_root.sh',
        expectedVersion: '1.3.2',
        logFilePath: '${tempDir.path}/update-macos.log',
      );
      final macRoot = File('${tempDir.path}/apply_mac_root.sh')..writeAsStringSync(macScripts.rootScript);
      final macUser = File('${tempDir.path}/apply_mac_update.sh')..writeAsStringSync(macScripts.userScript);

      expect(macScripts.userScript, contains('/usr/bin/ditto'));
      expect(macScripts.userScript, contains('/usr/bin/xattr -cr'));
      expect(macScripts.userScript, contains('/usr/bin/codesign --force --deep --sign -'));
      expect(macScripts.userScript, contains('with administrator privileges'));
      expect(macScripts.userScript, contains('/usr/bin/open -n "\$TARGET_APP"'));

      if (!Platform.isWindows) {
        for (final f in [linRoot, linUser, macRoot, macUser]) {
          final check = await Process.run('bash', ['-n', f.path]);
          expect(check.exitCode, 0, reason: 'bash -n failed for ${f.path}: ${check.stderr}');
        }
      }
    });
  });
}
