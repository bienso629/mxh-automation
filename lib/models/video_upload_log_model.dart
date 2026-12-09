class VideoUploadLog {
  final int? id;
  final String personaKey;
  final String personaName;
  final String platform; // 'facebook' | 'tiktok' | 'youtube' | 'instagram'
  final String executionMode; // 'device' | 'browser'
  final String filePath;
  final String fileName;
  final String fileFingerprint;
  final String caption;
  final String status; // 'posted' | 'failed' | 'skipped'
  final String? evidence;
  final String? errorNote;
  final DateTime createdAt;

  VideoUploadLog({
    this.id,
    required this.personaKey,
    required this.personaName,
    required this.platform,
    required this.executionMode,
    required this.filePath,
    required this.fileName,
    required this.fileFingerprint,
    required this.caption,
    required this.status,
    this.evidence,
    this.errorNote,
    DateTime? createdAt,
  }) : createdAt = createdAt ?? DateTime.now();

  Map<String, dynamic> toMap() => {
        if (id != null) 'id': id,
        'persona_key': personaKey,
        'persona_name': personaName,
        'platform': platform,
        'execution_mode': executionMode,
        'file_path': filePath,
        'file_name': fileName,
        'file_fingerprint': fileFingerprint,
        'caption': caption,
        'status': status,
        'evidence': evidence,
        'error_note': errorNote,
        'created_at': createdAt.toIso8601String(),
      };

  factory VideoUploadLog.fromMap(Map<String, dynamic> map) {
    return VideoUploadLog(
      id: (map['id'] is num) ? (map['id'] as num).toInt() : int.tryParse(map['id']?.toString() ?? ''),
      personaKey: map['persona_key']?.toString() ?? '',
      personaName: map['persona_name']?.toString() ?? '',
      platform: map['platform']?.toString() ?? 'facebook',
      executionMode: map['execution_mode']?.toString() ?? 'device',
      filePath: map['file_path']?.toString() ?? '',
      fileName: map['file_name']?.toString() ?? '',
      fileFingerprint: map['file_fingerprint']?.toString() ?? '',
      caption: map['caption']?.toString() ?? '',
      status: map['status']?.toString() ?? 'posted',
      evidence: map['evidence']?.toString(),
      errorNote: map['error_note']?.toString(),
      createdAt: DateTime.tryParse(map['created_at']?.toString() ?? '') ?? DateTime.now(),
    );
  }
}
