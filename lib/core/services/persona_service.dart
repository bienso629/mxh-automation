import 'dart:convert';
import 'dart:io';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import '../../models/persona_profile_model.dart';
import 'auto_video_upload_service.dart';
import 'database_service.dart';
import 'local_config_service.dart';
import 'storage_service.dart';

class PersonaService {
  static final PersonaService _instance = PersonaService._internal();
  factory PersonaService() => _instance;
  PersonaService._internal();

  final LocalConfigService _configService = LocalConfigService();
  final DatabaseService _dbService = DatabaseService();
  final Map<String, PersonaProfile> _cachedPersonas = {};
  final Set<String> _activeScopeIps = {};
  String? _currentUserKey;
  String _loadedUserKey = '';
  int _userGeneration = 0;
  bool _isLoaded = false;
  Future<Map<String, PersonaProfile>>? _loadingFuture;

  Set<String> get activeScopeIps => Set.unmodifiable(_activeScopeIps);

  String get _effectiveUserKey {
    if (_currentUserKey != null && _currentUserKey!.isNotEmpty) {
      return _currentUserKey!;
    }
    return _dbService.currentUserKey?.trim() ?? '';
  }

  void setActiveScopeIps(Iterable<String> ips) {
    _activeScopeIps.clear();
    _activeScopeIps.addAll(ips);
  }

  void clearActiveScope() {
    _activeScopeIps.clear();
  }

  void switchUser(String? userKey) {
    final normalized = (userKey == null || userKey.trim().isEmpty)
        ? ''
        : (userKey.contains('@') ? StorageService.sanitizeUserKey(userKey) : userKey.trim().toLowerCase());
    if (_currentUserKey != normalized || normalized.isEmpty) {
      _userGeneration++;
      _currentUserKey = normalized;
      _loadedUserKey = '';
      _cachedPersonas.clear();
      _activeScopeIps.clear();
      _isLoaded = false;
      _loadingFuture = null;
    }
  }

  void clearCache() {
    _userGeneration++;
    _loadedUserKey = '';
    _cachedPersonas.clear();
    _activeScopeIps.clear();
    _isLoaded = false;
    _loadingFuture = null;
  }

  List<String> get _candidateStoragePaths {
    final home = Platform.environment['USERPROFILE'] ??
        Platform.environment['HOME'] ??
        Directory.systemTemp.path;
    final primaryDir = p.join(home, '.agent_mxh_auto');
    if (!Directory(primaryDir).existsSync()) {
      try {
        Directory(primaryDir).createSync(recursive: true);
      } catch (_) {}
    }
    final key = _effectiveUserKey;
    if (key.isNotEmpty) {
      // Cô lập tuyệt đối theo từng tài khoản: chỉ đọc/ghi file personas_<userKey>.json của chính tài khoản đó,
      // tuyệt đối không trộn hay xóa nhầm file personas.json dùng chung giữa các tài khoản khác nhau.
      return [p.join(primaryDir, 'personas_$key.json')];
    }
    return [
      p.join(primaryDir, 'personas.json'),
      p.join(home, '.tadu_ai_agent', 'personas.json'),
      p.join(Directory.current.path, 'personas.json'),
    ];
  }

  String get _storageFilePath => _candidateStoragePaths.first;

  /// Nạp danh sách nhân vật từ database local của app (fallback json riêng của user nếu chưa có trong DB)
  Future<Map<String, PersonaProfile>> loadSavedPersonas({bool forceReload = false}) async {
    final activeKey = _effectiveUserKey;
    final keyChanged = activeKey != _loadedUserKey;
    final shouldForce = forceReload || keyChanged;

    if (!shouldForce && _isLoaded) {
      return Map.unmodifiable(_cachedPersonas);
    }
    if (!shouldForce && _loadingFuture != null) {
      return _loadingFuture!;
    }

    final future = _doLoadSavedPersonas(forceReload: shouldForce);
    _loadingFuture = future;
    try {
      return await future;
    } finally {
      if (identical(_loadingFuture, future)) {
        _loadingFuture = null;
      }
    }
  }

