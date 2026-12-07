import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:http/http.dart' as http;
import 'package:xml/xml.dart' as xml;
import '../../models/clicker_knowledge_model.dart';
import 'database_service.dart';
import 'local_config_service.dart';
import 'smart_autoclicker_service.dart';
import 'smart_scenario_builder_service.dart';

/// Hàm tạo bình luận ngữ cảnh (có thể truyền mock trong unit test).
typedef LiveAiCommentGenerator = Future<String?> Function({
  required String platformId,
  required String postContext,
  String? personaDescription,
  String? styleHint,
  required List<String> previousComments,
});

/// Thông tin bài viết/video đọc trực tiếp từ màn hình hiện tại qua `uiautomator dump`.
class VisiblePostContext {
  final bool isEligiblePost;
  final String? skipReason;
  final String postSummary;
  final String fingerprint;
  final ({int left, int top, int right, int bottom, String label})? commentButton;

  const VisiblePostContext({
    required this.isEligiblePost,
    this.skipReason,
    this.postSummary = '',
    this.fingerprint = '',
    this.commentButton,
  });
}

/// Kết quả một nhịp AI đọc bài hiện tại & bình luận trực tiếp trên thiết bị.
class LiveCommentAttemptResult {
  final bool commented;
  final bool skipped;
  final String? commentText;
  final String? postSummary;
  final String? skipOrErrorReason;
  final String? typingMethod;

  const LiveCommentAttemptResult({
    required this.commented,
    this.skipped = false,
    this.commentText,
    this.postSummary,
    this.skipOrErrorReason,
    this.typingMethod,
  });
}

/// Service bình luận ngữ cảnh thời gian thực kết hợp với Smart-AutoClicker (Hybrid):
/// - Smart-AutoClicker chạy 0 token cho các thao tác cơ học (lướt, thả like/tim, follow, đóng popup).
/// - Định kỳ tạm dừng Smart-AutoClicker -> đọc nội dung bài viết/video đang hiển thị trên màn hình
///   -> gọi AI 1 lượt ngắn sinh đúng 1 câu bình luận tự nhiên hợp ngữ cảnh & tính cách nhân vật
///   -> gõ trực tiếp tiếng Việt UTF-8 và gửi -> quay lại bảng tin -> tiếp tục Smart-AutoClicker.
class SmartLiveCommentService {
  static final RegExp _boundsRegex = RegExp(r'\[(\d+),(\d+)\]\[(\d+),(\d+)\]');
  static final RegExp _wmSizeRegex = RegExp(r'(\d+)\s*x\s*(\d+)');
  static final RegExp _emojiStripRegex = RegExp(
    r'[\u{1F300}-\u{1FAFF}\u{2600}-\u{27BF}\u{FE00}-\u{FE0F}\u{200D}]',
    unicode: true,
  );

  static const Set<String> _uiChromeStopWords = {
    'like',
    'liked',
    'thích',
    'đã thích',
    'bỏ thích',
    'unlike',
    'comment',
    'comments',
    'bình luận',
    'share',
    'chia sẻ',
    'send',
    'gửi',
    'follow',
    'following',
    'theo dõi',
    'đang theo dõi',
    'subscribe',
    'subscribed',
    'đăng ký',
    'đã đăng ký',
    'home',
    'trang chủ',
    'video',
    'videos',
    'reels',
    'shorts',
    'friends',
    'bạn bè',
    'marketplace',
    'notifications',
    'thông báo',
    'menu',
    'search',
    'tìm kiếm',
    'more',
    'xem thêm',
    'see more',
    'close',
    'đóng',
    'back',
    'quay lại',
    'navigate up',
    'live',
    'trực tiếp',
    'all',
    'tất cả',
    'profile',
    'trang cá nhân',
    'inbox',
    'hộp thư',
    'messenger',
    'create story',
    'tạo tin',
    'stories',
    'tin',
    'photo',
    'ảnh',
    'audio',
    'mute',
    'unmute',
    'save',
    'lưu',
    'repost',
    'đăng lại',
    'copy link',
    'sao chép liên kết',
    'hide',
    'ẩn',
  };

  static const Set<String> _adKeywords = {
    'sponsored',
    'được tài trợ',
    'quảng cáo',
    'promoted',
    'paid partnership',
    'tài trợ',
  };

  static const Set<String> _blockerKeywords = {
    'create new account',
    'tạo tài khoản mới',
    'forgotten password',
    'quên mật khẩu',
    'session expired',
    'phiên đăng nhập đã hết hạn',
    'log in to facebook',
    'đăng nhập vào facebook',
    'sign in to continue',
  };

  static const Set<String> _placeholderInputKeywords = {
    'comment as',
    'write a comment',
    'add a comment',
    'add comment',
    'viết bình luận',
    'thêm bình luận',
    'nhập bình luận',
    'bình luận với tư cách',
  };

  final AdbCommandRunner _runCommand;
  final LocalConfigService _configService;
  final LiveAiCommentGenerator? _commentGeneratorOverride;

  SmartLiveCommentService({
    AdbCommandRunner? commandRunner,
    LocalConfigService? configService,
    LiveAiCommentGenerator? commentGeneratorOverride,
  })  : _runCommand = commandRunner ?? _defaultCommandRunner,
        _configService = configService ?? LocalConfigService(),
        _commentGeneratorOverride = commentGeneratorOverride;

  static Future<ProcessResult> _defaultCommandRunner(
    String executable,
    List<String> arguments,
  ) {
    return Process.run(executable, arguments);
  }

