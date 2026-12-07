import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:archive/archive.dart';
import 'package:http/http.dart' as http;
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;
import 'package:xml/xml.dart';
import '../../models/clicker_knowledge_model.dart';
import 'adb_manager_service.dart';
import 'database_service.dart';
import 'local_config_service.dart';
import 'smart_autoclicker_service.dart';

typedef RawAdbRunner = Future<ProcessResult> Function(
  String executable,
  List<String> arguments, {
  bool binaryStdout,
});

typedef AiUiClassifier = Future<Map<String, dynamic>?> Function({
  required String platformName,
  required String packageName,
  required List<Map<String, dynamic>> compactNodes,
});

class SocialPlatformSpec {
  final String id; // 'facebook' | 'tiktok' | 'youtube' | 'instagram' | 'custom'
  final String displayName;
  final List<String> candidatePackages;
  final String defaultScenarioName;
  final int postLikePauseMs;
  final int settlePauseMs;
  final int fallbackScrollTimerMs;
  final int watchVideoDwellMs;
  final int viewPhotoDwellMs;
  final double swipeStartYRatio;
  final double swipeEndYRatio;

  bool get supportsTapOpenPhoto => id == 'facebook' || id == 'instagram';

  const SocialPlatformSpec({
    required this.id,
    required this.displayName,
    required this.candidatePackages,
    required this.defaultScenarioName,
    this.postLikePauseMs = 1100,
    this.settlePauseMs = 1600,
    this.fallbackScrollTimerMs = 4500,
    this.watchVideoDwellMs = 8500,
    this.viewPhotoDwellMs = 3500,
    this.swipeStartYRatio = 0.77,
    this.swipeEndYRatio = 0.27,
  });

  static const SocialPlatformSpec facebook = SocialPlatformSpec(
    id: 'facebook',
    displayName: 'Facebook',
    candidatePackages: ['com.facebook.katana', 'com.facebook.lite'],
    defaultScenarioName: 'Facebook Smart Like',
    postLikePauseMs: 1100,
    settlePauseMs: 1600,
    fallbackScrollTimerMs: 4500,
    watchVideoDwellMs: 8500,
    viewPhotoDwellMs: 3500,
    swipeStartYRatio: 0.77,
    swipeEndYRatio: 0.27,
  );

  static const SocialPlatformSpec tiktok = SocialPlatformSpec(
    id: 'tiktok',
    displayName: 'TikTok',
    candidatePackages: ['com.zhiliaoapp.musically', 'com.ss.android.ugc.trill'],
    defaultScenarioName: 'TikTok Smart Like',
    postLikePauseMs: 1800,
    settlePauseMs: 1200,
    fallbackScrollTimerMs: 7500,
    watchVideoDwellMs: 11000,
    viewPhotoDwellMs: 3200,
    swipeStartYRatio: 0.78,
    swipeEndYRatio: 0.22,
  );

  static const SocialPlatformSpec youtube = SocialPlatformSpec(
    id: 'youtube',
    displayName: 'YouTube',
    candidatePackages: ['com.google.android.youtube'],
    defaultScenarioName: 'YouTube Smart Like',
    postLikePauseMs: 1400,
    settlePauseMs: 1400,
    fallbackScrollTimerMs: 7000,
    watchVideoDwellMs: 10000,
    viewPhotoDwellMs: 3200,
    swipeStartYRatio: 0.76,
    swipeEndYRatio: 0.24,
  );

  static const SocialPlatformSpec instagram = SocialPlatformSpec(
    id: 'instagram',
    displayName: 'Instagram',
    candidatePackages: ['com.instagram.android'],
    defaultScenarioName: 'Instagram Smart Like',
    postLikePauseMs: 1200,
    settlePauseMs: 1500,
    fallbackScrollTimerMs: 5500,
    watchVideoDwellMs: 8000,
    viewPhotoDwellMs: 3500,
    swipeStartYRatio: 0.76,
    swipeEndYRatio: 0.26,
  );

  static const List<SocialPlatformSpec> presets = [
    facebook,
    tiktok,
    youtube,
    instagram,
  ];

  static SocialPlatformSpec resolve({String? platformOrHint, String? packageName}) {
    final hint = '${platformOrHint ?? ''} ${packageName ?? ''}'.toLowerCase();
    if (hint.contains('tiktok') || hint.contains('musically') || hint.contains('ugc.trill')) {
      return tiktok;
    }
    if (hint.contains('youtube')) {
      return youtube;
    }
    if (hint.contains('instagram')) {
      return instagram;
    }
    if (hint.contains('facebook') || hint.contains('katana') || hint.contains('fb.')) {
      return facebook;
    }
    final cleanPkg = packageName?.trim() ?? '';
    final rawHint = platformOrHint?.trim() ?? '';
    String cleanId = 'custom';
    if (cleanPkg.isNotEmpty) {
      final segments = cleanPkg
          .split('.')
          .map((s) => s.toLowerCase().replaceAll(RegExp(r'[^a-z0-9_]+'), ''))
          .where((s) => s.isNotEmpty)
          .toList();
      const genericSegments = {
        'com',
        'org',
        'net',
        'io',
        'co',
        'app',
        'android',
        'mobile',
        'client',
        'vn',
        'sg',
        'th',
        'id',
        'my',
        'ph',
        'us',
        'uk',
        'jp',
        'kr',
        'cn',
        'tw',
        'global',
        'lite',
        'pro',
        'main',
        'release',
        'debug',
      };
      cleanId = segments.reversed.firstWhere(
        (s) => !genericSegments.contains(s) && s.length > 2,
        orElse: () => segments.reversed.firstWhere(
          (s) => !genericSegments.contains(s),
          orElse: () => segments.isNotEmpty ? segments.last : 'custom',
        ),
      );
    } else if (RegExp(r'^[a-zA-Z0-9_-]{2,32}$').hasMatch(rawHint)) {
      cleanId = rawHint.toLowerCase();
    }
    return SocialPlatformSpec(
      id: cleanId,
      displayName: cleanPkg.isNotEmpty ? cleanPkg : cleanId,
      candidatePackages: cleanPkg.isNotEmpty ? [cleanPkg] : const [],
      defaultScenarioName: '${cleanId.toUpperCase()} Smart Auto',
    );
  }
}

class DiscoveredUiCandidate {
  final String role; // 'like' | 'dismiss_popup' | 'skip_ad'
  final String label;
  final int left;
  final int top;
  final int right;
  final int bottom;
  final String sampleText;
  final int score;

  const DiscoveredUiCandidate({
    required this.role,
    required this.label,
    required this.left,
    required this.top,
    required this.right,
    required this.bottom,
    required this.sampleText,
    required this.score,
  });

  int get width => right - left;
  int get height => bottom - top;
}

class UiXmlAnalysisResult {
  final List<DiscoveredUiCandidate> candidates;
  final String detectedLanguage; // 'en' | 'vi' | 'unknown'
  final bool looksLikeLoginScreen;

  const UiXmlAnalysisResult({
    required this.candidates,
    required this.detectedLanguage,
    required this.looksLikeLoginScreen,
  });
}

class SmartScenarioLearnResult {
  final bool success;
  final ClickerLearnedKnowledge? knowledge;
  final bool importedToDevice;
  final String message;

  const SmartScenarioLearnResult({
    required this.success,
    this.knowledge,
    this.importedToDevice = false,
    required this.message,
  });
}

class LiveSelfLearnResult {
  final bool learned;
  final int addedOrUpdatedCount;
  final List<String> learnedLabels;
  final String? scenarioZipPath;
  final ClickerLearnedKnowledge? knowledge;
  final String? message;

  const LiveSelfLearnResult({
    required this.learned,
    this.addedOrUpdatedCount = 0,
    this.learnedLabels = const [],
    this.scenarioZipPath,
    this.knowledge,
    this.message,
  });
}

/// Động cơ tự học giao diện (UI XML + Screenshot) và tự biên dịch gói kịch bản Smart-AutoClicker (v25 .zip)
/// cho Facebook, TikTok, YouTube, Instagram và các ứng dụng Android khác, kèm lưu kho tri thức & nhật ký SQLite.
class SmartScenarioBuilderService {
  final AdbManagerService _adbManager;
  final DatabaseService _dbService;
  final SmartAutoClickerService _clickerService;
  final LocalConfigService _configService;
  final RawAdbRunner _runRawAdb;
  final AiUiClassifier? _aiUiClassifierOverride;
  final String? _libraryRootOverride;

  SmartScenarioBuilderService({
    AdbManagerService? adbManager,
    DatabaseService? dbService,
    SmartAutoClickerService? clickerService,
    LocalConfigService? configService,
    RawAdbRunner? rawAdbRunner,
    AiUiClassifier? aiUiClassifierOverride,
    String? libraryRootOverride,
  })  : _adbManager = adbManager ?? AdbManagerService(),
        _dbService = dbService ?? DatabaseService(),
        _clickerService = clickerService ?? SmartAutoClickerService(),
        _configService = configService ?? LocalConfigService(),
        _runRawAdb = rawAdbRunner ?? _defaultRawAdbRunner,
        _aiUiClassifierOverride = aiUiClassifierOverride,
        _libraryRootOverride = libraryRootOverride;

  static Future<ProcessResult> _defaultRawAdbRunner(
    String executable,
    List<String> arguments, {
    bool binaryStdout = false,
  }) {
    return Process.run(
      executable,
      arguments,
      runInShell: false,
      stdoutEncoding: binaryStdout ? null : systemEncoding,
    );
  }

  Directory resolveLibraryDirectory() {
    final baseDir = (_libraryRootOverride != null && _libraryRootOverride!.trim().isNotEmpty)
        ? _libraryRootOverride!.trim()
        : p.join(DatabaseService.resolveDefaultDataDir(), 'clicker_library');
    final dir = Directory(baseDir);
    if (!dir.existsSync()) {
      dir.createSync(recursive: true);
    }
    return dir;
  }

  static final RegExp _boundsRegex = RegExp(r'\[(\d+),(\d+)\]\[(\d+),(\d+)\]');

  /// Rút gọn danh sách node UI có thể tương tác từ `uiautomator dump` để gửi cho AI nhận diện chính xác nút chức năng.
  static List<Map<String, dynamic>> extractCompactUiNodes({
    required String xmlContent,
    required int screenWidth,
    required int screenHeight,
    int maxNodes = 65,
  }) {
    if (xmlContent.trim().isEmpty) return const [];
    XmlDocument doc;
    try {
      doc = XmlDocument.parse(xmlContent);
    } catch (_) {
      return const [];
    }

    final nodes = <Map<String, dynamic>>[];
    final topSafe = (screenHeight * 0.03).round();
    final bottomSafe = (screenHeight * 0.97).round();

    for (final node in doc.findAllElements('node')) {
      if (nodes.length >= maxNodes) break;
      final text = (node.getAttribute('text') ?? '').trim();
      final desc = (node.getAttribute('content-desc') ?? '').trim();
      final resIdRaw = (node.getAttribute('resource-id') ?? '').trim();
      final resIdShort = resIdRaw.contains('/') ? resIdRaw.split('/').last : resIdRaw;
      final clickable = (node.getAttribute('clickable') ?? '').toLowerCase() == 'true';
      final selected = (node.getAttribute('selected') ?? '').toLowerCase() == 'true';
      final boundsStr = node.getAttribute('bounds') ?? '';

      if (text.isEmpty && desc.isEmpty && !clickable) continue;

      final match = _boundsRegex.firstMatch(boundsStr);
      if (match == null) continue;
      final left = int.parse(match.group(1)!);
      final top = int.parse(match.group(2)!);
      final right = int.parse(match.group(3)!);
      final bottom = int.parse(match.group(4)!);
      final w = right - left;
      final h = bottom - top;
      if (w < 24 || h < 24 || top < topSafe || bottom > bottomSafe) continue;

      nodes.add({
        'i': nodes.length,
        if (text.isNotEmpty) 't': text.length > 60 ? text.substring(0, 60) : text,
        if (desc.isNotEmpty) 'd': desc.length > 80 ? desc.substring(0, 80) : desc,
        if (resIdShort.isNotEmpty) 'r': resIdShort,
        'b': [left, top, right, bottom],
        if (selected) 's': true,
      });
    }
    return nodes;
  }

  /// Nhờ AI phân tích danh sách node UI đã rút gọn để tìm chính xác nút Like chưa bấm, nút đóng popup và ngôn ngữ app
  /// (đặc biệt hữu ích cho app mới, giao diện đổi layout hoặc app tùy chỉnh).
  Future<UiXmlAnalysisResult?> analyzeUiWithAi({
    required String xmlContent,
    required String platformName,
    required String packageName,
    required int screenWidth,
    required int screenHeight,
  }) async {
    final compactNodes = extractCompactUiNodes(
      xmlContent: xmlContent,
      screenWidth: screenWidth,
      screenHeight: screenHeight,
    );
    if (compactNodes.isEmpty) return null;

    Map<String, dynamic>? aiJson;
    final override = _aiUiClassifierOverride;
    if (override != null) {
      aiJson = await override(
        platformName: platformName,
        packageName: packageName,
        compactNodes: compactNodes,
      );
    } else {
      aiJson = await _callConfiguredAiClassifier(
        platformName: platformName,
        packageName: packageName,
        compactNodes: compactNodes,
      );
    }
    if (aiJson == null) return null;

    final candidates = <DiscoveredUiCandidate>[];

    void addByIndex(dynamic rawIdx, String role, String defaultLabel, int score) {
      final idx = rawIdx is num ? rawIdx.toInt() : int.tryParse(rawIdx?.toString() ?? '');
      if (idx == null || idx < 0 || idx >= compactNodes.length) return;
      final node = compactNodes[idx];
      if (role == 'like' && node['s'] == true) return;
      final b = node['b'] as List<dynamic>?;
      if (b == null || b.length != 4) return;
      final labelText = (node['t'] ?? node['d'] ?? node['r'] ?? defaultLabel).toString();
      candidates.add(DiscoveredUiCandidate(
        role: role,
        label: '$defaultLabel (AI: $labelText)',
        left: (b[0] as num).toInt(),
        top: (b[1] as num).toInt(),
        right: (b[2] as num).toInt(),
        bottom: (b[3] as num).toInt(),
        sampleText: labelText,
        score: score,
      ));
    }

    addByIndex(aiJson['like_index'], 'like', 'Nút Like chưa bấm', 115);
    addByIndex(aiJson['comment_index'], 'comment', 'Nút Bình luận', 105);
    addByIndex(aiJson['follow_index'], 'subscribe', 'Nút Theo dõi / Đăng ký', 105);
    addByIndex(aiJson['skip_ad_index'], 'skip_ad', 'Bỏ qua quảng cáo', 100);
    addByIndex(aiJson['dismiss_index'], 'dismiss_popup', 'Đóng popup', 90);

    final rawLang = aiJson['language']?.toString().trim().toLowerCase() ?? 'unknown';
    final lang = (rawLang == 'vi' || rawLang == 'en') ? rawLang : 'unknown';
    final looksLikeLogin = aiJson['looks_like_login'] == true;

    return UiXmlAnalysisResult(
      candidates: candidates,
      detectedLanguage: lang,
      looksLikeLoginScreen: looksLikeLogin,
    );
  }

  Future<Map<String, dynamic>?> _callConfiguredAiClassifier({
    required String platformName,
    required String packageName,
    required List<Map<String, dynamic>> compactNodes,
  }) async {
    try {
      final cfg = await _configService.loadConfig();
      final apiKey = cfg['proxy_api_key']?.toString().trim() ?? '';
      final rawBase = cfg['proxy_base_url']?.toString().trim() ?? '';
      final model = cfg['ai_model']?.toString().trim() ?? 'glm-5.3';
      if (apiKey.isEmpty || rawBase.isEmpty) return null;

      final baseUrl = rawBase.endsWith('/') ? rawBase.substring(0, rawBase.length - 1) : rawBase;
      final prompt = '''
Bạn đang phân tích cây UI Android của ứng dụng $platformName ($packageName) để dạy cho Smart-AutoClicker.
Danh sách node rút gọn (i=index, t=text, d=content-desc, r=resource-id, b=[left,top,right,bottom], s=selected):
${jsonEncode(compactNodes)}

Hãy trả về DUY NHẤT một JSON object hợp lệ (không markdown, không giải thích thêm):
{
  "like_index": <int hoặc null: chỉ chọn nút Like/Thích/Tim CHƯA bấm (s != true), tuyệt đối không chọn nút đã Like/Dislike>,
  "comment_index": <int hoặc null: nút mở khung Bình luận/Comment nếu có>,
  "follow_index": <int hoặc null: nút Follow/Theo dõi/Subscribe/Đăng ký CHƯA bấm nếu có>,
  "dismiss_index": <int hoặc null: nút đóng popup/Not now/Lúc khác/Skip nếu có>,
  "skip_ad_index": <int hoặc null: nút bỏ qua quảng cáo nếu có>,
  "looks_like_login": <true/false: màn hình hiện tại có phải màn hình đăng nhập không>,
  "language": <"vi" | "en" | "unknown">,
  "reasoning": "<mô tả ngắn gọn tiếng Việt>"
}
''';

      final resp = await http
          .post(
            Uri.parse('$baseUrl/chat/completions'),
            headers: {
              'Content-Type': 'application/json',
              'Accept': 'application/json',
              'Authorization': 'Bearer $apiKey',
            },
            body: jsonEncode({
              'model': model,
              'temperature': 0.1,
              'max_tokens': 300,
              'messages': [
                {'role': 'system', 'content': 'Trả về duy nhất JSON hợp lệ.'},
                {'role': 'user', 'content': prompt},
              ],
            }),
          )
          .timeout(const Duration(seconds: 18));

      if (resp.statusCode != 200) return null;
      final body = jsonDecode(resp.body);
      final choices = body['choices'] as List<dynamic>?;
      if (choices == null || choices.isEmpty) return null;
      final content = choices.first['message']?['content']?.toString().trim() ?? '';
      if (content.isEmpty) return null;

      final start = content.indexOf('{');
      final end = content.lastIndexOf('}');
      if (start == -1 || end <= start) return null;
      final parsed = jsonDecode(content.substring(start, end + 1));
      if (parsed is Map<String, dynamic>) return parsed;
      if (parsed is Map) return Map<String, dynamic>.from(parsed);
      return null;
    } catch (_) {
      return null;
    }
  }