  Future<Map<String, PersonaProfile>> _doLoadSavedPersonas({required bool forceReload}) async {
    final startGen = _userGeneration;
    final activeKey = _effectiveUserKey;
    final loaded = <String, PersonaProfile>{};

    if (!forceReload && _loadedUserKey == activeKey) {
      loaded.addAll(_cachedPersonas);
    }

    try {
      // 1. Tải từ database SQLite riêng của tài khoản đang đăng nhập
      final dbPersonas = await _dbService.getPersonaProfiles();
      if (startGen != _userGeneration || activeKey != _effectiveUserKey) {
        return Map.unmodifiable(_cachedPersonas);
      }
      if (dbPersonas.isNotEmpty) {
        loaded.addAll(dbPersonas);
      }
    } catch (_) {}

    // 2. Đồng bộ thêm từ file JSON dự phòng của CHÍNH tài khoản này nếu DB còn thiếu bản ghi/trường mới
    final primaryPath = _storageFilePath;
    for (final path in _candidateStoragePaths) {
      if (startGen != _userGeneration || activeKey != _effectiveUserKey) {
        return Map.unmodifiable(_cachedPersonas);
      }
      try {
        final file = File(path);
        if (await file.exists()) {
          final content = await file.readAsString();
          if (startGen != _userGeneration || activeKey != _effectiveUserKey) {
            return Map.unmodifiable(_cachedPersonas);
          }
          if (content.trim().isNotEmpty) {
            final decoded = jsonDecode(content);
            if (decoded is Map<String, dynamic>) {
              final toInsertToDb = <PersonaProfile>[];
              decoded.forEach((mapKey, val) {
                if (val is Map<String, dynamic>) {
                  final parsed = PersonaProfile.fromJson(val);
                  final hasExplicitEntryKey = val['entry_key'] != null && val['entry_key'].toString().trim().isNotEmpty;
                  final p = hasExplicitEntryKey ? parsed : parsed.copyWith(entryKey: mapKey);
                  final storageKey = p.effectiveEntryKey;

                  if (!loaded.containsKey(storageKey)) {
                    loaded[storageKey] = p;
                    toInsertToDb.add(p);
                  } else if (path == primaryPath) {
                    // Khôi phục browser_profile_id / browser_profile_name từ file JSON chính
                    // cho các bản ghi đã lưu trước khi SQLite bổ sung cột lưu trữ tương ứng
                    final existing = loaded[storageKey]!;
                    final existingBrowserId = existing.browserProfileId?.trim() ?? '';
                    final jsonBrowserId = p.browserProfileId?.trim() ?? '';
                    if (existingBrowserId.isEmpty && jsonBrowserId.isNotEmpty) {
                      final merged = existing.copyWith(
                        browserProfileId: p.browserProfileId,
                        browserProfileName: p.browserProfileName ?? p.browserProfileId,
                      );
                      loaded[storageKey] = merged;
                      toInsertToDb.add(merged);
                    }
                  }
                }
              });
              if (toInsertToDb.isNotEmpty && startGen == _userGeneration && activeKey == _effectiveUserKey) {
                await _dbService.batchUpsertPersonaProfiles(toInsertToDb);
              }
            }
          }
        }
      } catch (_) {}
    }

    if (startGen != _userGeneration || activeKey != _effectiveUserKey) {
      return Map.unmodifiable(_cachedPersonas);
    }

    _cachedPersonas
      ..clear()
      ..addAll(loaded);

    // 3. Nếu DB có profiles mà file JSON chính của tài khoản chưa có thì đồng bộ ngược lại JSON
    if (_cachedPersonas.isNotEmpty) {
      try {
        final mainFile = File(_storageFilePath);
        if (!await mainFile.exists()) {
          final mapToSave = <String, dynamic>{};
          _cachedPersonas.forEach((ip, profile) {
            mapToSave[ip] = profile.toJson();
          });
          await mainFile.writeAsString(const JsonEncoder.withIndent('  ').convert(mapToSave));
        }
      } catch (_) {}
    }

    _isLoaded = true;
    _loadedUserKey = activeKey;
    return Map.unmodifiable(_cachedPersonas);
  }

  /// Lưu hoặc cập nhật một nhân vật đơn lẻ vào cả database local và file cache của đúng tài khoản
  Future<bool> updatePersona(PersonaProfile persona) async {
    final activeKey = _effectiveUserKey;
    if (!_isLoaded || _loadedUserKey != activeKey) {
      await loadSavedPersonas(forceReload: true);
    }
    _cachedPersonas[persona.effectiveEntryKey] = persona;
    bool dbOk = false;
    try {
      dbOk = await _dbService.upsertPersonaProfile(persona);
    } catch (_) {}

    try {
      final file = File(_storageFilePath);
      final mapToSave = <String, dynamic>{};
      _cachedPersonas.forEach((ip, profile) {
        mapToSave[ip] = profile.toJson();
      });
      await file.writeAsString(const JsonEncoder.withIndent('  ').convert(mapToSave));
    } catch (_) {}

    try {
      AutoVideoUploadService.ensureWatchFolderExists(persona);
    } catch (_) {}

    return dbOk;
  }

