import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'package:archive/archive.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;
import 'package:xml/xml.dart';
import '../../models/clicker_knowledge_model.dart';
import 'adb_manager_service.dart';
import 'database_service.dart';
import 'smart_autoclicker_service.dart';
import 'smart_scenario_builder_service.dart';

enum RecordedTraceActionType {
  tap,
  swipe,
  text,
  systemBack,
  systemHome,
  systemRecent,
  pause,
}

/// Một hành động tương tác được tách ra từ lệnh ADB thô.
class ParsedAdbTraceAction {
  final RecordedTraceActionType actionType;
  final int? x;
  final int? y;
  final int? x2;
  final int? y2;
  final int? durationMs;
  final String? textValue;
  final bool validateInput;

  const ParsedAdbTraceAction({
    required this.actionType,
    this.x,
    this.y,
    this.x2,
    this.y2,
    this.durationMs,
    this.textValue,
    this.validateInput = false,
  });

  ParsedAdbTraceAction copyWith({bool? validateInput, int? durationMs}) {
    return ParsedAdbTraceAction(
      actionType: actionType,
      x: x,
      y: y,
      x2: x2,
      y2: y2,
      durationMs: durationMs ?? this.durationMs,
      textValue: textValue,
      validateInput: validateInput ?? this.validateInput,
    );
  }
}

class ParsedAdbCommandTrace {
  final List<ParsedAdbTraceAction> actions;
  final String? launchedPackage;
  final bool trailingEnterKey;

  const ParsedAdbCommandTrace({
    this.actions = const [],
    this.launchedPackage,
    this.trailingEnterKey = false,
  });

  bool get hasInteractiveActions => actions.isNotEmpty;
}

/// Một bước thao tác thực tế mà AI đã thực hiện trên thiết bị Android kèm ảnh màn hình ngay trước khi bấm.
class RecordedTraceStep {
  final String serial;
  final String packageName;
  final RecordedTraceActionType actionType;
  final DateTime timestamp;
  final int? x;
  final int? y;
  final int? x2;
  final int? y2;
  final int? durationMs;
  final String? textValue;
  final bool validateInput;
  final String? label;
  final Uint8List? beforeScreenshotPng;
  final ({int left, int top, int right, int bottom})? nodeBounds;
  final int screenWidth;
  final int screenHeight;

  const RecordedTraceStep({
    required this.serial,
    required this.packageName,
    required this.actionType,
    required this.timestamp,
    this.x,
    this.y,
    this.x2,
    this.y2,
    this.durationMs,
    this.textValue,
    this.validateInput = false,
    this.label,
    this.beforeScreenshotPng,
    this.nodeBounds,
    this.screenWidth = 1080,
    this.screenHeight = 1920,
  });

  RecordedTraceStep copyWith({
    bool? validateInput,
    int? durationMs,
    String? label,
  }) {
    return RecordedTraceStep(
      serial: serial,
      packageName: packageName,
      actionType: actionType,
      timestamp: timestamp,
      x: x,
      y: y,
      x2: x2,
      y2: y2,
      durationMs: durationMs ?? this.durationMs,
      textValue: textValue,
      validateInput: validateInput ?? this.validateInput,
      label: label ?? this.label,
      beforeScreenshotPng: beforeScreenshotPng,
      nodeBounds: nodeBounds,
      screenWidth: screenWidth,
      screenHeight: screenHeight,
    );
  }
}

/// Ảnh chụp trạng thái ngay trước khi lệnh ADB được chạy.
class PreActionSnapshot {
  final Uint8List? screenshotPng;
  final String? foregroundPackage;
  final int screenWidth;
  final int screenHeight;
  final String? cachedUiXml;

  const PreActionSnapshot({
    this.screenshotPng,
    this.foregroundPackage,
    this.screenWidth = 1080,
    this.screenHeight = 1920,
    this.cachedUiXml,
  });
}

class TraceCompileResult {
  final bool success;
  final ClickerLearnedKnowledge? knowledge;
  final bool importedToDevice;
  final int stepCount;
  final int stageCount;
  final String message;

  const TraceCompileResult({
    required this.success,
    this.knowledge,
    this.importedToDevice = false,
    this.stepCount = 0,
    this.stageCount = 0,
    required this.message,
  });
}

/// Bộ đệm ghi nhận chuỗi hành động AI trong một phiên làm việc (theo từng thiết bị ADB).
class AiActionTraceSession {
  final Map<String, List<RecordedTraceStep>> _stepsBySerial = {};
  final Map<String, ({String xml, DateTime capturedAt})> _latestXmlBySerial = {};
  final Map<String, ({int width, int height})> _screenSizeBySerial = {};
  final Map<String, String> _lastPackageBySerial = {};

  void cacheUiXml(String serial, String xmlContent) {
    final clean = xmlContent.trim();
    if (serial.trim().isEmpty || !clean.contains('<hierarchy')) return;
    _latestXmlBySerial[serial] = (xml: clean, capturedAt: DateTime.now());
  }

  String? getFreshUiXml(String serial, {Duration maxAge = const Duration(seconds: 45)}) {
    final entry = _latestXmlBySerial[serial];
    if (entry == null) return null;
    if (DateTime.now().difference(entry.capturedAt) > maxAge) return null;
    return entry.xml;
  }

  void cacheScreenSize(String serial, int width, int height) {
    if (width > 0 && height > 0) {
      _screenSizeBySerial[serial] = (width: width, height: height);
    }
  }

  ({int width, int height})? getCachedScreenSize(String serial) => _screenSizeBySerial[serial];

  void updatePackage(String serial, String? packageName) {
    final clean = packageName?.trim() ?? '';
    if (clean.isNotEmpty) {
      _lastPackageBySerial[serial] = clean;
    }
  }

  String? getLastPackage(String serial) => _lastPackageBySerial[serial];

  void addStep(RecordedTraceStep step) {
    final list = _stepsBySerial.putIfAbsent(step.serial, () => <RecordedTraceStep>[]);
    if (list.length >= 60) return;
    list.add(step);
    if (step.packageName.trim().isNotEmpty) {
      _lastPackageBySerial[step.serial] = step.packageName.trim();
    }
  }

  /// Gắn cờ Enter cho bước nhập chữ ngay trước đó nếu AI gửi `input keyevent 66` ở lệnh kế tiếp.
  void markLastTextValidated(String serial) {
    final list = _stepsBySerial[serial];
    if (list == null || list.isEmpty) return;
    final last = list.last;
    if (last.actionType == RecordedTraceActionType.text && !last.validateInput) {
      list[list.length - 1] = last.copyWith(validateInput: true);
    }
  }

  List<RecordedTraceStep> stepsFor(String serial) =>
      List<RecordedTraceStep>.unmodifiable(_stepsBySerial[serial] ?? const []);

  bool hasRecordedStepsFor(String serial) {
    final list = _stepsBySerial[serial];
    if (list == null || list.isEmpty) return false;
    return list.any((s) => s.actionType != RecordedTraceActionType.pause);
  }

  List<String> get recordedSerials => _stepsBySerial.entries
      .where((e) => e.value.any((s) => s.actionType != RecordedTraceActionType.pause))
      .map((e) => e.key)
      .toList();