  /// Phân tích cây UI XML (`uiautomator dump`) để tự phát hiện nút Like chưa bấm, nút đóng popup và ngôn ngữ app.
  static UiXmlAnalysisResult analyzeUiXml({
    required String xmlContent,
    required String platformId,
    required int screenWidth,
    required int screenHeight,
  }) {
    if (xmlContent.trim().isEmpty) {
      return const UiXmlAnalysisResult(
        candidates: [],
        detectedLanguage: 'unknown',
        looksLikeLoginScreen: false,
      );
    }

    XmlDocument doc;
    try {
      doc = XmlDocument.parse(xmlContent);
    } catch (_) {
      return const UiXmlAnalysisResult(
        candidates: [],
        detectedLanguage: 'unknown',
        looksLikeLoginScreen: false,
      );
    }

    final candidates = <DiscoveredUiCandidate>[];
    int viHits = 0;
    int enHits = 0;
    int loginHits = 0;
    bool hasFeedSignals = false;

    final topSafe = (screenHeight * 0.04).round();
    final bottomSafe = (screenHeight * 0.96).round();

    for (final node in doc.findAllElements('node')) {
      final text = (node.getAttribute('text') ?? '').trim();
      final desc = (node.getAttribute('content-desc') ?? '').trim();
      final textLower = text.toLowerCase();
      final descLower = desc.toLowerCase();
      final resId = (node.getAttribute('resource-id') ?? '').trim().toLowerCase();
      final selected = (node.getAttribute('selected') ?? '').toLowerCase() == 'true';
      final checked = (node.getAttribute('checked') ?? '').toLowerCase() == 'true';
      final boundsStr = node.getAttribute('bounds') ?? '';

      final primaryLabel = text.isNotEmpty ? text : desc;
      final combined = (text.isNotEmpty && desc.isNotEmpty && textLower != descLower)
          ? '$text $desc'
          : primaryLabel;
      final lower = combined.toLowerCase();

      bool exactAny(Set<String> set) =>
          (textLower.isNotEmpty && set.contains(textLower)) ||
          (descLower.isNotEmpty && set.contains(descLower));

      bool startsWithAny(List<String> prefixes) => prefixes.any(
            (p) => textLower.startsWith(p) || descLower.startsWith(p),
          );

      if (lower.contains('thích') ||
          lower.contains('bình luận') ||
          lower.contains('chia sẻ') ||
          lower.contains('bỏ qua') ||
          lower.contains('đăng nhập')) {
        viHits++;
      }
      if (lower.contains('like') ||
          lower.contains('comment') ||
          lower.contains('share') ||
          lower.contains('not now') ||
          lower.contains('log in')) {
        enHits++;
      }

      if (lower.contains('comment') ||
          lower.contains('bình luận') ||
          lower.contains('share') ||
          lower.contains('chia sẻ')) {
        hasFeedSignals = true;
      }

      if (exactAny(const {'log in', 'login', 'đăng nhập'}) ||
          lower.contains('create new account') ||
          lower.contains('tạo tài khoản mới') ||
          lower.contains('forgot password') ||
          lower.contains('quên mật khẩu')) {
        loginHits++;
      }

      final match = _boundsRegex.firstMatch(boundsStr);
      if (match == null) continue;
      final left = int.parse(match.group(1)!);
      final top = int.parse(match.group(2)!);
      final right = int.parse(match.group(3)!);
      final bottom = int.parse(match.group(4)!);
      final w = right - left;
      final h = bottom - top;

      if (w < 28 || h < 28 || top < topSafe || bottom > bottomSafe) continue;

      // 1. Nhận diện nút bỏ qua / đóng quảng cáo / nút Close (X) trên mọi phần mềm
      final isClearInputBtn = lower.contains('clear') ||
          lower.contains('xóa') ||
          lower.contains('hide post') ||
          lower.contains('ẩn bài viết');
      final isSkipAd = !isClearInputBtn &&
          (exactAny(const {
                'skip ad',
                'skip ads',
                'bỏ qua quảng cáo',
                'bỏ qua',
                'close ad',
                'đóng quảng cáo',
                'hide ad',
                'ẩn quảng cáo',
                'dismiss ad',
              }) ||
              resId.contains('ad_close') ||
              resId.contains('close_ad') ||
              resId.contains('mraid_close') ||
              resId.contains('interstitial_close'));
      final isTopCloseX = !isClearInputBtn &&
          top <= (screenHeight * 0.28) &&
          w <= 240 &&
          h <= 240 &&
          (exactAny(const {
                'x',
                '✕',
                '×',
                '✖',
                '╳',
                'close',
                'đóng',
                'close button',
                'nút đóng',
                'close dialog',
                'đóng hộp thoại',
                'close popup',
              }) ||
              resId.contains('close_btn') ||
              resId.contains('btn_close') ||
              resId.contains('close_button') ||
              resId.contains('ic_close') ||
              resId.contains('iab_close'));
      final isDismissPopup = !isClearInputBtn &&
          (isTopCloseX ||
              exactAny(const {
                'not now',
                'lúc khác',
                'no thanks',
                'không, cảm ơn',
                'dismiss',
                'skip',
                'allow',
                'cho phép',
              }));

      if ((isSkipAd || isDismissPopup) && w < (screenWidth * 0.65) && h < 240) {
        candidates.add(DiscoveredUiCandidate(
          role: (isSkipAd || isTopCloseX) ? 'skip_ad' : 'dismiss_popup',
          label: isSkipAd
              ? 'Bỏ qua quảng cáo'
              : (isTopCloseX ? 'Đóng quảng cáo (Close/X)' : 'Đóng popup ($primaryLabel)'),
          left: left,
          top: top,
          right: right,
          bottom: bottom,
          sampleText: primaryLabel,
          score: isSkipAd ? 98 : (isTopCloseX ? 92 : 80),
        ));
        continue;
      }

      // 2. Nhận diện nút Like / Thả tim CHƯA BẤM
      if (selected || checked) continue;
      final isYoutubeLikeHint = platformId == 'youtube' &&
          (startsWithAny(const ['like this video', 'thích video']) ||
              resId.contains('like_button') ||
              resId.contains('reel_like') ||
              resId.contains('reel_dyn_like'));
      if (lower.contains('dislike') ||
          lower.contains('không thích') ||
          lower.contains('unlike') ||
          lower.contains('bỏ thích') ||
          lower.contains('đã thích') ||
          lower.contains('liked by') ||
          (!isYoutubeLikeHint && (lower.contains('and others') || lower.contains('người khác')))) {
        continue;
      }

      int likeScore = 0;
      if (platformId == 'facebook') {
        final isFbLike = startsWithAny(const ['like button', 'nút thích']) ||
            exactAny(const {'like', 'thích'});
        if (isFbLike && w <= (screenWidth * 0.45) && h <= 180 && left < (screenWidth * 0.4)) {
          likeScore = startsWithAny(const ['like button', 'nút thích']) ? 100 : 90;
        }
      } else if (platformId == 'tiktok') {
        final isTtLike = lower.contains('like video') ||
            startsWithAny(const ['like', 'thích']) ||
            lower.contains('thích video') ||
            exactAny(const {'thích', 'like'}) ||
            lower.contains('thả tim') ||
            resId.contains('digg');
        if (isTtLike && w <= (screenWidth * 0.35) && h <= 220) {
          likeScore = (left > screenWidth * 0.6 || resId.contains('digg')) ? 100 : 85;
        }
      } else if (platformId == 'youtube') {
        final isYtLike = isYoutubeLikeHint ||
            exactAny(const {'like', 'thích'});
        if (isYtLike && w <= (screenWidth * 0.45) && h <= 220) {
          likeScore = (left > screenWidth * 0.6 || isYoutubeLikeHint) ? 100 : 92;
        }
      } else {
        final isGenericLike = exactAny(const {'like', 'thích'}) ||
            startsWithAny(const ['like button', 'like ']) ||
            resId.contains('row_feed_button_like') ||
            resId.contains('like_button');
        if (isGenericLike && w <= (screenWidth * 0.45) && h <= 180) {
          likeScore = 90;
        }
      }

      if (likeScore > 0) {
        // Ưu tiên nút ở vùng giữa màn hình để tránh bị thanh trên/dưới cắt
        if (top > screenHeight * 0.22 && bottom < screenHeight * 0.90) {
          likeScore += 10;
        }
        candidates.add(DiscoveredUiCandidate(
          role: 'like',
          label: 'Nút Like chưa bấm (${combined.isEmpty ? resId : combined})',
          left: left,
          top: top,
          right: right,
          bottom: bottom,
          sampleText: combined.isNotEmpty ? combined : resId,
          score: likeScore,
        ));
        continue;
      }

      // 3. Nhận diện nút Bình luận / Comment
      final isYtShortsComment = platformId == 'youtube' &&
          ((descLower.startsWith('view ') && descLower.contains('comment')) ||
              (descLower.startsWith('xem ') && descLower.contains('bình luận')) ||
              resId.contains('reel_comment') ||
              resId.contains('comments_button') ||
              resId.contains('reel_dyn_comment'));
      final isCommentBtn = exactAny(const {'comment', 'comments', 'bình luận'}) ||
          startsWithAny(const ['comment button', 'nút bình luận', 'read or add comments', 'bình luận']) ||
          isYtShortsComment ||
          resId.contains('comment_button') ||
          resId.contains('row_feed_button_comment') ||
          (platformId == 'tiktok' && resId.contains('comment'));
      if (isCommentBtn && w <= (screenWidth * 0.45) && h <= 220) {
        candidates.add(DiscoveredUiCandidate(
          role: 'comment',
          label: 'Nút Bình luận (${combined.isEmpty ? resId : combined})',
          left: left,
          top: top,
          right: right,
          bottom: bottom,
          sampleText: combined.isNotEmpty ? combined : resId,
          score: 90,
        ));
        continue;
      }

      // 4. Nhận diện nút Follow / Theo dõi / Subscribe / Đăng ký CHƯA bấm
      final isAlreadyFollowing = lower.contains('following') ||
          lower.contains('đang theo dõi') ||
          lower.contains('subscribed') ||
          lower.contains('đã đăng ký') ||
          lower.contains('unfollow') ||
          lower.contains('bỏ theo dõi') ||
          lower.contains('hủy đăng ký') ||
          lower.contains('tạo tài khoản') ||
          lower.contains('sign up');
      if (!isAlreadyFollowing) {
        final isFollowBtn = exactAny(const {'follow', 'theo dõi', 'subscribe', 'đăng ký'}) ||
            startsWithAny(const ['subscribe to ', 'follow ', 'theo dõi ', 'đăng ký ']) ||
            resId.contains('follow_button') ||
            resId.contains('subscribe_button');
        if (isFollowBtn && w <= (screenWidth * 0.50) && h <= 180) {
          candidates.add(DiscoveredUiCandidate(
            role: 'subscribe',
            label: 'Nút Theo dõi / Đăng ký (${combined.isEmpty ? resId : combined})',
            left: left,
            top: top,
            right: right,
            bottom: bottom,
            sampleText: combined.isNotEmpty ? combined : resId,
            score: 88,
          ));
        }
      }
    }

    candidates.sort((a, b) => b.score.compareTo(a.score));

    final lang = viHits > enHits ? 'vi' : (enHits > 0 ? 'en' : 'unknown');
    final looksLikeLogin = !hasFeedSignals && loginHits >= 2;

    return UiXmlAnalysisResult(
      candidates: candidates,
      detectedLanguage: lang,
      looksLikeLoginScreen: looksLikeLogin,
    );
  }

  /// Tìm nút đóng các hộp thoại / popup cản đường (xin quyền thông báo Android, popup onboarding,
  /// Form quảng cáo Lead Gen / Instant Form của Facebook/Meta, hộp thoại "Rời khỏi biểu mẫu?", trình duyệt quảng cáo trong app).
  /// Trả về tọa độ tâm nút cần bấm nếu có nút đóng rõ ràng, ngược lại trả `null`.
  static ({int cx, int cy, String label})? findBlockingPopupButtonInXml({
    required String xmlContent,
    required int screenWidth,
    required int screenHeight,
  }) {
    final action = detectBlockingOverlayOrAdFormInXml(
      xmlContent: xmlContent,
      screenWidth: screenWidth,
      screenHeight: screenHeight,
    );
    if (action == null || action.cx == null || action.cy == null) return null;
    return (cx: action.cx!, cy: action.cy!, label: action.label);
  }