  /// Lưu danh sách nhân vật vào cả database SQLite local và file JSON của đúng tài khoản
  Future<void> savePersonas(Map<String, PersonaProfile> personas) async {
    final activeKey = _effectiveUserKey;
    if (!_isLoaded || _loadedUserKey != activeKey) {
      await loadSavedPersonas(forceReload: true);
    }
    _cachedPersonas.addAll(personas);
    try {
      await _dbService.batchUpsertPersonaProfiles(personas.values.toList());
    } catch (_) {}

    try {
      final file = File(_storageFilePath);
      final mapToSave = <String, dynamic>{};
      _cachedPersonas.forEach((ip, profile) {
        mapToSave[ip] = profile.toJson();
      });
      await file.writeAsString(const JsonEncoder.withIndent('  ').convert(mapToSave));
    } catch (_) {}
    try {
      AutoVideoUploadService.ensureAllWatchFoldersExist(personas);
    } catch (_) {}
  }

  PersonaProfile? getPersona(String ip) {
    return _cachedPersonas[ip];
  }

  Map<String, PersonaProfile> get allPersonas => Map.unmodifiable(_cachedPersonas);

  /// Xóa một nhân vật theo khóa định danh (entryKey) khỏi cache, DB và file JSON
  /// Don cac entry khoi MOT file JSON du phong theo dieu kien (key hoac ip thuoc blacklist).
  /// Tra ve so entry da bi loai bo khoi file. Neu cleanAllCopies = true se quet HET cac
  /// file candidate (gom file legacy .tadu_ai_agent) - tranh tinh trang "hoi sinh" persona
  /// khi buoc load merge du lieu tu file du phong con sot vao DB.
  Future<int> _removeEntriesFromJsonFiles(
    bool Function(String key, String? ip) shouldRemove, {
    bool cleanAllCopies = false,
  }) async {
    final paths = cleanAllCopies ? _candidateStoragePaths : [_storageFilePath];
    int removedCount = 0;
    for (final path in paths) {
      try {
        final file = File(path);
        if (!await file.exists()) continue;
        final content = await file.readAsString();
        if (content.trim().isEmpty) continue;
        final decoded = jsonDecode(content);
        if (decoded is! Map<String, dynamic>) continue;
        final before = decoded.length;
        decoded.removeWhere((key, val) {
          String? pIp;
          if (val is Map<String, dynamic>) {
            pIp = val['ip']?.toString();
          }
          final hit = shouldRemove(key, pIp);
          if (hit) removedCount++;
          return hit;
        });
        if (decoded.length != before) {
          await file.writeAsString(const JsonEncoder.withIndent('  ').convert(decoded));
        }
      } catch (_) {}
    }
    return removedCount;
  }

  Future<bool> deletePersona(String entryKey) async {
    _cachedPersonas.remove(entryKey);
    bool dbOk = false;
    try {
      dbOk = await _dbService.deletePersonaProfile(entryKey);
    } catch (_) {}

    // Quet SACH moi file JSON du phong (gom legacy .tadu_ai_agent) - neu chi don file
    // chinh thi buoc load sau se merge entry tu file legacy roi hoi sinh persona.
    // Dieu kien: dung key, hoac persona nao co ip trung entryKey (ban ghi bi luu duoi khoa khac).
    try {
      await _removeEntriesFromJsonFiles(
        (key, ip) => key == entryKey || (ip != null && ip.isNotEmpty && ip == entryKey),
        cleanAllCopies: true,
      );
    } catch (_) {}

    return dbOk;
  }