  /// Trích xuất nội dung bài viết/video đang hiển thị trên màn hình cùng tọa độ nút Bình luận từ XML `uiautomator dump`.
  static VisiblePostContext extractVisiblePostContextFromXml({
    required String xmlContent,
    required String platformId,
    required int screenWidth,
    required int screenHeight,
  }) {
    final idx = xmlContent.indexOf('<hierarchy');
    if (idx < 0) {
      return const VisiblePostContext(
        isEligiblePost: false,
        skipReason: 'Không đọc được cây giao diện (XML rỗng).',
      );
    }

    xml.XmlDocument doc;
    try {
      doc = xml.XmlDocument.parse(xmlContent.substring(idx));
    } catch (_) {
      return const VisiblePostContext(
        isEligiblePost: false,
        skipReason: 'Lỗi phân tích XML giao diện hiện tại.',
      );
    }

    final plat = platformId.trim().toLowerCase();
    final isVerticalVideoFeed = plat == 'tiktok' || plat == 'instagram';

    ({int left, int top, int right, int bottom, String label, int score})? bestCommentBtn;
    final rawTextItems = <({String text, int top, int bottom, int left, int right, bool clickable})>[];

    bool detectedAd = false;
    bool detectedBlocker = false;

    for (final node in doc.findAllElements('node')) {
      final text = (node.getAttribute('text') ?? '').trim();
      final desc = (node.getAttribute('content-desc') ?? '').trim();
      final resId = (node.getAttribute('resource-id') ?? '').toLowerCase();
      final cls = (node.getAttribute('class') ?? '').toLowerCase();
      final clickable = (node.getAttribute('clickable') ?? '').toLowerCase() == 'true';
      final boundsStr = node.getAttribute('bounds') ?? '';

      final m = _boundsRegex.firstMatch(boundsStr);
      if (m == null) continue;
      final left = int.parse(m.group(1)!);
      final top = int.parse(m.group(2)!);
      final right = int.parse(m.group(3)!);
      final bottom = int.parse(m.group(4)!);
      final w = right - left;
      final h = bottom - top;
      if (w <= 0 || h <= 0) continue;

      final textLower = text.toLowerCase();
      final descLower = desc.toLowerCase();
      final combinedLower = '$textLower $descLower'.trim();

      // Kiểm tra màn hình đăng nhập / lỗi chặn
      if (_blockerKeywords.any((kw) => combinedLower.contains(kw))) {
        detectedBlocker = true;
      }

      // Kiểm tra nhãn Quảng cáo / Sponsored trong vùng nội dung hiển thị
      if (top >= (screenHeight * 0.06) && bottom <= (screenHeight * 0.92)) {
        if (_adKeywords.any((kw) =>
            textLower == kw ||
            descLower == kw ||
            textLower.startsWith('$kw ·') ||
            descLower.startsWith('$kw ·') ||
            textLower.contains(' · $kw') ||
            descLower.contains(' · $kw') ||
            textLower.contains('được tài trợ') ||
            descLower.contains('được tài trợ'))) {
          detectedAd = true;
        }
      }

      // 1. Tìm nút Bình luận / Comment đang hiện trong viewport
      final inCommentViewport = top >= (screenHeight * 0.12) &&
          bottom <= (screenHeight * 0.94) &&
          w >= 24 &&
          h >= 24 &&
          w <= (screenWidth * 0.55) &&
          h <= 240;

      if (inCommentViewport && !cls.contains('edittext')) {
        final isCommentBtn = textLower == 'comment' ||
            descLower == 'comment' ||
            textLower == 'bình luận' ||
            descLower == 'bình luận' ||
            descLower.startsWith('comment') ||
            descLower.startsWith('bình luận') ||
            descLower.contains('read or add comments') ||
            descLower.contains('open comments') ||
            descLower.contains('view comments') ||
            descLower.contains('xem bình luận') ||
            (resId.contains('comment') &&
                !resId.contains('edit') &&
                !resId.contains('input') &&
                !resId.contains('send') &&
                !resId.contains('composer'));

        if (isCommentBtn) {
          int score = 50;
          if (clickable) score += 25;
          if (textLower == 'comment' ||
              descLower == 'comment' ||
              textLower == 'bình luận' ||
              descLower == 'bình luận') {
            score += 30;
          }
          // Ưu tiên nút nằm giữa màn hình thay vì sát mép trên/dưới
          final centerY = (top + bottom) / 2;
          if (centerY >= screenHeight * 0.30 && centerY <= screenHeight * 0.85) {
            score += 15;
          }
          if (bestCommentBtn == null || score > bestCommentBtn.score) {
            final label = desc.isNotEmpty ? desc : (text.isNotEmpty ? text : resId);
            bestCommentBtn = (
              left: left,
              top: top,
              right: right,
              bottom: bottom,
              label: label,
              score: score,
            );
          }
        }
      }

      // 2. Gom văn bản hiển thị để hiểu nội dung bài viết / video
      if (top < (screenHeight * 0.06) || bottom > (screenHeight * 0.94)) continue;
      if (cls.contains('edittext')) continue;

      final candidate = text.isNotEmpty ? text : desc;
      if (candidate.isEmpty) continue;
      rawTextItems.add((
        text: candidate,
        top: top,
        bottom: bottom,
        left: left,
        right: right,
        clickable: clickable,
      ));
    }

    if (detectedBlocker) {
      return const VisiblePostContext(
        isEligiblePost: false,
        skipReason: 'Phát hiện màn hình đăng nhập hoặc lỗi chặn, bỏ qua bình luận.',
      );
    }

    if (bestCommentBtn == null) {
      return const VisiblePostContext(
        isEligiblePost: false,
        skipReason: 'Không thấy nút Bình luận trên màn hình hiện tại (có thể đang ở Stories/Menu/Đang tải).',
      );
    }

    if (detectedAd) {
      return const VisiblePostContext(
        isEligiblePost: false,
        skipReason: 'Bỏ qua bài quảng cáo / tài trợ (Sponsored).',
      );
    }

    // Lọc các đoạn chữ thực sự thuộc nội dung bài viết / video
    final seenNormalized = <String>{};
    final contentSnippets = <String>[];

    // Trên Facebook/YouTube feed dọc, nội dung bài nằm phía trên nút Comment;
    // trên TikTok/Reels/Shorts toàn màn hình, caption nằm phía dưới bên trái còn nút Comment ở cạnh phải.
    final maxYForFeedPost = isVerticalVideoFeed
        ? (screenHeight * 0.92).round()
        : (bestCommentBtn.top + 90).clamp(0, (screenHeight * 0.92).round());

    final sortedItems = List.of(rawTextItems)..sort((a, b) => a.top.compareTo(b.top));
    for (final item in sortedItems) {
      if (!isVerticalVideoFeed && item.top > maxYForFeedPost) continue;
      final cleaned = item.text.replaceAll(RegExp(r'\s+'), ' ').trim();
      if (cleaned.length < 3) continue;
      if (_isNoiseUiText(cleaned)) continue;

      final normKey = cleaned.toLowerCase();
      if (seenNormalized.contains(normKey)) continue;
      // Tránh lặp lại chuỗi con đã nằm gọn trong 1 đoạn dài hơn trước đó
      if (seenNormalized.any((prev) => prev.contains(normKey) || normKey.contains(prev))) {
        if (normKey.length <= 24) continue;
      }

      seenNormalized.add(normKey);
      contentSnippets.add(cleaned);
    }

    // Nếu ở chế độ feed thường mà vùng phía trên nút Comment bị trống (vd: Facebook Reels toàn màn hình),
    // mở rộng gom text trên toàn khung nhìn trừ thanh điều hướng.
    if (contentSnippets.isEmpty) {
      for (final item in sortedItems) {
        final cleaned = item.text.replaceAll(RegExp(r'\s+'), ' ').trim();
        if (cleaned.length < 4 || _isNoiseUiText(cleaned)) continue;
        final normKey = cleaned.toLowerCase();
        if (seenNormalized.add(normKey)) {
          contentSnippets.add(cleaned);
        }
      }
    }

    final joined = contentSnippets.join(' | ').trim();
    if (joined.length < 12) {
      return VisiblePostContext(
        isEligiblePost: false,
        skipReason: 'Chưa đọc đủ văn bản nội dung bài viết/video trên màn hình.',
        commentButton: (
          left: bestCommentBtn.left,
          top: bestCommentBtn.top,
          right: bestCommentBtn.right,
          bottom: bestCommentBtn.bottom,
          label: bestCommentBtn.label,
        ),
      );
    }

    final summary = joined.length > 700 ? '${joined.substring(0, 700)}...' : joined;
    final fpSource = joined.toLowerCase().replaceAll(RegExp(r'[^a-z0-9\u00c0-\u1ef9]+'), '');
    final fingerprint = fpSource.length > 100 ? fpSource.substring(0, 100) : fpSource;

    return VisiblePostContext(
      isEligiblePost: true,
      postSummary: summary,
      fingerprint: fingerprint,
      commentButton: (
        left: bestCommentBtn.left,
        top: bestCommentBtn.top,
        right: bestCommentBtn.right,
        bottom: bestCommentBtn.bottom,
        label: bestCommentBtn.label,
      ),
    );
  }

