import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:xml/xml.dart' as xml;
import '../../models/comment_reply_log_model.dart';
import '../../models/persona_profile_model.dart';
import 'adb_manager_service.dart';
import 'browser_cdp_service.dart';
import 'database_service.dart';
import 'local_config_service.dart';
import 'persona_service.dart';
import 'smart_autoclicker_service.dart';
import 'smart_live_comment_service.dart';
import 'smart_scenario_builder_service.dart';
import 'socks5_proxy_service.dart';

typedef AutoReplyAiGenerator = Future<String?> Function({
  required PersonaProfile persona,
  required String platform,
  required String commentAuthor,
  required String commentText,
  required List<String> recentReplies,
});

class DetectedCommentItem {
  final String author;
  final String text;
  final String platform;
  final String targetUrl;
  final String fingerprint;
  final String? domReplyBtnId;
  final ({int left, int top, int right, int bottom, String label})? androidReplyBounds;

  const DetectedCommentItem({
    required this.author,
    required this.text,
    required this.platform,
    required this.targetUrl,
    required this.fingerprint,
    this.domReplyBtnId,
    this.androidReplyBounds,
  });
}

class AndroidCommentScanResult {
  final List<DetectedCommentItem> comments;
  final ({int left, int top, int right, int bottom, String label})? commentSheetTrigger;

  const AndroidCommentScanResult({
    this.comments = const [],
    this.commentSheetTrigger,
  });
}

class AutoReplyRunSummary {
  final bool ok;
  final String executionMode; // 'browser' | 'device'
  final int scannedCount;
  final int repliedCount;
  final int skippedCount;
  final int failedCount;
  final String summary;
  final String? error;

  const AutoReplyRunSummary({
    required this.ok,
    required this.executionMode,
    this.scannedCount = 0,
    this.repliedCount = 0,
    this.skippedCount = 0,
    this.failedCount = 0,
    required this.summary,
    this.error,
  });
}

class AutoReplyPersonaState {
  final bool isMonitoring;
  final bool isRunningCycle;
  final String statusMessage;
  final DateTime? lastRunAt;
  final DateTime? nextRunAt;
  final int sessionRepliedCount;
  final String? lastError;

  const AutoReplyPersonaState({
    this.isMonitoring = false,
    this.isRunningCycle = false,
    this.statusMessage = 'Chưa kích hoạt',
    this.lastRunAt,
    this.nextRunAt,
    this.sessionRepliedCount = 0,
    this.lastError,
  });

  AutoReplyPersonaState copyWith({
    bool? isMonitoring,
    bool? isRunningCycle,
    String? statusMessage,
    DateTime? lastRunAt,
    DateTime? nextRunAt,
    bool clearNextRunAt = false,
    int? sessionRepliedCount,
    String? lastError,
    bool clearLastError = false,
  }) {
    return AutoReplyPersonaState(
      isMonitoring: isMonitoring ?? this.isMonitoring,
      isRunningCycle: isRunningCycle ?? this.isRunningCycle,
      statusMessage: statusMessage ?? this.statusMessage,
      lastRunAt: lastRunAt ?? this.lastRunAt,
      nextRunAt: clearNextRunAt ? null : (nextRunAt ?? this.nextRunAt),
      sessionRepliedCount: sessionRepliedCount ?? this.sessionRepliedCount,
      lastError: clearLastError ? null : (lastError ?? this.lastError),
    );
  }
}

/// Dịch vụ tự động quét & trả lời bình luận cho từng Profile (hỗ trợ cả Trình duyệt CDP và Thiết bị Android/LDPlayer qua ADB).
/// Hỗ trợ 3 chế độ sinh câu trả lời: AI ngữ cảnh theo tính cách nhân vật, Mẫu & Từ khóa (0 token), hoặc Kết hợp (Mẫu -> AI).
class AutoReplyCommentService extends ChangeNotifier {
  static final AutoReplyCommentService _instance = AutoReplyCommentService._internal();
  factory AutoReplyCommentService() => _instance;

  AutoReplyCommentService._internal({
    DatabaseService? dbService,
    LocalConfigService? configService,
    BrowserCdpService? cdpService,
    AdbManagerService? adbManager,
    AdbCommandRunner? adbRunner,
    AutoReplyAiGenerator? aiGeneratorOverride,
  })  : _dbService = dbService ?? DatabaseService(),
        _configService = configService ?? LocalConfigService(),
        _cdpService = cdpService ?? BrowserCdpService(),
        _adbManager = adbManager ?? AdbManagerService(),
        _adbRunner = adbRunner ?? _defaultAdbRunner,
        _aiGeneratorOverride = aiGeneratorOverride;

  @visibleForTesting
  AutoReplyCommentService.forTest({
    DatabaseService? dbService,
    LocalConfigService? configService,
    BrowserCdpService? cdpService,
    AdbManagerService? adbManager,
    AdbCommandRunner? adbRunner,
    AutoReplyAiGenerator? aiGeneratorOverride,
  })  : _dbService = dbService ?? DatabaseService(),
        _configService = configService ?? LocalConfigService(),
        _cdpService = cdpService ?? BrowserCdpService(),
        _adbManager = adbManager ?? AdbManagerService(),
        _adbRunner = adbRunner ?? _defaultAdbRunner,
        _aiGeneratorOverride = aiGeneratorOverride;

  static Future<ProcessResult> _defaultAdbRunner(String exe, List<String> args) => Process.run(exe, args);

  static final RegExp _boundsRegex = RegExp(r'\[(\d+),(\d+)\]\[(\d+),(\d+)\]');
  static final RegExp _emojiStripRegex = RegExp(
    r'[\u{1F300}-\u{1FAFF}\u{2600}-\u{27BF}\u{FE00}-\u{FE0F}\u{200D}]',
    unicode: true,
  );

  static const Set<String> _replyButtonLabels = {
    'trả lời',
    'reply',
    'phản hồi',
  };

  static const Set<String> _commentUiNoise = {
    'thích',
    'like',
    'đã thích',
    'trả lời',
    'reply',
    'phản hồi',
    'chia sẻ',
    'share',
    'ẩn',
    'hide',
    'báo cáo',
    'report',
    'xem thêm',
    'see more',
    'xem bản dịch',
    'see translation',
    'tác giả',
    'author',
    'vừa xong',
    'just now',
    'hàng đầu',
    'top',
    'mới nhất',
    'newest',
    'tất cả bình luận',
    'all comments',
  };

