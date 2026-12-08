class CommentReplyLog {
  final int? id;
  final String personaKey;
  final String personaName;
  final String platform;
  final String executionMode; // 'browser' | 'device'
  final String targetUrl;
  final String commentFingerprint;
  final String commentAuthor;
  final String commentText;
  final String replyText;
  final String status; // 'replied' | 'skipped' | 'failed'
  final String? errorNote;
  final DateTime createdAt;

  CommentReplyLog({
    this.id,
    required this.personaKey,
    required this.personaName,
    required this.platform,
    required this.executionMode,
    required this.targetUrl,
    required this.commentFingerprint,
    required this.commentAuthor,
    required this.commentText,
    required this.replyText,
    required this.status,
    this.errorNote,
    DateTime? createdAt,
  }) : createdAt = createdAt ?? DateTime.now();

  Map<String, dynamic> toMap() => {
        if (id != null) 'id': id,
        'persona_key': personaKey,
        'persona_name': personaName,
        'platform': platform,
        'execution_mode': executionMode,
        'target_url': targetUrl,
        'comment_fingerprint': commentFingerprint,
        'comment_author': commentAuthor,
        'comment_text': commentText,
        'reply_text': replyText,
        'status': status,
        'error_note': errorNote,
        'created_at': createdAt.toIso8601String(),
      };

  factory CommentReplyLog.fromMap(Map<String, dynamic> map) {
    return CommentReplyLog(
      id: (map['id'] is num) ? (map['id'] as num).toInt() : int.tryParse(map['id']?.toString() ?? ''),
      personaKey: map['persona_key']?.toString() ?? '',
      personaName: map['persona_name']?.toString() ?? '',
      platform: map['platform']?.toString() ?? 'facebook',
      executionMode: map['execution_mode']?.toString() ?? 'browser',
      targetUrl: map['target_url']?.toString() ?? '',
      commentFingerprint: map['comment_fingerprint']?.toString() ?? '',
      commentAuthor: map['comment_author']?.toString() ?? '',
      commentText: map['comment_text']?.toString() ?? '',
      replyText: map['reply_text']?.toString() ?? '',
      status: map['status']?.toString() ?? 'replied',
      errorNote: map['error_note']?.toString(),
      createdAt: DateTime.tryParse(map['created_at']?.toString() ?? '') ?? DateTime.now(),
    );
  }
}