  /// Xóa toàn bộ nhân vật thuộc một San khau (server) khỏi cache, DB và file JSON.
  /// Nhan vat cung San khau gom: nhan vat co ip = serverIp/aliasIps va cac nhan vat
  /// phu co entryKey dang 'ip##n' xuat phat tu cac IP do.
  /// Tra ve so nhan vat da xoa (-1 neu co loi nghiem trong).
  Future<int> deletePersonasByServerIps({
    required String serverIp,
    List<String> aliasIps = const [],
  }) async {
    final ips = <String>{serverIp, ...aliasIps.where((e) => e.trim().isNotEmpty)};
    ips.removeWhere((e) => e.trim().isEmpty);
    if (ips.isEmpty) return 0;

    // Gom tat ca entryKey thuoc cac IP cua San khau: chinh ip + cac khoa phu 'ip##n'
    final keysToRemove = <String>{};
    _cachedPersonas.forEach((key, p) {
      if (ips.contains(p.ip) || ips.contains(key) || ips.any((ip) => key.startsWith('$ip##'))) {
        keysToRemove.add(key);
      }
    });

    _cachedPersonas.removeWhere((key, _) => keysToRemove.contains(key));

    int removed = keysToRemove.length;
    int dbDeleted = 0;
    try {
      final dbResult = await _dbService.deletePersonaProfilesByServer(
        serverIp: serverIp,
        aliasIps: aliasIps,
      );
      if (dbResult >= 0) dbDeleted = dbResult;
    } catch (_) {}

    // Dong bo toan bo cac file JSON du phong (gom legacy): loai bo moi entry thuc San khau bi xoa
    await _removeEntriesFromJsonFiles(
      (key, pIp) =>
          ips.contains(key) ||
          ips.any((ip) => key.startsWith('$ip##')) ||
          (pIp != null && ips.contains(pIp)),
      cleanAllCopies: true,
    );

    if (removed == 0 && dbDeleted > 0) removed = dbDeleted;
    return removed;
  }

  /// Sinh khóa định danh khả dụng kế tiếp cho 1 IP:
  /// - IP chưa có nhân vật nào => trả về chính IP
  /// - IP đã có => 'ip##2', 'ip##3', ... (bỏ qua khóa đã tồn tại, kể cả khóa hỏng)
  String generateNextEntryKey(String ip) {
    if (!_cachedPersonas.containsKey(ip)) return ip;
    int n = 2;
    while (true) {
      final candidate = '$ip##$n';
      if (!_cachedPersonas.containsKey(candidate)) return candidate;
      n++;
    }
  }

  /// Trả về danh sách nhân vật thuộc cùng 1 địa chỉ IP (bao gồm nhân vật gốc và các nhân vật phụ)
  List<PersonaProfile> getPersonasForIp(String ip) {
    int rank(String key) {
      if (key == ip) return 0;
      final m = RegExp(r'^' + RegExp.escape(ip) + r'##(\d+)$').firstMatch(key);
      return m != null ? (int.tryParse(m.group(1)!) ?? 9999) : 9998;
    }

    return _cachedPersonas.values
        .where((p) => p.ip == ip)
        .toList()
      ..sort((a, b) => rank(a.effectiveEntryKey).compareTo(rank(b.effectiveEntryKey)));
  }

  /// Lấy macro tự động hóa của nhân vật theo IP và actionKey (ví dụ: 'facebook_like', 'tiktok_like')
  Map<String, dynamic>? getMacroForPersona(String ip, String actionKey) {
    final persona = _cachedPersonas[ip];
    if (persona?.automationMacros != null && persona!.automationMacros!.containsKey(actionKey)) {
      final val = persona.automationMacros![actionKey];
      if (val is Map) return Map<String, dynamic>.from(val);
    }
    return null;
  }

  /// Cập nhật macro tự động hóa và độ phân giải màn hình cho riêng nhân vật theo IP
  Future<bool> saveMacroForPersona({
    required String ip,
    required String actionKey,
    required Map<String, dynamic> macroData,
    String? resolution,
  }) async {
    final persona = _cachedPersonas[ip];
    if (persona == null) return false;

    final updatedMacros = Map<String, dynamic>.from(persona.automationMacros ?? {});
    updatedMacros[actionKey] = {
      ...macroData,
      'updated_at': DateTime.now().toIso8601String(),
    };

    final updatedProfile = persona.copyWith(
      automationMacros: updatedMacros,
      deviceResolution: (resolution != null && resolution.isNotEmpty) ? resolution : persona.deviceResolution,
    );

    return await updatePersona(updatedProfile);
  }