  List<RecordedTraceStep> takeStepsFor(String serial) {
    final removed = _stepsBySerial.remove(serial);
    return removed ?? const [];
  }
}

class _StageDraft {
  final int index;
  final String label;
  final LearnedUiElement? triggerElement;
  final Uint8List? templatePng;
  final List<_CompiledStageAction> actions = [];
  final int triggerTimerMs;

  _StageDraft({
    required this.index,
    required this.label,
    this.triggerElement,
    this.templatePng,
    this.triggerTimerMs = 1200,
  });

  bool get isVisualTrigger => triggerElement != null;
}

class _CompiledStageAction {
  final String kind; // 'click_cond' | 'click_lit' | 'swipe' | 'text' | 'system' | 'pause'
  final String name;
  final int? x;
  final int? y;
  final int? x2;
  final int? y2;
  final int? durationMs;
  final String? textValue;
  final bool validateInput;
  final String? systemActionType;

  const _CompiledStageAction({
    required this.kind,
    required this.name,
    this.x,
    this.y,
    this.x2,
    this.y2,
    this.durationMs,
    this.textValue,
    this.validateInput = false,
    this.systemActionType,
  });
}

/// Động cơ ghi vệt hành động AI (`Action Trace -> Smart Scenario`):
/// Tự ghi lại chuỗi thao tác đa bước AI thực hiện trên BẤT KỲ phần mềm Android nào (kể cả app điểm danh,
/// app nhiều menu, hoặc game/Canvas không có UI XML), cắt ảnh mẫu quanh điểm chạm và biên dịch thành
/// kịch bản Smart-AutoClicker v25 đa tầng sử dụng `TOGGLE_EVENT` (máy trạng thái hữu hạn).
class AiActionTraceService {
  final AdbManagerService _adbManager;
  final DatabaseService _dbService;
  final SmartAutoClickerService _clickerService;
  final RawAdbRunner _runRawAdb;
  final String? _libraryRootOverride;

  AiActionTraceService({
    AdbManagerService? adbManager,
    DatabaseService? dbService,
    SmartAutoClickerService? clickerService,
    RawAdbRunner? rawAdbRunner,
    String? libraryRootOverride,
  })  : _adbManager = adbManager ?? AdbManagerService(),
        _dbService = dbService ?? DatabaseService(),
        _clickerService = clickerService ?? SmartAutoClickerService(),
        _runRawAdb = rawAdbRunner ?? _defaultRawAdbRunner,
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

