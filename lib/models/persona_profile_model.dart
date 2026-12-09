class PersonaProfile {
  final String ip;
  /// Khóa định danh duy nhất cho nhân vật (entryKey).
  /// Nhân vật gốc: entryKey = ip. Nhân vật phụ cùng IP: entryKey = 'ip##n' (n >= 2).
  /// Luôn dùng entryKey làm khóa lưu trữ, còn ip là địa chỉ mạng thật để mở trình duyệt/proxy.
  final String entryKey;

  /// Khóa lưu trữ/track thực tế: entryKey nếu có, ngược lại dùng ip (tương thích dữ liệu cũ)
  String get effectiveEntryKey =>
      (entryKey.trim().isNotEmpty) ? entryKey.trim() : ip;
  final String name;
  final int age;
  final String gender;
  final String bio;
  final String avatarPrompt;
  final String? avatarUrl;
  final String? externalDeviceAddress;
  final bool useExternalDevice;
  final String? avdName;
  final String deviceType; // 'mobile' | 'tablet'
  final String? agentInfo; // Thông tin Agent / System role của nhân vật này
  final String? email; // Địa chỉ email của nhân vật
  final String? phoneNumber; // Số điện thoại gắn với nhân vật (từ SMSPool hoặc nhập tay)
  final bool autoSyncPhoneToDevice; // Switch tự động gắn số điện thoại vào thiết bị ngoại vi
  final String? smsOrderId; // Mã đơn hàng SMSPool (nếu có thuê qua SMSPool)
  final String? deviceResolution; // Độ phân giải màn hình SQLite
  final Map<String, dynamic>? automationMacros; // Bộ nhớ macro tự động hóa riêng biệt của nhân vật
  final String? browserProfileId; // ID profile của trình duyệt hệ thống gắn với nhân vật ('Default', 'Profile 1'...)
  final String? browserProfileName; // Tên hiển thị của profile trình duyệt đã gắn (cache tên để hiển thị nhanh)
  final bool autoRunSmartClicker; // Tự động cài, cấp quyền và chạy Smart-AutoClicker khi mở thiết bị AVD/Android
  final String? clickerScenarioName; // Tên kịch bản Smart-AutoClicker tự chạy trên thiết bị này
  final String? clickerBackupPath; // Đường dẫn tệp .zip kịch bản đồng bộ riêng cho thiết bị này
  final String? clickerTargetAppOrUrl; // Package ứng dụng (vd: com.facebook.katana) hoặc URL mở trước khi chạy
  final bool clickerHideMenu; // Ẩn thanh menu nổi Smart-AutoClicker khi tự chạy
  // Tự động trả lời bình luận (Auto-Reply Comment) theo từng profile
  final bool autoReplyCommentEnabled; // Bật/tắt tự động trả lời comment cho nhân vật này
  final String autoReplyMode; // 'ai' | 'template' | 'hybrid'
  final String autoReplyPlatform; // 'auto' | 'facebook' | 'tiktok' | 'youtube' | 'instagram'
  final String autoReplyExecutionTarget; // 'auto' | 'browser' | 'device'
  final String? autoReplyTargetUrls; // Danh sách link bài viết/page/video theo dõi (mỗi dòng 1 URL)
  final String? autoReplyPrompt; // Chỉ dẫn / giọng điệu / kịch bản trả lời riêng cho AI
  final String? autoReplyTemplates; // Mẫu câu trả lời hoặc luật từ khóa (`từ khóa => câu trả lời`, hỗ trợ `{name}`)
  final String? autoReplySkipKeywords; // Từ khóa bỏ qua không trả lời (cách nhau dấu phẩy)
  final int autoReplyIntervalMinutes; // Chu kỳ tự quét comment mới (phút)
  final int autoReplyMaxPerRun; // Số comment tối đa trả lời trong 1 lượt quét
  // Thư mục theo dõi tự động đăng video cho riêng nhân vật này
  final bool autoPostVideoEnabled; // Bật/tắt tự theo dõi thư mục thả video
  final String? videoWatchFolder; // Thư mục máy tính chứa video mới của riêng profile này
  final String autoPostVideoPlatform; // 'facebook' | 'tiktok' | 'youtube' | 'instagram'
  final String autoPostVideoExecutionTarget; // 'auto' | 'device' | 'browser'
  final String? autoPostVideoCaptionTemplate; // Mẫu caption mặc định (hỗ trợ {filename}, hoặc đọc file .txt cùng tên)
  final bool autoPostVideoMoveDone; // Tự chuyển video đã đăng vào thư mục con da_dang/

  PersonaProfile({
    required this.ip,
    String? entryKey,
    required this.name,
    required this.age,
    required this.gender,
    required this.bio,
    required this.avatarPrompt,
    this.avatarUrl,
    this.externalDeviceAddress,
    this.useExternalDevice = false,
    this.avdName,
    this.deviceType = 'mobile',
    this.agentInfo,
    this.email,
    this.phoneNumber,
    this.autoSyncPhoneToDevice = false,
    this.smsOrderId,
    this.deviceResolution,
    this.automationMacros,
    this.browserProfileId,
    this.browserProfileName,
    this.autoRunSmartClicker = true,
    this.clickerScenarioName,
    this.clickerBackupPath,
    this.clickerTargetAppOrUrl,
    this.clickerHideMenu = false,
    this.autoReplyCommentEnabled = false,
    this.autoReplyMode = 'ai',
    this.autoReplyPlatform = 'auto',
    this.autoReplyExecutionTarget = 'auto',
    this.autoReplyTargetUrls,
    this.autoReplyPrompt,
    this.autoReplyTemplates,
    this.autoReplySkipKeywords,
    this.autoReplyIntervalMinutes = 5,
    this.autoReplyMaxPerRun = 5,
    this.autoPostVideoEnabled = true,
    this.videoWatchFolder,
    this.autoPostVideoPlatform = 'facebook',
    this.autoPostVideoExecutionTarget = 'auto',
    this.autoPostVideoCaptionTemplate,
    this.autoPostVideoMoveDone = true,
  }) : entryKey = entryKey ?? ip;

  PersonaProfile copyWith({
    String? ip,
    String? entryKey,
    String? name,
    int? age,
    String? gender,
    String? bio,
    String? avatarPrompt,
    String? avatarUrl,
    String? externalDeviceAddress,
    bool? useExternalDevice,
    String? avdName,
    String? deviceType,
    String? agentInfo,
    String? email,
    String? phoneNumber,
    bool? autoSyncPhoneToDevice,
    String? smsOrderId,
    String? deviceResolution,
    Map<String, dynamic>? automationMacros,
    String? browserProfileId,
    String? browserProfileName,
    bool? autoRunSmartClicker,
    String? clickerScenarioName,
    String? clickerBackupPath,
    String? clickerTargetAppOrUrl,
    bool? clickerHideMenu,
    bool? autoReplyCommentEnabled,
    String? autoReplyMode,
    String? autoReplyPlatform,
    String? autoReplyExecutionTarget,
    String? autoReplyTargetUrls,
    String? autoReplyPrompt,
    String? autoReplyTemplates,
    String? autoReplySkipKeywords,
    int? autoReplyIntervalMinutes,
    int? autoReplyMaxPerRun,
    bool? autoPostVideoEnabled,
    String? videoWatchFolder,
    String? autoPostVideoPlatform,
    String? autoPostVideoExecutionTarget,
    String? autoPostVideoCaptionTemplate,
    bool? autoPostVideoMoveDone,
    bool clearSmsOrderId = false,
    bool clearAvdName = false,
    bool clearPhoneNumber = false,
    bool clearEmail = false,
    bool clearAvatarUrl = false,
    bool clearBrowserProfile = false,
    bool clearClickerScenarioName = false,
    bool clearClickerBackupPath = false,
    bool clearClickerTargetAppOrUrl = false,
    bool clearAutoReplyTargetUrls = false,
    bool clearAutoReplyPrompt = false,
    bool clearAutoReplyTemplates = false,
    bool clearAutoReplySkipKeywords = false,
    bool clearVideoWatchFolder = false,
    bool clearAutoPostVideoCaptionTemplate = false,
  }) {
    return PersonaProfile(
      ip: ip ?? this.ip,
      entryKey: entryKey ?? this.entryKey,
      name: name ?? this.name,
      age: age ?? this.age,
      gender: gender ?? this.gender,
      bio: bio ?? this.bio,
      avatarPrompt: avatarPrompt ?? this.avatarPrompt,
      avatarUrl: clearAvatarUrl ? null : (avatarUrl ?? this.avatarUrl),
      externalDeviceAddress: externalDeviceAddress ?? this.externalDeviceAddress,
      useExternalDevice: useExternalDevice ?? this.useExternalDevice,
      avdName: clearAvdName ? null : (avdName ?? this.avdName),
      deviceType: deviceType ?? this.deviceType,
      agentInfo: agentInfo ?? this.agentInfo,
      email: clearEmail ? null : (email ?? this.email),
      phoneNumber: clearPhoneNumber ? null : (phoneNumber ?? this.phoneNumber),
      autoSyncPhoneToDevice: autoSyncPhoneToDevice ?? this.autoSyncPhoneToDevice,
      smsOrderId: clearSmsOrderId ? null : (smsOrderId ?? this.smsOrderId),
      deviceResolution: deviceResolution ?? this.deviceResolution,
      automationMacros: automationMacros ?? this.automationMacros,
      browserProfileId: clearBrowserProfile ? null : (browserProfileId ?? this.browserProfileId),
      browserProfileName: clearBrowserProfile ? null : (browserProfileName ?? this.browserProfileName),
      autoRunSmartClicker: autoRunSmartClicker ?? this.autoRunSmartClicker,
      clickerScenarioName: clearClickerScenarioName ? null : (clickerScenarioName ?? this.clickerScenarioName),
      clickerBackupPath: clearClickerBackupPath ? null : (clickerBackupPath ?? this.clickerBackupPath),
      clickerTargetAppOrUrl: clearClickerTargetAppOrUrl ? null : (clickerTargetAppOrUrl ?? this.clickerTargetAppOrUrl),
      clickerHideMenu: clickerHideMenu ?? this.clickerHideMenu,
      autoReplyCommentEnabled: autoReplyCommentEnabled ?? this.autoReplyCommentEnabled,
      autoReplyMode: autoReplyMode ?? this.autoReplyMode,
      autoReplyPlatform: autoReplyPlatform ?? this.autoReplyPlatform,
      autoReplyExecutionTarget: autoReplyExecutionTarget ?? this.autoReplyExecutionTarget,
      autoReplyTargetUrls: clearAutoReplyTargetUrls ? null : (autoReplyTargetUrls ?? this.autoReplyTargetUrls),
      autoReplyPrompt: clearAutoReplyPrompt ? null : (autoReplyPrompt ?? this.autoReplyPrompt),
      autoReplyTemplates: clearAutoReplyTemplates ? null : (autoReplyTemplates ?? this.autoReplyTemplates),
      autoReplySkipKeywords: clearAutoReplySkipKeywords ? null : (autoReplySkipKeywords ?? this.autoReplySkipKeywords),
      autoReplyIntervalMinutes: (autoReplyIntervalMinutes ?? this.autoReplyIntervalMinutes).clamp(1, 1440),
      autoReplyMaxPerRun: (autoReplyMaxPerRun ?? this.autoReplyMaxPerRun).clamp(1, 50),
      autoPostVideoEnabled: autoPostVideoEnabled ?? this.autoPostVideoEnabled,
      videoWatchFolder: clearVideoWatchFolder ? null : (videoWatchFolder ?? this.videoWatchFolder),
      autoPostVideoPlatform: autoPostVideoPlatform ?? this.autoPostVideoPlatform,
      autoPostVideoExecutionTarget: autoPostVideoExecutionTarget ?? this.autoPostVideoExecutionTarget,
      autoPostVideoCaptionTemplate: clearAutoPostVideoCaptionTemplate
          ? null
          : (autoPostVideoCaptionTemplate ?? this.autoPostVideoCaptionTemplate),
      autoPostVideoMoveDone: autoPostVideoMoveDone ?? this.autoPostVideoMoveDone,
    );
  }

  Map<String, dynamic> toJson() => {
    'ip': ip,
    'entry_key': entryKey,
    'name': name,
    'age': age,
    'gender': gender,
    'bio': bio,
    'avatar_prompt': avatarPrompt,
    'avatar_url': avatarUrl,
    'external_device_address': externalDeviceAddress,
    'use_external_device': useExternalDevice ? 1 : 0,
    'avd_name': avdName,
    'device_type': deviceType,
    'agent_info': agentInfo,
    'email': email,
    'phone_number': phoneNumber,
    'auto_sync_phone_to_device': autoSyncPhoneToDevice ? 1 : 0,
    'sms_order_id': smsOrderId,
    'device_resolution': deviceResolution,
    'automation_macros': automationMacros,
    'browser_profile_id': browserProfileId,
    'browser_profile_name': browserProfileName,
    'auto_run_smart_clicker': autoRunSmartClicker ? 1 : 0,
    'clicker_scenario_name': clickerScenarioName,
    'clicker_backup_path': clickerBackupPath,
    'clicker_target_app_or_url': clickerTargetAppOrUrl,
    'clicker_hide_menu': clickerHideMenu ? 1 : 0,
    'auto_reply_comment_enabled': autoReplyCommentEnabled ? 1 : 0,
    'auto_reply_mode': autoReplyMode,
    'auto_reply_platform': autoReplyPlatform,
    'auto_reply_execution_target': autoReplyExecutionTarget,
    'auto_reply_target_urls': autoReplyTargetUrls,
    'auto_reply_prompt': autoReplyPrompt,
    'auto_reply_templates': autoReplyTemplates,
    'auto_reply_skip_keywords': autoReplySkipKeywords,
    'auto_reply_interval_minutes': autoReplyIntervalMinutes,
    'auto_reply_max_per_run': autoReplyMaxPerRun,
    'auto_post_video_enabled': autoPostVideoEnabled ? 1 : 0,
    'video_watch_folder': videoWatchFolder,
    'auto_post_video_platform': autoPostVideoPlatform,
    'auto_post_video_execution_target': autoPostVideoExecutionTarget,
    'auto_post_video_caption_template': autoPostVideoCaptionTemplate,
    'auto_post_video_move_done': autoPostVideoMoveDone ? 1 : 0,
  };

  factory PersonaProfile.fromJson(Map<String, dynamic> json) {
    Map<String, dynamic>? parsedMacros;
    if (json['automation_macros'] is Map) {
      parsedMacros = Map<String, dynamic>.from(json['automation_macros'] as Map);
    }

    final rawBrowserProfileId = json['browser_profile_id']?.toString().trim();
    final rawBrowserProfileName = json['browser_profile_name']?.toString().trim();
    final rawAutoRunClicker = json['auto_run_smart_clicker'];
    final autoRunClicker = rawAutoRunClicker == null
        ? true
        : (rawAutoRunClicker == 1 || rawAutoRunClicker == true || rawAutoRunClicker.toString().toLowerCase() == 'true');
    final rawClickerScenario = json['clicker_scenario_name']?.toString().trim();
    final rawClickerBackup = json['clicker_backup_path']?.toString().trim();
    final rawClickerTarget = json['clicker_target_app_or_url']?.toString().trim();
    final rawClickerHideMenu = json['clicker_hide_menu'];
    final clickerHideMenu = rawClickerHideMenu == 1 ||
        rawClickerHideMenu == true ||
        rawClickerHideMenu?.toString().toLowerCase() == 'true';

    final rawAutoReplyEnabled = json['auto_reply_comment_enabled'];
    final autoReplyEnabled = rawAutoReplyEnabled == 1 ||
        rawAutoReplyEnabled == true ||
        rawAutoReplyEnabled?.toString().toLowerCase() == 'true';
    final rawReplyMode = json['auto_reply_mode']?.toString().trim().toLowerCase();
    final replyMode = (rawReplyMode == 'template' || rawReplyMode == 'hybrid' || rawReplyMode == 'ai')
        ? rawReplyMode!
        : 'ai';
    final rawReplyPlatform = json['auto_reply_platform']?.toString().trim().toLowerCase();
    final replyPlatform = (rawReplyPlatform == 'facebook' ||
            rawReplyPlatform == 'tiktok' ||
            rawReplyPlatform == 'youtube' ||
            rawReplyPlatform == 'instagram' ||
            rawReplyPlatform == 'auto')
        ? rawReplyPlatform!
        : 'auto';
    final rawReplyTarget = json['auto_reply_execution_target']?.toString().trim().toLowerCase();
    final replyTarget = (rawReplyTarget == 'browser' || rawReplyTarget == 'device' || rawReplyTarget == 'auto')
        ? rawReplyTarget!
        : 'auto';
    final rawReplyUrls = json['auto_reply_target_urls']?.toString().trim();
    final rawReplyPrompt = json['auto_reply_prompt']?.toString().trim();
    final rawReplyTemplates = json['auto_reply_templates']?.toString().trim();
    final rawReplySkip = json['auto_reply_skip_keywords']?.toString().trim();
    final rawInterval = json['auto_reply_interval_minutes'];
    final intervalMinutes = ((rawInterval is num)
            ? rawInterval.toInt()
            : (int.tryParse(rawInterval?.toString() ?? '') ?? 5))
        .clamp(1, 1440);
    final rawMaxPerRun = json['auto_reply_max_per_run'];
    final maxPerRun = ((rawMaxPerRun is num)
            ? rawMaxPerRun.toInt()
            : (int.tryParse(rawMaxPerRun?.toString() ?? '') ?? 5))
        .clamp(1, 50);

    final rawAutoPostEnabled = json['auto_post_video_enabled'];
    final autoPostEnabled = rawAutoPostEnabled == null
        ? true
        : (rawAutoPostEnabled == 1 ||
            rawAutoPostEnabled == true ||
            rawAutoPostEnabled.toString().toLowerCase() == 'true');
    final rawWatchFolder = json['video_watch_folder']?.toString().trim();
    final rawPostPlatform = json['auto_post_video_platform']?.toString().trim().toLowerCase();
    final postPlatform = (rawPostPlatform == 'facebook' ||
            rawPostPlatform == 'tiktok' ||
            rawPostPlatform == 'youtube' ||
            rawPostPlatform == 'instagram')
        ? rawPostPlatform!
        : 'facebook';
    final rawPostTarget = json['auto_post_video_execution_target']?.toString().trim().toLowerCase();
    final postTarget = (rawPostTarget == 'device' || rawPostTarget == 'browser' || rawPostTarget == 'auto')
        ? rawPostTarget!
        : 'auto';
    final rawPostCaption = json['auto_post_video_caption_template']?.toString().trim();
    final rawMoveDone = json['auto_post_video_move_done'];
    final postMoveDone = rawMoveDone == null
        ? true
        : (rawMoveDone == 1 || rawMoveDone == true || rawMoveDone.toString().toLowerCase() == 'true');

    return PersonaProfile(
      ip: json['ip']?.toString() ?? '',
      entryKey: json['entry_key']?.toString(),
      name: json['name']?.toString() ?? '',
      age: (json['age'] is num) ? (json['age'] as num).toInt() : (int.tryParse(json['age']?.toString() ?? '') ?? 25),
      gender: json['gender']?.toString() ?? 'Nam',
      bio: json['bio']?.toString() ?? '',
      avatarPrompt: json['avatar_prompt']?.toString() ?? json['avatarPrompt']?.toString() ?? '',
      avatarUrl: json['avatar_url']?.toString() ?? json['avatarUrl']?.toString(),
      externalDeviceAddress: json['external_device_address']?.toString(),
      useExternalDevice: json['use_external_device'] == 1 || json['use_external_device'] == true,
      avdName: json['avd_name']?.toString(),
      deviceType: json['device_type']?.toString() ?? 'mobile',
      agentInfo: json['agent_info']?.toString(),
      email: json['email']?.toString(),
      phoneNumber: json['phone_number']?.toString(),
      autoSyncPhoneToDevice: json['auto_sync_phone_to_device'] == 1 || json['auto_sync_phone_to_device'] == true,
      smsOrderId: json['sms_order_id']?.toString(),
      deviceResolution: json['device_resolution']?.toString(),
      automationMacros: parsedMacros,
      browserProfileId: (rawBrowserProfileId != null && rawBrowserProfileId.isNotEmpty) ? rawBrowserProfileId : null,
      browserProfileName: (rawBrowserProfileName != null && rawBrowserProfileName.isNotEmpty) ? rawBrowserProfileName : null,
      autoRunSmartClicker: autoRunClicker,
      clickerScenarioName: (rawClickerScenario != null && rawClickerScenario.isNotEmpty) ? rawClickerScenario : null,
      clickerBackupPath: (rawClickerBackup != null && rawClickerBackup.isNotEmpty) ? rawClickerBackup : null,
      clickerTargetAppOrUrl: (rawClickerTarget != null && rawClickerTarget.isNotEmpty) ? rawClickerTarget : null,
      clickerHideMenu: clickerHideMenu,
      autoReplyCommentEnabled: autoReplyEnabled,
      autoReplyMode: replyMode,
      autoReplyPlatform: replyPlatform,
      autoReplyExecutionTarget: replyTarget,
      autoReplyTargetUrls: (rawReplyUrls != null && rawReplyUrls.isNotEmpty) ? rawReplyUrls : null,
      autoReplyPrompt: (rawReplyPrompt != null && rawReplyPrompt.isNotEmpty) ? rawReplyPrompt : null,
      autoReplyTemplates: (rawReplyTemplates != null && rawReplyTemplates.isNotEmpty) ? rawReplyTemplates : null,
      autoReplySkipKeywords: (rawReplySkip != null && rawReplySkip.isNotEmpty) ? rawReplySkip : null,
      autoReplyIntervalMinutes: intervalMinutes,
      autoReplyMaxPerRun: maxPerRun,
      autoPostVideoEnabled: autoPostEnabled,
      videoWatchFolder: (rawWatchFolder != null && rawWatchFolder.isNotEmpty) ? rawWatchFolder : null,
      autoPostVideoPlatform: postPlatform,
      autoPostVideoExecutionTarget: postTarget,
      autoPostVideoCaptionTemplate: (rawPostCaption != null && rawPostCaption.isNotEmpty) ? rawPostCaption : null,
      autoPostVideoMoveDone: postMoveDone,
    );
  }
}
