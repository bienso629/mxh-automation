import 'dart:convert';

/// Một thành phần UI (nút Like, nút đóng popup, nút theo dõi...) mà hệ thống đã tự học từ màn hình thiết bị.
class LearnedUiElement {
  final String role; // 'like' | 'dismiss_popup' | 'skip_ad' | 'comment' | 'follow'
  final String label;
  final int left;
  final int top;
  final int right;
  final int bottom;
  final int detectionAreaLeft;
  final int detectionAreaTop;
  final int detectionAreaRight;
  final int detectionAreaBottom;
  final int threshold;
  final String templateFileName;
  final String? templateLocalPath;
  final String? sampleText;

  const LearnedUiElement({
    required this.role,
    required this.label,
    required this.left,
    required this.top,
    required this.right,
    required this.bottom,
    required this.detectionAreaLeft,
    required this.detectionAreaTop,
    required this.detectionAreaRight,
    required this.detectionAreaBottom,
    this.threshold = 12,
    required this.templateFileName,
    this.templateLocalPath,
    this.sampleText,
  });

  int get width => (right - left).clamp(1, 10000);
  int get height => (bottom - top).clamp(1, 10000);

  Map<String, dynamic> toJson() => {
        'role': role,
        'label': label,
        'left': left,
        'top': top,
        'right': right,
        'bottom': bottom,
        'detection_area_left': detectionAreaLeft,
        'detection_area_top': detectionAreaTop,
        'detection_area_right': detectionAreaRight,
        'detection_area_bottom': detectionAreaBottom,
        'threshold': threshold,
        'template_file_name': templateFileName,
        if (templateLocalPath != null) 'template_local_path': templateLocalPath,
        if (sampleText != null) 'sample_text': sampleText,
      };

  factory LearnedUiElement.fromJson(Map<String, dynamic> json) {
    int asInt(dynamic v, [int fb = 0]) =>
        v is num ? v.toInt() : (int.tryParse(v?.toString() ?? '') ?? fb);
    return LearnedUiElement(
      role: json['role']?.toString() ?? 'like',
      label: json['label']?.toString() ?? '',
      left: asInt(json['left']),
      top: asInt(json['top']),
      right: asInt(json['right']),
      bottom: asInt(json['bottom']),
      detectionAreaLeft: asInt(json['detection_area_left']),
      detectionAreaTop: asInt(json['detection_area_top']),
      detectionAreaRight: asInt(json['detection_area_right']),
      detectionAreaBottom: asInt(json['detection_area_bottom']),
      threshold: asInt(json['threshold'], 12),
      templateFileName: json['template_file_name']?.toString() ?? 'Condition_101.png',
      templateLocalPath: json['template_local_path']?.toString(),
      sampleText: json['sample_text']?.toString(),
    );
  }
}

/// Kho tri thức Smart-AutoClicker đã tự học cho một phần mềm (Facebook, TikTok, YouTube, Instagram...) theo độ phân giải.
class ClickerLearnedKnowledge {
  final int? id;
  final String platform; // 'facebook' | 'tiktok' | 'youtube' | 'instagram' | 'custom'
  final String packageName;
  final String screenResolution; // vd: '1080x1920'
  final String uiLanguage; // 'en' | 'vi' | 'unknown'
  final String scenarioName;
  final String scenarioZipPath;
  final List<LearnedUiElement> elements;
  final String? deviceSerial;
  final String? personaKey;
  final int usageCount;
  final int successCount;
  final DateTime? lastUsedAt;
  final DateTime createdAt;
  final DateTime updatedAt;

  ClickerLearnedKnowledge({
    this.id,
    required this.platform,
    required this.packageName,
    required this.screenResolution,
    this.uiLanguage = 'unknown',
    required this.scenarioName,
    required this.scenarioZipPath,
    this.elements = const [],
    this.deviceSerial,
    this.personaKey,
    this.usageCount = 0,
    this.successCount = 0,
    this.lastUsedAt,
    DateTime? createdAt,
    DateTime? updatedAt,
  })  : createdAt = createdAt ?? DateTime.now(),
        updatedAt = updatedAt ?? DateTime.now();

  Map<String, dynamic> toMap() => {
        if (id != null) 'id': id,
        'platform': platform,
        'package_name': packageName,
        'screen_resolution': screenResolution,
        'ui_language': uiLanguage,
        'scenario_name': scenarioName,
        'scenario_zip_path': scenarioZipPath,
        'learned_elements_json': jsonEncode(elements.map((e) => e.toJson()).toList()),
        'device_serial': deviceSerial,
        'persona_key': personaKey,
        'usage_count': usageCount,
        'success_count': successCount,
        'last_used_at': lastUsedAt?.toIso8601String(),
        'created_at': createdAt.toIso8601String(),
        'updated_at': updatedAt.toIso8601String(),
      };