  static final RegExp _relativeTimeRegex = RegExp(
    r'^(\d+\s*(giây|phút|giờ|ngày|tuần|tháng|năm|s|m|h|d|w|y|min|hr|hrs|sec|day|days|ago)\b.*|\d+[smhdwy])$',
    caseSensitive: false,
  );

  final DatabaseService _dbService;
  final LocalConfigService _configService;
  final BrowserCdpService _cdpService;
  final AdbManagerService _adbManager;
  final AdbCommandRunner _adbRunner;
  final AutoReplyAiGenerator? _aiGeneratorOverride;

  final Map<String, Timer> _timers = {};
  final Map<String, AutoReplyPersonaState> _states = {};
  final Map<String, int> _templateRotation = {};

  AutoReplyPersonaState stateFor(String entryKey) {
    return _states[entryKey] ?? const AutoReplyPersonaState();
  }

  bool isMonitoring(String entryKey) => _states[entryKey]?.isMonitoring == true;
  bool isRunningCycle(String entryKey) => _states[entryKey]?.isRunningCycle == true;
  int get activeMonitorCount => _states.values.where((s) => s.isMonitoring).length;

  void _updateState(String entryKey, AutoReplyPersonaState next) {
    _states[entryKey] = next;
    notifyListeners();
  }

  /// Dừng toàn bộ vòng quét khi đăng xuất / chuyển tài khoản người dùng.
  void resetForUserSwitch() {
    for (final t in _timers.values) {
      t.cancel();
    }
    _timers.clear();
    _states.clear();
    _templateRotation.clear();
    notifyListeners();
  }

  // ==================== PURE / TESTABLE HELPERS ====================

  static List<String> parseTargetUrls(String? rawUrls) {
    if (rawUrls == null || rawUrls.trim().isEmpty) return const [];
    final seen = <String>{};
    final out = <String>[];
    for (final line in rawUrls.split(RegExp(r'[\r\n]+'))) {
      final clean = line.trim();
      if (clean.isEmpty) continue;
      if (seen.add(clean.toLowerCase())) {
        out.add(clean);
      }
    }
    return out;
  }

  static List<String> parseSkipKeywords(String? rawKeywords) {
    if (rawKeywords == null || rawKeywords.trim().isEmpty) return const [];
    return rawKeywords
        .split(RegExp(r'[,;\r\n]+'))
        .map((s) => s.trim().toLowerCase())
        .where((s) => s.isNotEmpty)
        .toList();
  }

  static String computeCommentFingerprint({
    required String personaKey,
    required String targetUrl,
    required String author,
    required String commentText,
  }) {
    String norm(String s) => s.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');
    final raw = '${norm(personaKey)}|${norm(targetUrl)}|${norm(author)}|${norm(commentText)}';
    return sha256.convert(utf8.encode(raw)).toString();
  }

  static String resolvePlatformForUrl(String url, String configuredPlatform) {
    final lower = url.trim().toLowerCase();
    if (lower.contains('facebook.com') || lower.contains('fb.watch') || lower.contains('fb.com') || lower.startsWith('fb://')) {
      return 'facebook';
    }
    if (lower.contains('tiktok.com')) return 'tiktok';
    if (lower.contains('youtube.com') || lower.contains('youtu.be')) return 'youtube';
    if (lower.contains('instagram.com')) return 'instagram';
    final cfg = configuredPlatform.trim().toLowerCase();
    if (cfg.isNotEmpty && cfg != 'auto') return cfg;
    return 'facebook';
  }

  /// Kiểm tra một comment có cần bỏ qua hay không (comment rỗng, tự chính profile viết, hoặc chứa từ khóa loại trừ).
  static String? evaluateSkipReason({
    required String author,
    required String commentText,
    required String personaName,
    required List<String> skipKeywords,
  }) {
    final text = commentText.trim();
    if (text.length < 2) return 'Nội dung bình luận quá ngắn hoặc trống.';

    final normAuthor = author.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');
    final normSelf = personaName.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');
    if (normSelf.isNotEmpty && normAuthor.isNotEmpty && (normAuthor == normSelf || normAuthor.contains(normSelf))) {
      return 'Bỏ qua bình luận của chính nhân vật ($personaName).';
    }

    final textLower = text.toLowerCase();
    for (final kw in skipKeywords) {
      if (kw.isNotEmpty && textLower.contains(kw)) {
        return 'Khớp từ khóa bỏ qua: "$kw".';
      }
    }
    return null;
  }

  /// Khớp mẫu trả lời có sẵn theo từ khóa (`từ khóa 1, từ khóa 2 => câu trả lời`) hoặc chọn xoay vòng câu mẫu chung.
  /// Hỗ trợ biến `{name}` / `{ten}` để chèn tên người bình luận.
  static String? matchTemplateReply({
    required String? templatesRaw,
    required String author,
    required String commentText,
    int fallbackRotationIndex = 0,
  }) {
    if (templatesRaw == null || templatesRaw.trim().isEmpty) return null;
    final commentLower = commentText.toLowerCase();
    final genericTemplates = <String>[];

    String applyPlaceholders(String template) {
      final displayName = author.trim().isNotEmpty ? author.trim() : 'bạn';
      return template
          .replaceAll('{name}', displayName)
          .replaceAll('{NAME}', displayName)
          .replaceAll('{ten}', displayName)
          .replaceAll('{TEN}', displayName)
          .trim();
    }

    for (final rawLine in templatesRaw.split(RegExp(r'[\r\n]+'))) {
      final line = rawLine.trim();
      if (line.isEmpty || line.startsWith('#')) continue;

      int sepIdx = line.indexOf('=>');
      int sepLen = 2;
      if (sepIdx < 0) {
        sepIdx = line.indexOf('->');
        sepLen = 2;
      }

      if (sepIdx > 0) {
        final left = line.substring(0, sepIdx).trim();
        final right = line.substring(sepIdx + sepLen).trim();
        if (right.isEmpty) continue;
        final keywords = left
            .split(RegExp(r'[,|]+'))
            .map((k) => k.trim().toLowerCase())
            .where((k) => k.isNotEmpty)
            .toList();
        for (final kw in keywords) {
          if (commentLower.contains(kw)) {
            return applyPlaceholders(right);
          }
        }
      } else {
        genericTemplates.add(line);
      }
    }

    if (genericTemplates.isEmpty) return null;
    final picked = genericTemplates[fallbackRotationIndex.abs() % genericTemplates.length];
    return applyPlaceholders(picked);
  }