  Future<Map<String, PersonaProfile>> generatePersonas({
    required List<String> ips,
    String? model,
  }) async {
    if (ips.isEmpty) return {};

    final cfg = await _configService.loadConfig();
    final prompt = '''Bạn là một đạo diễn tuyển chọn diễn viên và biên kịch điện ảnh chuyên nghiệp (Casting Director & Screenwriter) cho các dự án phim điện ảnh, phim ngắn và phim tài liệu nghệ thuật.
Dưới đây là danh sách các định danh phân cảnh/thiết bị nhân vật:
${ips.map((ip) => "- $ip").join("\n")}

Nhiệm vụ: Hãy sáng tạo cho MỖI mục định danh một hình tượng nhân vật hư cấu (movie character / cast persona) hoàn chỉnh, sinh động, giàu tính điện ảnh và đời sống thực tế cho các tác phẩm phim.
Mỗi nhân vật gồm:
- ip: Giữ nguyên mã định danh tương ứng chính xác
- name: Họ và tên của nhân vật trong kịch bản phim (ví dụ: Nguyễn Hoàng Nam, Trần Thu Hà, Lê Minh Triết, David Nguyen...)
- age: Tuổi của nhân vật (từ 18 đến 55)
- gender: Giới tính ("Nam" hoặc "Nữ")
- bio: Một câu duy nhất CỰC NGẮN mô tả ngoại hình/tính cách nổi bật nhất của nhân vật (bắt buộc dưới 15 từ, ví dụ: "40 tuổi, trọc đầu, râu lấm tấm, kính tròn, áo ba lỗ"). TUYỆT ĐỐI không viết dài hơn 1 câu.
- email: Hộp thư liên hệ đóng vai của nhân vật (ví dụ: nam.hoangnguyen@cinema-studio.vn, ha.tran@filmmakers.vn...)
- agent_info: Vai trò của nhân vật trong kịch bản phim (ví dụ: "Nhân vật chính - Chàng kỹ sư công nghệ đam mê sáng tạo", "Nhiếp ảnh gia du lịch lãng mạn", "Nhà phê bình ẩm thực phố cổ", "Chuyên viên truyền thông nhiệt huyết"...)
- avatar_prompt: Prompt tiếng Anh chi tiết chuyên dùng cho AI tạo ảnh chân dung điện ảnh (cinematic film still headshot) cho nhân vật này. Yêu cầu: Ảnh chụp cận cảnh chân dung điện ảnh (close-up cinematic headshot portrait), ánh sáng nghệ thuật điện ảnh (cinematic lighting, 35mm film grain, 8k resolution, authentic expression, photorealistic), không có watermark, không có logo hay chữ. Ví dụ: "Cinematic film still, close-up headshot portrait of a 28-year-old Vietnamese movie character, expressive eyes, warm natural skin texture, soft dramatic rim lighting, 35mm lens, depth of field, 8k, photorealistic, authentic film mood, no watermark, no text".

BẮT BUỘC TRẢ VỀ ĐỊNH DẠNG JSON DUY NHẤT (không bọc trong markdown hoặc chỉ bọc trong ```json ... ```):
[
  {
    "ip": "...",
    "name": "...",
    "age": 25,
    "gender": "Nam",
    "bio": "...",
    "email": "...",
    "agent_info": "...",
    "avatar_prompt": "..."
  }
]''';

    // Gọi Cloud API qua Proxy Base URL và API Key
    var baseUrl = cfg['proxy_base_url']?.toString() ?? 'https://api.mitom.ai/v1';
    if (!LocalConfigService.isValidMitomProxyUrl(baseUrl)) {
      throw Exception('Cấu hình Proxy Base URL không hợp lệ. Chỉ chấp nhận domain thuộc *.mitom.ai');
    }
    if (baseUrl.endsWith('/')) {
      baseUrl = baseUrl.substring(0, baseUrl.length - 1);
    }
    final apiKey = cfg['proxy_api_key']?.toString() ?? '';
    final defaultModel = cfg['ai_model']?.toString() ?? 'glm-5.3';
    final targetModel = (model != null && model.isNotEmpty) ? model : defaultModel;

    final uri = Uri.parse('$baseUrl/chat/completions');
    final response = await http.post(
      uri,
      headers: {
        'Content-Type': 'application/json',
        'Accept': 'application/json',
        if (apiKey.isNotEmpty) 'Authorization': 'Bearer $apiKey',
      },
      body: jsonEncode({
        'model': targetModel,
        'messages': [
          {
            'role': 'system',
            'content': 'Bạn là đạo diễn và biên kịch điện ảnh chuyên tạo hồ sơ nhân vật kịch bản phim dưới định dạng mảng JSON thuần túy. Luôn trả về mảng JSON hợp lệ.',
          },
          {
            'role': 'user',
            'content': prompt,
          }
        ],
        'temperature': 0.7,
      }),
    );

    if (response.statusCode != 200) {
      throw Exception('Lỗi gọi AI API (${response.statusCode}): ${response.body}');
    }

    final data = jsonDecode(utf8.decode(response.bodyBytes));
    final choices = data['choices'] as List<dynamic>?;
    if (choices == null || choices.isEmpty) {
      throw Exception('Phản hồi AI trống');
    }

    final rawReply = choices[0]['message']?['content']?.toString() ?? '';

    final parsedProfiles = _parseAiJson(rawReply, ips);
    await savePersonas(parsedProfiles);
    return parsedProfiles;
  }