  factory ClickerLearnedKnowledge.fromMap(Map<String, dynamic> map) {
    final parsedElements = <LearnedUiElement>[];
    final rawElements = map['learned_elements_json']?.toString() ?? '';
    if (rawElements.trim().isNotEmpty) {
      try {
        final decoded = jsonDecode(rawElements);
        if (decoded is List) {
          for (final item in decoded) {
            if (item is Map) {
              parsedElements.add(LearnedUiElement.fromJson(Map<String, dynamic>.from(item)));
            }
          }
        }
      } catch (_) {}
    }

    int asInt(dynamic v, [int fb = 0]) =>
        v is num ? v.toInt() : (int.tryParse(v?.toString() ?? '') ?? fb);

    return ClickerLearnedKnowledge(
      id: map['id'] is num ? (map['id'] as num).toInt() : null,
      platform: map['platform']?.toString() ?? 'custom',
      packageName: map['package_name']?.toString() ?? '',
      screenResolution: map['screen_resolution']?.toString() ?? '1080x1920',
      uiLanguage: map['ui_language']?.toString() ?? 'unknown',
      scenarioName: map['scenario_name']?.toString() ?? '',
      scenarioZipPath: map['scenario_zip_path']?.toString() ?? '',
      elements: parsedElements,
      deviceSerial: map['device_serial']?.toString(),
      personaKey: map['persona_key']?.toString(),
      usageCount: asInt(map['usage_count']),
      successCount: asInt(map['success_count']),
      lastUsedAt: map['last_used_at'] != null ? DateTime.tryParse(map['last_used_at'].toString()) : null,
      createdAt: DateTime.tryParse(map['created_at']?.toString() ?? '') ?? DateTime.now(),
      updatedAt: DateTime.tryParse(map['updated_at']?.toString() ?? '') ?? DateTime.now(),
    );
  }

  ClickerLearnedKnowledge copyWith({
    int? id,
    String? platform,
    String? packageName,
    String? screenResolution,
    String? uiLanguage,
    String? scenarioName,
    String? scenarioZipPath,
    List<LearnedUiElement>? elements,
    String? deviceSerial,
    String? personaKey,
    int? usageCount,
    int? successCount,
    DateTime? lastUsedAt,
    DateTime? createdAt,
    DateTime? updatedAt,
  }) {
    return ClickerLearnedKnowledge(
      id: id ?? this.id,
      platform: platform ?? this.platform,
      packageName: packageName ?? this.packageName,
      screenResolution: screenResolution ?? this.screenResolution,
      uiLanguage: uiLanguage ?? this.uiLanguage,
      scenarioName: scenarioName ?? this.scenarioName,
      scenarioZipPath: scenarioZipPath ?? this.scenarioZipPath,
      elements: elements ?? this.elements,
      deviceSerial: deviceSerial ?? this.deviceSerial,
      personaKey: personaKey ?? this.personaKey,
      usageCount: usageCount ?? this.usageCount,
      successCount: successCount ?? this.successCount,
      lastUsedAt: lastUsedAt ?? this.lastUsedAt,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }
}

/// Bản ghi nhật ký những gì Smart-AutoClicker đã tự học và thực thi trên từng phần mềm/thiết bị.
class ClickerActivityLog {
  final int? id;
  final String? personaKey;
  final String? personaName;
  final String deviceSerial;
  final String platform;
  final String packageName;
  final String scenarioName;
  final String actionType; // 'learn_ui' | 'auto_run' | 'scheduled_run' | 'stop'
  final String status; // 'success' | 'failed' | 'cancelled'
  final int durationSeconds;
  final String summary;
  final Map<String, dynamic>? metadata;
  final DateTime createdAt;

  ClickerActivityLog({
    this.id,
    this.personaKey,
    this.personaName,
    required this.deviceSerial,
    required this.platform,
    required this.packageName,
    required this.scenarioName,
    required this.actionType,
    required this.status,
    this.durationSeconds = 0,
    required this.summary,
    this.metadata,
    DateTime? createdAt,
  }) : createdAt = createdAt ?? DateTime.now();

  Map<String, dynamic> toMap() => {
        if (id != null) 'id': id,
        'persona_key': personaKey,
        'persona_name': personaName,
        'device_serial': deviceSerial,
        'platform': platform,
        'package_name': packageName,
        'scenario_name': scenarioName,
        'action_type': actionType,
        'status': status,
        'duration_seconds': durationSeconds,
        'summary': summary,
        'metadata_json': metadata != null ? jsonEncode(metadata) : null,
        'created_at': createdAt.toIso8601String(),
      };

  factory ClickerActivityLog.fromMap(Map<String, dynamic> map) {
    Map<String, dynamic>? meta;
    final rawMeta = map['metadata_json']?.toString() ?? '';
    if (rawMeta.trim().isNotEmpty) {
      try {
        final decoded = jsonDecode(rawMeta);
        if (decoded is Map) meta = Map<String, dynamic>.from(decoded);
      } catch (_) {}
    }

    final rawDur = map['duration_seconds'];
    final dur = rawDur is num ? rawDur.toInt() : (int.tryParse(rawDur?.toString() ?? '') ?? 0);

    return ClickerActivityLog(
      id: map['id'] is num ? (map['id'] as num).toInt() : null,
      personaKey: map['persona_key']?.toString(),
      personaName: map['persona_name']?.toString(),
      deviceSerial: map['device_serial']?.toString() ?? '',
      platform: map['platform']?.toString() ?? 'custom',
      packageName: map['package_name']?.toString() ?? '',
      scenarioName: map['scenario_name']?.toString() ?? '',
      actionType: map['action_type']?.toString() ?? 'auto_run',
      status: map['status']?.toString() ?? 'success',
      durationSeconds: dur,
      summary: map['summary']?.toString() ?? '',
      metadata: meta,
      createdAt: DateTime.tryParse(map['created_at']?.toString() ?? '') ?? DateTime.now(),
    );
  }
}