  static String? sanitizeReplyOutput(String? raw) {
    if (raw == null) return null;
    var text = raw.replaceAll(_emojiStripRegex, '').trim();
    if (text.isEmpty) return null;
    if (text.toUpperCase() == 'SKIP' || text.toUpperCase().startsWith('SKIP ')) {
      return null;
    }
    // Bỏ tiền tố thường gặp do AI thêm vào
    text = text.replaceFirst(RegExp(r'^(trả lời|phản hồi|reply|bình luận)\s*[:\-]\s*', caseSensitive: false), '').trim();
    // Bỏ dấu ngoặc kép bọc ngoài
    if ((text.startsWith('"') && text.endsWith('"')) || (text.startsWith("'") && text.endsWith("'"))) {
      text = text.substring(1, text.length - 1).trim();
    }
    text = text.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (text.length < 2) return null;
    if (text.length > 260) {
      text = text.substring(0, 260).trim();
    }
    return text;
  }

  static String buildAiReplyPrompt({
    required PersonaProfile persona,
    required String platform,
    required String commentAuthor,
    required String commentText,
    List<String> recentReplies = const [],
  }) {
    final buf = StringBuffer();
    buf.writeln('Bạn đang đóng vai nhân vật mạng xã hội sau để trả lời bình luận trên $platform:');
    buf.writeln('- Tên nhân vật: ${persona.name} (${persona.age} tuổi, ${persona.gender})');
    if (persona.bio.trim().isNotEmpty) {
      buf.writeln('- Tiểu sử / phong cách: ${persona.bio.trim()}');
    }
    if (persona.agentInfo != null && persona.agentInfo!.trim().isNotEmpty) {
      buf.writeln('- Vai trò / hướng dẫn nhân vật: ${persona.agentInfo!.trim()}');
    }
    if (persona.autoReplyPrompt != null && persona.autoReplyPrompt!.trim().isNotEmpty) {
      buf.writeln('- Kịch bản / quy tắc trả lời bắt buộc: ${persona.autoReplyPrompt!.trim()}');
    }
    buf.writeln('');
    buf.writeln('Bình luận cần trả lời:');
    if (commentAuthor.trim().isNotEmpty) {
      buf.writeln('- Người bình luận: ${commentAuthor.trim()}');
    }
    buf.writeln('- Nội dung bình luận: "${commentText.trim()}"');
    if (recentReplies.isNotEmpty) {
      buf.writeln('');
      buf.writeln('Các câu bạn vừa trả lời gần đây (tránh lặp lại y hệt):');
      for (final r in recentReplies.take(5)) {
        buf.writeln('- $r');
      }
    }
    buf.writeln('');
    buf.writeln('YÊU CẦU BẮT BUỘC:');
    buf.writeln('1. Viết đúng 1 đến 2 câu trả lời tiếng Việt tự nhiên, lịch sự, sát nội dung bình luận và đúng vai nhân vật.');
    buf.writeln('2. Nếu bình luận là spam rác, lừa đảo, chửi bới thô tục hoặc không nên trả lời -> chỉ trả về đúng từ: SKIP');
    buf.writeln('3. Không ngoặc kép, không tiền tố "Trả lời:", không giải thích dài dòng, không dùng emoji/icon.');
    return buf.toString();
  }

  /// Trích xuất danh sách bình luận và nút "Trả lời / Reply" từ cây UI XML Android (`uiautomator dump` / `DUMP_UI_TREE`).
  static AndroidCommentScanResult extractVisibleCommentsFromXml({
    required String xmlContent,
    required String platformId,
    required String targetUrl,
    required String personaKey,
    required int screenWidth,
    required int screenHeight,
  }) {
    final idx = xmlContent.indexOf('<hierarchy');
    if (idx < 0) return const AndroidCommentScanResult();

    xml.XmlDocument doc;
    try {
      doc = xml.XmlDocument.parse(xmlContent.substring(idx));
    } catch (_) {
      return const AndroidCommentScanResult();
    }

    final replyButtons = <({int left, int top, int right, int bottom, String label})>[];
    final textNodes = <({String text, int left, int top, int right, int bottom, bool clickable})>[];
    ({int left, int top, int right, int bottom, String label})? commentTrigger;

    for (final node in doc.findAllElements('node')) {
      final text = (node.getAttribute('text') ?? '').trim();
      final desc = (node.getAttribute('content-desc') ?? '').trim();
      final clickable = (node.getAttribute('clickable') ?? '').toLowerCase() == 'true';
      final cls = (node.getAttribute('class') ?? '').toLowerCase();
      final boundsStr = node.getAttribute('bounds') ?? '';
      final m = _boundsRegex.firstMatch(boundsStr);
      if (m == null) continue;

      final left = int.parse(m.group(1)!);
      final top = int.parse(m.group(2)!);
      final right = int.parse(m.group(3)!);
      final bottom = int.parse(m.group(4)!);
      if (right <= left || bottom <= top) continue;

      final label = text.isNotEmpty ? text : desc;
      final labelLower = label.toLowerCase().trim();
      if (labelLower.isEmpty) continue;

      // Bỏ qua thanh trạng thái trên cùng và ô nhập bình luận dưới đáy
      if (top < (screenHeight * 0.05).round() || bottom > (screenHeight * 0.92).round()) continue;
      if (cls.contains('edittext')) continue;

      if (_replyButtonLabels.contains(labelLower) ||
          (clickable && (labelLower == 'trả lời' || labelLower == 'reply' || labelLower.startsWith('trả lời ') || labelLower.startsWith('reply ')))) {
        replyButtons.add((left: left, top: top, right: right, bottom: bottom, label: label));
        continue;
      }

      if (commentTrigger == null &&
          clickable &&
          (labelLower == 'bình luận' ||
              labelLower == 'comment' ||
              labelLower == 'comments' ||
              labelLower.contains('bình luận') ||
              labelLower.contains('comment'))) {
        if (!labelLower.contains('viết bình luận') && !labelLower.contains('write a comment')) {
          commentTrigger = (left: left, top: top, right: right, bottom: bottom, label: label);
        }
      }

      if (!_commentUiNoise.contains(labelLower) && !_relativeTimeRegex.hasMatch(labelLower)) {
        textNodes.add((text: label, left: left, top: top, right: right, bottom: bottom, clickable: clickable));
      }
    }

    replyButtons.sort((a, b) => a.top.compareTo(b.top));

    final detected = <DetectedCommentItem>[];
    final seenFp = <String>{};
    int prevBoundaryTop = (screenHeight * 0.05).round();

    for (final btn in replyButtons) {
      final minBandTop = (btn.top - (screenHeight * 0.22).round()).clamp(prevBoundaryTop, btn.top);
      final bandNodes = textNodes
          .where((n) => n.bottom <= btn.top + 16 && n.top >= minBandTop && n.left < (screenWidth * 0.92).round())
          .toList()
        ..sort((a, b) {
          final dy = a.top.compareTo(b.top);
          return dy != 0 ? dy : a.left.compareTo(b.left);
        });

      prevBoundaryTop = btn.bottom;

      if (bandNodes.isEmpty) continue;

      // Loại bỏ chuỗi trùng lắp
      final uniqueTexts = <String>[];
      for (final n in bandNodes) {
        final t = n.text.replaceAll(RegExp(r'\s+'), ' ').trim();
        if (t.isEmpty) continue;
        if (!uniqueTexts.any((u) => u.toLowerCase() == t.toLowerCase())) {
          uniqueTexts.add(t);
        }
      }
      if (uniqueTexts.isEmpty) continue;

      String author = '';
      String commentBody = '';
      if (uniqueTexts.length == 1) {
        // Một số bản Facebook gộp "Tên người dùng\nNội dung comment" vào chung 1 node
        final parts = uniqueTexts.first.split(RegExp(r'[\r\n]+')).map((e) => e.trim()).where((e) => e.isNotEmpty).toList();
        if (parts.length >= 2) {
          author = parts.first;
          commentBody = parts.sublist(1).join(' ');
        } else {
          commentBody = uniqueTexts.first;
        }
      } else {
        author = uniqueTexts.first;
        commentBody = uniqueTexts.sublist(1).join(' ').trim();
      }

      if (commentBody.trim().length < 2) continue;

      final fp = computeCommentFingerprint(
        personaKey: personaKey,
        targetUrl: targetUrl,
        author: author,
        commentText: commentBody,
      );
      if (!seenFp.add(fp)) continue;

      detected.add(DetectedCommentItem(
        author: author,
        text: commentBody,
        platform: platformId,
        targetUrl: targetUrl,
        fingerprint: fp,
        androidReplyBounds: btn,
      ));
    }

    return AndroidCommentScanResult(
      comments: detected,
      commentSheetTrigger: commentTrigger,
    );
  }