  /// Phát hiện màn hình đang bị chặn bởi:
  /// 1) Hộp thoại xin quyền Android / popup thông báo / onboarding ("Not now", "Lúc khác", "Không cho phép"...)
  /// 2) Form quảng cáo Facebook / Meta Lead Ad Form ("Suggested answers", "Generated by AI from Meta",
  ///    "Nhập câu trả lời của bạn", "Continue/Tiếp tục" kèm nút X đóng ở góc trên, hoặc hộp thoại xác nhận "Rời khỏi biểu mẫu?")
  /// 3) Trình duyệt quảng cáo trong ứng dụng (In-App Browser / WebView quảng cáo)
  ///
  /// Trả về:
  /// - `cx, cy`: tọa độ nút đóng cần chạm (ưu tiên bấm nút X / Rời khỏi / Không cho phép)
  /// - `pressBack`: `true` nếu xác nhận đang kẹt trong Form quảng cáo / In-App Browser nhưng không tìm được nút X có nhãn -> nhấn BACK thoát
  /// - `isAdForm`: `true` nếu là Form quảng cáo / trình duyệt quảng cáo (nên vuốt bỏ qua bài quảng cáo sau khi đóng)
  /// - `foregroundPackage`: package chính đang hiển thị trên cây UI (dùng phát hiện bị quảng cáo đá sang Chrome / Play Store)
  static ({
    int? cx,
    int? cy,
    int? left,
    int? top,
    int? right,
    int? bottom,
    bool pressBack,
    bool isAdForm,
    String label,
    String reason,
    String? foregroundPackage,
  })? detectBlockingOverlayOrAdFormInXml({
    required String xmlContent,
    required int screenWidth,
    required int screenHeight,
  }) {
    final idx = xmlContent.indexOf('<hierarchy');
    if (idx < 0) return null;
    XmlDocument doc;
    try {
      doc = XmlDocument.parse(xmlContent.substring(idx));
    } catch (_) {
      return null;
    }

    final lowerAll = xmlContent.toLowerCase();
    final isPermissionDialog = lowerAll.contains('permissioncontroller') ||
        lowerAll.contains('send you notifications') ||
        lowerAll.contains('gửi thông báo') ||
        lowerAll.contains('permission_deny_button') ||
        lowerAll.contains('permission_allow_button') ||
        lowerAll.contains('turn on notifications') ||
        lowerAll.contains('bật thông báo');

    // Thu thập thống kê package & tín hiệu màn hình (phân biệt Feed bình thường vs Lead Ad Form / In-App Browser / Popup quảng cáo có nút Close/X)
    final pkgCounts = <String, int>{};
    bool hasFeedLike = false;
    bool hasFeedComment = false;
    bool hasFeedShare = false;
    bool hasContinueBottomBtn = false;
    bool hasEditableAnswerBox = false;
    bool hasSuggestedAnswersSignal = false;
    bool hasLeadFormKeyword = false;
    bool hasLeaveFormConfirm = false;
    bool hasInAppBrowserSignal = false;
    bool hasCommentSheetOpen = false;
    bool hasAdSignal = false;

    for (final node in doc.findAllElements('node')) {
      final pkg = (node.getAttribute('package') ?? '').trim().toLowerCase();
      if (pkg.isNotEmpty &&
          !pkg.contains('systemui') &&
          !pkg.contains('smartautoclicker') &&
          !pkg.contains('inputmethod') &&
          !pkg.contains('adbkeyboard')) {
        pkgCounts[pkg] = (pkgCounts[pkg] ?? 0) + 1;
      }

      final text = (node.getAttribute('text') ?? '').trim();
      final desc = (node.getAttribute('content-desc') ?? '').trim();
      final resId = (node.getAttribute('resource-id') ?? '').trim().toLowerCase();
      final cls = (node.getAttribute('class') ?? '').trim().toLowerCase();
      final editable = (node.getAttribute('editable') ?? '').toLowerCase() == 'true';
      final tLower = text.toLowerCase();
      final dLower = desc.toLowerCase();
      final combo = '$tLower $dLower $resId';

      if (tLower == 'like' || tLower == 'thích' || dLower == 'like' || dLower == 'thích') {
        hasFeedLike = true;
      }
      if (tLower == 'comment' || tLower == 'bình luận' || dLower == 'comment' || dLower == 'bình luận') {
        hasFeedComment = true;
      }
      if (tLower == 'share' || tLower == 'chia sẻ' || dLower == 'share' || dLower == 'chia sẻ') {
        hasFeedShare = true;
      }

      if ((cls.contains('edittext') || editable) &&
          (combo.contains('comment') || combo.contains('bình luận'))) {
        hasCommentSheetOpen = true;
      }

      if (tLower == 'sponsored' ||
          tLower == 'được tài trợ' ||
          tLower == 'quảng cáo' ||
          tLower == 'ad' ||
          tLower == 'advertisement' ||
          tLower == 'promoted' ||
          combo.contains('close ad') ||
          combo.contains('đóng quảng cáo') ||
          combo.contains('skip ad') ||
          combo.contains('bỏ qua quảng cáo') ||
          combo.contains('ad_close') ||
          combo.contains('close_ad') ||
          combo.contains('mraid_close') ||
          combo.contains('interstitial_close')) {
        hasAdSignal = true;
      }

      if (combo.contains('suggested answers') ||
          combo.contains('câu trả lời gợi ý') ||
          combo.contains('generated by ai from meta') ||
          combo.contains('do ai của meta tạo') ||
          combo.contains('nhập câu trả lời của bạn') ||
          combo.contains('enter your answer') ||
          combo.contains('type your answer')) {
        hasSuggestedAnswersSignal = true;
      }

      if (combo.contains('leadgen') ||
          combo.contains('lead_gen') ||
          combo.contains('instant_form') ||
          combo.contains('lead_form') ||
          combo.contains('thông tin liên hệ') ||
          combo.contains('contact information') ||
          combo.contains('submit your info') ||
          combo.contains('gửi thông tin của bạn') ||
          combo.contains('chính sách quyền riêng tư của')) {
        hasLeadFormKeyword = true;
      }

      if (combo.contains('rời khỏi biểu mẫu') ||
          combo.contains('leave this form') ||
          combo.contains('leave form') ||
          combo.contains('bỏ biểu mẫu') ||
          combo.contains('discard form') ||
          combo.contains('your progress will be lost') ||
          combo.contains('tiến trình của bạn sẽ bị mất') ||
          combo.contains('những thay đổi bạn đã thực hiện sẽ không được lưu')) {
        hasLeaveFormConfirm = true;
      }

      if (resId.contains('iab_') ||
          resId.contains('in_app_browser') ||
          resId.contains('browser_chrome') ||
          resId.contains('iab_close') ||
          combo.contains('open in external browser') ||
          combo.contains('mở bằng trình duyệt')) {
        hasInAppBrowserSignal = true;
      }

      final boundsStr = node.getAttribute('bounds') ?? '';
      final bm = _boundsRegex.firstMatch(boundsStr);
      if (bm != null) {
        final left = int.parse(bm.group(1)!);
        final top = int.parse(bm.group(2)!);
        final right = int.parse(bm.group(3)!);
        final bottom = int.parse(bm.group(4)!);
        final w = right - left;
        final h = bottom - top;

        if ((cls.contains('edittext') || editable) &&
            w >= screenWidth * 0.45 &&
            top >= screenHeight * 0.25 &&
            bottom <= screenHeight * 0.78 &&
            (combo.contains('trả lời') ||
                combo.contains('answer') ||
                combo.contains('họ tên') ||
                combo.contains('số điện thoại') ||
                combo.contains('email') ||
                combo.contains('phone'))) {
          hasEditableAnswerBox = true;
        }

        if ((tLower == 'tiếp tục' ||
                tLower == 'continue' ||
                tLower == 'next' ||
                tLower == 'tiếp' ||
                tLower == 'gửi' ||
                tLower == 'submit') &&
            top >= screenHeight * 0.78 &&
            w >= screenWidth * 0.55 &&
            h >= 60) {
          hasContinueBottomBtn = true;
        }
      }
    }

    String? dominantPkg;
    int maxPkgCount = 0;
    pkgCounts.forEach((k, v) {
      if (v > maxPkgCount) {
        maxPkgCount = v;
        dominantPkg = k;
      }
    });

    final looksLikeNormalFeed = hasFeedLike && (hasFeedComment || hasFeedShare);
    final isFacebookLeadAdForm = hasLeaveFormConfirm ||
        hasSuggestedAnswersSignal ||
        (!looksLikeNormalFeed && hasLeadFormKeyword && (hasContinueBottomBtn || hasEditableAnswerBox)) ||
        (!looksLikeNormalFeed && hasEditableAnswerBox && hasContinueBottomBtn);
    final isAdWebView = !looksLikeNormalFeed && hasInAppBrowserSignal;

    const exactDismissLabels = {
      "don't allow",
      'dont allow',
      'không cho phép',
      'từ chối',
      'deny',
      'not now',
      'lúc khác',
      'no thanks',
      'no, thanks',
      'không, cảm ơn',
      'không cảm ơn',
      'maybe later',
      'để sau',
      'skip',
      'bỏ qua',
      'dismiss',
      'got it',
      'đã hiểu',
      'agree and continue',
      'đồng ý và tiếp tục',
      'accept all',
      'chấp nhận tất cả',
      'continue without signing in',
    };

    const leaveFormConfirmLabels = {
      'rời khỏi',
      'leave',
      'leave form',
      'rời khỏi biểu mẫu',
      'bỏ',
      'bỏ đi',
      'discard',
      'thoát',
      'exit',
      'đóng',
      'close',
    };

    const explicitAdCloseLabels = {
      'close ad',
      'đóng quảng cáo',
      'skip ad',
      'skip ads',
      'bỏ qua quảng cáo',
      'hide ad',
      'ẩn quảng cáo',
      'dismiss ad',
    };

    const genericCloseLabels = {
      'x',
      '✕',
      '×',
      '✖',
      '╳',
      'close',
      'đóng',
      'close button',
      'nút đóng',
      'close dialog',
      'đóng hộp thoại',
      'close popup',
      'đóng cửa sổ',
      'close form',
      'đóng biểu mẫu',
    };

    ({
      int cx,
      int cy,
      int left,
      int top,
      int right,
      int bottom,
      String label,
      int score,
      bool isAdForm,
      String reason,
    })? best;

    for (final node in doc.findAllElements('node')) {
      final text = (node.getAttribute('text') ?? '').trim();
      final desc = (node.getAttribute('content-desc') ?? '').trim();
      final resId = (node.getAttribute('resource-id') ?? '').trim().toLowerCase();
      final pkg = (node.getAttribute('package') ?? '').trim().toLowerCase();
      final textLower = text.toLowerCase();
      final descLower = desc.toLowerCase();
      final combinedLower = '$textLower $descLower $resId';
      final boundsStr = node.getAttribute('bounds') ?? '';

      final m = _boundsRegex.firstMatch(boundsStr);
      if (m == null) continue;
      final left = int.parse(m.group(1)!);
      final top = int.parse(m.group(2)!);
      final right = int.parse(m.group(3)!);
      final bottom = int.parse(m.group(4)!);
      final w = right - left;
      final h = bottom - top;
      if (w < 24 || h < 24 || w > (screenWidth * 0.92) || h > 260) continue;
      if (top < (screenHeight * 0.02) || bottom > (screenHeight * 0.96)) continue;

      int score = 0;
      bool matchedAdForm = false;
      String matchedReason = 'popup';
      final label = text.isNotEmpty ? text : (desc.isNotEmpty ? desc : resId);

      // Bỏ qua các nút xóa chữ tìm kiếm hoặc nút ẩn bài viết thường trên feed để tránh bấm nhầm
      final isIgnoredControl = combinedLower.contains('clear query') ||
          combinedLower.contains('clear text') ||
          combinedLower.contains('clear search') ||
          combinedLower.contains('xóa tìm kiếm') ||
          combinedLower.contains('hide post') ||
          combinedLower.contains('ẩn bài viết') ||
          combinedLower.contains('hide this post') ||
          combinedLower.contains('close comment') ||
          combinedLower.contains('đóng bình luận');

      final isExplicitAdClose = !isIgnoredControl &&
          (explicitAdCloseLabels.contains(textLower) ||
              explicitAdCloseLabels.contains(descLower) ||
              resId.contains('ad_close') ||
              resId.contains('close_ad') ||
              resId.contains('mraid_close') ||
              resId.contains('interstitial_close'));

      final isGenericClose = !isIgnoredControl &&
          (genericCloseLabels.contains(textLower) ||
              genericCloseLabels.contains(descLower) ||
              descLower.startsWith('close ') ||
              descLower.startsWith('đóng ') ||
              resId.contains('close_button') ||
              resId.contains('close_btn') ||
              resId.contains('btn_close') ||
              resId.contains('ic_close') ||
              resId.contains('iv_close') ||
              resId.contains('img_close') ||
              resId.contains('iab_close') ||
              resId.contains('lead_gen_close'));

      // 1. Ưu tiên cao nhất: nút đóng quảng cáo rõ ràng (Close ad / Đóng quảng cáo / Skip ad / ad_close) trên MỌI phần mềm
      if (isExplicitAdClose && w <= (screenWidth * 0.65) && h <= 240) {
        score = 155;
        matchedAdForm = true;
        matchedReason = 'explicit_ad_close';
      }

      // 2. Hộp thoại xác nhận "Rời khỏi biểu mẫu?" sau khi bấm X trên Lead Ad Form
      if (score == 0 &&
          hasLeaveFormConfirm &&
          (leaveFormConfirmLabels.contains(textLower) || leaveFormConfirmLabels.contains(descLower))) {
        score = 150;
        matchedAdForm = true;
        matchedReason = 'facebook_lead_form_confirm_leave';
      }

      // 3. Nút X / Close / Đóng ở thanh trên cùng của Form quảng cáo Facebook hoặc In-App Browser
      if (score == 0 && (isFacebookLeadAdForm || isAdWebView)) {
        final isTopCornerClose = top <= (screenHeight * 0.26) && w <= 240 && h <= 240;
        if (isTopCornerClose && (isGenericClose || descLower.contains('dismiss'))) {
          score = 140;
          if (left >= (screenWidth * 0.65)) score += 10; // Nút X góc trên phải chuẩn Lead Form
          matchedAdForm = true;
          matchedReason = isFacebookLeadAdForm ? 'facebook_lead_ad_form' : 'in_app_ad_browser';
        }
      }

      // 4. Quy tắc tổng quát cho MỌI phần mềm: cứ thấy nút Close / Đóng / X là bấm đóng!
      // - Khi KHÔNG phải bảng tin bình thường và KHÔNG đang mở ô gõ bình luận -> bấm mọi nút Close/X gọn hợp lệ.
      // - Khi đang ở bảng tin nhưng có dấu hiệu quảng cáo hoặc là nút Close/X banner/overlay ở phần trên cùng -> cũng bấm đóng ngay.
      if (score == 0 && !hasCommentSheetOpen && isGenericClose && w <= 260 && h <= 260) {
        final isTopArea = top <= (screenHeight * 0.28);
        final allowOnCurrentScreen = !looksLikeNormalFeed || hasAdSignal || isTopArea;
        if (allowOnCurrentScreen) {
          score = 132;
          if (isTopArea) score += 6;
          if (left >= (screenWidth * 0.65) || right <= (screenWidth * 0.35)) score += 4;
          matchedAdForm = hasAdSignal || !looksLikeNormalFeed;
          matchedReason = 'generic_close_x_button';
        }
      }

      // 5. Nút tắt trên hộp thoại xin quyền hệ thống Android (Don't allow / Không cho phép / Allow)
      if (score == 0 && (isPermissionDialog || pkg.contains('permissioncontroller'))) {
        if (resId.contains('permission_deny_button') ||
            textLower == "don't allow" ||
            textLower == 'không cho phép' ||
            textLower == 'deny' ||
            textLower == 'từ chối') {
          score = 120;
          matchedReason = 'permission_dialog';
        } else if (resId.contains('permission_allow_button') ||
            textLower == 'allow' ||
            textLower == 'cho phép') {
          score = 90;
          matchedReason = 'permission_dialog';
        }
      }

      // 6. Các nút đóng popup onboarding / thông báo / cookie trong app MXH
      if (score == 0 &&
          top >= (screenHeight * 0.08) &&
          (exactDismissLabels.contains(textLower) || exactDismissLabels.contains(descLower))) {
        score = 100;
        matchedReason = 'blocking_popup';
        if (textLower == "don't allow" ||
            textLower == 'không cho phép' ||
            textLower == 'not now' ||
            textLower == 'lúc khác' ||
            textLower == 'no thanks' ||
            textLower == 'không, cảm ơn') {
          score += 15;
        }
      }

      if (score > 0 && (best == null || score > best.score)) {
        best = (
          cx: ((left + right) / 2).round(),
          cy: ((top + bottom) / 2).round(),
          left: left,
          top: top,
          right: right,
          bottom: bottom,
          label: label,
          score: score,
          isAdForm: matchedAdForm,
          reason: matchedReason,
        );
      }
    }

    if (best != null) {
      return (
        cx: best.cx,
        cy: best.cy,
        left: best.left,
        top: best.top,
        right: best.right,
        bottom: best.bottom,
        pressBack: false,
        isAdForm: best.isAdForm,
        label: best.label,
        reason: best.reason,
        foregroundPackage: dominantPkg,
      );
    }

    // Fallback an toàn: đã xác nhận chắc chắn đang kẹt trong Form quảng cáo / In-App Browser nhưng nút X không có nhãn chữ/desc -> bấm BACK thoát
    if (isFacebookLeadAdForm || isAdWebView) {
      return (
        cx: null,
        cy: null,
        left: null,
        top: null,
        right: null,
        bottom: null,
        pressBack: true,
        isAdForm: true,
        label: isFacebookLeadAdForm ? 'Form quảng cáo' : 'Trình duyệt quảng cáo',
        reason: isFacebookLeadAdForm ? 'facebook_lead_ad_form_back' : 'in_app_ad_browser_back',
        foregroundPackage: dominantPkg,
      );
    }

    return null;
  }

  /// Trích xuất package chính đang hiển thị ở tiền cảnh từ cây UI XML (bỏ qua SystemUI, bàn phím và lớp phủ Người dẫn đường).
  static String? extractDominantPackageFromXml(String xmlContent) {
    final idx = xmlContent.indexOf('<hierarchy');
    if (idx < 0) return null;
    XmlDocument doc;
    try {
      doc = XmlDocument.parse(xmlContent.substring(idx));
    } catch (_) {
      return null;
    }
    final counts = <String, int>{};
    for (final node in doc.findAllElements('node')) {
      final pkg = (node.getAttribute('package') ?? '').trim().toLowerCase();
      if (pkg.isEmpty ||
          pkg.contains('systemui') ||
          pkg.contains('smartautoclicker') ||
          pkg.contains('inputmethod') ||
          pkg.contains('adbkeyboard')) {
        continue;
      }
      counts[pkg] = (counts[pkg] ?? 0) + 1;
    }
    String? bestPkg;
    int bestCount = 0;
    counts.forEach((pkg, c) {
      if (c > bestCount) {
        bestCount = c;
        bestPkg = pkg;
      }
    });
    return bestPkg;
  }

  /// Tìm tab `Shorts` ở thanh điều hướng đáy trên ứng dụng YouTube (dùng khi AI học UI từ trang chủ YouTube không có nút Like).
  static ({int cx, int cy})? findYoutubeShortsTabInXml({
    required String xmlContent,
    required int screenHeight,
  }) {
    final idx = xmlContent.indexOf('<hierarchy');
    if (idx < 0) return null;
    XmlDocument doc;
    try {
      doc = XmlDocument.parse(xmlContent.substring(idx));
    } catch (_) {
      return null;
    }

    for (final node in doc.findAllElements('node')) {
      final text = (node.getAttribute('text') ?? '').trim().toLowerCase();
      final desc = (node.getAttribute('content-desc') ?? '').trim().toLowerCase();
      if (text != 'shorts' && desc != 'shorts' && !desc.startsWith('shorts')) continue;
      final boundsStr = node.getAttribute('bounds') ?? '';
      final m = _boundsRegex.firstMatch(boundsStr);
      if (m == null) continue;
      final left = int.parse(m.group(1)!);
      final top = int.parse(m.group(2)!);
      final right = int.parse(m.group(3)!);
      final bottom = int.parse(m.group(4)!);
      if (top >= (screenHeight * 0.78) && (right - left) >= 40 && (bottom - top) >= 30) {
        return (cx: ((left + right) / 2).round(), cy: ((top + bottom) / 2).round());
      }
    }
    return null;
  }