  Directory _resolveLibraryDirectory() {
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

  /// Tách lệnh ADB thô (hỗ trợ cả chuỗi nối `&&` hoặc `;`) thành danh sách hành động tương tác có cấu trúc.
  static ParsedAdbCommandTrace parseAdbCommandToActions(String rawCmd) {
    final trimmed = rawCmd.trim();
    if (trimmed.isEmpty) return const ParsedAdbCommandTrace();

    // Bỏ qua các lệnh quản trị Smart-AutoClicker hoặc truy vấn chỉ đọc
    final lowerAll = trimmed.toLowerCase();
    if (lowerAll.contains('com.buzbuz.smartautoclicker') ||
        lowerAll.startsWith('devices') ||
        lowerAll.startsWith('connect ') ||
        lowerAll.startsWith('disconnect ') ||
        lowerAll.startsWith('push ') ||
        lowerAll.startsWith('pull ')) {
      return const ParsedAdbCommandTrace();
    }

    // Chuẩn hóa phần đầu: bỏ `adb`, `-s <serial>`, `shell`
    var body = trimmed;
    body = body.replaceFirst(RegExp(r'^adb\s+', caseSensitive: false), '');
    body = body.replaceFirst(RegExp(r'^-s\s+\S+\s+'), '');
    body = body.replaceFirst(RegExp(r'^shell\s+', caseSensitive: false), '');

    final segments = _splitShellSegments(body);
    final actions = <ParsedAdbTraceAction>[];
    String? launchedPkg;
    bool trailingEnterKey = false;

    for (final seg in segments) {
      final tokens = _tokenizeShellSegment(seg);
      if (tokens.isEmpty) continue;

      final head = tokens.first.toLowerCase();

      // Mở app bằng monkey -p <pkg>
      if (head == 'monkey') {
        final pIdx = tokens.indexOf('-p');
        if (pIdx != -1 && pIdx + 1 < tokens.length) {
          final candidate = tokens[pIdx + 1].trim();
          if (candidate.contains('.') && !_isSystemOrIgnoredPackage(candidate)) {
            launchedPkg = candidate;
          }
        }
        continue;
      }

      // Mở app bằng am start hoặc nhập chữ bằng ADBKeyboard broadcast
      if (head == 'am' && tokens.length >= 2) {
        final sub = tokens[1].toLowerCase();
        if (sub == 'broadcast') {
          final isAdbInput = tokens.any((t) => t == 'ADB_INPUT_B64');
          if (isAdbInput) {
            final msgIdx = tokens.indexOf('msg');
            if (msgIdx != -1 && msgIdx + 1 < tokens.length) {
              try {
                final decoded = utf8.decode(base64Decode(tokens[msgIdx + 1]));
                if (decoded.isNotEmpty) {
                  actions.add(ParsedAdbTraceAction(
                    actionType: RecordedTraceActionType.text,
                    textValue: decoded,
                  ));
                }
              } catch (_) {}
            }
          }
          continue;
        }
        if (sub == 'start') {
          final nIdx = tokens.indexOf('-n');
          if (nIdx != -1 && nIdx + 1 < tokens.length) {
            final comp = tokens[nIdx + 1].split('/').first.trim();
            if (comp.contains('.') && !_isSystemOrIgnoredPackage(comp)) {
              launchedPkg = comp;
            }
          } else {
            for (final tok in tokens.skip(2).toList().reversed) {
              if (!tok.startsWith('-') &&
                  !tok.startsWith('http') &&
                  !tok.startsWith('android.intent.') &&
                  RegExp(r'^[a-zA-Z0-9_]+(?:\.[a-zA-Z0-9_]+)+$').hasMatch(tok) &&
                  !_isSystemOrIgnoredPackage(tok)) {
                launchedPkg = tok;
                break;
              }
            }
          }
        }
        continue;
      }

      if (head == 'sleep' && tokens.length >= 2) {
        final sec = double.tryParse(tokens[1]);
        if (sec != null && sec > 0) {
          actions.add(ParsedAdbTraceAction(
            actionType: RecordedTraceActionType.pause,
            durationMs: (sec * 1000).round().clamp(250, 10000),
          ));
        }
        continue;
      }

      if (head != 'input' || tokens.length < 2) continue;

      int idx = 1;
      const inputSources = {
        'touchscreen',
        'mouse',
        'stylus',
        'keyboard',
        'dpad',
        'trackball',
        'touchnavigation',
      };
      if (inputSources.contains(tokens[idx].toLowerCase())) {
        idx++;
      }
      if (idx >= tokens.length) continue;

      final op = tokens[idx].toLowerCase();
      if (op == 'tap' && idx + 2 < tokens.length) {
        final x = double.tryParse(tokens[idx + 1])?.round();
        final y = double.tryParse(tokens[idx + 2])?.round();
        if (x != null && y != null && x >= 0 && y >= 0) {
          actions.add(ParsedAdbTraceAction(
            actionType: RecordedTraceActionType.tap,
            x: x,
            y: y,
          ));
        }
      } else if ((op == 'swipe' || op == 'draganddrop') && idx + 4 < tokens.length) {
        final x1 = double.tryParse(tokens[idx + 1])?.round();
        final y1 = double.tryParse(tokens[idx + 2])?.round();
        final x2 = double.tryParse(tokens[idx + 3])?.round();
        final y2 = double.tryParse(tokens[idx + 4])?.round();
        final dur = (idx + 5 < tokens.length) ? int.tryParse(tokens[idx + 5]) : null;
        if (x1 != null && y1 != null && x2 != null && y2 != null) {
          actions.add(ParsedAdbTraceAction(
            actionType: RecordedTraceActionType.swipe,
            x: x1,
            y: y1,
            x2: x2,
            y2: y2,
            durationMs: (dur ?? 360).clamp(120, 4000),
          ));
        }
      } else if (op == 'text' && idx + 1 < tokens.length) {
        final rawText = tokens.sublist(idx + 1).join(' ');
        final unescaped = rawText.replaceAll('%s', ' ').replaceAll("\\'", "'");
        if (unescaped.isNotEmpty) {
          actions.add(ParsedAdbTraceAction(
            actionType: RecordedTraceActionType.text,
            textValue: unescaped,
          ));
        }
      } else if (op == 'keyevent' && idx + 1 < tokens.length) {
        final key = tokens[idx + 1].toUpperCase();
        if (key == '4' || key == 'KEYCODE_BACK') {
          actions.add(const ParsedAdbTraceAction(actionType: RecordedTraceActionType.systemBack));
        } else if (key == '3' || key == 'KEYCODE_HOME') {
          actions.add(const ParsedAdbTraceAction(actionType: RecordedTraceActionType.systemHome));
        } else if (key == '187' || key == 'KEYCODE_APP_SWITCH') {
          actions.add(const ParsedAdbTraceAction(actionType: RecordedTraceActionType.systemRecent));
        } else if (key == '66' || key == 'KEYCODE_ENTER') {
          if (actions.isNotEmpty && actions.last.actionType == RecordedTraceActionType.text) {
            actions[actions.length - 1] = actions.last.copyWith(validateInput: true);
          } else {
            trailingEnterKey = true;
          }
        }
      }
    }

    return ParsedAdbCommandTrace(
      actions: actions,
      launchedPackage: launchedPkg,
      trailingEnterKey: trailingEnterKey,
    );
  }

  static List<String> _splitShellSegments(String input) {
    final result = <String>[];
    final buf = StringBuffer();
    bool inSingle = false;
    bool inDouble = false;

    for (int i = 0; i < input.length; i++) {
      final ch = input[i];
      if (ch == "'" && !inDouble) {
        inSingle = !inSingle;
        buf.write(ch);
        continue;
      }
      if (ch == '"' && !inSingle) {
        inDouble = !inDouble;
        buf.write(ch);
        continue;
      }
      if (!inSingle && !inDouble) {
        if (ch == ';') {
          final seg = buf.toString().trim();
          if (seg.isNotEmpty) result.add(seg);
          buf.clear();
          continue;
        }
        if (ch == '&' && i + 1 < input.length && input[i + 1] == '&') {
          final seg = buf.toString().trim();
          if (seg.isNotEmpty) result.add(seg);
          buf.clear();
          i++;
          continue;
        }
      }
      buf.write(ch);
    }
    final last = buf.toString().trim();
    if (last.isNotEmpty) result.add(last);
    return result;
  }

  static List<String> _tokenizeShellSegment(String segment) {
    final tokens = <String>[];
    final buf = StringBuffer();
    bool inSingle = false;
    bool inDouble = false;

    for (int i = 0; i < segment.length; i++) {
      final ch = segment[i];
      if (ch == "'" && !inDouble) {
        inSingle = !inSingle;
        continue;
      }
      if (ch == '"' && !inSingle) {
        inDouble = !inDouble;
        continue;
      }
      if (!inSingle && !inDouble && ch.trim().isEmpty) {
        if (buf.isNotEmpty) {
          tokens.add(buf.toString());
          buf.clear();
        }
        continue;
      }
      buf.write(ch);
    }
    if (buf.isNotEmpty) tokens.add(buf.toString());
    return tokens;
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

  /// Tìm node UI XML khít nhất chứa tọa độ chạm `(x, y)` để lấy khung nút chuẩn và nhãn mô tả.
  static ({int left, int top, int right, int bottom, String label})? findMatchingXmlNodeAtPoint({
    required String xmlContent,
    required int x,
    required int y,
    required int screenWidth,
    required int screenHeight,
  }) {
    if (xmlContent.trim().isEmpty) return null;
    XmlDocument doc;
    try {
      doc = XmlDocument.parse(xmlContent);
    } catch (_) {
      return null;
    }

    ({int left, int top, int right, int bottom, String label, int score, int area})? best;

    for (final node in doc.findAllElements('node')) {
      final boundsStr = node.getAttribute('bounds') ?? '';
      final m = _boundsRegex.firstMatch(boundsStr);
      if (m == null) continue;
      final left = int.parse(m.group(1)!);
      final top = int.parse(m.group(2)!);
      final right = int.parse(m.group(3)!);
      final bottom = int.parse(m.group(4)!);
      final w = right - left;
      final h = bottom - top;

      if (x < left || x > right || y < top || y > bottom) continue;
      if (w < 18 || h < 18) continue;
      if (w > (screenWidth * 0.78) || h > (screenHeight * 0.35)) continue;

      final text = (node.getAttribute('text') ?? '').trim();
      final desc = (node.getAttribute('content-desc') ?? '').trim();
      final resRaw = (node.getAttribute('resource-id') ?? '').trim();
      final resShort = resRaw.contains('/') ? resRaw.split('/').last : resRaw;
      final clickable = (node.getAttribute('clickable') ?? '').toLowerCase() == 'true';

      final label = text.isNotEmpty
          ? text
          : (desc.isNotEmpty ? desc : (resShort.isNotEmpty ? resShort : ''));

      int score = 0;
      if (clickable) score += 20;
      if (text.isNotEmpty || desc.isNotEmpty) score += 25;
      if (resShort.isNotEmpty) score += 10;

      final area = w * h;
      if (best == null ||
          area < best.area ||
          (area == best.area && score > best.score)) {
        best = (
          left: left,
          top: top,
          right: right,
          bottom: bottom,
          label: label,
          score: score,
          area: area,
        );
      }
    }

    if (best == null) return null;
    return (
      left: best.left,
      top: best.top,
      right: best.right,
      bottom: best.bottom,
      label: best.label,
    );
  }

  /// Cắt mẫu ảnh quanh điểm AI vừa bấm:
  /// - Nếu có khung node XML (`preferredBounds`): cắt sát biểu tượng/chữ của đúng nút đó.
  /// - Nếu là app Canvas/OpenGL/Game không lộ XML: tự cắt vùng ảnh trực quan quanh `(x, y)` và kiểm tra độ tương phản
  ///   để chắc chắn không lấy nhầm mảng màu đơn sắc vô nghĩa.
  static ({Uint8List pngBytes, int left, int top, int right, int bottom})? cropVisualPatchAroundPoint({
    required Uint8List fullScreenshotPng,
    required int x,
    required int y,
    ({int left, int top, int right, int bottom})? preferredBounds,
    int fallbackHalfW = 64,
    int fallbackHalfH = 48,
  }) {
    final decoded = img.decodePng(fullScreenshotPng);
    if (decoded == null || decoded.width < 32 || decoded.height < 32) return null;

    int targetLeft;
    int targetTop;
    int targetRight;
    int targetBottom;

    if (preferredBounds != null &&
        (preferredBounds.right - preferredBounds.left) >= 24 &&
        (preferredBounds.bottom - preferredBounds.top) >= 24) {
      targetLeft = preferredBounds.left.clamp(0, decoded.width - 1);
      targetTop = preferredBounds.top.clamp(0, decoded.height - 1);
      targetRight = preferredBounds.right.clamp(targetLeft + 1, decoded.width);
      targetBottom = preferredBounds.bottom.clamp(targetTop + 1, decoded.height);
    } else {
      targetLeft = (x - fallbackHalfW).clamp(0, decoded.width - 24);
      targetTop = (y - fallbackHalfH).clamp(0, decoded.height - 24);
      targetRight = (x + fallbackHalfW).clamp(targetLeft + 24, decoded.width);
      targetBottom = (y + fallbackHalfH).clamp(targetTop + 24, decoded.height);
    }

    final cropped = SmartScenarioBuilderService.tightCropButtonTemplate(
      fullScreenshotPng: fullScreenshotPng,
      left: targetLeft,
      top: targetTop,
      right: targetRight,
      bottom: targetBottom,
      padding: 10,
    );
    if (cropped == null) return null;

    // Kiểm tra xem vùng cắt có đủ chi tiết/độ tương phản không (tránh ảnh nền đơn sắc khớp sai toàn màn hình)
    final patchImg = img.decodePng(cropped.pngBytes);
    if (patchImg == null || patchImg.width < 20 || patchImg.height < 20) return null;

    final stepX = math.max(1, patchImg.width ~/ 12);
    final stepY = math.max(1, patchImg.height ~/ 12);
    int sampleCount = 0;
    int sumR = 0, sumG = 0, sumB = 0;
    final samples = <(int, int, int)>[];
    for (int py = 0; py < patchImg.height; py += stepY) {
      for (int px = 0; px < patchImg.width; px += stepX) {
        final pxl = patchImg.getPixel(px, py);
        final r = pxl.r.toInt();
        final g = pxl.g.toInt();
        final b = pxl.b.toInt();
        sumR += r;
        sumG += g;
        sumB += b;
        samples.add((r, g, b));
        sampleCount++;
      }
    }
    if (sampleCount == 0) return null;
    final meanR = sumR / sampleCount;
    final meanG = sumG / sampleCount;
    final meanB = sumB / sampleCount;

    int distinctPixels = 0;
    for (final (r, g, b) in samples) {
      final delta = (r - meanR).abs() + (g - meanG).abs() + (b - meanB).abs();
      if (delta >= 28) distinctPixels++;
    }
    // Cần tối thiểu 4% điểm lấy mẫu khác biệt so với màu trung bình (chứng tỏ có icon/chữ/viền nút)
    if (distinctPixels < math.max(2, (sampleCount * 0.04).ceil())) {
      return null;
    }

    return cropped;
  }

  /// Chụp nhanh trạng thái màn hình & ứng dụng tiền cảnh NGAY TRƯỚC khi AI thực thi lệnh tap/swipe.
  Future<PreActionSnapshot> capturePreActionSnapshot({
    required String adbExe,
    required String serial,
    required AiActionTraceSession session,
    required bool needsScreenshot,
  }) async {
    int width = 1080;
    int height = 1920;
    final cachedSize = session.getCachedScreenSize(serial);
    if (cachedSize != null) {
      width = cachedSize.width;
      height = cachedSize.height;
    } else {
      try {
        final szRes = await _runRawAdb(adbExe, ['-s', serial, 'shell', 'wm', 'size'])
            .timeout(const Duration(seconds: 2));
        final matches = RegExp(r'(\d+)x(\d+)').allMatches(szRes.stdout.toString()).toList();
        if (matches.isNotEmpty) {
          width = int.parse(matches.last.group(1)!);
          height = int.parse(matches.last.group(2)!);
          session.cacheScreenSize(serial, width, height);
        }
      } catch (_) {}
    }

    String? fgPkg = session.getLastPackage(serial);
    try {
      final winRes = await _runRawAdb(adbExe, ['-s', serial, 'shell', 'dumpsys', 'window'])
          .timeout(const Duration(seconds: 2));
      final regex = RegExp(r'(?:mCurrentFocus|mFocusedApp)=[^\n]*?([a-zA-Z0-9_]+(?:\.[a-zA-Z0-9_]+)+)/');
      for (final m in regex.allMatches(winRes.stdout.toString())) {
        final pkg = m.group(1)?.trim() ?? '';
        if (pkg.isNotEmpty && !_isSystemOrIgnoredPackage(pkg)) {
          fgPkg = pkg;
          session.updatePackage(serial, pkg);
          break;
        }
      }
    } catch (_) {}

    Uint8List? pngBytes;
    if (needsScreenshot) {
      try {
        final capRes = await _runRawAdb(
          adbExe,
          ['-s', serial, 'exec-out', 'screencap', '-p'],
          binaryStdout: true,
        ).timeout(const Duration(milliseconds: 2500));
        if (capRes.exitCode == 0 && capRes.stdout is List<int>) {
          final bytes = Uint8List.fromList(capRes.stdout as List<int>);
          if (bytes.length > 100) {
            pngBytes = bytes;
          }
        }
      } catch (_) {}
    }

    return PreActionSnapshot(
      screenshotPng: pngBytes,
      foregroundPackage: fgPkg,
      screenWidth: width,
      screenHeight: height,
      cachedUiXml: session.getFreshUiXml(serial),
    );
  }

  /// Đẩy các hành động đã phân tích (sau khi lệnh ADB chạy thành công) vào phiên ghi vệt.
  void commitParsedActionsToSession({
    required AiActionTraceSession session,
    required String serial,
    required ParsedAdbCommandTrace parsed,
    required PreActionSnapshot snapshot,
  }) {
    if (parsed.launchedPackage != null && parsed.launchedPackage!.isNotEmpty) {
      session.updatePackage(serial, parsed.launchedPackage);
    }
    if (parsed.trailingEnterKey) {
      session.markLastTextValidated(serial);
    }
    if (!parsed.hasInteractiveActions) return;

    final pkg = snapshot.foregroundPackage ?? session.getLastPackage(serial) ?? '';
    final now = DateTime.now();

    for (int i = 0; i < parsed.actions.length; i++) {
      final act = parsed.actions[i];
      ({int left, int top, int right, int bottom})? nodeBounds;
      String? nodeLabel;

      // Chỉ gắn beforeScreenshot cho bước tap đầu tiên của chuỗi lệnh ghép (vì sau bước 1 màn hình đã thay đổi)
      final canAttachBeforeVisual = i == 0 && act.actionType == RecordedTraceActionType.tap;
      if (canAttachBeforeVisual &&
          act.x != null &&
          act.y != null &&
          snapshot.cachedUiXml != null) {
        final matched = findMatchingXmlNodeAtPoint(
          xmlContent: snapshot.cachedUiXml!,
          x: act.x!,
          y: act.y!,
          screenWidth: snapshot.screenWidth,
          screenHeight: snapshot.screenHeight,
        );
        if (matched != null) {
          nodeBounds = (
            left: matched.left,
            top: matched.top,
            right: matched.right,
            bottom: matched.bottom,
          );
          if (matched.label.isNotEmpty) {
            nodeLabel = matched.label;
          }
        }
      }

      session.addStep(RecordedTraceStep(
        serial: serial,
        packageName: pkg,
        actionType: act.actionType,
        timestamp: now.add(Duration(milliseconds: i * 10)),
        x: act.x,
        y: act.y,
        x2: act.x2,
        y2: act.y2,
        durationMs: act.durationMs,
        textValue: act.textValue,
        validateInput: act.validateInput,
        label: nodeLabel,
        beforeScreenshotPng: canAttachBeforeVisual ? snapshot.screenshotPng : null,
        nodeBounds: nodeBounds,
        screenWidth: snapshot.screenWidth,
        screenHeight: snapshot.screenHeight,
      ));
    }
  }

  /// Làm sạch chuỗi bước ghi nhận: gộp các bước nghỉ liên tiếp và loại bỏ các cú chạm lặp lỗi sát nhau.
  static List<RecordedTraceStep> normalizeRecordedSteps(List<RecordedTraceStep> rawSteps) {
    final cleaned = <RecordedTraceStep>[];
    for (final step in rawSteps) {
      if (cleaned.isNotEmpty) {
        final prev = cleaned.last;
        // Gộp pause liền kề
        if (prev.actionType == RecordedTraceActionType.pause &&
            step.actionType == RecordedTraceActionType.pause) {
          final mergedMs = ((prev.durationMs ?? 500) + (step.durationMs ?? 500)).clamp(300, 10000);
          cleaned[cleaned.length - 1] = prev.copyWith(durationMs: mergedMs);
          continue;
        }
        // Chống trùng tap thử lại y hệt cùng vị trí trong 1.5s
        if (prev.actionType == RecordedTraceActionType.tap &&
            step.actionType == RecordedTraceActionType.tap &&
            prev.x != null &&
            prev.y != null &&
            step.x != null &&
            step.y != null) {
          final dist = math.sqrt(math.pow(prev.x! - step.x!, 2) + math.pow(prev.y! - step.y!, 2));
          final dtMs = step.timestamp.difference(prev.timestamp).inMilliseconds.abs();
          if (dist <= 20 && dtMs <= 1500 && prev.packageName == step.packageName) {
            if (prev.beforeScreenshotPng == null && step.beforeScreenshotPng != null) {
              cleaned[cleaned.length - 1] = step;
            }
            continue;
          }
        }
      }
      cleaned.add(step);
    }
    return cleaned;
  }

  /// Tạo tên kịch bản ngắn gọn, dễ đọc cho quy trình đa bước vừa học.
  static String deriveWorkflowScenarioName({
    required SocialPlatformSpec spec,
    required int stageCount,
    String? hintText,
    String? customScenarioName,
  }) {
    if (customScenarioName != null && customScenarioName.trim().isNotEmpty) {
      return customScenarioName.trim();
    }
    final appTitle = spec.id == 'custom'
        ? 'App'
        : (SocialPlatformSpec.presets.any((p) => p.id == spec.id)
            ? spec.displayName
            : '${spec.id[0].toUpperCase()}${spec.id.substring(1)}');

    final lowerHint = (hintText ?? '').toLowerCase();
    String? intentTag;
    const intentKeywords = <String, String>{
      'điểm danh': 'Diem danh',
      'diem danh': 'Diem danh',
      'nhận xu': 'Nhan xu',
      'nhan xu': 'Nhan xu',
      'nhận thưởng': 'Nhan thuong',
      'nhiệm vụ': 'Nhiem vu',
      'thả tim': 'Tha tim',
      'like': 'Smart Like',
      'lướt': 'Luot feed',
      'bình luận': 'Binh luan',
      'comment': 'Binh luan',
      'nhắn tin': 'Nhan tin',
      'đăng bài': 'Dang bai',
      'đọc báo': 'Doc bao',
    };
    for (final entry in intentKeywords.entries) {
      if (lowerHint.contains(entry.key)) {
        intentTag = entry.value;
        break;
      }
    }

    final base = intentTag != null
        ? '$appTitle - $intentTag ($stageCount buoc)'
        : '$appTitle Workflow ($stageCount buoc)';
    return base.length > 56 ? base.substring(0, 56).trim() : base;
  }

  /// Biên dịch chuỗi thao tác đa bước (`RecordedTraceStep`) thành tệp backup `.zip` chuẩn Smart-AutoClicker v25
  /// sử dụng cơ chế chuyển tầng `TOGGLE_EVENT` (`eventsToggle`) giúp chạy chính xác các quy trình nhiều màn hình.
  static ({
    Uint8List zipBytes,
    List<LearnedUiElement> elements,
    Map<String, Uint8List> templatesByFileName,
    int stageCount,
    List<String> stepSummaries,
  }) compileTraceToSmartScenarioZip({
    required String scenarioName,
    required List<RecordedTraceStep> rawSteps,
    required int screenWidth,
    required int screenHeight,
    int maxStages = 20,
  }) {
    final steps = normalizeRecordedSteps(rawSteps);
    final stages = <_StageDraft>[];
    final learnedElements = <LearnedUiElement>[];
    final templatesByFileName = <String, Uint8List>{};
    final stepSummaries = <String>[];
    int condFileSeq = 101;

    _StageDraft ensureActiveStage() {
      if (stages.isEmpty) {
        final leading = _StageDraft(
          index: 0,
          label: 'Buoc khoi dau (tu dong)',
          triggerTimerMs: 1200,
        );
        stages.add(leading);
      }
      return stages.last;
    }

    for (int i = 0; i < steps.length; i++) {
      final step = steps[i];

      // Tính khoảng nghỉ tự nhiên giữa 2 bước liên tiếp (nếu bước trước không phải pause)
      if (i > 0 &&
          stages.isNotEmpty &&
          step.actionType != RecordedTraceActionType.pause &&
          steps[i - 1].actionType != RecordedTraceActionType.pause) {
        final rawDelta = step.timestamp.difference(steps[i - 1].timestamp).inMilliseconds;
        final clampedDelay = rawDelta > 150 ? rawDelta.clamp(450, 3000) : 700;
        // Chỉ thêm pause vào cuối stage hiện tại nếu bước mới KHÔNG mở stage visual mới
        // (nếu mở stage visual mới, chính stage trước đã kết thúc bằng pause trước TOGGLE_EVENT)
        if (step.actionType != RecordedTraceActionType.tap || step.beforeScreenshotPng == null) {
          stages.last.actions.add(_CompiledStageAction(
            kind: 'pause',
            name: 'Nghi tu nhien',
            durationMs: clampedDelay,
          ));
        }
      }

      switch (step.actionType) {
        case RecordedTraceActionType.tap:
          final tx = (step.x ?? (screenWidth ~/ 2)).clamp(0, screenWidth - 1);
          final ty = (step.y ?? (screenHeight ~/ 2)).clamp(0, screenHeight - 1);

          ({Uint8List pngBytes, int left, int top, int right, int bottom})? visualPatch;
          if (step.beforeScreenshotPng != null && stages.length < maxStages) {
            visualPatch = cropVisualPatchAroundPoint(
              fullScreenshotPng: step.beforeScreenshotPng!,
              x: tx,
              y: ty,
              preferredBounds: step.nodeBounds,
            );
          }

          if (visualPatch != null) {
            final stageIdx = stages.length;
            final fileName = 'Condition_${condFileSeq++}.png';
            final role = 'step_${stageIdx + 1}';
            final cleanLabel = (step.label != null && step.label!.trim().isNotEmpty)
                ? step.label!.trim()
                : 'Diem cham (${tx}x$ty)';

            final detLeft = (visualPatch.left - 140).clamp(0, screenWidth - 1);
            final detTop = (visualPatch.top - 180).clamp(0, screenHeight - 1);
            final detRight = (visualPatch.right + 140).clamp(detLeft + 1, screenWidth);
            final detBottom = (visualPatch.bottom + 180).clamp(detTop + 1, screenHeight);

            final element = LearnedUiElement(
              role: role,
              label: 'Buoc ${stageIdx + 1}: $cleanLabel',
              left: visualPatch.left,
              top: visualPatch.top,
              right: visualPatch.right,
              bottom: visualPatch.bottom,
              detectionAreaLeft: detLeft,
              detectionAreaTop: detTop,
              detectionAreaRight: detRight,
              detectionAreaBottom: detBottom,
              threshold: 14,
              templateFileName: fileName,
              sampleText: cleanLabel,
            );
            learnedElements.add(element);
            templatesByFileName[fileName] = visualPatch.pngBytes;

            final draft = _StageDraft(
              index: stageIdx,
              label: 'Buoc ${stageIdx + 1}: $cleanLabel',
              triggerElement: element,
              templatePng: visualPatch.pngBytes,
            );
            draft.actions.add(_CompiledStageAction(
              kind: 'click_cond',
              name: 'Bam $cleanLabel',
            ));
            stages.add(draft);
            stepSummaries.add('B${stageIdx + 1}: Tap "$cleanLabel" (nhan dien anh ${visualPatch.right - visualPatch.left}x${visualPatch.bottom - visualPatch.top})');
          } else {
            final cur = ensureActiveStage();
            if (cur.actions.isNotEmpty && cur.actions.last.kind != 'pause') {
              cur.actions.add(const _CompiledStageAction(
                kind: 'pause',
                name: 'Nghi tu nhien',
                durationMs: 650,
              ));
            }
            final cleanLabel = (step.label != null && step.label!.trim().isNotEmpty)
                ? step.label!.trim()
                : 'Toa do ($tx,$ty)';
            cur.actions.add(_CompiledStageAction(
              kind: 'click_lit',
              name: 'Bam $cleanLabel',
              x: tx,
              y: ty,
            ));
            stepSummaries.add('Tap toa do ($tx,$ty)');
          }
          break;

        case RecordedTraceActionType.swipe:
          final cur = ensureActiveStage();
          final sx1 = (step.x ?? (screenWidth ~/ 2)).clamp(0, screenWidth - 1);
          final sy1 = (step.y ?? (screenHeight * 0.75).round()).clamp(0, screenHeight - 1);
          final sx2 = (step.x2 ?? sx1).clamp(0, screenWidth - 1);
          final sy2 = (step.y2 ?? (screenHeight * 0.25).round()).clamp(0, screenHeight - 1);
          final dur = (step.durationMs ?? 360).clamp(150, 3500);
          cur.actions.add(_CompiledStageAction(
            kind: 'swipe',
            name: 'Vuot ($sx1,$sy1 -> $sx2,$sy2)',
            x: sx1,
            y: sy1,
            x2: sx2,
            y2: sy2,
            durationMs: dur,
          ));
          stepSummaries.add('Vuot ($sx1,$sy1)->($sx2,$sy2)');
          break;

        case RecordedTraceActionType.text:
          final txt = step.textValue ?? '';
          if (txt.isNotEmpty) {
            final cur = ensureActiveStage();
            cur.actions.add(_CompiledStageAction(
              kind: 'text',
              name: 'Nhap noi dung',
              textValue: txt,
              validateInput: step.validateInput,
            ));
            stepSummaries.add('Nhap text (${txt.length} ky tu${step.validateInput ? " + Enter" : ""})');
          }
          break;

        case RecordedTraceActionType.systemBack:
          final cur = ensureActiveStage();
          cur.actions.add(const _CompiledStageAction(
            kind: 'system',
            name: 'Quay lai (Back)',
            systemActionType: 'BACK',
          ));
          stepSummaries.add('System BACK');
          break;

        case RecordedTraceActionType.systemHome:
          final cur = ensureActiveStage();
          cur.actions.add(const _CompiledStageAction(
            kind: 'system',
            name: 'Ve man hinh chinh (Home)',
            systemActionType: 'HOME',
          ));
          stepSummaries.add('System HOME');
          break;

        case RecordedTraceActionType.systemRecent:
          final cur = ensureActiveStage();
          cur.actions.add(const _CompiledStageAction(
            kind: 'system',
            name: 'Ung dung gan day',
            systemActionType: 'RECENT_APPS',
          ));
          stepSummaries.add('System RECENT_APPS');
          break;

        case RecordedTraceActionType.pause:
          final cur = ensureActiveStage();
          final dur = (step.durationMs ?? 1000).clamp(300, 10000);
          cur.actions.add(_CompiledStageAction(
            kind: 'pause',
            name: 'Cho ${(dur / 1000).toStringAsFixed(1)}s',
            durationMs: dur,
          ));
          stepSummaries.add('Cho ${dur}ms');
          break;
      }
    }

    if (stages.isEmpty) {
      throw StateError('Không có hành động tương tác nào để biên dịch thành kịch bản Smart-AutoClicker.');
    }

    // Cấp phát trước toàn bộ eventId để TOGGLE_EVENT tham chiếu chính xác sang tầng kế tiếp
    final eventIds = List<int>.generate(stages.length, (idx) => 10 + idx);
    final events = <Map<String, dynamic>>[];

    int nextConditionId = 101;
    int nextActionId = 1001;
    int nextFingerId = 2001;
    int nextMotionId = 3001;
    int nextToggleId = 4001;

    Map<String, dynamic> buildClickConditionAction({
      required int eventId,
      required int priority,
      required String name,
      required int conditionId,
    }) {
      final aId = nextActionId++;
      final fId = nextFingerId++;
      return {
        'action': {
          'id': aId,
          'eventId': eventId,
          'priority': priority,
          'name': name,
          'type': 'CLICK',
        },
        'gestureFingers': [
          {
            'finger': {'id': fId, 'actionId': aId, 'index': 0, 'startTimeMs': 0},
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
      required int priority,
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
          'priority': priority,
          'name': name,
          'type': 'CLICK',
        },
        'gestureFingers': [
          {
            'finger': {'id': fId, 'actionId': aId, 'index': 0, 'startTimeMs': 0},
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

    Map<String, dynamic> buildSwipeAction({
      required int eventId,
      required int priority,
      required String name,
      required int x1,
      required int y1,
      required int x2,
      required int y2,
      required int durationMs,
    }) {
      final aId = nextActionId++;
      final fId = nextFingerId++;
      return {
        'action': {
          'id': aId,
          'eventId': eventId,
          'priority': priority,
          'name': name,
          'type': 'GESTURE',
        },
        'gestureFingers': [
          {
            'finger': {'id': fId, 'actionId': aId, 'index': 0, 'startTimeMs': 0},
            'motions': [
              {
                'id': nextMotionId++,
                'fingerId': fId,
                'index': 0,
                'motionType': 'PRESS',
                'xCoordinateType': 'LITERAL',
                'yCoordinateType': 'LITERAL',
                'xLiteral': x1,
                'yLiteral': y1,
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
                'xLiteral': x2,
                'yLiteral': y2,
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

    Map<String, dynamic> buildPauseAction({
      required int eventId,
      required int priority,
      required String name,
      required int durationMs,
    }) {
      return {
        'action': {
          'id': nextActionId++,
          'eventId': eventId,
          'priority': priority,
          'name': name,
          'type': 'PAUSE',
          'pauseDuration': durationMs,
        },
        'gestureFingers': [],
        'intentExtras': [],
        'eventsToggle': [],
      };
    }

    for (int sIdx = 0; sIdx < stages.length; sIdx++) {
      final stage = stages[sIdx];
      final evId = eventIds[sIdx];
      final condId = nextConditionId++;
      final isMultiStage = stages.length > 1;
      final isLastStage = sIdx == stages.length - 1;

      final conditions = <Map<String, dynamic>>[];
      if (stage.isVisualTrigger) {
        final el = stage.triggerElement!;
        conditions.add({
          'id': condId,
          'eventId': evId,
          'name': el.label,
          'type': 'ON_IMAGE_DETECTED',
          'priority': 0,
          'shouldBeDetected': true,
          'path': el.templateFileName,
          'areaLeft': el.left,
          'areaTop': el.top,
          'areaRight': el.right,
          'areaBottom': el.bottom,
          'threshold': el.threshold,
          'detectionType': 3, // IN_AREA
          'detectionAreaLeft': el.detectionAreaLeft,
          'detectionAreaTop': el.detectionAreaTop,
          'detectionAreaRight': el.detectionAreaRight,
          'detectionAreaBottom': el.detectionAreaBottom,
        });
      } else {
        conditions.add({
          'id': condId,
          'eventId': evId,
          'name': 'Kich hoat sau ${(stage.triggerTimerMs / 1000).toStringAsFixed(1)}s',
          'type': 'ON_TIMER_REACHED',
          'priority': 0,
          'timerValueMs': stage.triggerTimerMs,
          'restartWhenReached': !isMultiStage,
        });
      }

      final compiledActions = <Map<String, dynamic>>[];
      int actPriority = 0;

      for (final act in stage.actions) {
        switch (act.kind) {
          case 'click_cond':
            compiledActions.add(buildClickConditionAction(
              eventId: evId,
              priority: actPriority++,
              name: act.name,
              conditionId: condId,
            ));
            break;
          case 'click_lit':
            compiledActions.add(buildClickLiteralAction(
              eventId: evId,
              priority: actPriority++,
              name: act.name,
              x: act.x ?? (screenWidth ~/ 2),
              y: act.y ?? (screenHeight ~/ 2),
            ));
            break;
          case 'swipe':
            compiledActions.add(buildSwipeAction(
              eventId: evId,
              priority: actPriority++,
              name: act.name,
              x1: act.x ?? (screenWidth ~/ 2),
              y1: act.y ?? (screenHeight * 0.75).round(),
              x2: act.x2 ?? (screenWidth ~/ 2),
              y2: act.y2 ?? (screenHeight * 0.25).round(),
              durationMs: act.durationMs ?? 360,
            ));
            break;
          case 'text':
            compiledActions.add({
              'action': {
                'id': nextActionId++,
                'eventId': evId,
                'priority': actPriority++,
                'name': act.name,
                'type': 'TEXT',
                'textValue': act.textValue ?? '',
                'textValidateInput': act.validateInput,
              },
              'gestureFingers': [],
              'intentExtras': [],
              'eventsToggle': [],
            });
            break;
          case 'system':
            compiledActions.add({
              'action': {
                'id': nextActionId++,
                'eventId': evId,
                'priority': actPriority++,
                'name': act.name,
                'type': 'SYSTEM',
                'systemActionType': act.systemActionType ?? 'BACK',
              },
              'gestureFingers': [],
              'intentExtras': [],
              'eventsToggle': [],
            });
            break;
          case 'pause':
            compiledActions.add(buildPauseAction(
              eventId: evId,
              priority: actPriority++,
              name: act.name,
              durationMs: act.durationMs ?? 800,
            ));
            break;
        }
      }

      // Luôn có độ trễ nhỏ cuối tầng để màn hình chuyển cảnh ổn định trước khi bật tầng kế tiếp
      if (stage.actions.isEmpty || stage.actions.last.kind != 'pause') {
        compiledActions.add(buildPauseAction(
          eventId: evId,
          priority: actPriority++,
          name: 'Cho chuyen man hinh',
          durationMs: isLastStage ? 1400 : 900,
        ));
      }

      // Cộng bộ đếm hoàn thành chu trình ở bước cuối
      if (isLastStage) {
        compiledActions.add({
          'action': {
            'id': nextActionId++,
            'eventId': evId,
            'priority': actPriority++,
            'name': 'Dem so chu trinh hoan thanh',
            'type': 'CHANGE_COUNTER',
            'counterName': 'workflow_cycles',
            'counterOperation': 'ADD',
            'counterOperationValueType': 'NUMBER',
            'counterOperationValue': 1.0,
          },
          'gestureFingers': [],
          'intentExtras': [],
          'eventsToggle': [],
        });
      }

      // Chuyển tầng máy trạng thái hữu hạn (tắt tầng hiện tại, bật tầng kế tiếp theo vòng tròn)
      if (isMultiStage) {
        final nextEvId = eventIds[(sIdx + 1) % stages.length];
        final toggleActionId = nextActionId++;
        compiledActions.add({
          'action': {
            'id': toggleActionId,
            'eventId': evId,
            'priority': actPriority++,
            'name': isLastStage
                ? 'Quay lai Buoc 1'
                : 'Chuyen sang Buoc ${sIdx + 2}',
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
              'toggleEventId': nextEvId,
            },
          ],
        });
      }

      events.add({
        'event': {
          'id': evId,
          'scenarioId': 1,
          'name': stage.label,
          'conditionOperator': 1,
          'priority': sIdx,
          'enabledOnStart': sIdx == 0,
          'type': stage.isVisualTrigger ? 'IMAGE_EVENT' : 'TRIGGER_EVENT',
          if (stage.isVisualTrigger) 'keepDetecting': false,
          if (stage.isVisualTrigger) 'detectionCooldownMs': 1200,
        },
        'conditions': conditions,
        'actions': compiledActions,
      });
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
            'name': 'workflow_cycles',
            'scenarioId': 1,
            'startingValue': 0.0,
          },
        ],
      },
    };

    final archive = Archive();
    final jsonBytes = utf8.encode(const JsonEncoder.withIndent('  ').convert(backupPayload));
    archive.addFile(ArchiveFile('1/1.json', jsonBytes.length, jsonBytes));
    templatesByFileName.forEach((fileName, pngBytes) {
      archive.addFile(ArchiveFile('1/$fileName', pngBytes.length, pngBytes));
    });

    final zipped = ZipEncoder().encode(archive);
    return (
      zipBytes: Uint8List.fromList(zipped),
      elements: learnedElements,
      templatesByFileName: templatesByFileName,
      stageCount: stages.length,
      stepSummaries: stepSummaries,
    );
  }

  /// Hoàn tất phiên ghi vệt cho một thiết bị: biên dịch chuỗi hành động AI vừa làm thành kịch bản `.zip` v25,
  /// lưu kho tri thức + nhật ký SQLite và tự nạp lên Smart-AutoClicker trên thiết bị.
  Future<TraceCompileResult?> finalizeAndLearnFromTrace({
    required AiActionTraceSession session,
    required String serial,
    String? adbExeOverride,
    String? hintUrlOrText,
    String? customScenarioName,
    String? personaKey,
    String? personaName,
    bool autoImportToDevice = true,
  }) async {
    final steps = session.takeStepsFor(serial);
    final interactiveSteps = steps.where((s) => s.actionType != RecordedTraceActionType.pause).toList();
    if (interactiveSteps.isEmpty) return null;

    final adbExe = (adbExeOverride != null && adbExeOverride.trim().isNotEmpty)
        ? adbExeOverride.trim()
        : await _adbManager.resolveAdbPath();

    // Xác định ứng dụng chính mà chuỗi thao tác nhắm tới (ưu tiên package xuất hiện nhiều nhất)
    final pkgCounts = <String, int>{};
    for (final s in interactiveSteps) {
      final pName = s.packageName.trim();
      if (pName.isNotEmpty && !_isSystemOrIgnoredPackage(pName)) {
        pkgCounts[pName] = (pkgCounts[pName] ?? 0) + 1;
      }
    }
    String targetPkg = session.getLastPackage(serial) ?? '';
    if (pkgCounts.isNotEmpty) {
      final sortedPkgs = pkgCounts.entries.toList()..sort((a, b) => b.value.compareTo(a.value));
      targetPkg = sortedPkgs.first.key;
    }

    final screenWidth = interactiveSteps.first.screenWidth;
    final screenHeight = interactiveSteps.first.screenHeight;
    final resolution = '${screenWidth}x$screenHeight';

    final spec = SocialPlatformSpec.resolve(
      platformOrHint: hintUrlOrText,
      packageName: targetPkg,
    );

    try {
      // Biên dịch lần sơ bộ để lấy số tầng chính xác cho tên kịch bản nếu cần
      final provisionalName = deriveWorkflowScenarioName(
        spec: spec,
        stageCount: interactiveSteps.length,
        hintText: hintUrlOrText,
        customScenarioName: customScenarioName,
      );

      final firstPass = compileTraceToSmartScenarioZip(
        scenarioName: provisionalName,
        rawSteps: steps,
        screenWidth: screenWidth,
        screenHeight: screenHeight,
      );

      final finalScenarioName = deriveWorkflowScenarioName(
        spec: spec,
        stageCount: firstPass.stageCount,
        hintText: hintUrlOrText,
        customScenarioName: customScenarioName,
      );

      final compiled = finalScenarioName == provisionalName
          ? firstPass
          : compileTraceToSmartScenarioZip(
              scenarioName: finalScenarioName,
              rawSteps: steps,
              screenWidth: screenWidth,
              screenHeight: screenHeight,
            );

      final libDir = _resolveLibraryDirectory();
      final safeSlug = finalScenarioName
          .toLowerCase()
          .replaceAll(RegExp(r'[^a-z0-9]+'), '_')
          .replaceAll(RegExp(r'^_+|_+$'), '');

      final persistedElements = <LearnedUiElement>[];
      for (final el in compiled.elements) {
        final png = compiled.templatesByFileName[el.templateFileName];
        String? localPath;
        if (png != null) {
          final f = File(p.join(libDir.path, '${safeSlug}_${resolution}_${el.templateFileName}'));
          await f.writeAsBytes(png, flush: true);
          localPath = f.path;
        }
        persistedElements.add(LearnedUiElement(
          role: el.role,
          label: el.label,
          left: el.left,
          top: el.top,
          right: el.right,
          bottom: el.bottom,
          detectionAreaLeft: el.detectionAreaLeft,
          detectionAreaTop: el.detectionAreaTop,
          detectionAreaRight: el.detectionAreaRight,
          detectionAreaBottom: el.detectionAreaBottom,
          threshold: el.threshold,
          templateFileName: el.templateFileName,
          templateLocalPath: localPath,
          sampleText: el.sampleText,
        ));
      }

      final zipFile = File(p.join(libDir.path, '${safeSlug}_$resolution.zip'));
      await zipFile.writeAsBytes(compiled.zipBytes, flush: true);

      final knowledge = ClickerLearnedKnowledge(
        platform: spec.id,
        packageName: targetPkg.isNotEmpty ? targetPkg : (spec.candidatePackages.firstOrNull ?? ''),
        screenResolution: resolution,
        uiLanguage: 'auto',
        scenarioName: finalScenarioName,
        scenarioZipPath: zipFile.path,
        elements: persistedElements,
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
          );
          importedToDevice = impStatus != null && impStatus.ok;
        } catch (_) {}
      }

      final summary =
          'AI đã ghi vệt quy trình ${compiled.stageCount} tầng (${interactiveSteps.length} thao tác) trên '
          '${targetPkg.isNotEmpty ? targetPkg : spec.displayName} ($resolution), biên dịch "$finalScenarioName"'
          '${importedToDevice ? ' và nạp sẵn vào Smart-AutoClicker trên $serial' : ''}.';

      await _dbService.insertClickerActivityLog(ClickerActivityLog(
        personaKey: personaKey,
        personaName: personaName,
        deviceSerial: serial,
        platform: spec.id,
        packageName: targetPkg,
        scenarioName: finalScenarioName,
        actionType: 'ai_trace_learn',
        status: 'success',
        summary: summary,
        metadata: {
          'resolution': resolution,
          'stepCount': interactiveSteps.length,
          'stageCount': compiled.stageCount,
          'visualTemplateCount': persistedElements.length,
          'workflowSteps': compiled.stepSummaries,
          'zipPath': zipFile.path,
          'importedToDevice': importedToDevice,
        },
      ));

      return TraceCompileResult(
        success: true,
        knowledge: persisted,
        importedToDevice: importedToDevice,
        stepCount: interactiveSteps.length,
        stageCount: compiled.stageCount,
        message: summary,
      );
    } catch (e) {
      final errMsg = 'Lỗi biên dịch vệt hành động AI trên $serial: $e';
      await _dbService.insertClickerActivityLog(ClickerActivityLog(
        personaKey: personaKey,
        personaName: personaName,
        deviceSerial: serial,
        platform: spec.id,
        packageName: targetPkg,
        scenarioName: customScenarioName ?? '${spec.displayName} Workflow',
        actionType: 'ai_trace_learn',
        status: 'failed',
        summary: errMsg,
      ));
      return TraceCompileResult(success: false, message: errMsg);
    }
  }
}