  /// JavaScript quét bình luận trên trình duyệt (hỗ trợ Facebook, TikTok, YouTube, Instagram và fallback DOM chung).
  @visibleForTesting
  static String buildBrowserScanCommentsJs(String platform) {
    return '''
(() => {
  const vis = el => {
    if (!el) return false;
    const r = el.getBoundingClientRect();
    const s = getComputedStyle(el);
    return r.width > 0 && r.height > 0 && s.visibility !== 'hidden' && s.display !== 'none';
  };
  document.querySelectorAll('[data-mxh-reply-btn]').forEach(e => e.removeAttribute('data-mxh-reply-btn'));
  const replyRe = /^(trả lời|reply|phản hồi)(\\s*\\d*)?\$/i;
  const noiseRe = /^(thích|like|đã thích|trả lời|reply|phản hồi|chia sẻ|share|ẩn|hide|xem thêm|see more|tác giả|author|vừa xong|just now|\\d+\\s*(giây|phút|giờ|ngày|tuần|tháng|năm|s|m|h|d|w|y))\$/i;

  const btns = Array.from(document.querySelectorAll('div[role="button"], button, span[role="button"], a[role="button"]'))
    .filter(el => {
      if (!vis(el)) return false;
      const txt = (el.innerText || el.getAttribute('aria-label') || '').trim().replace(/\\s+/g, ' ');
      return txt.length > 0 && txt.length <= 24 && replyRe.test(txt);
    });

  const results = [];
  let idx = 0;
  for (const btn of btns) {
    const container =
      btn.closest('[role="article"]') ||
      btn.closest('[data-e2e="comment-item"]') ||
      btn.closest('ytd-comment-thread-renderer') ||
      btn.closest('li') ||
      btn.parentElement?.parentElement?.parentElement;
    if (!container) continue;

    // Thu thập tên tác giả và nội dung bình luận trong khối comment
    let author = '';
    const authorEl =
      container.querySelector('a[role="link"] span, a[href*="/user/"], a[href*="/@"], #author-text, h3 a, strong a') ||
      container.querySelector('a[role="link"], strong');
    if (authorEl) {
      author = (authorEl.innerText || authorEl.textContent || '').trim().replace(/\\s+/g, ' ').slice(0, 60);
    }

    const rawLines = (container.innerText || '')
      .split(/\\r?\\n+/)
      .map(l => l.trim())
      .filter(l => l.length > 0 && !noiseRe.test(l));

    const bodyLines = [];
    for (const l of rawLines) {
      if (author && l.toLowerCase() === author.toLowerCase() && bodyLines.length === 0) continue;
      if (replyRe.test(l)) continue;
      bodyLines.push(l);
    }
    const text = bodyLines.join(' ').trim().slice(0, 400);
    if (text.length < 2) continue;

    idx++;
    const tag = 'r_' + idx;
    btn.setAttribute('data-mxh-reply-btn', tag);
    results.push({ id: tag, author, text });
    if (results.length >= 25) break;
  }
  return JSON.stringify({ url: location.href, items: results });
})()
''';
  }

  /// JavaScript bấm vào nút Trả lời và focus chính xác ô nhập phản hồi mới bật ra trên trình duyệt.
  @visibleForTesting
  static String buildBrowserClickAndFocusReplyJs(String domReplyBtnId) {
    final safeId = jsonEncode(domReplyBtnId);
    return '''
(async () => {
  const btn = document.querySelector('[data-mxh-reply-btn=' + $safeId + ']');
  if (!btn) return JSON.stringify({ ok: false, error: 'BTN_NOT_FOUND' });
  btn.scrollIntoView({ block: 'center', inline: 'center' });
  btn.click();
  await new Promise(r => setTimeout(r, 900));

  const vis = el => {
    if (!el) return false;
    const r = el.getBoundingClientRect();
    const s = getComputedStyle(el);
    return r.width > 0 && r.height > 0 && s.visibility !== 'hidden' && s.display !== 'none';
  };

  let input = document.activeElement;
  const isEditable = el => el && vis(el) && (el.isContentEditable || el.tagName === 'TEXTAREA' || (el.tagName === 'INPUT' && el.type === 'text') || el.getAttribute('role') === 'textbox');
  if (!isEditable(input)) {
    const scope = btn.closest('[role="article"]')?.parentElement || btn.closest('ytd-comment-thread-renderer') || btn.closest('li') || document;
    const candidates = Array.from(scope.querySelectorAll('[contenteditable="true"], [role="textbox"], textarea')).filter(vis);
    input = candidates[candidates.length - 1] || Array.from(document.querySelectorAll('[contenteditable="true"], [role="textbox"], textarea')).filter(vis).pop() || null;
  }
  if (!input) return JSON.stringify({ ok: false, error: 'INPUT_NOT_FOUND' });
  input.scrollIntoView({ block: 'center' });
  input.focus();
  return JSON.stringify({ ok: true });
})()
''';
  }