  /// Phân tích cây UI XML sau khi đã mở khung bình luận để tìm tọa độ thật của ô nhập liệu (`EditText`)
  /// và nút Gửi/Đăng (`Send`/`Post`/`Gửi`/`Đăng`).
  static ({
    ({int left, int top, int right, int bottom, String label})? commentInput,
    ({int left, int top, int right, int bottom, String label})? commentSend,
  }) findCommentBoxAndSendInXml({
    required String xmlContent,
    required int screenWidth,
    required int screenHeight,
  }) {
    if (xmlContent.trim().isEmpty) {
      return (commentInput: null, commentSend: null);
    }
    XmlDocument doc;
    try {
      doc = XmlDocument.parse(xmlContent);
    } catch (_) {
      return (commentInput: null, commentSend: null);
    }

    ({int left, int top, int right, int bottom, String label, int score})? bestInput;
    ({int left, int top, int right, int bottom, String label, int score})? bestSend;

    for (final node in doc.findAllElements('node')) {
      final cls = (node.getAttribute('class') ?? '').toLowerCase();
      final text = (node.getAttribute('text') ?? '').trim();
      final desc = (node.getAttribute('content-desc') ?? '').trim();
      final textLower = text.toLowerCase();
      final descLower = desc.toLowerCase();
      final resId = (node.getAttribute('resource-id') ?? '').toLowerCase();
      final editable = (node.getAttribute('editable') ?? '').toLowerCase() == 'true';
      final boundsStr = node.getAttribute('bounds') ?? '';

      final m = _boundsRegex.firstMatch(boundsStr);
      if (m == null) continue;
      final left = int.parse(m.group(1)!);
      final top = int.parse(m.group(2)!);
      final right = int.parse(m.group(3)!);
      final bottom = int.parse(m.group(4)!);
      final w = right - left;
      final h = bottom - top;
      if (w < 30 || h < 24 || top < (screenHeight * 0.25)) continue;

      final label = text.isNotEmpty ? text : (desc.isNotEmpty ? desc : resId);
      final combinedLower = '$textLower $descLower';

      // 1. Ô nhập bình luận (EditText / editable / Comment as... / Add comment / Viết bình luận)
      final isEditText = cls.contains('edittext') || editable;
      final looksLikeCommentInput = combinedLower.contains('comment as') ||
          combinedLower.contains('write a comment') ||
          combinedLower.contains('add a comment') ||
          combinedLower.contains('add comment') ||
          combinedLower.contains('viết bình luận') ||
          combinedLower.contains('thêm bình luận') ||
          combinedLower.contains('nhập bình luận') ||
          resId.contains('comment_edit') ||
          resId.contains('comment_input');
      if ((isEditText || looksLikeCommentInput) && w >= (screenWidth * 0.25) && h <= 260) {
        int score = 0;
        if (isEditText) score += 60;
        if (looksLikeCommentInput) score += 50;
        if (top > screenHeight * 0.45) score += 10;
        if (bestInput == null || score > bestInput.score) {
          bestInput = (left: left, top: top, right: right, bottom: bottom, label: label, score: score);
        }
        continue;
      }

      // 2. Nút Gửi / Đăng bình luận (ở nửa phải màn hình, kích thước nút gọn)
      final isSendLabel = textLower == 'send' ||
          descLower == 'send' ||
          textLower == 'post' ||
          descLower == 'post' ||
          textLower == 'gửi' ||
          descLower == 'gửi' ||
          textLower == 'đăng' ||
          descLower == 'đăng' ||
          descLower.startsWith('send ') ||
          descLower.startsWith('post comment') ||
          descLower.startsWith('gửi bình luận') ||
          resId.contains('send_button') ||
          resId.contains('comment_send') ||
          resId.contains('post_comment');
      if (isSendLabel && left >= (screenWidth * 0.65) && w <= (screenWidth * 0.35) && h <= 180) {
        int score = 80;
        if (descLower == 'send' || textLower == 'send' || descLower == 'gửi' || textLower == 'gửi') {
          score += 20;
        }
        if (bestSend == null || score > bestSend.score) {
          bestSend = (left: left, top: top, right: right, bottom: bottom, label: label, score: score);
        }
      }
    }

    return (
      commentInput: bestInput != null
          ? (left: bestInput.left, top: bestInput.top, right: bestInput.right, bottom: bestInput.bottom, label: bestInput.label)
          : null,
      commentSend: bestSend != null
          ? (left: bestSend.left, top: bestSend.top, right: bestSend.right, bottom: bestSend.bottom, label: bestSend.label)
          : null,
    );
  }

  /// Cắt gọn ảnh mẫu PNG từ ảnh chụp màn hình đầy đủ, tự động co sát phần biểu tượng/chữ (hỗ trợ cả nền sáng & tối).
  static ({Uint8List pngBytes, int left, int top, int right, int bottom})? tightCropButtonTemplate({
    required Uint8List fullScreenshotPng,
    required int left,
    required int top,
    required int right,
    required int bottom,
    int padding = 10,
  }) {
    final decoded = img.decodePng(fullScreenshotPng);
    if (decoded == null) return null;

    final x1 = left.clamp(0, decoded.width - 1);
    final y1 = top.clamp(0, decoded.height - 1);
    final x2 = right.clamp(x1 + 1, decoded.width);
    final y2 = bottom.clamp(y1 + 1, decoded.height);
    final w = x2 - x1;
    final h = y2 - y1;
    if (w < 16 || h < 16) return null;

    // Ước lượng màu nền cục bộ từ 4 góc của vùng nút
    final cornerCoords = [
      (x1 + 2, y1 + 2),
      ((x2 - 3).clamp(x1, x2 - 1), y1 + 2),
      (x1 + 2, (y2 - 3).clamp(y1, y2 - 1)),
      ((x2 - 3).clamp(x1, x2 - 1), (y2 - 3).clamp(y1, y2 - 1)),
    ];
    int sumR = 0, sumG = 0, sumB = 0;
    for (final (cx, cy) in cornerCoords) {
      final px = decoded.getPixel(cx, cy);
      sumR += px.r.toInt();
      sumG += px.g.toInt();
      sumB += px.b.toInt();
    }
    final bgR = sumR ~/ cornerCoords.length;
    final bgG = sumG ~/ cornerCoords.length;
    final bgB = sumB ~/ cornerCoords.length;

    int minX = w, minY = h, maxX = -1, maxY = -1;
    for (int y = 0; y < h; y++) {
      for (int x = 0; x < w; x++) {
        final px = decoded.getPixel(x1 + x, y1 + y);
        final diff = (px.r.toInt() - bgR).abs() +
            (px.g.toInt() - bgG).abs() +
            (px.b.toInt() - bgB).abs();
        if (diff > 36) {
          if (x < minX) minX = x;
          if (y < minY) minY = y;
          if (x > maxX) maxX = x;
          if (y > maxY) maxY = y;
        }
      }
    }

    int finalLeft = x1;
    int finalTop = y1;
    int finalRight = x2;
    int finalBottom = y2;

    if (maxX >= minX && maxY >= minY) {
      final tLeft = (x1 + minX - padding).clamp(x1, x2 - 1);
      final tTop = (y1 + minY - padding).clamp(y1, y2 - 1);
      final tRight = (x1 + maxX + padding + 1).clamp(tLeft + 1, x2);
      final tBottom = (y1 + maxY + padding + 1).clamp(tTop + 1, y2);
      if ((tRight - tLeft) >= 24 && (tBottom - tTop) >= 24) {
        finalLeft = tLeft;
        finalTop = tTop;
        finalRight = tRight;
        finalBottom = tBottom;
      }
    }

    final cropped = img.copyCrop(
      decoded,
      x: finalLeft,
      y: finalTop,
      width: finalRight - finalLeft,
      height: finalBottom - finalTop,
    );
    final pngBytes = Uint8List.fromList(img.encodePng(cropped));
    return (
      pngBytes: pngBytes,
      left: finalLeft,
      top: finalTop,
      right: finalRight,
      bottom: finalBottom,
    );
  }

  /// Bộ câu bình luận mẫu tự nhiên mặc định theo từng nền tảng (không dùng emoji, đa dạng câu để xoay vòng 0 token).
  static List<String> defaultSampleCommentsForPlatform(String platformId) {
    switch (platformId.trim().toLowerCase()) {
      case 'tiktok':
        return const [
          'Clip cuốn thật sự, xem mãi không chán luôn',
          'Đúng cái mình đang tìm, cảm ơn bạn đã chia sẻ nha',
          'Quay dựng mượt ghê, thả tim ủng hộ kênh tiếp nhé',
          'Xem đoạn cuối mới thấy bất ngờ, hay quá bác ơi',
          'Lưu lại xem dần mới được, nội dung chất lượng quá',
          'Lần nào lướt trúng kênh này cũng phải dừng lại xem hết',
        ];
      case 'youtube':
        return const [
          'Video chia sẻ rất dễ hiểu và chi tiết, cảm ơn kênh nhiều nhé',
          'Nội dung đầu tư chỉn chu thật sự, ủng hộ kênh ra thêm nhiều tập mới',
          'Xem từ đầu tới cuối không bỏ sót giây nào, quá hữu ích luôn',
          'Cảm ơn chia sẻ thực tế của bạn, áp dụng được ngay',
          'Kênh làm nội dung chất lượng quá, đã like ủng hộ nhé',
          'Đang cần tìm hiểu đúng chủ đề này, cảm ơn video rất nhiều',
        ];
      case 'instagram':
        return const [
          'Ảnh và góc quay đẹp quá, nhìn rất có gu luôn',
          'Nội dung nhẹ nhàng mà cuốn thật sự, thả tim nhé',
          'Chia sẻ rất hay, lưu lại để tham khảo thêm',
          'Mỗi lần ghé trang đều thấy nhiều bài chất lượng',
          'Rất thích phong cách làm nội dung này, ủng hộ bạn nhé',
          'Bài đăng gọn gàng mà nhiều thông tin hữu ích quá',
        ];
      case 'facebook':
      default:
        return const [
          'Bài viết chia sẻ rất hay và thực tế, cảm ơn trang nhiều nhé',
          'Nội dung chất lượng thật sự, đọc xong mở mang ra bao nhiêu thứ',
          'Ủng hộ bài viết nhé, mong trang ra thêm nhiều chia sẻ bổ ích như này',
          'Góc nhìn rất hay, lưu lại để lúc rảnh xem kỹ hơn mới được',
          'Thông tin gọn gàng dễ hiểu quá, cảm ơn bạn đã chia sẻ nha',
          'Theo dõi trang lâu rồi, bài nào đăng lên cũng rất đáng xem',
        ];
    }
  }

  /// Nhờ AI sinh bộ câu bình luận mẫu mới (sát theo nền tảng và chủ đề/link kênh), tự dự phòng về bộ mẫu mặc định nếu AI chưa cấu hình.
  Future<List<String>> generateSampleCommentsWithAi({
    required String platformId,
    String? topicHint,
    int count = 6,
  }) async {
    final fallback = defaultSampleCommentsForPlatform(platformId);
    try {
      final cfg = await _configService.loadConfig();
      final apiKey = cfg['proxy_api_key']?.toString().trim() ?? '';
      final rawBase = cfg['proxy_base_url']?.toString().trim() ?? '';
      final model = cfg['ai_model']?.toString().trim() ?? 'glm-5.3';
      if (apiKey.isEmpty || rawBase.isEmpty) return fallback;

      final baseUrl = rawBase.endsWith('/') ? rawBase.substring(0, rawBase.length - 1) : rawBase;
      final hint = (topicHint ?? '').trim();
      final prompt = '''
Hãy viết $count câu bình luận tiếng Việt ngắn gọn, tự nhiên như người dùng thật trên nền tảng $platformId${hint.isNotEmpty ? ' liên quan tới chủ đề/kênh: "$hint"' : ''}.
Yêu cầu:
- Mỗi câu 1 phong cách khác nhau, không lặp cấu trúc, không sáo rỗng, không dùng emoji/icon.
- Trả về DUY NHẤT một JSON array gồm $count chuỗi, không giải thích thêm.
''';

      final resp = await http
          .post(
            Uri.parse('$baseUrl/chat/completions'),
            headers: {
              'Content-Type': 'application/json',
              'Accept': 'application/json',
              'Authorization': 'Bearer $apiKey',
            },
            body: jsonEncode({
              'model': model,
              'temperature': 0.8,
              'max_tokens': 400,
              'messages': [
                {'role': 'system', 'content': 'Trả về duy nhất JSON array gồm các chuỗi tiếng Việt tự nhiên.'},
                {'role': 'user', 'content': prompt},
              ],
            }),
          )
          .timeout(const Duration(seconds: 15));

      if (resp.statusCode != 200) return fallback;
      final body = jsonDecode(resp.body);
      final choices = body['choices'] as List<dynamic>?;
      if (choices == null || choices.isEmpty) return fallback;
      final content = choices.first['message']?['content']?.toString().trim() ?? '';
      final start = content.indexOf('[');
      final end = content.lastIndexOf(']');
      if (start == -1 || end <= start) return fallback;
      final parsed = jsonDecode(content.substring(start, end + 1));
      if (parsed is List) {
        final cleaned = parsed
            .map((e) => e.toString().trim())
            .where((s) => s.length >= 4 && s.length <= 160)
            .take(8)
            .toList();
        if (cleaned.isNotEmpty) return cleaned;
      }
      return fallback;
    } catch (_) {
      return fallback;
    }
  }

  /// Tạo tên kịch bản chuẩn theo nền tảng và tổ hợp hành động Người dẫn đường đã chọn.
  static String buildScenarioNameForActions(SocialPlatformSpec spec, Iterable<String> actions) {
    final actSet = actions.map((a) => a.trim().toLowerCase()).where((a) => a.isNotEmpty).toSet();
    final parts = <String>[];
    if (actSet.contains('like')) parts.add('Like');
    if (actSet.contains('comment')) parts.add('Comment');
    if (actSet.contains('subscribe')) parts.add('Follow');
    if (actSet.contains('watch_video') || actSet.contains('watch')) parts.add('Xem Video');
    if (actSet.contains('view_photo')) parts.add('Xem Hinh');
    if (parts.isEmpty) {
      return '${spec.displayName} Smart Luot';
    }
    if (parts.length == 1 && parts.first == 'Like') {
      return spec.defaultScenarioName;
    }
    return '${spec.displayName} Smart ${parts.join(' + ')}';
  }