  Map<String, PersonaProfile> _parseAiJson(String rawText, List<String> ips) {
    String clean = rawText.trim();
    if (clean.startsWith('```json')) {
      clean = clean.substring(7);
    } else if (clean.startsWith('```')) {
      clean = clean.substring(3);
    }
    if (clean.endsWith('```')) {
      clean = clean.substring(0, clean.length - 3);
    }
    clean = clean.trim();

    // Find JSON array start and end
    final startIdx = clean.indexOf('[');
    final endIdx = clean.lastIndexOf(']');
    if (startIdx != -1 && endIdx != -1 && endIdx > startIdx) {
      clean = clean.substring(startIdx, endIdx + 1);
    }

    final Map<String, PersonaProfile> result = {};
    try {
      final decoded = jsonDecode(clean);
      if (decoded is List) {
        for (int i = 0; i < decoded.length; i++) {
          final item = decoded[i];
          if (item is Map<String, dynamic>) {
            var ip = item['ip']?.toString().trim() ?? '';
            if (ip.isEmpty || !ips.contains(ip)) {
              if (i < ips.length) {
                ip = ips[i];
              }
            }
            if (ip.isNotEmpty) {
              result[ip] = PersonaProfile(
                ip: ip,
                entryKey: ip,
                name: item['name']?.toString() ?? 'Nhân vật AI',
                age: (item['age'] is num) ? (item['age'] as num).toInt() : 25,
                gender: item['gender']?.toString() ?? 'Nam',
                bio: item['bio']?.toString() ?? 'Người dùng mạng xã hội',
                agentInfo: item['agent_info']?.toString() ?? item['agentInfo']?.toString() ?? 'Tương tác mạng xã hội tự nhiên',
                email: item['email']?.toString(),
                avatarPrompt: item['avatar_prompt']?.toString() ?? item['avatarPrompt']?.toString() ?? 'Portrait photo, photorealistic 8k',
              );
            }
          }
        }
      }
    } catch (e) {
      if (rawText.contains('Xin lỗi') || rawText.contains('không thể hỗ trợ') || rawText.contains('từ chối')) {
        throw Exception('Mô hình AI từ chối do hiểu nhầm ngữ cảnh. Đã tối ưu lại prompt hồ sơ nhân vật điện ảnh, vui lòng thử lại.');
      }
      final preview = rawText.length > 200 ? '${rawText.substring(0, 200)}...' : rawText;
      throw Exception('Lỗi phân tích JSON từ AI: $e. Phản hồi: $preview');
    }

    // Fallback: Nếu một số IP chưa có trong kết quả, gán IP tương ứng
    for (int i = 0; i < ips.length; i++) {
      final ip = ips[i];
      if (!result.containsKey(ip)) {
        result[ip] = PersonaProfile(
          ip: ip,
          entryKey: ip,
          name: 'Diễn viên $ip',
          age: 25,
          gender: 'Nam',
          bio: 'Nhân vật nghệ thuật trong dự án phim tài liệu và điện ảnh ngắn',
          agentInfo: 'Nhân vật kịch bản phim, thể hiện phong cách diễn xuất tự nhiên',
          avatarPrompt: 'Cinematic film still, portrait of a young Vietnamese actor, dramatic cinematic lighting, 35mm photography, 8k',
        );
      }
    }

    return result;
  }

  /// Sinh hình ảnh Avatar AI dựa trên avatarPrompt của Nhân vật

  Future<String> setCustomAvatarFromFile(PersonaProfile persona, String sourceFilePath) async {
    final sourceFile = File(sourceFilePath);
    if (!await sourceFile.exists()) {
      throw Exception('Tệp ảnh không tồn tại: $sourceFilePath');
    }

    final home = Platform.environment['USERPROFILE'] ??
        Platform.environment['HOME'] ??
        Directory.systemTemp.path;
    final avatarDir = Directory(p.join(home, '.agent_mxh_auto', 'avatars'));
    if (!avatarDir.existsSync()) {
      avatarDir.createSync(recursive: true);
    }

    // Dung entryKey (khong phai ip) de cac nhan vat cung 1 IP khong xoa avatar cua nhau
    final sanitizedIp = persona.effectiveEntryKey.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_');
    final timestamp = DateTime.now().millisecondsSinceEpoch;
    final ext = p.extension(sourceFilePath).isNotEmpty ? p.extension(sourceFilePath).toLowerCase() : '.png';
    final localImagePath = p.join(avatarDir.path, 'avatar_${sanitizedIp}_$timestamp$ext');

    try {
      if (avatarDir.existsSync()) {
        final existingFiles = avatarDir.listSync();
        for (final file in existingFiles) {
          if (file is File && p.basename(file.path).startsWith('avatar_$sanitizedIp')) {
            try {
              file.deleteSync();
            } catch (_) {}
          }
        }
      }
    } catch (_) {}

    await sourceFile.copy(localImagePath);
    final updated = persona.copyWith(avatarUrl: localImagePath);
    await updatePersona(updated);
    return localImagePath;
  }