  // ==================== AI / TEMPLATE REPLY GENERATION ====================

  Future<String?> generateReplyForComment({
    required PersonaProfile persona,
    required String platform,
    required String commentAuthor,
    required String commentText,
    required List<String> recentReplies,
  }) async {
    final mode = persona.autoReplyMode.trim().toLowerCase();
    final key = persona.effectiveEntryKey;
    final rot = _templateRotation[key] ?? 0;

    if (mode == 'template') {
      final matched = matchTemplateReply(
        templatesRaw: persona.autoReplyTemplates,
        author: commentAuthor,
        commentText: commentText,
        fallbackRotationIndex: rot,
      );
      if (matched != null) {
        _templateRotation[key] = rot + 1;
      }
      return sanitizeReplyOutput(matched);
    }

    if (mode == 'hybrid') {
      final matched = matchTemplateReply(
        templatesRaw: persona.autoReplyTemplates,
        author: commentAuthor,
        commentText: commentText,
        fallbackRotationIndex: rot,
      );
      if (matched != null && matched.trim().isNotEmpty) {
        _templateRotation[key] = rot + 1;
        return sanitizeReplyOutput(matched);
      }
    }

    // Chế độ AI (hoặc fallback của Hybrid)
    if (_aiGeneratorOverride != null) {
      final raw = await _aiGeneratorOverride!(
        persona: persona,
        platform: platform,
        commentAuthor: commentAuthor,
        commentText: commentText,
        recentReplies: recentReplies,
      );
      return sanitizeReplyOutput(raw);
    }

    final prompt = buildAiReplyPrompt(
      persona: persona,
      platform: platform,
      commentAuthor: commentAuthor,
      commentText: commentText,
      recentReplies: recentReplies,
    );

    final aiRaw = await _callSingleTurnAi(prompt);
    final cleaned = sanitizeReplyOutput(aiRaw);
    if (cleaned != null) return cleaned;

    // Nếu AI chưa cấu hình hoặc trả rỗng -> thử fallback sang mẫu câu nếu người dùng có nhập sẵn
    if (persona.autoReplyTemplates != null && persona.autoReplyTemplates!.trim().isNotEmpty) {
      final fb = matchTemplateReply(
        templatesRaw: persona.autoReplyTemplates,
        author: commentAuthor,
        commentText: commentText,
        fallbackRotationIndex: rot,
      );
      if (fb != null) {
        _templateRotation[key] = rot + 1;
        return sanitizeReplyOutput(fb);
      }
    }
    return null;
  }