  /// Biên dịch danh sách các nút đã học thành tệp backup `.zip` chuẩn Smart-AutoClicker v25
  /// hỗ trợ tổ hợp hành động: đóng popup, Follow/Subscribe, Dừng xem video, Xem hình, Like, Bình luận mẫu xoay vòng (0 token) và tự cuộn.
  static Uint8List compileSmartScenarioZip({
    required String scenarioName,
    required SocialPlatformSpec spec,
    required int screenWidth,
    required int screenHeight,
    required List<LearnedUiElement> elements,
    required Map<String, Uint8List> templatePngByFileName,
    Set<String> enabledActions = const {'like', 'scroll', 'dismiss_popup'},
    List<String> sampleComments = const [],
  }) {
    final effectiveActions = enabledActions.isEmpty
        ? const {'like', 'scroll', 'dismiss_popup'}
        : enabledActions;
    final wantsDismiss = effectiveActions.contains('dismiss_popup');
    final wantsFollow = effectiveActions.contains('subscribe');
    final wantsLike = effectiveActions.contains('like');
    final wantsComment = effectiveActions.contains('comment');
    final wantsWatchVideo = effectiveActions.contains('watch_video') || effectiveActions.contains('watch');
    final wantsViewPhoto = effectiveActions.contains('view_photo');
    final wantsScroll = effectiveActions.contains('scroll') ||
        wantsWatchVideo ||
        wantsViewPhoto ||
        (!wantsLike && !wantsComment && !wantsFollow);
    final rawCleanComments = sampleComments
        .map((c) => c.trim())
        .where((c) => c.isNotEmpty)
        .take(8)
        .toList();
    final cleanComments = (wantsComment && rawCleanComments.isEmpty)
        ? defaultSampleCommentsForPlatform(spec.id).take(6).toList()
        : rawCleanComments;

    final events = <Map<String, dynamic>>[];
    int nextEventId = 10;
    int nextConditionId = 101;
    int nextActionId = 1001;
    int nextFingerId = 2001;
    int nextMotionId = 3001;
    int nextToggleId = 4001;
    int priority = 0;

    Map<String, dynamic> buildClickAction({
      required int eventId,
      required int actionPriority,
      required String name,
      required int conditionId,
    }) {
      final aId = nextActionId++;
      final fId = nextFingerId++;
      return {
        'action': {
          'id': aId,
          'eventId': eventId,
          'priority': actionPriority,
          'name': name,
          'type': 'CLICK',
        },
        'gestureFingers': [
          {
            'finger': {
              'id': fId,
              'actionId': aId,
              'index': 0,
              'startTimeMs': 0,
            },
            'motions': [
              {
                'id': nextMotionId++,
                'fingerId': fId,
                'index': 0,
                'motionType': 'PRESS',
                'xCoordinateType': 'CONDITION',
                'yCoordinateType': 'CONDITION',
                'conditionId': conditionId,
                'xOffsetCoordinateType': 'LITERAL',
                'yOffsetCoordinateType': 'LITERAL',
                'xOffsetLiteral': 0,
                'yOffsetLiteral': 0,
              },
              {
                'id': nextMotionId++,
                'fingerId': fId,
                'index': 1,
                'motionType': 'WAIT',
                'durationMs': 60,
              },
              {
                'id': nextMotionId++,
                'fingerId': fId,
                'index': 2,
                'motionType': 'RELEASE',
              },
            ],
          },
        ],
        'intentExtras': [],
        'eventsToggle': [],
      };
    }

    Map<String, dynamic> buildClickLiteralAction({
      required int eventId,
      required int actionPriority,
      required String name,
      required int x,
      required int y,
    }) {
      final aId = nextActionId++;
      final fId = nextFingerId++;
      return {
        'action': {
          'id': aId,
          'eventId': eventId,
          'priority': actionPriority,
          'name': name,
          'type': 'CLICK',
        },
        'gestureFingers': [
          {
            'finger': {
              'id': fId,
              'actionId': aId,
              'index': 0,
              'startTimeMs': 0,
            },
            'motions': [
              {
                'id': nextMotionId++,
                'fingerId': fId,
                'index': 0,
                'motionType': 'PRESS',
                'xCoordinateType': 'LITERAL',
                'yCoordinateType': 'LITERAL',
                'xLiteral': x,
                'yLiteral': y,
                'xOffsetCoordinateType': 'LITERAL',
                'yOffsetCoordinateType': 'LITERAL',
                'xOffsetLiteral': 0,
                'yOffsetLiteral': 0,
              },
              {
                'id': nextMotionId++,
                'fingerId': fId,
                'index': 1,
                'motionType': 'WAIT',
                'durationMs': 60,
              },
              {
                'id': nextMotionId++,
                'fingerId': fId,
                'index': 2,
                'motionType': 'RELEASE',
              },
            ],
          },
        ],
        'intentExtras': [],
        'eventsToggle': [],
      };
    }

    Map<String, dynamic> buildPauseAction({
      required int eventId,
      required int actionPriority,
      required String name,
      required int durationMs,
    }) {
      return {
        'action': {
          'id': nextActionId++,
          'eventId': eventId,
          'priority': actionPriority,
          'name': name,
          'type': 'PAUSE',
          'pauseDuration': durationMs,
        },
        'gestureFingers': [],
        'intentExtras': [],
        'eventsToggle': [],
      };
    }

    Map<String, dynamic> buildSwipeVectorAction({
      required int eventId,
      required int actionPriority,
      required String name,
      required int startX,
      required int startY,
      required int endX,
      required int endY,
      int durationMs = 360,
    }) {
      final aId = nextActionId++;
      final fId = nextFingerId++;
      return {
        'action': {
          'id': aId,
          'eventId': eventId,
          'priority': actionPriority,
          'name': name,
          'type': 'GESTURE',
        },
        'gestureFingers': [
          {
            'finger': {
              'id': fId,
              'actionId': aId,
              'index': 0,
              'startTimeMs': 0,
            },
            'motions': [
              {
                'id': nextMotionId++,
                'fingerId': fId,
                'index': 0,
                'motionType': 'PRESS',
                'xCoordinateType': 'LITERAL',
                'yCoordinateType': 'LITERAL',
                'xLiteral': startX,
                'yLiteral': startY,
                'xOffsetCoordinateType': 'LITERAL',
                'yOffsetCoordinateType': 'LITERAL',
                'xOffsetLiteral': 0,
                'yOffsetLiteral': 0,
              },
              {
                'id': nextMotionId++,
                'fingerId': fId,
                'index': 1,
                'motionType': 'MOVE',
                'durationMs': durationMs,
                'xCoordinateType': 'LITERAL',
                'yCoordinateType': 'LITERAL',
                'xLiteral': endX,
                'yLiteral': endY,
                'xOffsetCoordinateType': 'LITERAL',
                'yOffsetCoordinateType': 'LITERAL',
                'xOffsetLiteral': 0,
                'yOffsetLiteral': 0,
              },
              {
                'id': nextMotionId++,
                'fingerId': fId,
                'index': 2,
                'motionType': 'RELEASE',
              },
            ],
          },
        ],
        'intentExtras': [],
        'eventsToggle': [],
      };
    }

    Map<String, dynamic> buildSwipeAction({
      required int eventId,
      required int actionPriority,
      required String name,
      required int x,
      required int startY,
      required int endY,
      int durationMs = 360,
    }) {
      return buildSwipeVectorAction(
        eventId: eventId,
        actionPriority: actionPriority,
        name: name,
        startX: x,
        startY: startY,
        endX: x,
        endY: endY,
        durationMs: durationMs,
      );
    }

    /// Tạo chuỗi thao tác Xem hình tự nhiên:
    /// - Facebook/Instagram: chạm mở hình toàn màn hình -> dừng ngắm -> vuốt ngang xem ảnh kế trong album -> Back quay lại bảng tin.
    /// - TikTok/YouTube: dừng ngắm + vuốt ngang xem ảnh carousel (không bấm Back tránh thoát Shorts/app).
    List<Map<String, dynamic>> buildViewPhotoSequence({
      required int eventId,
      required int Function() nextPriority,
    }) {
      final photoX = (screenWidth * 0.5).round();
      final photoY = (screenHeight * 0.43).round();
      final hSwipeStartX = (screenWidth * 0.78).round();
      final hSwipeEndX = (screenWidth * 0.24).round();
      final hSwipeY = (screenHeight * 0.46).round();

      if (spec.supportsTapOpenPhoto) {
        return [
          buildClickLiteralAction(
            eventId: eventId,
            actionPriority: nextPriority(),
            name: 'Cham mo xem hinh anh',
            x: photoX,
            y: photoY,
          ),
          buildPauseAction(
            eventId: eventId,
            actionPriority: nextPriority(),
            name: 'Dung ngam hinh anh',
            durationMs: spec.viewPhotoDwellMs,
          ),
          buildSwipeVectorAction(
            eventId: eventId,
            actionPriority: nextPriority(),
            name: 'Vuot ngang xem anh tiep theo',
            startX: hSwipeStartX,
            startY: hSwipeY,
            endX: hSwipeEndX,
            endY: hSwipeY,
            durationMs: 320,
          ),
          buildPauseAction(
            eventId: eventId,
            actionPriority: nextPriority(),
            name: 'Dung ngam anh ke tiep',
            durationMs: 2200,
          ),
          {
            'action': {
              'id': nextActionId++,
              'eventId': eventId,
              'priority': nextPriority(),
              'name': 'Dong xem hinh quay lai bang tin (Back)',
              'type': 'SYSTEM',
              'systemActionType': 'BACK',
            },
            'gestureFingers': [],
            'intentExtras': [],
            'eventsToggle': [],
          },
          buildPauseAction(
            eventId: eventId,
            actionPriority: nextPriority(),
            name: 'Cho quay lai bang tin',
            durationMs: 900,
          ),
        ];
      }

      return [
        buildPauseAction(
          eventId: eventId,
          actionPriority: nextPriority(),
          name: 'Dung ngam hinh anh',
          durationMs: spec.viewPhotoDwellMs,
        ),
        buildSwipeVectorAction(
          eventId: eventId,
          actionPriority: nextPriority(),
          name: 'Vuot ngang xem anh carousel',
          startX: hSwipeStartX,
          startY: hSwipeY,
          endX: hSwipeEndX,
          endY: hSwipeY,
          durationMs: 320,
        ),
        buildPauseAction(
          eventId: eventId,
          actionPriority: nextPriority(),
          name: 'Dung ngam anh ke tiep',
          durationMs: 2000,
        ),
      ];
    }

    final swipeX = (screenWidth * 0.5).round();
    final swipeStartY = (screenHeight * spec.swipeStartYRatio).round();
    final swipeEndY = (screenHeight * spec.swipeEndYRatio).round();

    // 1. Sự kiện đóng popup / nút Close (X) / bỏ qua quảng cáo (ưu tiên cao nhất — skip_ad luôn được bật)
    final popupElements = elements.where(
      (e) => e.role == 'skip_ad' || (wantsDismiss && e.role == 'dismiss_popup'),
    );
    for (final popupEl in popupElements) {
      final evId = nextEventId++;
      final condId = nextConditionId++;
      events.add({
        'event': {
          'id': evId,
          'scenarioId': 1,
          'name': 'Tu dong dong popup: ${popupEl.label}',
          'conditionOperator': 1,
          'priority': priority++,
          'enabledOnStart': true,
          'type': 'IMAGE_EVENT',
          'keepDetecting': false,
          'detectionCooldownMs': 2000,
        },
        'conditions': [
          {
            'id': condId,
            'eventId': evId,
            'name': popupEl.label,
            'type': 'ON_IMAGE_DETECTED',
            'priority': 0,
            'shouldBeDetected': true,
            'path': popupEl.templateFileName,
            'areaLeft': popupEl.left,
            'areaTop': popupEl.top,
            'areaRight': popupEl.right,
            'areaBottom': popupEl.bottom,
            'threshold': popupEl.threshold,
            'detectionType': 2, // WHOLE_SCREEN cho popup / nút X quảng cáo
          },
        ],
        'actions': [
          buildClickAction(
            eventId: evId,
            actionPriority: 0,
            name: 'Bam dong popup',
            conditionId: condId,
          ),
          buildPauseAction(
            eventId: evId,
            actionPriority: 1,
            name: 'Cho sau khi dong popup',
            durationMs: 900,
          ),
        ],
      });
    }

    // 2. Sự kiện Follow / Đăng ký kênh khi người dùng bật hành động subscribe
    if (wantsFollow) {
      for (final followEl in elements.where((e) => e.role == 'subscribe')) {
        final evId = nextEventId++;
        final condId = nextConditionId++;
        events.add({
          'event': {
            'id': evId,
            'scenarioId': 1,
            'name': 'Tu dong Follow / Dang ky (${spec.displayName})',
            'conditionOperator': 1,
            'priority': priority++,
            'enabledOnStart': true,
            'type': 'IMAGE_EVENT',
            'keepDetecting': false,
            'detectionCooldownMs': 2500,
          },
          'conditions': [
            {
              'id': condId,
              'eventId': evId,
              'name': followEl.label,
              'type': 'ON_IMAGE_DETECTED',
              'priority': 0,
              'shouldBeDetected': true,
              'path': followEl.templateFileName,
              'areaLeft': followEl.left,
              'areaTop': followEl.top,
              'areaRight': followEl.right,
              'areaBottom': followEl.bottom,
              'threshold': followEl.threshold,
              'detectionType': 3,
              'detectionAreaLeft': followEl.detectionAreaLeft,
              'detectionAreaTop': followEl.detectionAreaTop,
              'detectionAreaRight': followEl.detectionAreaRight,
              'detectionAreaBottom': followEl.detectionAreaBottom,
            },
          ],
          'actions': [
            buildClickAction(
              eventId: evId,
              actionPriority: 0,
              name: 'Bam Theo doi / Dang ky',
              conditionId: condId,
            ),
            buildPauseAction(
              eventId: evId,
              actionPriority: 1,
              name: 'Cho xac nhan Follow',
              durationMs: 900,
            ),
          ],
        });
      }
    }

    // 3. Sự kiện chính: Nhận diện nút Like chưa bấm -> (tùy chọn dừng xem video / xem hình) -> bấm Like -> cộng bộ đếm -> nghỉ -> lướt sang bài mới
    if (wantsLike) {
      for (final likeEl in elements.where((e) => e.role == 'like')) {
        final evId = nextEventId++;
        final condId = nextConditionId++;
        int likeActP = 0;
        final likeActions = <Map<String, dynamic>>[];

        if (wantsWatchVideo) {
          likeActions.add(buildPauseAction(
            eventId: evId,
            actionPriority: likeActP++,
            name: 'Dung xem video truoc khi tuong tac',
            durationMs: (spec.watchVideoDwellMs * 0.55).round(),
          ));
        }
        if (wantsViewPhoto) {
          likeActions.addAll(buildViewPhotoSequence(
            eventId: evId,
            nextPriority: () => likeActP++,
          ));
        }

        final effectivePostLikePauseMs = wantsWatchVideo
            ? ((spec.watchVideoDwellMs * 0.45).round() > spec.postLikePauseMs
                ? (spec.watchVideoDwellMs * 0.45).round()
                : spec.postLikePauseMs)
            : spec.postLikePauseMs;

        likeActions.addAll([
          buildClickAction(
            eventId: evId,
            actionPriority: likeActP++,
            name: 'Bam vao nut Like',
            conditionId: condId,
          ),
          {
            'action': {
              'id': nextActionId++,
              'eventId': evId,
              'priority': likeActP++,
              'name': 'Dem so luot Like',
              'type': 'CHANGE_COUNTER',
              'counterName': 'likes_done',
              'counterOperation': 'ADD',
              'counterOperationValueType': 'NUMBER',
              'counterOperationValue': 1.0,
            },
            'gestureFingers': [],
            'intentExtras': [],
            'eventsToggle': [],
          },
          buildPauseAction(
            eventId: evId,
            actionPriority: likeActP++,
            name: wantsWatchVideo ? 'Dung xem not video sau khi Like' : 'Nghi tu nhien sau khi Like',
            durationMs: effectivePostLikePauseMs,
          ),
        ]);
        // Nếu KHÔNG đồng thời bật comment thì lướt luôn sau khi Like; nếu có bật comment để sự kiện comment xử lý rồi mới lướt
        if (wantsScroll && !(wantsComment && elements.any((e) => e.role == 'comment') && cleanComments.isNotEmpty)) {
          likeActions.add(buildSwipeAction(
            eventId: evId,
            actionPriority: likeActP++,
            name: 'Luot sang bai/video tiep theo',
            x: swipeX,
            startY: swipeStartY,
            endY: swipeEndY,
          ));
          likeActions.add(buildPauseAction(
            eventId: evId,
            actionPriority: likeActP++,
            name: 'Cho giao dien on dinh',
            durationMs: spec.settlePauseMs,
          ));
        }

        events.add({
          'event': {
            'id': evId,
            'scenarioId': 1,
            'name': 'Phat hien nut Like chua bam (${spec.displayName})',
            'conditionOperator': 1,
            'priority': priority++,
            'enabledOnStart': true,
            'type': 'IMAGE_EVENT',
            'keepDetecting': false,
            'detectionCooldownMs': 1500,
          },
          'conditions': [
            {
              'id': condId,
              'eventId': evId,
              'name': likeEl.label,
              'type': 'ON_IMAGE_DETECTED',
              'priority': 0,
              'shouldBeDetected': true,
              'path': likeEl.templateFileName,
              'areaLeft': likeEl.left,
              'areaTop': likeEl.top,
              'areaRight': likeEl.right,
              'areaBottom': likeEl.bottom,
              'threshold': likeEl.threshold,
              'detectionType': 3, // IN_AREA
              'detectionAreaLeft': likeEl.detectionAreaLeft,
              'detectionAreaTop': likeEl.detectionAreaTop,
              'detectionAreaRight': likeEl.detectionAreaRight,
              'detectionAreaBottom': likeEl.detectionAreaBottom,
            },
          ],
          'actions': likeActions,
        });
      }
    }

    // 4. Sự kiện Bình luận mẫu xoay vòng (0 token AI) khi người dùng bật comment và có câu mẫu
    if (wantsComment && cleanComments.isNotEmpty) {
      final commentEl = elements.where((e) => e.role == 'comment').firstOrNull;
      if (commentEl != null) {
        final commentInputEl = elements.where((e) => e.role == 'comment_input').firstOrNull;
        final commentSendEl = elements.where((e) => e.role == 'comment_send').firstOrNull;
        final focusInputX = commentInputEl != null
            ? ((commentInputEl.left + commentInputEl.right) ~/ 2).clamp(0, screenWidth - 1)
            : (screenWidth * 0.42).round();
        final focusInputY = commentInputEl != null
            ? ((commentInputEl.top + commentInputEl.bottom) ~/ 2).clamp(0, screenHeight - 1)
            : (screenHeight * 0.93).round();

        final commentEvIds = List<int>.generate(cleanComments.length, (_) => nextEventId++);
        for (int cIdx = 0; cIdx < cleanComments.length; cIdx++) {
          final evId = commentEvIds[cIdx];
          final condId = nextConditionId++;
          int actP = 0;
          final commentActions = <Map<String, dynamic>>[
            buildClickAction(
              eventId: evId,
              actionPriority: actP++,
              name: 'Mo khung binh luan',
              conditionId: condId,
            ),
            buildPauseAction(
              eventId: evId,
              actionPriority: actP++,
              name: 'Cho khung binh luan mo',
              durationMs: 1500,
            ),
            buildClickLiteralAction(
              eventId: evId,
              actionPriority: actP++,
              name: 'Cham focus o nhap binh luan',
              x: focusInputX,
              y: focusInputY,
            ),
            buildPauseAction(
              eventId: evId,
              actionPriority: actP++,
              name: 'Cho o nhap binh luan san sang',
              durationMs: 900,
            ),
            {
              'action': {
                'id': nextActionId++,
                'eventId': evId,
                'priority': actP++,
                'name': 'Nhap binh luan mau #${cIdx + 1}',
                'type': 'TEXT',
                'textValue': cleanComments[cIdx],
                'textValidateInput': commentSendEl == null,
              },
              'gestureFingers': [],
              'intentExtras': [],
              'eventsToggle': [],
            },
            buildPauseAction(
              eventId: evId,
              actionPriority: actP++,
              name: 'Cho dien chu xong',
              durationMs: 700,
            ),
            if (commentSendEl != null) ...[
              buildClickLiteralAction(
                eventId: evId,
                actionPriority: actP++,
                name: 'Bam nut Gui binh luan',
                x: ((commentSendEl.left + commentSendEl.right) ~/ 2).clamp(0, screenWidth - 1),
                y: ((commentSendEl.top + commentSendEl.bottom) ~/ 2).clamp(0, screenHeight - 1),
              ),
              buildPauseAction(
                eventId: evId,
                actionPriority: actP++,
                name: 'Cho dang binh luan',
                durationMs: 1400,
              ),
            ] else
              buildPauseAction(
                eventId: evId,
                actionPriority: actP++,
                name: 'Cho gui binh luan',
                durationMs: 1200,
              ),
            {
              'action': {
                'id': nextActionId++,
                'eventId': evId,
                'priority': actP++,
                'name': 'Dong ban phim (Back 1)',
                'type': 'SYSTEM',
                'systemActionType': 'BACK',
              },
              'gestureFingers': [],
              'intentExtras': [],
              'eventsToggle': [],
            },
            buildPauseAction(
              eventId: evId,
              actionPriority: actP++,
              name: 'Cho dong ban phim',
              durationMs: 550,
            ),
            {
              'action': {
                'id': nextActionId++,
                'eventId': evId,
                'priority': actP++,
                'name': 'Dong khung binh luan (Back 2)',
                'type': 'SYSTEM',
                'systemActionType': 'BACK',
              },
              'gestureFingers': [],
              'intentExtras': [],
              'eventsToggle': [],
            },
            buildPauseAction(
              eventId: evId,
              actionPriority: actP++,
              name: 'Cho quay lai bang tin',
              durationMs: 900,
            ),
          ];

          if (wantsScroll) {
            commentActions.add(buildSwipeAction(
              eventId: evId,
              actionPriority: actP++,
              name: 'Luot sang bai/video tiep theo',
              x: swipeX,
              startY: swipeStartY,
              endY: swipeEndY,
            ));
            commentActions.add(buildPauseAction(
              eventId: evId,
              actionPriority: actP++,
              name: 'Cho giao dien on dinh',
              durationMs: spec.settlePauseMs,
            ));
          }

          // Nếu có nhiều câu mẫu -> tự xoay vòng sang câu kế tiếp bằng TOGGLE_EVENT
          if (cleanComments.length > 1) {
            final nextCommentEvId = commentEvIds[(cIdx + 1) % cleanComments.length];
            final toggleActionId = nextActionId++;
            commentActions.add({
              'action': {
                'id': toggleActionId,
                'eventId': evId,
                'priority': actP++,
                'name': 'Xoay sang cau binh luan #${((cIdx + 1) % cleanComments.length) + 1}',
                'type': 'TOGGLE_EVENT',
                'toggleAll': false,
              },
              'gestureFingers': [],
              'intentExtras': [],
              'eventsToggle': [
                {
                  'id': nextToggleId++,
                  'actionId': toggleActionId,
                  'type': 'DISABLE',
                  'toggleEventId': evId,
                },
                {
                  'id': nextToggleId++,
                  'actionId': toggleActionId,
                  'type': 'ENABLE',
                  'toggleEventId': nextCommentEvId,
                },
              ],
            });
          }

          events.add({
            'event': {
              'id': evId,
              'scenarioId': 1,
              'name': 'Binh luan mau #${cIdx + 1} (${spec.displayName})',
              'conditionOperator': 1,
              'priority': priority++,
              'enabledOnStart': cIdx == 0,
              'type': 'IMAGE_EVENT',
              'keepDetecting': false,
              'detectionCooldownMs': 3500,
            },
            'conditions': [
              {
                'id': condId,
                'eventId': evId,
                'name': commentEl.label,
                'type': 'ON_IMAGE_DETECTED',
                'priority': 0,
                'shouldBeDetected': true,
                'path': commentEl.templateFileName,
                'areaLeft': commentEl.left,
                'areaTop': commentEl.top,
                'areaRight': commentEl.right,
                'areaBottom': commentEl.bottom,
                'threshold': commentEl.threshold,
                'detectionType': 3,
                'detectionAreaLeft': commentEl.detectionAreaLeft,
                'detectionAreaTop': commentEl.detectionAreaTop,
                'detectionAreaRight': commentEl.detectionAreaRight,
                'detectionAreaBottom': commentEl.detectionAreaBottom,
              },
            ],
            'actions': commentActions,
          });
        }
      }
    }

    // 5. Sự kiện hẹn giờ cuộn tự động / dừng xem video / xen kẽ xem hình
    if (wantsScroll || events.isEmpty) {
      final scrollTimerMs = wantsWatchVideo
          ? spec.watchVideoDwellMs
          : (wantsViewPhoto ? (spec.fallbackScrollTimerMs + spec.viewPhotoDwellMs) : spec.fallbackScrollTimerMs);
      final swipeFallbackEndY = (screenHeight * ((spec.swipeEndYRatio + 0.08).clamp(0.2, 0.5))).round();

      if (wantsViewPhoto) {
        // Xoay vòng 2 nhịp bằng TOGGLE_EVENT:
        // - Nhịp 1: dừng xem (video/bài viết) đủ thời gian rồi lướt sang bài kế tiếp
        // - Nhịp 2: mở/ngắm hình ảnh -> vuốt ngang xem ảnh kế -> đóng quay lại bảng tin -> lướt sang bài kế tiếp
        final watchSwipeEvId = nextEventId++;
        final viewPhotoEvId = nextEventId++;

        final toggleToPhotoId = nextActionId++;
        events.add({
          'event': {
            'id': watchSwipeEvId,
            'scenarioId': 1,
            'name': wantsWatchVideo
                ? 'Dung xem video va luot (${spec.displayName})'
                : 'Tu cuon noi dung (${spec.displayName})',
            'conditionOperator': 1,
            'priority': priority++,
            'enabledOnStart': true,
            'type': 'TRIGGER_EVENT',
          },
          'conditions': [
            {
              'id': nextConditionId++,
              'eventId': watchSwipeEvId,
              'name': wantsWatchVideo
                  ? 'Dung xem video ${(scrollTimerMs / 1000).toStringAsFixed(1)}s roi cuon'
                  : 'Hen gio cuon moi ${(scrollTimerMs / 1000).toStringAsFixed(1)}s',
              'type': 'ON_TIMER_REACHED',
              'priority': 0,
              'timerValueMs': scrollTimerMs,
              'restartWhenReached': true,
            },
          ],
          'actions': [
            buildSwipeAction(
              eventId: watchSwipeEvId,
              actionPriority: 0,
              name: 'Cuon tim noi dung tiep theo',
              x: swipeX,
              startY: swipeStartY,
              endY: swipeFallbackEndY,
              durationMs: 380,
            ),
            buildPauseAction(
              eventId: watchSwipeEvId,
              actionPriority: 1,
              name: 'Cho nap noi dung moi',
              durationMs: 1200,
            ),
            {
              'action': {
                'id': toggleToPhotoId,
                'eventId': watchSwipeEvId,
                'priority': 2,
                'name': 'Chuyen sang nhip xem hinh',
                'type': 'TOGGLE_EVENT',
                'toggleAll': false,
              },
              'gestureFingers': [],
              'intentExtras': [],
              'eventsToggle': [
                {
                  'id': nextToggleId++,
                  'actionId': toggleToPhotoId,
                  'type': 'DISABLE',
                  'toggleEventId': watchSwipeEvId,
                },
                {
                  'id': nextToggleId++,
                  'actionId': toggleToPhotoId,
                  'type': 'ENABLE',
                  'toggleEventId': viewPhotoEvId,
                },
              ],
            },
          ],
        });

        int photoActP = 0;
        final photoTimerActions = <Map<String, dynamic>>[
          ...buildViewPhotoSequence(
            eventId: viewPhotoEvId,
            nextPriority: () => photoActP++,
          ),
          buildSwipeAction(
            eventId: viewPhotoEvId,
            actionPriority: photoActP++,
            name: 'Cuon sang bai tiep theo sau khi xem hinh',
            x: swipeX,
            startY: swipeStartY,
            endY: swipeFallbackEndY,
            durationMs: 380,
          ),
          buildPauseAction(
            eventId: viewPhotoEvId,
            actionPriority: photoActP++,
            name: 'Cho nap noi dung moi',
            durationMs: 1200,
          ),
        ];
        final toggleBackWatchId = nextActionId++;
        photoTimerActions.add({
          'action': {
            'id': toggleBackWatchId,
            'eventId': viewPhotoEvId,
            'priority': photoActP++,
            'name': 'Quay lai nhip xem va luot',
            'type': 'TOGGLE_EVENT',
            'toggleAll': false,
          },
          'gestureFingers': [],
          'intentExtras': [],
          'eventsToggle': [
            {
              'id': nextToggleId++,
              'actionId': toggleBackWatchId,
              'type': 'DISABLE',
              'toggleEventId': viewPhotoEvId,
            },
            {
              'id': nextToggleId++,
              'actionId': toggleBackWatchId,
              'type': 'ENABLE',
              'toggleEventId': watchSwipeEvId,
            },
          ],
        });

        events.add({
          'event': {
            'id': viewPhotoEvId,
            'scenarioId': 1,
            'name': 'Dung xem hinh anh (${spec.displayName})',
            'conditionOperator': 1,
            'priority': priority++,
            'enabledOnStart': false,
            'type': 'TRIGGER_EVENT',
          },
          'conditions': [
            {
              'id': nextConditionId++,
              'eventId': viewPhotoEvId,
              'name': 'Xem hinh moi ${(scrollTimerMs / 1000).toStringAsFixed(1)}s',
              'type': 'ON_TIMER_REACHED',
              'priority': 0,
              'timerValueMs': scrollTimerMs,
              'restartWhenReached': true,
            },
          ],
          'actions': photoTimerActions,
        });
      } else {
        final timerEvId = nextEventId++;
        events.add({
          'event': {
            'id': timerEvId,
            'scenarioId': 1,
            'name': wantsWatchVideo
                ? 'Dung xem video va tu cuon (${spec.displayName})'
                : 'Tu cuon noi dung (${spec.displayName})',
            'conditionOperator': 1,
            'priority': priority++,
            'enabledOnStart': true,
            'type': 'TRIGGER_EVENT',
          },
          'conditions': [
            {
              'id': nextConditionId++,
              'eventId': timerEvId,
              'name': wantsWatchVideo
                  ? 'Dung xem video ${(scrollTimerMs / 1000).toStringAsFixed(1)}s roi cuon'
                  : 'Hen gio cuon moi ${(scrollTimerMs / 1000).toStringAsFixed(1)}s',
              'type': 'ON_TIMER_REACHED',
              'priority': 0,
              'timerValueMs': scrollTimerMs,
              'restartWhenReached': true,
            },
          ],
          'actions': [
            buildSwipeAction(
              eventId: timerEvId,
              actionPriority: 0,
              name: 'Cuon tim noi dung tiep theo',
              x: swipeX,
              startY: swipeStartY,
              endY: swipeFallbackEndY,
              durationMs: 380,
            ),
            buildPauseAction(
              eventId: timerEvId,
              actionPriority: 1,
              name: 'Cho nap noi dung moi',
              durationMs: 1200,
            ),
          ],
        });
      }
    }

    final backupPayload = {
      'version': 25,
      'screenWidth': screenWidth,
      'screenHeight': screenHeight,
      'scenario': {
        'scenario': {
          'id': 1,
          'name': scenarioName,
          'detectionQuality': 1200,
          'computeRate': 0.0,
          'randomize': true,
          'keepScreenOn': true,
        },
        'events': events,
        'counters': [
          {
            'name': 'likes_done',
            'scenarioId': 1,
            'startingValue': 0.0,
          },
        ],
      },
    };

    final archive = Archive();
    final jsonBytes = utf8.encode(const JsonEncoder.withIndent('  ').convert(backupPayload));
    archive.addFile(ArchiveFile('1/1.json', jsonBytes.length, jsonBytes));

    templatePngByFileName.forEach((fileName, pngBytes) {
      archive.addFile(ArchiveFile('1/$fileName', pngBytes.length, pngBytes));
    });

    final zipped = ZipEncoder().encode(archive);
    return Uint8List.fromList(zipped);
  }