  static bool _isNoiseUiText(String text) {
    final lower = text.trim().toLowerCase();
    if (lower.isEmpty) return true;
    if (_uiChromeStopWords.contains(lower)) return true;

    // Bỏ qua các nhãn chỉ số đếm / thời gian ngắn kiểu "1.2K", "543", "2h", "14 phút", "17:04", "345 bình luận"
    if (RegExp(r'^[\d.,kKmMbB\s%+:\-]+$').hasMatch(lower)) return true;
    if (RegExp(r'^\d+\s*(s|m|h|d|w|y|giây|phút|giờ|ngày|tuần|tháng|năm)(\s*trước|\s*ago)?$').hasMatch(lower)) {
      return true;
    }
    if (RegExp(r'^[\d.,kKmM]+\s*(likes?|comments?|shares?|views?|lượt thích|bình luận|lượt chia sẻ|lượt xem)$')
        .hasMatch(lower)) {
      return true;
    }
    if (lower.startsWith('what\'s on your mind') ||
        lower.startsWith('bạn đang nghĩ gì') ||
        lower.startsWith('search ') ||
        lower.startsWith('tìm kiếm ') ||
        lower.startsWith('double tap to') ||
        lower.startsWith('press and hold') ||
        lower.startsWith('comment as ') ||
        lower.startsWith('write a comment') ||
        lower.startsWith('viết bình luận') ||
        lower.startsWith('like button') ||
        lower.startsWith('comment button') ||
        lower.startsWith('share button') ||
        lower.endsWith(' button')) {
      return true;
    }
    return false;
  }

  /// Làm sạch câu bình luận AI trả về; trả về `null` nếu AI quyết định `SKIP` hoặc câu không hợp lệ.
  static String? sanitizeAiCommentOutput(String raw) {
    var cleaned = raw.trim();
    if (cleaned.isEmpty) return null;

    // Xử lý nếu AI trả nhiều dòng -> lấy dòng có nghĩa đầu tiên (bỏ dòng chú thích markdown)
    final lines = cleaned
        .split(RegExp(r'[\r\n]+'))
        .map((l) => l.trim())
        .where((l) => l.isNotEmpty && !l.startsWith('```'))
        .toList();
    if (lines.isEmpty) return null;
    cleaned = lines.first;

    // Xóa tiền tố kiểu "Bình luận:", "Comment:", "- ", "* "
    cleaned = cleaned
        .replaceFirst(RegExp(r'^(?:bình luận|comment|trả lời|reply)\s*[:\-]\s*', caseSensitive: false), '')
        .replaceFirst(RegExp(r'^[\-\*•\d\.]+\s+'), '')
        .trim();

    // Bỏ dấu ngoặc kép/đơn bọc ngoài
    if ((cleaned.startsWith('"') && cleaned.endsWith('"')) ||
        (cleaned.startsWith("'") && cleaned.endsWith("'")) ||
        (cleaned.startsWith('«') && cleaned.endsWith('»'))) {
      cleaned = cleaned.substring(1, cleaned.length - 1).trim();
    }

    // Xóa emoji / icon nếu model vô tình chèn vào
    cleaned = cleaned.replaceAll(_emojiStripRegex, '').replaceAll(RegExp(r'\s+'), ' ').trim();

    if (cleaned.isEmpty) return null;
    final upper = cleaned.toUpperCase();
    if (upper == 'SKIP' ||
        upper.startsWith('SKIP ') ||
        upper.startsWith('SKIP:') ||
        upper.startsWith('SKIP.') ||
        upper == 'BỎ QUA') {
      return null;
    }

    if (cleaned.length < 4) return null;
    if (cleaned.length > 220) {
      // Cắt gọn theo dấu câu gần nhất để giữ tự nhiên
      final cut = cleaned.substring(0, 200);
      final lastPunc = cut.lastIndexOf(RegExp(r'[.!?]'));
      cleaned = (lastPunc >= 25) ? cut.substring(0, lastPunc + 1).trim() : cut.trim();
    }
    return cleaned;
  }