  Future<String> generateAvatarImage(PersonaProfile persona) async {
    final cfg = await _configService.loadConfig();
    var baseUrl = cfg['proxy_base_url']?.toString() ?? 'https://api.mitom.ai/v1';
    if (!LocalConfigService.isValidMitomProxyUrl(baseUrl)) {
      throw Exception('Cấu hình Proxy Base URL không hợp lệ. Chỉ chấp nhận domain thuộc *.mitom.ai');
    }
    if (baseUrl.endsWith('/')) {
      baseUrl = baseUrl.substring(0, baseUrl.length - 1);
    }
    final apiKey = cfg['proxy_api_key']?.toString() ?? '';

    // Thư mục lưu trữ avatar cục bộ
    final home = Platform.environment['USERPROFILE'] ??
        Platform.environment['HOME'] ??
        Directory.systemTemp.path;
    final avatarDir = Directory(p.join(home, '.agent_mxh_auto', 'avatars'));
    if (!avatarDir.existsSync()) {
      avatarDir.createSync(recursive: true);
    }

    // Dung entryKey (khong phai ip) de cac nhan vat cung 1 IP khong xoa avatar cua nhau
    final sanitizedIp = persona.effectiveEntryKey.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_');
    final timestamp = DateTime.now().millisecondsSinceEpoch;
    final localImagePath = p.join(avatarDir.path, 'avatar_${sanitizedIp}_$timestamp.png');

    // Xóa các avatar cũ của IP này nếu có để không bị đầy ổ đĩa
    try {
      if (avatarDir.existsSync()) {
        final existingFiles = avatarDir.listSync();
        for (final file in existingFiles) {
          if (file is File && p.basename(file.path).startsWith('avatar_$sanitizedIp')) {
            try {
              file.deleteSync();
            } catch (_) {}
          }
        }
      }
    } catch (_) {}

    // Xây dựng prompt avatar AI cận cảnh tập trung vào khuôn mặt (Close-up face portrait)
    // Tận dụng chính xác các thông tin: Tên, Tuổi, Giới tính, Cá tính (Bio), Vai trò (Agent Info) và avatarPrompt
    final genderEn = persona.gender.toLowerCase() == 'nữ' ? 'Vietnamese woman' : 'Vietnamese man';
    final ageText = '${persona.age} years old';
    final nameContext = persona.name.isNotEmpty ? 'named ${persona.name}' : '';
    final bioContext = persona.bio.trim().isNotEmpty ? ', personality: ${persona.bio.trim()}' : '';
    final roleContext = (persona.agentInfo != null && persona.agentInfo!.trim().isNotEmpty)
        ? ', profession/role: ${persona.agentInfo!.trim()}'
        : '';

    String promptCore;
    if (persona.avatarPrompt.trim().isNotEmpty) {
      promptCore = persona.avatarPrompt.trim();
    } else {
      promptCore = 'A realistic detailed close-up face portrait of a $genderEn, $ageText$nameContext$bioContext$roleContext';
    }

    // Luôn định hướng trọng tâm vào khuôn mặt (headshot, facial features, eyes, expression)
    final effectivePrompt = '$promptCore, headshot portrait, looking directly at camera, detailed facial features, realistic human skin texture, natural expression, focused on face, soft natural cinematic lighting, 8k resolution, photorealistic, sharp focus, masterpiece, authentic photo, NO watermark, NO logo, NO text, NO signature, NO cartoon, NO anime, NO 3D render, NO illustration';

    String lastError = '';

    // 1. ƯU TIÊN TUYỆT ĐỐI MODEL AI gemini-nano-banana-2.1 (Chat Multimodal Output 2K)
    // Sinh ảnh chân dung 2K siêu nét, chuẩn tỷ lệ 1:1, không watermark, không logo
    if (apiKey.isNotEmpty) {
      try {
        final chatUri = Uri.parse('$baseUrl/chat/completions');
        final promptForGemini = 'A 1:1 square headshot avatar portrait photo of a $genderEn named ${persona.name}, ${persona.age} years old$bioContext$roleContext. Showing full face from forehead to chin, looking directly into camera with natural facial expression, realistic detailed skin pores and eyes, studio lighting, ultra-sharp 2K 2048x2048 resolution masterpiece, clean background, no watermark, no text, no logo.';
        
        final res = await http.post(
          chatUri,
          headers: {
            'Content-Type': 'application/json',
            'Accept': 'application/json',
            'Authorization': 'Bearer $apiKey',
          },
          body: jsonEncode({
            'model': 'gemini-nano-banana-2.1',
            'messages': [
              {'role': 'user', 'content': promptForGemini},
            ],
            'modalities': ['text', 'image'],
          }),
        ).timeout(const Duration(seconds: 120));

        if (res.statusCode == 200) {
          final data = jsonDecode(utf8.decode(res.bodyBytes));
          final choices = data['choices'] as List<dynamic>?;
          if (choices != null && choices.isNotEmpty) {
            final content = choices[0]['message']?['content']?.toString() ?? '';
            
            // Tìm chuỗi base64 qua data:image
            const marker = 'data:image/';
            final markerIdx = content.indexOf(marker);
            if (markerIdx != -1) {
              final base64Marker = ';base64,';
              final b64Start = content.indexOf(base64Marker, markerIdx);
              if (b64Start != -1) {
                final contentStart = b64Start + base64Marker.length;
                // Tìm ký tự kết thúc như ')', '"', '\n', hoặc hết chuỗi
                var contentEnd = content.length;
                for (var i = contentStart; i < content.length; i++) {
                  final code = content.codeUnitAt(i);
                  if (code == 41 || code == 34 || code == 39 || code == 10 || code == 13 || code == 32) { // ), ", ', \n, \r, space
                    contentEnd = i;
                    break;
                  }
                }
                var rawB64 = content.substring(contentStart, contentEnd).replaceAll(RegExp(r'\s+'), '');
                while (rawB64.length % 4 != 0) {
                  rawB64 += '=';
                }
                final bytes = base64Decode(rawB64);
                if (bytes.length > 5000) {
                  await File(localImagePath).writeAsBytes(bytes);
                  final updated = persona.copyWith(avatarUrl: localImagePath);
                  await updatePersona(updated);
                  return localImagePath;
                }
              }
            }
          } else {
            lastError = 'Server trả về choices rỗng';
          }
        } else {
          lastError = 'HTTP ${res.statusCode}: ${res.body}';
        }
      } catch (e) {
        lastError = e.toString();
      }

      // Thử tiếp các model Image qua images/generations với chuẩn 2K/1024
      final imageModels = [
        'qwen-image-3.0',
        'wan2.7-image',
        'doubao-seedream-5-0-260128',
        'dall-e-3',
      ];

      for (final modelName in imageModels) {
        try {
          final imageUri = Uri.parse('$baseUrl/images/generations');
          final res = await http.post(
            imageUri,
            headers: {
              'Content-Type': 'application/json',
              'Accept': 'application/json',
              'Authorization': 'Bearer $apiKey',
            },
            body: jsonEncode({
              'model': modelName,
              'prompt': effectivePrompt,
              'n': 1,
              'size': '2048x2048',
              'response_format': 'b64_json',
            }),
          ).timeout(const Duration(seconds: 60));

          if (res.statusCode == 200) {
            final data = jsonDecode(utf8.decode(res.bodyBytes));
            final dataList = data['data'] as List<dynamic>?;
            if (dataList != null && dataList.isNotEmpty) {
              final first = dataList[0];
              if (first['b64_json'] != null) {
                final bytes = base64Decode(first['b64_json'].toString());
                if (bytes.length > 3000) {
                  await File(localImagePath).writeAsBytes(bytes);
                  final updated = persona.copyWith(avatarUrl: localImagePath);
                  await updatePersona(updated);
                  return localImagePath;
                }
              } else if (first['url'] != null) {
                final imgUrl = first['url'].toString();
                final dlRes = await http.get(Uri.parse(imgUrl)).timeout(const Duration(seconds: 30));
                if (dlRes.statusCode == 200 && dlRes.bodyBytes.length > 3000) {
                  await File(localImagePath).writeAsBytes(dlRes.bodyBytes);
                  final updated = persona.copyWith(avatarUrl: localImagePath);
                  await updatePersona(updated);
                  return localImagePath;
                }
              }
            }
          }
        } catch (_) {}
      }
    }

    throw Exception('Không thể tạo ảnh bằng model AI gemini-nano-banana-2.1. Chi tiết: ${lastError.isNotEmpty ? lastError : "Chưa cấu hình API Key hoặc Proxy không phản hồi."}');
  }
}