  /// Biên dịch nhanh kịch bản khởi đầu (bootstrap Smart `.zip` v25) ngoại tuyến mà KHÔNG mở ứng dụng MXH trước.
  /// Giúp Người dẫn đường luôn được khởi chạy và xác minh đang chạy TRƯỚC rồi mới mở ứng dụng MXH nối tiếp,
  /// sau đó cơ chế tự học trực tiếp (live self-learning) sẽ học các nút Like/Follow/Close thật ngay trong phiên chạy.
  Future<({String zipPath, String scenarioName})> buildBootstrapScenarioZip({
    required String adbExe,
    required String serial,
    required SocialPlatformSpec spec,
    String? customScenarioName,
    Iterable<String>? enabledActions,
    List<String>? sampleComments,
  }) async {
    final size = await queryDeviceScreenSize(adbExe: adbExe, serial: serial);
    final actionSet = (enabledActions != null && enabledActions.isNotEmpty)
        ? enabledActions.map((e) => e.trim().toLowerCase()).where((e) => e.isNotEmpty).toSet()
        : const <String>{'like', 'scroll', 'dismiss_popup'};
    final scenarioName = (customScenarioName != null && customScenarioName.trim().isNotEmpty)
        ? customScenarioName.trim()
        : buildScenarioNameForActions(spec, actionSet);
    final commentList = (sampleComments != null && sampleComments.isNotEmpty)
        ? sampleComments
        : (actionSet.contains('comment') ? defaultSampleCommentsForPlatform(spec.id) : const <String>[]);

    final zipBytes = compileSmartScenarioZip(
      scenarioName: scenarioName,
      spec: spec,
      screenWidth: size.width,
      screenHeight: size.height,
      elements: const [],
      templatePngByFileName: const {},
      enabledActions: actionSet,
      sampleComments: commentList,
    );

    final libDir = resolveLibraryDirectory();
    final slug = scenarioName
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9]+'), '_')
        .replaceAll(RegExp(r'^_+|_+$'), '');
    final outFile = File(p.join(libDir.path, '${slug.isNotEmpty ? slug : spec.id}_bootstrap_${size.width}x${size.height}.zip'));
    await outFile.writeAsBytes(zipBytes, flush: true);
    return (zipPath: outFile.path, scenarioName: scenarioName);
  }

  /// Lấy kích thước màn hình thật của thiết bị ADB (`1080x1920`).
  Future<({int width, int height})> queryDeviceScreenSize({
    required String adbExe,
    required String serial,
  }) async {
    final res = await _runRawAdb(adbExe, ['-s', serial, 'shell', 'wm', 'size']);
    final out = res.stdout.toString();
    final matches = RegExp(r'(\d+)x(\d+)').allMatches(out).toList();
    if (matches.isNotEmpty) {
      // Nếu có Override size thì lấy dòng cuối cùng
      final last = matches.last;
      return (width: int.parse(last.group(1)!), height: int.parse(last.group(2)!));
    }
    return (width: 1080, height: 1920);
  }

  /// Kiểm tra gói ứng dụng mục tiêu đã cài trên thiết bị (vd: chọn `com.zhiliaoapp.musically` hoặc `com.ss.android.ugc.trill`).
  Future<String?> resolveInstalledTargetPackage({
    required String adbExe,
    required String serial,
    required SocialPlatformSpec spec,
    String? explicitPackage,
  }) async {
    final candidates = <String>[
      if (explicitPackage != null && explicitPackage.trim().isNotEmpty) explicitPackage.trim(),
      ...spec.candidatePackages,
    ];
    if (candidates.isEmpty) return null;

    final res = await _runRawAdb(adbExe, ['-s', serial, 'shell', 'pm', 'list', 'packages']);
    if (res.exitCode != 0) return candidates.first;

    final installed = res.stdout
        .toString()
        .split(RegExp(r'\r?\n'))
        .map((line) => line.replaceFirst('package:', '').trim())
        .where((s) => s.isNotEmpty)
        .toSet();

    for (final c in candidates) {
      if (installed.contains(c)) return c;
    }
    return null;
  }

  /// Phát hiện ứng dụng đang mở ở tiền cảnh trên thiết bị Android (`mCurrentFocus` / `mFocusedApp`).
  Future<String?> detectForegroundPackage({
    required String adbExe,
    required String serial,
  }) async {
    try {
      final res = await _runRawAdb(adbExe, ['-s', serial, 'shell', 'dumpsys', 'window']);
      final out = res.stdout.toString();
      final regex = RegExp(r'(?:mCurrentFocus|mFocusedApp)=[^\n]*?([a-zA-Z0-9_]+(?:\.[a-zA-Z0-9_]+)+)/');
      for (final m in regex.allMatches(out)) {
        final pkg = m.group(1)?.trim() ?? '';
        if (pkg.isEmpty) continue;
        if (_isSystemOrIgnoredPackage(pkg)) continue;
        return pkg;
      }
    } catch (_) {}
    return null;
  }

  static bool _isSystemOrIgnoredPackage(String pkg) {
    final lower = pkg.toLowerCase();
    return lower == 'android' ||
        lower.startsWith('com.android.') ||
        lower.startsWith('com.google.android.apps.nexuslauncher') ||
        lower.startsWith('com.google.android.inputmethod') ||
        lower.startsWith('com.google.android.permissioncontroller') ||
        lower.startsWith('com.buzbuz.smartautoclicker');
  }

  /// Tự mở phần mềm trên thiết bị Android, kết hợp AI + quét UI để học các nút tương tác, cắt ảnh mẫu,
  /// biên dịch gói Smart-AutoClicker `.zip`, lưu vào kho tri thức SQLite và tự đồng bộ lên thiết bị.
  Future<SmartScenarioLearnResult> learnAndBuildScenario({
    required String serial,
    required String platform,
    String? explicitPackage,
    String? customScenarioName,
    String? personaKey,
    String? personaName,
    String? adbExeOverride,
    bool autoImportToDevice = true,
    bool useAiGuidance = true,
    bool launchAppFirst = true,
    String logActionType = 'learn_ui',
    List<String>? enabledActions,
    List<String>? sampleComments,
    int maxExploreSteps = 4,
    void Function(String status)? onStatus,
  }) async {
    final adbExe = (adbExeOverride != null && adbExeOverride.trim().isNotEmpty)
        ? adbExeOverride.trim()
        : await _adbManager.resolveAdbPath();

    final spec = SocialPlatformSpec.resolve(
      platformOrHint: platform,
      packageName: explicitPackage,
    );
    final actionSet = (enabledActions != null && enabledActions.isNotEmpty)
        ? enabledActions.map((e) => e.trim().toLowerCase()).where((e) => e.isNotEmpty).toSet()
        : const {'like', 'scroll', 'dismiss_popup'};
    final commentList = (sampleComments ?? const <String>[])
        .map((c) => c.trim())
        .where((c) => c.isNotEmpty)
        .toList();
    final requiresVisualRole = actionSet.contains('like') ||
        actionSet.contains('comment') ||
        actionSet.contains('subscribe');

    final scenarioName = (customScenarioName != null && customScenarioName.trim().isNotEmpty)
        ? customScenarioName.trim()
        : buildScenarioNameForActions(spec, actionSet);

    try {
      onStatus?.call('Đang kiểm tra ứng dụng ${spec.displayName} trên $serial...');
      final targetPkg = await resolveInstalledTargetPackage(
        adbExe: adbExe,
        serial: serial,
        spec: spec,
        explicitPackage: explicitPackage,
      );
      if (targetPkg == null || targetPkg.isEmpty) {
        final msg = 'Thiết bị $serial chưa cài đặt ứng dụng ${spec.displayName} (${spec.candidatePackages.join(', ')}).';
        await _dbService.insertClickerActivityLog(ClickerActivityLog(
          personaKey: personaKey,
          personaName: personaName,
          deviceSerial: serial,
          platform: spec.id,
          packageName: explicitPackage ?? spec.candidatePackages.firstOrNull ?? '',
          scenarioName: scenarioName,
          actionType: logActionType,
          status: 'failed',
          summary: msg,
        ));
        return SmartScenarioLearnResult(success: false, message: msg);
      }

      final size = await queryDeviceScreenSize(adbExe: adbExe, serial: serial);
      final resolution = '${size.width}x${size.height}';

      if (launchAppFirst) {
        // Cấp sẵn quyền thông báo cho ứng dụng đích để Android 13-16 không bật popup "Allow ... to send you notifications?"
        await _runRawAdb(adbExe, [
          '-s',
          serial,
          'shell',
          'pm',
          'grant',
          targetPkg,
          'android.permission.POST_NOTIFICATIONS',
        ]);
        onStatus?.call('Đang mở ${spec.displayName} ($targetPkg) trên $serial ($resolution)...');
        await _runRawAdb(adbExe, [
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
        // Đợi tối đa ~8s để ứng dụng nặng (như TikTok) thực sự lên tiền cảnh, tránh chụp nhầm màn hình ứng dụng trước đó
        final waitDeadline = DateTime.now().add(const Duration(seconds: 8));
        await Future.delayed(const Duration(seconds: 3));
        while (DateTime.now().isBefore(waitDeadline)) {
          final fg = await detectForegroundPackage(adbExe: adbExe, serial: serial);
          if (fg != null &&
              (fg == targetPkg || spec.candidatePackages.contains(fg))) {
            break;
          }
          await Future.delayed(const Duration(milliseconds: 1000));
        }
      }

      final learnedByRole = <String, LearnedUiElement>{};
      final templatesByFileName = <String, Uint8List>{};
      String detectedLang = 'unknown';
      bool sawLoginScreen = false;
      bool usedAiClassifier = false;
      int condSeq = 101;

      final libDir = resolveLibraryDirectory();
      final slug = '${spec.id}_$resolution';
      bool attemptedYoutubeShortsSwitch = false;

      for (int step = 0; step < maxExploreSteps; step++) {
        onStatus?.call('Đang chụp màn hình và phân tích giao diện ${spec.displayName} (bước ${step + 1}/$maxExploreSteps)...');

        String xmlStr = '';
        for (int dismissTry = 0; dismissTry < 3; dismissTry++) {
          final dumpRes = await _runRawAdb(adbExe, [
            '-s',
            serial,
            'shell',
            'uiautomator dump /sdcard/mxh_learn_ui.xml && cat /sdcard/mxh_learn_ui.xml',
          ]);
          xmlStr = dumpRes.stdout.toString();
          final blockingPopup = findBlockingPopupButtonInXml(
            xmlContent: xmlStr,
            screenWidth: size.width,
            screenHeight: size.height,
          );
          if (blockingPopup == null) break;
          onStatus?.call('Phát hiện popup che màn hình ("${blockingPopup.label}"), đang tự động tắt trước...');
          await _runRawAdb(adbExe, [
            '-s',
            serial,
            'shell',
            'input',
            'tap',
            '${blockingPopup.cx}',
            '${blockingPopup.cy}',
          ]);
          await Future.delayed(const Duration(seconds: 2));
        }

        final screenRes = await _runRawAdb(
          adbExe,
          ['-s', serial, 'exec-out', 'screencap', '-p'],
          binaryStdout: true,
        );
        final rawPng = screenRes.stdout is List<int>
            ? Uint8List.fromList(screenRes.stdout as List<int>)
            : Uint8List(0);

        final heuristic = analyzeUiXml(
          xmlContent: xmlStr,
          platformId: spec.id,
          screenWidth: size.width,
          screenHeight: size.height,
        );
        final mergedCandidates = <DiscoveredUiCandidate>[...heuristic.candidates];

        if (heuristic.detectedLanguage != 'unknown') {
          detectedLang = heuristic.detectedLanguage;
        }
        if (heuristic.looksLikeLoginScreen) {
          sawLoginScreen = true;
        }

        // Gọi AI hỗ trợ phân tích UI nếu heuristic chưa tìm thấy nút Like, hoặc app là nền tảng mới/tùy chỉnh, hoặc có AI classifier override
        final needsAiAssist = useAiGuidance &&
            (_aiUiClassifierOverride != null ||
                !mergedCandidates.any((c) => c.role == 'like') ||
                !SocialPlatformSpec.presets.any((p) => p.id == spec.id));
        if (needsAiAssist && xmlStr.trim().isNotEmpty) {
          onStatus?.call('AI đang phân tích bố cục giao diện ${spec.displayName} để học vị trí nút tương tác...');
          final aiAnalysis = await analyzeUiWithAi(
            xmlContent: xmlStr,
            platformName: spec.displayName,
            packageName: targetPkg,
            screenWidth: size.width,
            screenHeight: size.height,
          );
          if (aiAnalysis != null) {
            usedAiClassifier = true;
            mergedCandidates.addAll(aiAnalysis.candidates);
            mergedCandidates.sort((a, b) => b.score.compareTo(a.score));
            if (aiAnalysis.detectedLanguage != 'unknown') {
              detectedLang = aiAnalysis.detectedLanguage;
            }
            if (aiAnalysis.looksLikeLoginScreen) {
              sawLoginScreen = true;
            }
          }
        }

        if (rawPng.length > 100) {
          for (final cand in mergedCandidates) {
            if (learnedByRole.containsKey(cand.role)) continue;

            final cropped = tightCropButtonTemplate(
              fullScreenshotPng: rawPng,
              left: cand.left,
              top: cand.top,
              right: cand.right,
              bottom: cand.bottom,
            );
            if (cropped == null) continue;

            final fileName = 'Condition_${condSeq++}.png';
            final templateFile = File(p.join(libDir.path, '${slug}_$fileName'));
            await templateFile.writeAsBytes(cropped.pngBytes, flush: true);

            final topSafe = (size.height * 0.12).round();
            final bottomSafe = (size.height * 0.94).round();
            final detLeft = cand.role == 'like'
                ? (cropped.left - 90).clamp(0, size.width - 1)
                : 0;
            final detRight = cand.role == 'like'
                ? (cropped.right + 120).clamp(detLeft + 1, size.width)
                : size.width;

            learnedByRole[cand.role] = LearnedUiElement(
              role: cand.role,
              label: cand.label,
              left: cropped.left,
              top: cropped.top,
              right: cropped.right,
              bottom: cropped.bottom,
              detectionAreaLeft: detLeft,
              detectionAreaTop: topSafe,
              detectionAreaRight: detRight,
              detectionAreaBottom: bottomSafe,
              threshold: cand.role == 'like' ? 12 : 15,
              templateFileName: fileName,
              templateLocalPath: templateFile.path,
              sampleText: cand.sampleText,
            );
            templatesByFileName[fileName] = cropped.pngBytes;
          }
        }

        final hasPrimaryVisual = (!actionSet.contains('like') || learnedByRole.containsKey('like')) &&
            (!actionSet.contains('comment') || learnedByRole.containsKey('comment')) &&
            (!actionSet.contains('subscribe') || learnedByRole.containsKey('subscribe'));
        if (!requiresVisualRole || hasPrimaryVisual) {
          break;
        }

        // Chưa thấy nút Like (vd: Trang chủ YouTube chỉ hiện ảnh thumbnail, hoặc Stories trên Facebook)
        if (step < maxExploreSteps - 1) {
          if (spec.id == 'youtube' && !attemptedYoutubeShortsSwitch && !learnedByRole.containsKey('like')) {
            attemptedYoutubeShortsSwitch = true;
            final shortsTab = findYoutubeShortsTabInXml(
              xmlContent: xmlStr,
              screenHeight: size.height,
            );
            if (shortsTab != null) {
              onStatus?.call('Trang chủ YouTube chưa hiện nút Like — đang chuyển sang mục YouTube Shorts để AI học nút tương tác...');
              await _runRawAdb(adbExe, ['-s', serial, 'shell', 'input', 'tap', '${shortsTab.cx}', '${shortsTab.cy}']);
            } else {
              onStatus?.call('Đang mở YouTube Shorts trực tiếp để AI học nút Like / Comment / Subscribe...');
              await _runRawAdb(adbExe, [
                '-s',
                serial,
                'shell',
                'am',
                'start',
                '-a',
                'android.intent.action.VIEW',
                '-d',
                'https://www.youtube.com/shorts',
                '-p',
                'com.google.android.youtube',
              ]);
            }
            await Future.delayed(const Duration(seconds: 4));
            continue;
          }
          onStatus?.call('Chưa thấy nút Like trên khung hình hiện tại, đang cuộn xuống để AI học tiếp...');
          final cx = (size.width * 0.5).round();
          final sy = (size.height * 0.78).round();
          final ey = (size.height * 0.42).round();
          await _runRawAdb(adbExe, ['-s', serial, 'shell', 'input', 'swipe', '$cx', '$sy', '$cx', '$ey', '350']);
          await Future.delayed(const Duration(seconds: 2));
        }
      }

      final hasAnyRequestedVisual = (actionSet.contains('like') && learnedByRole.containsKey('like')) ||
          (actionSet.contains('comment') && learnedByRole.containsKey('comment')) ||
          (actionSet.contains('subscribe') && learnedByRole.containsKey('subscribe'));
      if (requiresVisualRole && !hasAnyRequestedVisual) {
        final reason = sawLoginScreen
            ? 'Ứng dụng ${spec.displayName} trên $serial đang ở màn hình đăng nhập. Hãy đăng nhập tài khoản trước rồi cho AI học lại.'
            : 'Không tìm thấy nút tương tác (${actionSet.join(', ')}) trên ${spec.displayName} sau $maxExploreSteps lượt quét màn hình.';
        await _dbService.insertClickerActivityLog(ClickerActivityLog(
          personaKey: personaKey,
          personaName: personaName,
          deviceSerial: serial,
          platform: spec.id,
          packageName: targetPkg,
          scenarioName: scenarioName,
          actionType: logActionType,
          status: 'failed',
          summary: reason,
        ));
        return SmartScenarioLearnResult(success: false, message: reason);
      }

      // Nếu có bật hành động Bình luận và đã tìm thấy nút Comment -> mở thử khung bình luận 1 nhịp để học tọa độ thật của ô EditText & nút Gửi
      if (actionSet.contains('comment') && learnedByRole.containsKey('comment')) {
        try {
          final cEl = learnedByRole['comment']!;
          final cx = ((cEl.left + cEl.right) ~/ 2).clamp(0, size.width - 1);
          final cy = ((cEl.top + cEl.bottom) ~/ 2).clamp(0, size.height - 1);
          onStatus?.call('Đang dò vị trí ô nhập và nút Gửi bình luận trên ${spec.displayName}...');
          await _runRawAdb(adbExe, ['-s', serial, 'shell', 'input', 'tap', '$cx', '$cy']);
          await Future.delayed(const Duration(milliseconds: 1700));

          final sheetDump = await _runRawAdb(adbExe, [
            '-s',
            serial,
            'shell',
            'uiautomator dump /sdcard/mxh_learn_comment.xml && cat /sdcard/mxh_learn_comment.xml',
          ]);
          var probed = findCommentBoxAndSendInXml(
            xmlContent: sheetDump.stdout.toString(),
            screenWidth: size.width,
            screenHeight: size.height,
          );

          if (probed.commentInput != null) {
            final inp = probed.commentInput!;
            learnedByRole['comment_input'] = LearnedUiElement(
              role: 'comment_input',
              label: 'Ô nhập bình luận (${inp.label})',
              left: inp.left,
              top: inp.top,
              right: inp.right,
              bottom: inp.bottom,
              detectionAreaLeft: 0,
              detectionAreaTop: 0,
              detectionAreaRight: size.width,
              detectionAreaBottom: size.height,
              templateFileName: '',
              sampleText: inp.label,
            );

            // Chạm vào ô nhập để bật bàn phím và bắt đúng tọa độ nút Gửi khi bàn phím đang mở
            if (probed.commentSend == null) {
              final ix = ((inp.left + inp.right) ~/ 2).clamp(0, size.width - 1);
              final iy = ((inp.top + inp.bottom) ~/ 2).clamp(0, size.height - 1);
              await _runRawAdb(adbExe, ['-s', serial, 'shell', 'input', 'tap', '$ix', '$iy']);
              await Future.delayed(const Duration(milliseconds: 1200));
              final focusedDump = await _runRawAdb(adbExe, [
                '-s',
                serial,
                'shell',
                'uiautomator dump /sdcard/mxh_learn_comment2.xml && cat /sdcard/mxh_learn_comment2.xml',
              ]);
              probed = findCommentBoxAndSendInXml(
                xmlContent: focusedDump.stdout.toString(),
                screenWidth: size.width,
                screenHeight: size.height,
              );
            }
          }

          if (probed.commentSend != null) {
            final snd = probed.commentSend!;
            learnedByRole['comment_send'] = LearnedUiElement(
              role: 'comment_send',
              label: 'Nút Gửi bình luận (${snd.label})',
              left: snd.left,
              top: snd.top,
              right: snd.right,
              bottom: snd.bottom,
              detectionAreaLeft: 0,
              detectionAreaTop: 0,
              detectionAreaRight: size.width,
              detectionAreaBottom: size.height,
              templateFileName: '',
              sampleText: snd.label,
            );
          }

          // Đóng gọn bàn phím và khung bình luận về lại bảng tin
          await _runRawAdb(adbExe, ['-s', serial, 'shell', 'input', 'keyevent', '4']);
          await Future.delayed(const Duration(milliseconds: 500));
          await _runRawAdb(adbExe, ['-s', serial, 'shell', 'input', 'keyevent', '4']);
          await Future.delayed(const Duration(milliseconds: 500));
        } catch (_) {}
      }

      final learnedElements = learnedByRole.values.toList();
      onStatus?.call('Đang biên dịch kịch bản Smart "$scenarioName" (${learnedElements.length} mẫu ảnh)...');

      final zipBytes = compileSmartScenarioZip(
        scenarioName: scenarioName,
        spec: spec,
        screenWidth: size.width,
        screenHeight: size.height,
        elements: learnedElements,
        templatePngByFileName: templatesByFileName,
        enabledActions: actionSet,
        sampleComments: commentList,
      );

      final safeFileSlug = scenarioName
          .toLowerCase()
          .replaceAll(RegExp(r'[^a-z0-9]+'), '_')
          .replaceAll(RegExp(r'^_+|_+$'), '');
      final zipFile = File(p.join(libDir.path, '${safeFileSlug}_$resolution.zip'));
      await zipFile.writeAsBytes(zipBytes, flush: true);

      final knowledge = ClickerLearnedKnowledge(
        platform: spec.id,
        packageName: targetPkg,
        screenResolution: resolution,
        uiLanguage: detectedLang,
        scenarioName: scenarioName,
        scenarioZipPath: zipFile.path,
        elements: learnedElements,
        deviceSerial: serial,
        personaKey: personaKey,
      );
      final savedId = await _dbService.upsertClickerKnowledge(knowledge);
      final persisted = savedId > 0 ? knowledge.copyWith(id: savedId) : knowledge;

      bool importedToDevice = false;
      if (autoImportToDevice) {
        try {
          final pkg = await _clickerService.ensureInstalled(
            adbExe: adbExe,
            serial: serial,
            onStatus: onStatus,
          );
          await _clickerService.grantAllPermissions(
            adbExe: adbExe,
            serial: serial,
            packageName: pkg,
          );
          final impStatus = await _clickerService.pushAndImportBackup(
            adbExe: adbExe,
            serial: serial,
            packageName: pkg,
            localZipPath: zipFile.path,
            onStatus: onStatus,
          );
          importedToDevice = impStatus != null && impStatus.ok;
        } catch (_) {}
      }

      final rolesSummary = learnedElements.map((e) => '${e.role}(${e.width}x${e.height})').join(', ');
      final modeLabel = usedAiClassifier ? 'AI + UI' : 'UI';
      final summary =
          'Đã tự học ($modeLabel) ${spec.displayName} ($resolution, ngôn ngữ: $detectedLang) gồm [$rolesSummary], '
          'tạo kịch bản "$scenarioName"${importedToDevice ? ' và tự nạp kiến thức vào ${SmartAutoClickerService.displayAppName} trên $serial' : ''}.';

      await _dbService.insertClickerActivityLog(ClickerActivityLog(
        personaKey: personaKey,
        personaName: personaName,
        deviceSerial: serial,
        platform: spec.id,
        packageName: targetPkg,
        scenarioName: scenarioName,
        actionType: logActionType,
        status: 'success',
        summary: summary,
        metadata: {
          'resolution': resolution,
          'language': detectedLang,
          'usedAiClassifier': usedAiClassifier,
          'zipPath': zipFile.path,
          'elements': learnedElements.map((e) => e.toJson()).toList(),
          'importedToDevice': importedToDevice,
        },
      ));

      return SmartScenarioLearnResult(
        success: true,
        knowledge: persisted,
        importedToDevice: importedToDevice,
        message: summary,
      );
    } catch (e) {
      final errMsg = 'Lỗi tự học giao diện ${spec.displayName}: $e';
      await _dbService.insertClickerActivityLog(ClickerActivityLog(
        personaKey: personaKey,
        personaName: personaName,
        deviceSerial: serial,
        platform: spec.id,
        packageName: explicitPackage ?? spec.candidatePackages.firstOrNull ?? '',
        scenarioName: scenarioName,
        actionType: logActionType,
        status: 'failed',
        summary: errMsg,
      ));
      return SmartScenarioLearnResult(success: false, message: errMsg);
    }
  }

  /// Tự động rút trích kiến thức từ phiên AI vừa sử dụng một ứng dụng (Facebook, TikTok, YouTube, Instagram...)
  /// trên thiết bị Android mà không làm gián đoạn ứng dụng đang mở, lưu vào kho tri thức và đồng bộ lên Smart-AutoClicker.
  Future<SmartScenarioLearnResult?> learnFromAiDeviceSession({
    required String serial,
    String? adbExeOverride,
    String? hintUrlOrText,
    String? personaKey,
    String? personaName,
    bool forceRefresh = false,
  }) async {
    try {
      final adbExe = (adbExeOverride != null && adbExeOverride.trim().isNotEmpty)
          ? adbExeOverride.trim()
          : await _adbManager.resolveAdbPath();

      final fgPkg = await detectForegroundPackage(adbExe: adbExe, serial: serial);
      final hint = hintUrlOrText?.trim() ?? '';
      if ((fgPkg == null || fgPkg.isEmpty) && hint.isEmpty) {
        return null;
      }

      final spec = SocialPlatformSpec.resolve(
        platformOrHint: hint,
        packageName: fgPkg,
      );
      if (spec.id == 'custom' && (fgPkg == null || fgPkg.isEmpty)) {
        return null;
      }

      final size = await queryDeviceScreenSize(adbExe: adbExe, serial: serial);
      final resolution = '${size.width}x${size.height}';

      // Tránh học lặp lại nếu đã có kiến thức mới (< 12 giờ) cho cùng phần mềm + độ phân giải
      if (!forceRefresh) {
        final existing = await _dbService.findBestClickerKnowledge(
          platform: spec.id,
          packageName: fgPkg,
          screenResolution: resolution,
        );
        if (existing != null &&
            existing.screenResolution == resolution &&
            File(existing.scenarioZipPath).existsSync() &&
            DateTime.now().difference(existing.updatedAt) < const Duration(hours: 12)) {
          return null;
        }
      }

      return await learnAndBuildScenario(
        serial: serial,
        platform: spec.id,
        explicitPackage: fgPkg,
        customScenarioName: spec.defaultScenarioName,
        personaKey: personaKey,
        personaName: personaName,
        adbExeOverride: adbExe,
        autoImportToDevice: true,
        useAiGuidance: true,
        launchAppFirst: false, // Đang ở đúng màn hình AI vừa thao tác, không khởi động lại app
        logActionType: 'ai_distill',
        maxExploreSteps: 2,
      );
    } catch (_) {
      return null;
    }
  }

  /// Tự học bổ sung trực tiếp từ màn hình đang chạy (dùng cây UI XML đã lấy từ `DUMP_UI_TREE` + `screencap -p`,
  /// tuyệt đối KHÔNG gọi `uiautomator dump` nên KHÔNG làm ngắt `AccessibilityService` của Người dẫn đường!).
  ///
  /// Hỗ trợ 2 trường hợp:
  /// 1) Bắt được nút quảng cáo / popup (`Close` / `X`) mới (`explicitPopupCandidate`) -> cắt mẫu ảnh, gộp bổ sung
  ///    vào kịch bản hiện tại để lần sau Người dẫn đường tự bấm native 0ms.
  /// 2) Phát hiện phần mềm đổi giao diện / kịch bản cũ không còn bấm trúng nút tương tác (`refreshInteractiveRoles`)
  ///    -> chụp mẫu mới của nút Like/Follow/Comment (kèm AI hỗ trợ nếu màn hình lạ), hợp nhất vào kho tri thức & biên dịch lại `.zip`.
  Future<LiveSelfLearnResult> learnAndMergeLiveScreen({
    required String serial,
    required String adbExe,
    required SocialPlatformSpec spec,
    required String scenarioName,
    required String xmlContent,
    required int screenWidth,
    required int screenHeight,
    required List<String> enabledActions,
    List<String> sampleComments = const [],
    ({int left, int top, int right, int bottom, String label, String role})? explicitPopupCandidate,
    bool refreshInteractiveRoles = false,
    bool useAiGuidance = true,
    String? personaKey,
    String? personaName,
    bool recordHistory = true,
    void Function(String status)? onStatus,
  }) async {
    try {
      final resolution = '${screenWidth}x$screenHeight';
      final actionSet = enabledActions
          .map((e) => e.trim().toLowerCase())
          .where((e) => e.isNotEmpty)
          .toSet();
      final effectiveActions = actionSet.isEmpty ? const {'like', 'scroll', 'dismiss_popup'} : actionSet;

      // 1. Nạp kiến thức cũ (nếu có) và khôi phục toàn bộ ảnh mẫu .png cũ để gộp bổ sung không làm mất kiến thức trước đó
      ClickerLearnedKnowledge? existing;
      try {
        existing = await _dbService.findBestClickerKnowledge(
          scenarioName: scenarioName,
          platform: spec.id,
          screenResolution: resolution,
        );
        existing ??= await _dbService.findBestClickerKnowledge(
          platform: spec.id,
          screenResolution: resolution,
        );
      } catch (_) {}

      final mergedElements = <LearnedUiElement>[];
      final templatesByFileName = <String, Uint8List>{};
      int maxCondNum = 100;

      if (existing != null) {
        Map<String, Uint8List> zipImages = const {};
        if (existing.scenarioZipPath.isNotEmpty && File(existing.scenarioZipPath).existsSync()) {
          try {
            final archive = ZipDecoder().decodeBytes(await File(existing.scenarioZipPath).readAsBytes());
            final extracted = <String, Uint8List>{};
            for (final f in archive.files) {
              if (!f.isFile || !f.name.toLowerCase().endsWith('.png')) continue;
              final base = p.basename(f.name);
              extracted[base] = Uint8List.fromList(f.content as List<int>);
            }
            zipImages = extracted;
          } catch (_) {}
        }

        for (final el in existing.elements) {
          final fn = el.templateFileName.trim();
          if (fn.isNotEmpty) {
            final numMatch = RegExp(r'(\d+)').firstMatch(fn);
            if (numMatch != null) {
              final n = int.tryParse(numMatch.group(1)!) ?? 100;
              if (n > maxCondNum) maxCondNum = n;
            }
            Uint8List? bytes;
            if (el.templateLocalPath != null &&
                el.templateLocalPath!.isNotEmpty &&
                File(el.templateLocalPath!).existsSync()) {
              try {
                bytes = await File(el.templateLocalPath!).readAsBytes();
              } catch (_) {}
            }
            bytes ??= zipImages[fn];
            if (bytes != null && bytes.isNotEmpty) {
              templatesByFileName[fn] = bytes;
              mergedElements.add(el);
            }
          } else {
            // Phần tử tọa độ không cần ảnh mẫu (vd: comment_input, comment_send)
            mergedElements.add(el);
          }
        }
      }

      // 2. Xác định các ứng viên cần học bổ sung từ màn hình hiện tại
      final candidatesToLearn = <DiscoveredUiCandidate>[];
      String detectedLang = existing?.uiLanguage ?? 'unknown';
      final dominantPkg = extractDominantPackageFromXml(xmlContent) ??
          (existing?.packageName.isNotEmpty == true
              ? existing!.packageName
              : (spec.candidatePackages.firstOrNull ?? ''));

      if (explicitPopupCandidate != null) {
        final dup = mergedElements.any((e) =>
            (e.role == 'skip_ad' || e.role == 'dismiss_popup') &&
            (e.left - explicitPopupCandidate.left).abs() <= 24 &&
            (e.top - explicitPopupCandidate.top).abs() <= 24 &&
            (e.right - explicitPopupCandidate.right).abs() <= 24 &&
            (e.bottom - explicitPopupCandidate.bottom).abs() <= 24);
        if (!dup) {
          candidatesToLearn.add(DiscoveredUiCandidate(
            role: explicitPopupCandidate.role,
            label: explicitPopupCandidate.label,
            left: explicitPopupCandidate.left,
            top: explicitPopupCandidate.top,
            right: explicitPopupCandidate.right,
            bottom: explicitPopupCandidate.bottom,
            sampleText: explicitPopupCandidate.label,
            score: 100,
          ));
        }
      }

      if (refreshInteractiveRoles) {
        final heuristic = analyzeUiXml(
          xmlContent: xmlContent,
          platformId: spec.id,
          screenWidth: screenWidth,
          screenHeight: screenHeight,
        );
        if (heuristic.detectedLanguage != 'unknown') {
          detectedLang = heuristic.detectedLanguage;
        }
        final combined = <DiscoveredUiCandidate>[...heuristic.candidates];

        final wantsLike = effectiveActions.contains('like');
        final wantsSubscribe = effectiveActions.contains('subscribe');
        final wantsComment = effectiveActions.contains('comment');
        final missingPrimary = (wantsLike && !combined.any((c) => c.role == 'like')) ||
            (wantsSubscribe && !combined.any((c) => c.role == 'subscribe'));

        if (useAiGuidance && missingPrimary && xmlContent.trim().isNotEmpty) {
          final aiRes = await analyzeUiWithAi(
            xmlContent: xmlContent,
            platformName: spec.displayName,
            packageName: dominantPkg,
            screenWidth: screenWidth,
            screenHeight: screenHeight,
          );
          if (aiRes != null) {
            combined.addAll(aiRes.candidates);
            combined.sort((a, b) => b.score.compareTo(a.score));
          }
        }

        final desiredRoles = <String>{
          if (wantsLike) 'like',
          if (wantsSubscribe) 'subscribe',
          if (wantsComment) 'comment',
          'skip_ad',
        };
        final pickedRoles = <String>{};
        for (final cand in combined) {
          if (!desiredRoles.contains(cand.role) || pickedRoles.contains(cand.role)) continue;
          pickedRoles.add(cand.role);
          candidatesToLearn.add(cand);
        }
      }

      if (candidatesToLearn.isEmpty) {
        return const LiveSelfLearnResult(
          learned: false,
          message: 'Không phát hiện mẫu giao diện mới nào cần bổ sung.',
        );
      }

      // 3. Chụp ảnh màn hình trực tiếp bằng screencap -p (an toàn 100%, không làm ngắt AccessibilityService)
      final capRes = await _runRawAdb(
        adbExe,
        ['-s', serial, 'exec-out', 'screencap', '-p'],
        binaryStdout: true,
      );
      final rawPng = capRes.stdout is List<int>
          ? Uint8List.fromList(capRes.stdout as List<int>)
          : Uint8List(0);
      if (rawPng.length <= 100) {
        return const LiveSelfLearnResult(
          learned: false,
          message: 'Không chụp được ảnh màn hình để cắt mẫu học bổ sung.',
        );
      }

      final libDir = resolveLibraryDirectory();
      final slug = '${spec.id}_$resolution';
      int condSeq = maxCondNum + 1;
      int addedOrUpdated = 0;
      final learnedLabels = <String>[];
      final topSafe = (screenHeight * 0.04).round();
      final bottomSafe = (screenHeight * 0.96).round();

      for (final cand in candidatesToLearn) {
        final cropped = tightCropButtonTemplate(
          fullScreenshotPng: rawPng,
          left: cand.left,
          top: cand.top,
          right: cand.right,
          bottom: cand.bottom,
        );
        if (cropped == null) continue;

        final fileName = 'Condition_${condSeq++}.png';
        final templateFile = File(p.join(libDir.path, '${slug}_$fileName'));
        await templateFile.writeAsBytes(cropped.pngBytes, flush: true);

        final isPopupRole = cand.role == 'skip_ad' || cand.role == 'dismiss_popup';
        final detLeft = cand.role == 'like'
            ? (cropped.left - 90).clamp(0, screenWidth - 1)
            : 0;
        final detRight = cand.role == 'like'
            ? (cropped.right + 120).clamp(detLeft + 1, screenWidth)
            : screenWidth;

        final newElement = LearnedUiElement(
          role: cand.role,
          label: cand.label,
          left: cropped.left,
          top: cropped.top,
          right: cropped.right,
          bottom: cropped.bottom,
          detectionAreaLeft: detLeft,
          detectionAreaTop: isPopupRole ? topSafe : (screenHeight * 0.12).round(),
          detectionAreaRight: detRight,
          detectionAreaBottom: bottomSafe,
          threshold: cand.role == 'like' ? 12 : 15,
          templateFileName: fileName,
          templateLocalPath: templateFile.path,
          sampleText: cand.sampleText,
        );

        if (isPopupRole) {
          // Thêm mẫu đóng quảng cáo / Close / X mới, giữ tối đa 6 mẫu gần nhất để kịch bản gọn nhẹ
          mergedElements.add(newElement);
          final popupIndices = <int>[];
          for (int i = 0; i < mergedElements.length; i++) {
            final r = mergedElements[i].role;
            if (r == 'skip_ad' || r == 'dismiss_popup') popupIndices.add(i);
          }
          while (popupIndices.length > 6) {
            final removeIdx = popupIndices.removeAt(0);
            mergedElements.removeAt(removeIdx);
            for (int k = 0; k < popupIndices.length; k++) {
              popupIndices[k] -= 1;
            }
          }
        } else {
          // Với role tương tác (like/subscribe/comment): thay thế mẫu cũ bằng mẫu giao diện mới nhất
          mergedElements.removeWhere((e) => e.role == cand.role);
          mergedElements.add(newElement);
        }

        templatesByFileName[fileName] = cropped.pngBytes;
        addedOrUpdated++;
        learnedLabels.add(cand.label.isNotEmpty ? cand.label : cand.role);
      }

      if (addedOrUpdated == 0) {
        return const LiveSelfLearnResult(
          learned: false,
          message: 'Không cắt được mẫu ảnh hợp lệ từ khung hình hiện tại.',
        );
      }

      // Chỉ giữ lại các tệp ảnh .png còn được tham chiếu bởi mergedElements
      final activeFiles = mergedElements
          .map((e) => e.templateFileName)
          .where((fn) => fn.isNotEmpty)
          .toSet();
      final cleanedTemplates = <String, Uint8List>{
        for (final fn in activeFiles)
          if (templatesByFileName.containsKey(fn)) fn: templatesByFileName[fn]!,
      };

      onStatus?.call(
        'Đang biên dịch lại kịch bản "$scenarioName" với $addedOrUpdated mẫu vừa tự học (${learnedLabels.join(', ')})...',
      );
      final zipBytes = compileSmartScenarioZip(
        scenarioName: scenarioName,
        spec: spec,
        screenWidth: screenWidth,
        screenHeight: screenHeight,
        elements: mergedElements,
        templatePngByFileName: cleanedTemplates,
        enabledActions: effectiveActions,
        sampleComments: sampleComments,
      );

      final safeFileSlug = scenarioName
          .toLowerCase()
          .replaceAll(RegExp(r'[^a-z0-9]+'), '_')
          .replaceAll(RegExp(r'^_+|_+$'), '');
      final zipFile = File(p.join(libDir.path, '${safeFileSlug}_$resolution.zip'));
      await zipFile.writeAsBytes(zipBytes, flush: true);

      final knowledge = ClickerLearnedKnowledge(
        id: existing?.id,
        platform: spec.id,
        packageName: dominantPkg,
        screenResolution: resolution,
        uiLanguage: detectedLang,
        scenarioName: scenarioName,
        scenarioZipPath: zipFile.path,
        elements: mergedElements,
        deviceSerial: serial,
        personaKey: personaKey,
      );
      ClickerLearnedKnowledge persisted = knowledge;
      if (recordHistory) {
        try {
          final savedId = await _dbService.upsertClickerKnowledge(knowledge);
          if (savedId > 0) persisted = knowledge.copyWith(id: savedId);
          await _dbService.insertClickerActivityLog(ClickerActivityLog(
            personaKey: personaKey,
            personaName: personaName,
            deviceSerial: serial,
            platform: spec.id,
            packageName: dominantPkg,
            scenarioName: scenarioName,
            actionType: 'live_self_learn',
            status: 'success',
            summary:
                'Tự học bổ sung trực tiếp $addedOrUpdated mẫu mới (${learnedLabels.join(', ')}) và nâng cấp kịch bản "$scenarioName" (tổng ${mergedElements.length} mẫu).',
            metadata: {
              'resolution': resolution,
              'learnedLabels': learnedLabels,
              'totalElements': mergedElements.length,
              'zipPath': zipFile.path,
            },
          ));
        } catch (_) {}
      }

      return LiveSelfLearnResult(
        learned: true,
        addedOrUpdatedCount: addedOrUpdated,
        learnedLabels: learnedLabels,
        scenarioZipPath: zipFile.path,
        knowledge: persisted,
        message: 'Đã tự học bổ sung $addedOrUpdated mẫu (${learnedLabels.join(', ')}).',
      );
    } catch (e) {
      return LiveSelfLearnResult(
        learned: false,
        message: 'Lỗi tự học bổ sung trực tiếp: $e',
      );
    }
  }
}