  /// Xây dựng prompt gọn nhẹ (~200 token) để AI đọc đúng nội dung bài viết/video và sinh 1 bình luận tự nhiên.
  static String buildContextualCommentPrompt({
    required String platformId,
    required String postContext,
    String? personaDescription,
    String? styleHint,
    required List<String> previousComments,
  }) {
    final buf = StringBuffer();
    buf.writeln('Bạn là một người dùng thật đang lướt $platformId trên điện thoại.');
    if (personaDescription != null && personaDescription.trim().isNotEmpty) {
      buf.writeln('Nhân vật của bạn: ${personaDescription.trim()}');
    }
    buf.writeln('');
    buf.writeln('NỘI DUNG BÀI VIẾT / VIDEO ĐANG HIỆN TRÊN MÀN HÌNH:');
    buf.writeln(postContext.trim());
    if (styleHint != null && styleHint.trim().isNotEmpty) {
      buf.writeln('');
      buf.writeln('Gợi ý phong cách từ người dùng (chỉ tham khảo giọng điệu, KHÔNG chép nguyên văn): ${styleHint.trim()}');
    }
    if (previousComments.isNotEmpty) {
      buf.writeln('');
      buf.writeln('Các bình luận bạn vừa viết gần đây (TUYỆT ĐỐI KHÔNG lặp lại ý hoặc cấu trúc câu):');
      for (final prev in previousComments.take(6)) {
        buf.writeln('- $prev');
      }
    }
    buf.writeln('');
    buf.writeln('YÊU CẦU BẮT BUỘC:');
    buf.writeln('1. Đọc kỹ nội dung và sắc thái cảm xúc của bài viết/video trên:');
    buf.writeln('   - Nếu là tin buồn, tai nạn, thương tâm -> viết lời chia buồn, xót xa hoặc nhắc nhở cẩn thận thật tự nhiên (TUYỆT ĐỐI KHÔNG khen "bài hay quá").');
    buf.writeln('   - Nếu là kiến thức, mẹo hay, review, giải trí, đời sống -> nhắc tới đúng 1 chi tiết cụ thể trong bài để bình luận giống người thật.');
    buf.writeln('2. Nếu nội dung là quảng cáo bán hàng, spam, lỗi màn hình, hoặc không đủ thông tin để hiểu chủ đề -> trả lời DUY NHẤT từ: SKIP');
    buf.writeln('3. Nếu phù hợp để bình luận -> trả lời DUY NHẤT 1 câu bình luận tiếng Việt tự nhiên (6 đến 28 từ).');
    buf.writeln('4. Không ngoặc kép, không giải thích, không tiền tố "Bình luận:", không dùng emoji/icon, không hashtag.');
    return buf.toString();
  }

  /// Gọi AI (Proxy API hoặc Local CLI Agent theo cấu hình) để tạo 1 câu bình luận gắn sát nội dung bài đang xem.
  Future<String?> generateContextualCommentWithAi({
    required String platformId,
    required String postContext,
    String? personaDescription,
    String? styleHint,
    List<String> previousComments = const [],
  }) async {
    if (_commentGeneratorOverride != null) {
      final raw = await _commentGeneratorOverride!(
        platformId: platformId,
        postContext: postContext,
        personaDescription: personaDescription,
        styleHint: styleHint,
        previousComments: previousComments,
      );
      if (raw == null) return null;
      return sanitizeAiCommentOutput(raw);
    }

    final prompt = buildContextualCommentPrompt(
      platformId: platformId,
      postContext: postContext,
      personaDescription: personaDescription,
      styleHint: styleHint,
      previousComments: previousComments,
    );

    Map<String, dynamic> cfg = {};
    try {
      cfg = await _configService.loadConfig();
    } catch (_) {}

    final engineType = (cfg['ai_engine_type']?.toString().trim().toLowerCase() ?? 'proxy');
    final apiKey = cfg['proxy_api_key']?.toString().trim() ?? '';
    final rawBase = cfg['proxy_base_url']?.toString().trim() ?? '';
    final model = cfg['ai_model']?.toString().trim() ?? 'glm-5.3';
    final activeCli = cfg['active_cli_agent']?.toString().trim() ?? 'antigravity-cli';

    final canUseProxy = apiKey.isNotEmpty && rawBase.isNotEmpty;

    if (engineType == 'cli') {
      final viaCli = await _generateSingleTurnViaCli(cliName: activeCli, prompt: prompt);
      if (viaCli != null) return sanitizeAiCommentOutput(viaCli);
      if (canUseProxy) {
        final viaProxy = await _generateSingleTurnViaProxy(
          rawBaseUrl: rawBase,
          apiKey: apiKey,
          model: model,
          prompt: prompt,
        );
        if (viaProxy != null) return sanitizeAiCommentOutput(viaProxy);
      }
      return null;
    }

    if (canUseProxy) {
      final viaProxy = await _generateSingleTurnViaProxy(
        rawBaseUrl: rawBase,
        apiKey: apiKey,
        model: model,
        prompt: prompt,
      );
      if (viaProxy != null) return sanitizeAiCommentOutput(viaProxy);
    }

    // Dự phòng gọi Local CLI nếu chưa cấu hình API Key
    final viaCli = await _generateSingleTurnViaCli(cliName: activeCli, prompt: prompt);
    if (viaCli != null) return sanitizeAiCommentOutput(viaCli);
    return null;
  }