  Future<String?> _callSingleTurnAi(String prompt) async {
    Map<String, dynamic> cfg = {};
    try {
      cfg = await _configService.loadConfig();
    } catch (_) {}

    final engineType = (cfg['ai_engine_type']?.toString().trim().toLowerCase() ?? 'proxy');
    final apiKey = cfg['proxy_api_key']?.toString().trim() ?? '';
    final rawBase = cfg['proxy_base_url']?.toString().trim() ?? '';
    final model = cfg['ai_model']?.toString().trim() ?? 'glm-5.3';

    if (engineType != 'cli' && apiKey.isNotEmpty && rawBase.isNotEmpty) {
      try {
        final baseUrl = rawBase.endsWith('/') ? rawBase.substring(0, rawBase.length - 1) : rawBase;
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
                'temperature': 0.7,
                'max_tokens': 140,
                'messages': [
                  {
                    'role': 'system',
                    'content':
                        'Chỉ trả về đúng 1 đến 2 câu trả lời bình luận tiếng Việt tự nhiên hoặc từ SKIP. Không giải thích, không ngoặc kép, không emoji.',
                  },
                  {'role': 'user', 'content': prompt},
                ],
              }),
            )
            .timeout(const Duration(seconds: 20));
        if (resp.statusCode == 200) {
          final decoded = jsonDecode(resp.body);
          final choices = decoded['choices'] as List<dynamic>?;
          if (choices != null && choices.isNotEmpty) {
            return choices.first['message']?['content']?.toString().trim();
          }
        }
      } catch (_) {}
    }

    // Dự phòng dùng SmartLiveCommentService (hỗ trợ cả Local CLI Agent)
    try {
      final liveSvc = SmartLiveCommentService(configService: _configService);
      return await liveSvc.generateContextualCommentWithAi(
        platformId: 'facebook',
        postContext: prompt,
      );
    } catch (_) {
      return null;
    }
  }

  // ==================== EXECUTION ENGINE ====================

  /// Bật vòng lặp quét & trả lời comment tự động định kỳ cho 1 profile.
  void startMonitoringForPersona(PersonaProfile persona, {bool runImmediately = true}) {
    final key = persona.effectiveEntryKey;
    _timers[key]?.cancel();

    final intervalMin = persona.autoReplyIntervalMinutes.clamp(1, 1440);
    final interval = Duration(minutes: intervalMin);
    final cur = stateFor(key);
    _updateState(
      key,
      cur.copyWith(
        isMonitoring: true,
        statusMessage: 'Đang theo dõi tự động mỗi $intervalMin phút...',
        nextRunAt: DateTime.now().add(interval),
        clearLastError: true,
      ),
    );

    if (runImmediately) {
      unawaited(_runScheduledCycle(key));
    }

    _timers[key] = Timer.periodic(interval, (_) {
      unawaited(_runScheduledCycle(key));
    });
  }

  /// Tắt vòng lặp theo dõi tự động của 1 profile.
  void stopMonitoringForPersona(String entryKey) {
    _timers.remove(entryKey)?.cancel();
    final cur = stateFor(entryKey);
    _updateState(
      entryKey,
      cur.copyWith(
        isMonitoring: false,
        statusMessage: 'Đã dừng tự động trả lời comment',
        clearNextRunAt: true,
      ),
    );
  }

  Future<void> _runScheduledCycle(String entryKey) async {
    if (!isMonitoring(entryKey) || isRunningCycle(entryKey)) return;
    final personas = await PersonaService().loadSavedPersonas();
    final latest = personas[entryKey];
    if (latest == null) {
      stopMonitoringForPersona(entryKey);
      return;
    }
    await runSingleAutoReplyCycle(persona: latest);
    if (isMonitoring(entryKey)) {
      final intervalMin = latest.autoReplyIntervalMinutes.clamp(1, 1440);
      final cur = stateFor(entryKey);
      _updateState(
        entryKey,
        cur.copyWith(nextRunAt: DateTime.now().add(Duration(minutes: intervalMin))),
      );
    }
  }

  /// Chạy trọn vẹn 1 lượt quét & trả lời comment cho 1 profile (trên Trình duyệt CDP hoặc Thiết bị Android/LDPlayer).
  Future<AutoReplyRunSummary> runSingleAutoReplyCycle({
    required PersonaProfile persona,
    String? adbExeOverride,
    String? deviceSerialOverride,
    Duration stepDelay = const Duration(milliseconds: 800),
    void Function(String status)? onStatus,
  }) async {
    final key = persona.effectiveEntryKey;
    if (isRunningCycle(key)) {
      return const AutoReplyRunSummary(
        ok: false,
        executionMode: 'browser',
        summary: 'Profile này đang chạy một lượt quét comment khác.',
        error: 'Đang chạy',
      );
    }

    void emit(String msg) {
      onStatus?.call(msg);
      _updateState(key, stateFor(key).copyWith(isRunningCycle: true, statusMessage: msg));
    }

    emit('Đang xác định môi trường chạy cho ${persona.name}...');

    try {
      final resolvedMode = await _resolveExecutionMode(
        persona: persona,
        deviceSerialOverride: deviceSerialOverride,
      );

      if (resolvedMode == null) {
        const err =
            'Chưa có Trình duyệt (profile cô lập) hoặc Thiết bị Android/LDPlayer nào đang mở cho nhân vật này. Hãy bấm "Mở browser" hoặc "Mở device" trước rồi thử lại.';
        _updateState(
          key,
          stateFor(key).copyWith(
            isRunningCycle: false,
            lastRunAt: DateTime.now(),
            statusMessage: err,
            lastError: err,
          ),
        );
        return const AutoReplyRunSummary(
          ok: false,
          executionMode: 'browser',
          summary: err,
          error: err,
        );
      }

      final AutoReplyRunSummary result;
      if (resolvedMode == 'device') {
        result = await _runDeviceAutoReply(
          persona: persona,
          adbExeOverride: adbExeOverride,
          deviceSerialOverride: deviceSerialOverride,
          stepDelay: stepDelay,
          onStatus: emit,
        );
      } else {
        result = await _runBrowserAutoReply(
          persona: persona,
          stepDelay: stepDelay,
          onStatus: emit,
        );
      }

      final cur = stateFor(key);
      _updateState(
        key,
        cur.copyWith(
          isRunningCycle: false,
          lastRunAt: DateTime.now(),
          sessionRepliedCount: cur.sessionRepliedCount + result.repliedCount,
          statusMessage: result.summary,
          lastError: result.error,
          clearLastError: result.error == null,
        ),
      );
      return result;
    } catch (e) {
      final errMsg = 'Lỗi tự động trả lời comment: $e';
      _updateState(
        key,
        stateFor(key).copyWith(
          isRunningCycle: false,
          lastRunAt: DateTime.now(),
          statusMessage: errMsg,
          lastError: errMsg,
        ),
      );
      return AutoReplyRunSummary(
        ok: false,
        executionMode: persona.autoReplyExecutionTarget == 'device' ? 'device' : 'browser',
        summary: errMsg,
        error: errMsg,
      );
    }
  }

  Future<String?> _resolveExecutionMode({
    required PersonaProfile persona,
    String? deviceSerialOverride,
  }) async {
    final pref = persona.autoReplyExecutionTarget.trim().toLowerCase();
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

    // Chế độ 'auto': kiểm tra thiết bị trước nếu đang chạy, sau đó kiểm tra trình duyệt CDP
    if (deviceSerialOverride != null && deviceSerialOverride.trim().isNotEmpty) return 'device';
    final serial = await Socks5ProxyService().getRunningDeviceSerialForIp(persona.ip, entryKey: key);
    if (serial != null && serial.trim().isNotEmpty) return 'device';
    final port = await _cdpService.getDebugPort(key);
    if (port != null) return 'browser';
    return null;
  }

  /// Thực thi quét & trả lời comment trên Trình duyệt Profile qua Chrome DevTools Protocol (CDP).
  Future<AutoReplyRunSummary> _runBrowserAutoReply({
    required PersonaProfile persona,
    required Duration stepDelay,
    required void Function(String status) onStatus,
  }) async {
    final key = persona.effectiveEntryKey;
    final urls = parseTargetUrls(persona.autoReplyTargetUrls);
    final effectiveUrls = urls.isNotEmpty ? urls : [''];
    final skipKeywords = parseSkipKeywords(persona.autoReplySkipKeywords);
    final maxReplies = persona.autoReplyMaxPerRun.clamp(1, 50);

    int scanned = 0;
    int replied = 0;
    int skipped = 0;
    int failed = 0;
    final recentReplies = <String>[];

    for (final rawUrl in effectiveUrls) {
      if (replied >= maxReplies) break;
      String activeUrl = rawUrl;
      if (rawUrl.isNotEmpty) {
        onStatus('Đang mở trang theo dõi comment trên trình duyệt: $rawUrl');
        await _cdpService.navigate(key, rawUrl);
        await Future<void>.delayed(stepDelay * 2);
      }

      final platform = resolvePlatformForUrl(activeUrl, persona.autoReplyPlatform);
      onStatus('Đang quét bình luận trên trình duyệt ($platform)...');
      final rawScan = await _cdpService.evaluateJs(key, buildBrowserScanCommentsJs(platform));
      final parsed = jsonDecode(rawScan?.toString() ?? '{}');
      final pageUrl = parsed['url']?.toString().trim() ?? activeUrl;
      if (activeUrl.isEmpty) activeUrl = pageUrl;
      final items = (parsed['items'] as List<dynamic>?) ?? const [];

      for (final rawItem in items) {
        if (replied >= maxReplies) break;
        if (rawItem is! Map) continue;
        final domId = rawItem['id']?.toString() ?? '';
        final author = rawItem['author']?.toString().trim() ?? '';
        final text = rawItem['text']?.toString().trim() ?? '';
        if (domId.isEmpty || text.isEmpty) continue;

        scanned++;
        final fp = computeCommentFingerprint(
          personaKey: key,
          targetUrl: activeUrl,
          author: author,
          commentText: text,
        );

        final skipReason = evaluateSkipReason(
          author: author,
          commentText: text,
          personaName: persona.name,
          skipKeywords: skipKeywords,
        );
        if (skipReason != null) {
          skipped++;
          continue;
        }

        if (await _dbService.hasRepliedToComment(key, fp)) {
          skipped++;
          continue;
        }

        onStatus('Đang soạn câu trả lời cho "${author.isNotEmpty ? author : 'người dùng'}"...');
        final replyText = await generateReplyForComment(
          persona: persona,
          platform: platform,
          commentAuthor: author,
          commentText: text,
          recentReplies: recentReplies,
        );
        if (replyText == null || replyText.trim().isEmpty) {
          skipped++;
          continue;
        }

        onStatus('Đang gửi trả lời trên trình duyệt: "$replyText"');
        final focusRaw = await _cdpService.evaluateJs(key, buildBrowserClickAndFocusReplyJs(domId));
        final focusRes = jsonDecode(focusRaw?.toString() ?? '{}');
        if (focusRes['ok'] != true) {
          failed++;
          await _dbService.insertCommentReplyLog(CommentReplyLog(
            personaKey: key,
            personaName: persona.name,
            platform: platform,
            executionMode: 'browser',
            targetUrl: activeUrl,
            commentFingerprint: fp,
            commentAuthor: author,
            commentText: text,
            replyText: replyText,
            status: 'failed',
            errorNote: 'Không mở được ô nhập trả lời (${focusRes['error']})',
          ));
          continue;
        }

        await _cdpService.insertText(key, replyText);
        await Future<void>.delayed(stepDelay);
        await _cdpService.pressKey(key, 'Enter');
        // Với YouTube / Instagram / TikTok nút Gửi có thể cần bấm rõ ràng nếu Enter chỉ xuống dòng
        if (platform == 'youtube' || platform == 'instagram' || platform == 'tiktok') {
          try {
            await _cdpService.evaluateJs(key, '''
(() => {
  const btns = Array.from(document.querySelectorAll('button, [role="button"]'));
  const send = btns.find(b => /^(trả lời|reply|bình luận|comment|đăng|post|gửi|send)\$/i.test((b.innerText || b.getAttribute('aria-label') || '').trim()));
  if (send && !send.disabled) send.click();
  return true;
})()
''');
          } catch (_) {}
        }
        await Future<void>.delayed(stepDelay * 2);

        replied++;
        recentReplies.add(replyText);
        await _dbService.insertCommentReplyLog(CommentReplyLog(
          personaKey: key,
          personaName: persona.name,
          platform: platform,
          executionMode: 'browser',
          targetUrl: activeUrl,
          commentFingerprint: fp,
          commentAuthor: author,
          commentText: text,
          replyText: replyText,
          status: 'replied',
        ));
      }
    }

    final msg = replied > 0
        ? 'Trình duyệt: đã trả lời $replied bình luận (quét $scanned, bỏ qua $skipped).'
        : 'Trình duyệt: quét $scanned bình luận, chưa có bình luận mới cần trả lời.';
    return AutoReplyRunSummary(
      ok: true,
      executionMode: 'browser',
      scannedCount: scanned,
      repliedCount: replied,
      skippedCount: skipped,
      failedCount: failed,
      summary: msg,
    );
  }

  /// Thực thi quét & trả lời comment trên Thiết bị Android / LDPlayer qua ADB + UI Tree.
  Future<AutoReplyRunSummary> _runDeviceAutoReply({
    required PersonaProfile persona,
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
      const err = 'Không tìm thấy thiết bị Android/LDPlayer đang kết nối cho profile này.';
      return const AutoReplyRunSummary(ok: false, executionMode: 'device', summary: err, error: err);
    }

    final clickerService = SmartAutoClickerService(commandRunner: _adbRunner);
    final liveCommentSvc = SmartLiveCommentService(
      commandRunner: _adbRunner,
      configService: _configService,
    );

    // Kiểm tra xem Người dẫn đường có đang chạy để đọc UI Tree an toàn & tạm dừng trong lúc gõ trả lời
    String? clickerPkg;
    bool pausedClicker = false;
    try {
      final detectedPkg = await clickerService.detectInstalledPackage(adbExe: adbExe, serial: serial);
      if (detectedPkg != null && detectedPkg.toLowerCase().contains('smartautoclicker')) {
        clickerPkg = detectedPkg;
        final st = await clickerService.getStatus(adbExe: adbExe, serial: serial, packageName: clickerPkg);
        if (st != null && st.isDetecting) {
          await clickerService.pauseScenario(adbExe: adbExe, serial: serial, packageName: clickerPkg);
          pausedClicker = true;
        }
      }
    } catch (_) {}

    final urls = parseTargetUrls(persona.autoReplyTargetUrls);
    final effectiveUrls = urls.isNotEmpty ? urls : [''];
    final skipKeywords = parseSkipKeywords(persona.autoReplySkipKeywords);
    final maxReplies = persona.autoReplyMaxPerRun.clamp(1, 50);

    int scanned = 0;
    int replied = 0;
    int skipped = 0;
    int failed = 0;
    final recentReplies = <String>[];

    Future<String> dumpXml() async {
      if (clickerPkg != null && clickerPkg.isNotEmpty) {
        try {
          final remoteXml = await clickerService.dumpUiTreeRemote(
            adbExe: adbExe,
            serial: serial,
            packageName: clickerPkg,
          );
          if (remoteXml != null && remoteXml.contains('<hierarchy')) {
            return remoteXml;
          }
        } catch (_) {}
      }
      await _adbRunner(adbExe, ['-s', serial, 'shell', 'uiautomator', 'dump', '/sdcard/mxh_autoreply_ui.xml']);
      final catRes = await _adbRunner(adbExe, ['-s', serial, 'shell', 'cat', '/sdcard/mxh_autoreply_ui.xml']);
      return catRes.stdout.toString();
    }

    int screenWidth = 1080;
    int screenHeight = 1920;
    try {
      final sz = await _adbRunner(adbExe, ['-s', serial, 'shell', 'wm', 'size']);
      final m = RegExp(r'(\d+)\s*x\s*(\d+)').firstMatch(sz.stdout.toString());
      if (m != null) {
        screenWidth = int.parse(m.group(1)!);
        screenHeight = int.parse(m.group(2)!);
      }
    } catch (_) {}

    try {
      for (final rawUrl in effectiveUrls) {
        if (replied >= maxReplies) break;
        final platform = resolvePlatformForUrl(rawUrl, persona.autoReplyPlatform);
        if (rawUrl.isNotEmpty) {
          onStatus('Đang mở liên kết trong ứng dụng $platform trên $serial...');
          await clickerService.openTargetInNativeApp(
            adbExe: adbExe,
            serial: serial,
            targetAppOrUrl: rawUrl,
            platformSpec: SocialPlatformSpec.resolve(platformOrHint: platform),
            onStatus: onStatus,
          );
          await Future<void>.delayed(stepDelay * 3);
        }

        onStatus('Đang quét danh sách bình luận trên thiết bị $serial...');
        var xmlStr = await dumpXml();
        var scan = extractVisibleCommentsFromXml(
          xmlContent: xmlStr,
          platformId: platform,
          targetUrl: rawUrl,
          personaKey: key,
          screenWidth: screenWidth,
          screenHeight: screenHeight,
        );

        // Nếu đang ở màn hình bài viết chưa mở khung bình luận -> bấm nút Bình luận để bung danh sách comment
        if (scan.comments.isEmpty && scan.commentSheetTrigger != null) {
          final trig = scan.commentSheetTrigger!;
          final tx = ((trig.left + trig.right) / 2).round();
          final ty = ((trig.top + trig.bottom) / 2).round();
          onStatus('Đang mở khung bình luận trên $serial...');
          await _adbRunner(adbExe, ['-s', serial, 'shell', 'input', 'tap', '$tx', '$ty']);
          await Future<void>.delayed(stepDelay * 2);
          xmlStr = await dumpXml();
          scan = extractVisibleCommentsFromXml(
            xmlContent: xmlStr,
            platformId: platform,
            targetUrl: rawUrl,
            personaKey: key,
            screenWidth: screenWidth,
            screenHeight: screenHeight,
          );
        }

        for (final item in scan.comments) {
          if (replied >= maxReplies) break;
          scanned++;

          final skipReason = evaluateSkipReason(
            author: item.author,
            commentText: item.text,
            personaName: persona.name,
            skipKeywords: skipKeywords,
          );
          if (skipReason != null) {
            skipped++;
            continue;
          }

          if (await _dbService.hasRepliedToComment(key, item.fingerprint)) {
            skipped++;
            continue;
          }

          onStatus('Đang tạo câu trả lời cho "${item.author.isNotEmpty ? item.author : 'bình luận'}"...');
          final replyText = await generateReplyForComment(
            persona: persona,
            platform: platform,
            commentAuthor: item.author,
            commentText: item.text,
            recentReplies: recentReplies,
          );
          if (replyText == null || replyText.trim().isEmpty) {
            skipped++;
            continue;
          }

          final replyBtn = item.androidReplyBounds;
          if (replyBtn == null) {
            failed++;
            continue;
          }

          final rx = ((replyBtn.left + replyBtn.right) / 2).round();
          final ry = ((replyBtn.top + replyBtn.bottom) / 2).round();
          onStatus('Đang bấm Trả lời và gửi phản hồi trên $serial...');
          await _adbRunner(adbExe, ['-s', serial, 'shell', 'input', 'tap', '$rx', '$ry']);
          await Future<void>.delayed(stepDelay * 1.5);

          final sheetXml = await dumpXml();
          final nodes = SmartScenarioBuilderService.findCommentBoxAndSendInXml(
            xmlContent: sheetXml,
            screenWidth: screenWidth,
            screenHeight: screenHeight,
          );
          if (nodes.commentInput == null) {
            failed++;
            await _dbService.insertCommentReplyLog(CommentReplyLog(
              personaKey: key,
              personaName: persona.name,
              platform: platform,
              executionMode: 'device',
              targetUrl: rawUrl,
              commentFingerprint: item.fingerprint,
              commentAuthor: item.author,
              commentText: item.text,
              replyText: replyText,
              status: 'failed',
              errorNote: 'Không tìm thấy ô nhập EditText sau khi bấm Trả lời.',
            ));
            continue;
          }

          final ix = ((nodes.commentInput!.left + nodes.commentInput!.right) / 2).round();
          final iy = ((nodes.commentInput!.top + nodes.commentInput!.bottom) / 2).round();
          await _adbRunner(adbExe, ['-s', serial, 'shell', 'input', 'tap', '$ix', '$iy']);
          await Future<void>.delayed(stepDelay);

          await liveCommentSvc.typeVietnameseTextOnDevice(
            adbExe: adbExe,
            serial: serial,
            text: replyText,
            clickerService: clickerPkg != null ? clickerService : null,
            clickerPackageName: clickerPkg,
            stepDelay: stepDelay < const Duration(milliseconds: 350)
                ? stepDelay
                : const Duration(milliseconds: 350),
          );
          await Future<void>.delayed(stepDelay);

          final afterXml = await dumpXml();
          final afterNodes = SmartScenarioBuilderService.findCommentBoxAndSendInXml(
            xmlContent: afterXml,
            screenWidth: screenWidth,
            screenHeight: screenHeight,
          );
          if (afterNodes.commentSend != null) {
            final sx = ((afterNodes.commentSend!.left + afterNodes.commentSend!.right) / 2).round();
            final sy = ((afterNodes.commentSend!.top + afterNodes.commentSend!.bottom) / 2).round();
            await _adbRunner(adbExe, ['-s', serial, 'shell', 'input', 'tap', '$sx', '$sy']);
          } else {
            await _adbRunner(adbExe, ['-s', serial, 'shell', 'input', 'keyevent', '66']);
          }
          await Future<void>.delayed(stepDelay * 2);

          replied++;
          recentReplies.add(replyText);
          await _dbService.insertCommentReplyLog(CommentReplyLog(
            personaKey: key,
            personaName: persona.name,
            platform: platform,
            executionMode: 'device',
            targetUrl: rawUrl,
            commentFingerprint: item.fingerprint,
            commentAuthor: item.author,
            commentText: item.text,
            replyText: replyText,
            status: 'replied',
          ));
        }
      }
    } finally {
      if (pausedClicker && clickerPkg != null) {
        try {
          await clickerService.resumeScenario(adbExe: adbExe, serial: serial, packageName: clickerPkg);
        } catch (_) {}
      }
    }

    final msg = replied > 0
        ? 'Thiết bị ($serial): đã trả lời $replied bình luận (quét $scanned, bỏ qua $skipped).'
        : 'Thiết bị ($serial): quét $scanned bình luận, chưa có bình luận mới cần trả lời.';
    return AutoReplyRunSummary(
      ok: true,
      executionMode: 'device',
      scannedCount: scanned,
      repliedCount: replied,
      skippedCount: skipped,
      failedCount: failed,
      summary: msg,
    );
  }
}