  Future<String?> _generateSingleTurnViaProxy({
    required String rawBaseUrl,
    required String apiKey,
    required String model,
    required String prompt,
  }) async {
    try {
      final baseUrl = rawBaseUrl.endsWith('/') ? rawBaseUrl.substring(0, rawBaseUrl.length - 1) : rawBaseUrl;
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
              'temperature': 0.75,
              'max_tokens': 120,
              'messages': [
                {
                  'role': 'system',
                  'content': 'Chỉ trả về đúng 1 câu bình luận tiếng Việt tự nhiên hoặc từ SKIP. Không giải thích, không emoji.',
                },
                {'role': 'user', 'content': prompt},
              ],
            }),
          )
          .timeout(const Duration(seconds: 14));

      if (resp.statusCode != 200) return null;
      final decoded = jsonDecode(resp.body);
      final choices = decoded['choices'] as List<dynamic>?;
      if (choices == null || choices.isEmpty) return null;
      return choices.first['message']?['content']?.toString().trim();
    } catch (_) {
      return null;
    }
  }

  String _resolveCliExecutable(String cliName) {
    final home = Platform.environment['HOME'] ?? Platform.environment['USERPROFILE'] ?? '';
    final m = cliName.toLowerCase();
    if (m.contains('antigravity') || m == 'agy') {
      final p1 = '$home/.local/bin/agy';
      if (File(p1).existsSync()) return p1;
      final p2 = '$home/.local/bin/antigravity';
      if (File(p2).existsSync()) return p2;
      return 'agy';
    }
    if (m.contains('claude')) {
      final localBin = '$home/.local/bin/claude';
      if (File(localBin).existsSync()) return localBin;
      return 'claude';
    }
    if (m.contains('gemini')) {
      final localBin = '$home/.local/bin/gemini';
      if (File(localBin).existsSync()) return localBin;
      return 'gemini';
    }
    return cliName;
  }

  Future<String?> _generateSingleTurnViaCli({
    required String cliName,
    required String prompt,
  }) async {
    Process? process;
    try {
      final exe = _resolveCliExecutable(cliName);
      final m = cliName.toLowerCase();
      final List<String> args;
      if (m.contains('claude')) {
        args = ['-p', prompt, '--output-format', 'stream-json', '--verbose', '--dangerously-skip-permissions'];
      } else if (m.contains('antigravity') || m == 'agy') {
        args = [
          '--print',
          prompt,
          '--output-format',
          'stream-json',
          '--disable-slash-commands',
          '--effort',
          'low',
          '--dangerously-skip-permissions',
        ];
      } else {
        args = ['-p', prompt];
      }

      final env = Map<String, String>.from(Platform.environment);
      final home = Platform.environment['HOME'] ?? Platform.environment['USERPROFILE'] ?? '';
      if (!Platform.isWindows && home.isNotEmpty) {
        final curPath = env['PATH'] ?? '';
        env['PATH'] = '$home/.local/bin:$home/bin:/usr/local/bin:$curPath';
      }

      // Chạy ở thư mục tạm nhẹ để CLI (`agy`, `claude`) không tốn thời gian quét toàn bộ mã nguồn dự án khi chỉ cần viết 1 câu bình luận
      process = await Process.start(
        exe,
        args,
        workingDirectory: Directory.systemTemp.path,
        environment: env,
        runInShell: false,
      );
      // Bắt buộc đóng stdin ngay để CLI (`agy`, `claude`, `gemini`) không treo chờ EOF!
      try {
        await process.stdin.close();
      } catch (_) {}

      final buffer = StringBuffer();
      String? finalResult;
      final stdoutDone = Completer<void>();

      process.stdout.transform(utf8.decoder).transform(const LineSplitter()).listen(
        (rawLine) {
          final line = rawLine.trim();
          if (line.isEmpty) return;
          try {
            final parsed = jsonDecode(line);
            if (parsed is Map<String, dynamic>) {
              if (parsed['event'] == 'step_update') {
                final step = parsed['step_update'] as Map<String, dynamic>?;
                final delta = step?['text_delta']?.toString();
                if (delta != null && delta.isNotEmpty) buffer.write(delta);
                return;
              }
              if (parsed['event'] == 'result') {
                final r = parsed['result'] as Map<String, dynamic>?;
                final resp = r?['response']?.toString();
                if (resp != null && resp.isNotEmpty) finalResult = resp;
                return;
              }
              if (parsed['type'] == 'content_block_delta') {
                final delta = (parsed['delta'] as Map<String, dynamic>?)?['text']?.toString();
                if (delta != null && delta.isNotEmpty) buffer.write(delta);
                return;
              }
              if (parsed['type'] == 'result') {
                final r = parsed['result']?.toString();
                if (r != null && r.isNotEmpty) finalResult = r;
                return;
              }
              return;
            }
          } catch (_) {
            // Không phải JSON -> giữ plain text
          }
          buffer.writeln(line);
        },
        onDone: () {
          if (!stdoutDone.isCompleted) stdoutDone.complete();
        },
        onError: (_) {
          if (!stdoutDone.isCompleted) stdoutDone.complete();
        },
      );
      // Đọc bỏ stderr để tránh đầy pipe buffer
      process.stderr.drain<void>().catchError((_) {});

      final exitCode = await process.exitCode.timeout(const Duration(seconds: 35));
      try {
        await stdoutDone.future.timeout(const Duration(seconds: 3));
      } catch (_) {}

      final text = buffer.toString().trim().isNotEmpty ? buffer.toString().trim() : (finalResult ?? '').trim();
      if (exitCode != 0 && text.isEmpty) return null;
      return text.isEmpty ? null : text;
    } catch (_) {
      try {
        process?.kill();
      } catch (_) {}
      return null;
    }
  }

  /// Nhập văn bản tiếng Việt UTF-8 vào ô `EditText` đang được chọn trên Android qua ADB:
  /// 0. Ưu tiên cao nhất: `SET_FOCUSED_TEXT` native qua `AccessibilityNodeInfo.ACTION_SET_TEXT` bên trong Smart-AutoClicker (full UTF-8, không cần ADBKeyboard).
  /// 1. Dự phòng: ADBKeyboard `ADB_INPUT_B64` -> `cmd clipboard set-text` + `KEYCODE_PASTE` -> `input text` (ASCII).
  Future<String> typeVietnameseTextOnDevice({
    required String adbExe,
    required String serial,
    required String text,
    SmartAutoClickerService? clickerService,
    String? clickerPackageName,
    Duration stepDelay = const Duration(milliseconds: 350),
  }) async {
    if (clickerService != null &&
        clickerPackageName != null &&
        clickerPackageName.trim().isNotEmpty) {
      try {
        final ok = await clickerService.setFocusedTextRemote(
          adbExe: adbExe,
          serial: serial,
          packageName: clickerPackageName.trim(),
          text: text,
        );
        if (ok) {
          await Future.delayed(stepDelay);
          return 'accessibility_set_text';
        }
      } catch (_) {}
    }

    final hasNonAscii = text.runes.any((r) => r > 127);

    // 1. Kiểm tra ADBKeyboard
    final imeRes = await _runCommand(adbExe, ['-s', serial, 'shell', 'ime', 'list', '-s']);
    final installedImes = imeRes.stdout
        .toString()
        .split(RegExp(r'\r?\n'))
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();
    String? adbIme;
    for (final ime in installedImes) {
      if (ime.toLowerCase().contains('adbkeyboard')) {
        adbIme = ime;
        break;
      }
    }

    if (adbIme != null) {
      final curImeRes = await _runCommand(adbExe, [
        '-s',
        serial,
        'shell',
        'settings',
        'get',
        'secure',
        'default_input_method',
      ]);
      final prevIme = curImeRes.stdout.toString().trim();
      await _runCommand(adbExe, ['-s', serial, 'shell', 'ime', 'enable', adbIme]);
      await _runCommand(adbExe, ['-s', serial, 'shell', 'ime', 'set', adbIme]);
      await Future.delayed(stepDelay);

      final b64 = base64Encode(utf8.encode(text));
      await _runCommand(adbExe, [
        '-s',
        serial,
        'shell',
        'am',
        'broadcast',
        '-a',
        'ADB_INPUT_B64',
        '--es',
        'msg',
        b64,
      ]);
      await Future.delayed(stepDelay);

      if (prevIme.isNotEmpty && prevIme != 'null' && prevIme != adbIme) {
        await _runCommand(adbExe, ['-s', serial, 'shell', 'ime', 'set', prevIme]);
      }
      return 'adb_keyboard_b64';
    }

    // 2. Nếu có tiếng Việt có dấu -> đẩy vào clipboard Android rồi dán bằng KEYCODE_PASTE (279)
    if (hasNonAscii) {
      final clipRes = await _runCommand(adbExe, [
        '-s',
        serial,
        'shell',
        'cmd',
        'clipboard',
        'set-text',
        SmartAutoClickerService.shellQuote(text),
      ]);
      if (clipRes.exitCode == 0) {
        await Future.delayed(stepDelay);
        await _runCommand(adbExe, ['-s', serial, 'shell', 'input', 'keyevent', '279']);
        await Future.delayed(stepDelay);
        return 'cmd_clipboard_paste';
      }

      // Dự phòng broadcast clipper nếu máy cài Clipper
      await _runCommand(adbExe, [
        '-s',
        serial,
        'shell',
        'am',
        'broadcast',
        '-a',
        'clipper.set',
        '-e',
        'text',
        SmartAutoClickerService.shellQuote(text),
      ]);
      await Future.delayed(stepDelay);
      await _runCommand(adbExe, ['-s', serial, 'shell', 'input', 'keyevent', '279']);
      await Future.delayed(stepDelay);
      return 'clipper_paste';
    }

    // 3. Chuỗi ASCII thuần -> gõ trực tiếp
    final escaped = text
        .replaceAll('\\', '\\\\')
        .replaceAll("'", "\\'")
        .replaceAll('"', '\\"')
        .replaceAll(' ', '%s');
    await _runCommand(adbExe, ['-s', serial, 'shell', 'input', 'text', escaped]);
    await Future.delayed(stepDelay);
    return 'adb_input_ascii';
  }

  Future<({int width, int height})> _readScreenSize({
    required String adbExe,
    required String serial,
  }) async {
    final res = await _runCommand(adbExe, ['-s', serial, 'shell', 'wm', 'size']);
    final matches = _wmSizeRegex.allMatches(res.stdout.toString()).toList();
    if (matches.isNotEmpty) {
      final m = matches.last;
      final w = int.tryParse(m.group(1) ?? '');
      final h = int.tryParse(m.group(2) ?? '');
      if (w != null && h != null && w >= 240 && h >= 240) {
        return (width: w, height: h);
      }
    }
    return (width: 1080, height: 1920);
  }

  Future<String> _dumpUiXml({
    required String adbExe,
    required String serial,
    SmartAutoClickerService? clickerService,
    String? clickerPackageName,
    String remotePath = '/sdcard/mxh_live_comment_ui.xml',
  }) async {
    // Ưu tiên đọc cây UI trực tiếp qua SmartAutoClickerService (`DUMP_UI_TREE`) để KHÔNG gọi `uiautomator dump`
    // (vì `uiautomator dump` trên Android 10-16 sẽ ngắt toàn bộ AccessibilityService đang chạy!).
    if (clickerService != null &&
        clickerPackageName != null &&
        clickerPackageName.trim().isNotEmpty) {
      try {
        final nativeXml = await clickerService.dumpUiTreeRemote(
          adbExe: adbExe,
          serial: serial,
          packageName: clickerPackageName.trim(),
        );
        if (nativeXml != null && nativeXml.contains('<hierarchy')) {
          return nativeXml;
        }
      } catch (_) {}
    }

    await _runCommand(adbExe, ['-s', serial, 'shell', 'uiautomator', 'dump', remotePath]);
    final catRes = await _runCommand(adbExe, ['-s', serial, 'shell', 'cat', remotePath]);
    return catRes.stdout.toString();
  }

  static bool _looksLikePlaceholderText(String? label) {
    final lower = (label ?? '').trim().toLowerCase();
    if (lower.isEmpty) return true;
    return _placeholderInputKeywords.any((kw) => lower.contains(kw));
  }

  /// Đọc bài viết/video hiện tại trên thiết bị, nhờ AI tạo bình luận đúng ngữ cảnh và đăng trực tiếp qua ADB.
  /// Luôn tự đóng hộp thoại bình luận quay về bảng tin an toàn trước khi trả quyền cho Smart-AutoClicker.
  Future<LiveCommentAttemptResult> executeLiveContextualCommentOnDevice({
    required String adbExe,
    required String serial,
    required String platformId,
    String? scenarioName,
    String? personaKey,
    String? personaName,
    String? personaDescription,
    String? styleHint,
    required Set<String> seenPostFingerprints,
    required List<String> previousComments,
    bool recordHistory = true,
    SmartAutoClickerService? clickerService,
    String? clickerPackageName,
    Duration stepDelay = const Duration(milliseconds: 900),
    void Function(String status)? onStatus,
  }) async {
    final size = await _readScreenSize(adbExe: adbExe, serial: serial);
    final feedXml = await _dumpUiXml(
      adbExe: adbExe,
      serial: serial,
      clickerService: clickerService,
      clickerPackageName: clickerPackageName,
    );
    final ctx = extractVisiblePostContextFromXml(
      xmlContent: feedXml,
      platformId: platformId,
      screenWidth: size.width,
      screenHeight: size.height,
    );

    if (!ctx.isEligiblePost || ctx.commentButton == null) {
      return LiveCommentAttemptResult(
        commented: false,
        skipped: true,
        skipOrErrorReason: ctx.skipReason ?? 'Không đủ điều kiện bình luận trên màn hình hiện tại.',
      );
    }

    if (ctx.fingerprint.isNotEmpty && seenPostFingerprints.contains(ctx.fingerprint)) {
      return LiveCommentAttemptResult(
        commented: false,
        skipped: true,
        postSummary: ctx.postSummary,
        skipOrErrorReason: 'Bài viết hiện tại đã được AI xem trước đó, chờ cuộn sang bài mới.',
      );
    }
    if (ctx.fingerprint.isNotEmpty) {
      seenPostFingerprints.add(ctx.fingerprint);
    }

    onStatus?.call('AI đang đọc nội dung bài viết/video để viết bình luận tự nhiên...');
    final generatedComment = await generateContextualCommentWithAi(
      platformId: platformId,
      postContext: ctx.postSummary,
      personaDescription: personaDescription,
      styleHint: styleHint,
      previousComments: previousComments,
    );

    if (generatedComment == null || generatedComment.trim().isEmpty) {
      return LiveCommentAttemptResult(
        commented: false,
        skipped: true,
        postSummary: ctx.postSummary,
        skipOrErrorReason: 'AI quyết định bỏ qua bài này (quảng cáo/nhạy cảm/chưa kết nối AI).',
      );
    }

    bool openedCommentSheet = false;
    try {
      // 1. Bấm mở nút Bình luận và xác nhận khung nhập EditText THỰC SỰ mở ra (tuyệt đối không chạm mù tọa độ dưới đáy dễ trúng thanh điều khiển nổi Smart-AutoClicker)
      final cBtn = ctx.commentButton!;
      final btnX = ((cBtn.left + cBtn.right) / 2).round();
      final btnY = ((cBtn.top + cBtn.bottom) / 2).round();
      onStatus?.call('Đang mở khung bình luận và nhập câu AI vừa viết...');

      ({
        ({int left, int top, int right, int bottom, String label})? commentInput,
        ({int left, int top, int right, int bottom, String label})? commentSend,
      }) sheetNodes = (commentInput: null, commentSend: null);

      for (int openAttempt = 0; openAttempt < 2; openAttempt++) {
        await _runCommand(adbExe, ['-s', serial, 'shell', 'input', 'tap', '$btnX', '$btnY']);
        await Future.delayed(stepDelay * 2);

        var sheetXml = await _dumpUiXml(
          adbExe: adbExe,
          serial: serial,
          clickerService: clickerService,
          clickerPackageName: clickerPackageName,
        );
        sheetNodes = SmartScenarioBuilderService.findCommentBoxAndSendInXml(
          xmlContent: sheetXml,
          screenWidth: size.width,
          screenHeight: size.height,
        );
        if (sheetNodes.commentInput != null) break;

        // Đợi thêm 1 nhịp cho hiệu ứng mở khung bình luận trên máy ảo tải chậm
        await Future.delayed(stepDelay * 1.5);
        sheetXml = await _dumpUiXml(
          adbExe: adbExe,
          serial: serial,
          clickerService: clickerService,
          clickerPackageName: clickerPackageName,
        );
        sheetNodes = SmartScenarioBuilderService.findCommentBoxAndSendInXml(
          xmlContent: sheetXml,
          screenWidth: size.width,
          screenHeight: size.height,
        );
        if (sheetNodes.commentInput != null) break;
      }

      if (sheetNodes.commentInput == null) {
        return LiveCommentAttemptResult(
          commented: false,
          skipped: true,
          postSummary: ctx.postSummary,
          skipOrErrorReason: 'Không mở được khung nhập bình luận cho bài viết này (chưa thấy ô EditText).',
        );
      }

      openedCommentSheet = true;

      // 2. Bấm chính xác vào ô EditText thật để focus nhập liệu
      final inputNode = sheetNodes.commentInput!;
      final focusX = ((inputNode.left + inputNode.right) / 2).round();
      final focusY = ((inputNode.top + inputNode.bottom) / 2).round();
      await _runCommand(adbExe, ['-s', serial, 'shell', 'input', 'tap', '$focusX', '$focusY']);
      await Future.delayed(stepDelay);

      // 3. Nhập bình luận tiếng Việt UTF-8
      final typingMethod = await typeVietnameseTextOnDevice(
        adbExe: adbExe,
        serial: serial,
        text: generatedComment,
        clickerService: clickerService,
        clickerPackageName: clickerPackageName,
        stepDelay: stepDelay < const Duration(milliseconds: 350)
            ? stepDelay
            : const Duration(milliseconds: 350),
      );
      await Future.delayed(stepDelay);

      // 4. Đọc lại UI sau khi nhập: xác nhận ô EditText vẫn đang mở, thực sự có chữ & tìm tọa độ nút Gửi/Send
      final afterTypeXml = await _dumpUiXml(
        adbExe: adbExe,
        serial: serial,
        clickerService: clickerService,
        clickerPackageName: clickerPackageName,
      );
      final afterTypeNodes = SmartScenarioBuilderService.findCommentBoxAndSendInXml(
        xmlContent: afterTypeXml,
        screenWidth: size.width,
        screenHeight: size.height,
      );

      if (afterTypeNodes.commentInput == null && afterTypeNodes.commentSend == null) {
        return LiveCommentAttemptResult(
          commented: false,
          skipped: false,
          postSummary: ctx.postSummary,
          typingMethod: typingMethod,
          skipOrErrorReason: 'Khung nhập bình luận bị đóng bất ngờ trước khi kịp bấm Gửi.',
        );
      }

      // Nếu đọc được EditText và chắc chắn nó vẫn đang trống hoặc giữ nguyên placeholder -> không bấm gửi mù
      final typedLabel = afterTypeNodes.commentInput?.label;
      if (afterTypeNodes.commentInput != null &&
          _looksLikePlaceholderText(typedLabel) &&
          typingMethod != 'adb_keyboard_b64' &&
          typingMethod != 'accessibility_set_text') {
        return LiveCommentAttemptResult(
          commented: false,
          skipped: false,
          postSummary: ctx.postSummary,
          typingMethod: typingMethod,
          skipOrErrorReason:
              'Ô bình luận chưa nhận được chữ tiếng Việt ($typingMethod). Hãy kiểm tra ADBKeyboard trên thiết bị.',
        );
      }

      if (afterTypeNodes.commentSend != null) {
        final sBtn = afterTypeNodes.commentSend!;
        final sx = ((sBtn.left + sBtn.right) / 2).round();
        final sy = ((sBtn.top + sBtn.bottom) / 2).round();
        await _runCommand(adbExe, ['-s', serial, 'shell', 'input', 'tap', '$sx', '$sy']);
      } else {
        await _runCommand(adbExe, ['-s', serial, 'shell', 'input', 'keyevent', '66']);
      }
      await Future.delayed(stepDelay * 1.5);

      previousComments.add(generatedComment);

      if (recordHistory) {
        try {
          await DatabaseService().insertClickerActivityLog(ClickerActivityLog(
            personaKey: personaKey,
            personaName: personaName,
            deviceSerial: serial,
            platform: platformId,
            packageName: SocialPlatformSpec.resolve(platformOrHint: platformId).candidatePackages.firstOrNull ?? '',
            scenarioName: scenarioName ?? '${SocialPlatformSpec.resolve(platformOrHint: platformId).displayName} Live AI Comment',
            actionType: 'ai_live_comment',
            status: 'success',
            durationSeconds: 0,
            summary: 'AI bình luận ngữ cảnh: "$generatedComment"',
            metadata: {
              'comment': generatedComment,
              'postSnippet': ctx.postSummary.length > 260 ? '${ctx.postSummary.substring(0, 260)}...' : ctx.postSummary,
              'typingMethod': typingMethod,
            },
          ));
        } catch (_) {}
      }

      return LiveCommentAttemptResult(
        commented: true,
        commentText: generatedComment,
        postSummary: ctx.postSummary,
        typingMethod: typingMethod,
      );
    } finally {
      // Đóng bàn phím & khung bình luận an toàn (kiểm tra lại UI trước khi bấm BACK lần 2 để không thoát nhầm app)
      if (openedCommentSheet) {
        try {
          await _runCommand(adbExe, ['-s', serial, 'shell', 'input', 'keyevent', '4']);
          await Future.delayed(stepDelay * 0.7);
          final checkXml = await _dumpUiXml(
            adbExe: adbExe,
            serial: serial,
            clickerService: clickerService,
            clickerPackageName: clickerPackageName,
          );
          final checkNodes = SmartScenarioBuilderService.findCommentBoxAndSendInXml(
            xmlContent: checkXml,
            screenWidth: size.width,
            screenHeight: size.height,
          );
          if (checkNodes.commentInput != null) {
            await _runCommand(adbExe, ['-s', serial, 'shell', 'input', 'keyevent', '4']);
            await Future.delayed(stepDelay * 0.5);
          }
        } catch (_) {}
      }
    }
  }
}
