import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import '../../models/attachment_item.dart';
import '../../models/chat_message.dart';
import '../../models/chat_session.dart';
import '../../models/clicker_knowledge_model.dart';
import '../../models/comment_reply_log_model.dart';
import '../../models/persona_profile_model.dart';
import '../../models/schedule_task_model.dart';
import '../../models/video_upload_log_model.dart';
import 'encryption_service.dart';
import 'storage_service.dart';

class DatabaseService {
  static final DatabaseService _instance = DatabaseService._internal();
  factory DatabaseService() => _instance;
  DatabaseService._internal();

  Database? _db;
  final EncryptionService _enc = EncryptionService();
  String? _resolvedPath;
  String? _currentUserKey;
  Future<void> _opChain = Future.value();

  String? get resolvedPath => _resolvedPath;
  String? get currentUserKey => _currentUserKey;

  Future<T> _synchronized<T>(Future<T> Function() action) {
    final prev = _opChain;
    final completer = Completer<void>();
    _opChain = completer.future;
    return prev.then((_) => action()).whenComplete(() {
      if (!completer.isCompleted) {
        completer.complete();
      }
    });
  }

  static String resolveDefaultDataDir() {
    final userProfile = Platform.environment['USERPROFILE']?.trim();
    final homeEnv = Platform.environment['HOME']?.trim();
    final appDataEnv = Platform.environment['APPDATA']?.trim();
    final homeDir = (userProfile != null && userProfile.isNotEmpty)
        ? userProfile
        : ((homeEnv != null && homeEnv.isNotEmpty)
            ? homeEnv
            : ((appDataEnv != null && appDataEnv.isNotEmpty) ? appDataEnv : Directory.systemTemp.path));
    return p.join(homeDir, '.agent_mxh_auto');
  }

  /// Kiểm tra xem một userKey có sẵn dữ liệu (DB / personas JSON / config JSON) trên đĩa hay không
  static bool hasUserDataOnDisk(String userKey) {
    final k = userKey.trim();
    if (k.isEmpty) return false;
    final dataDir = resolveDefaultDataDir();
    final dbFile = File(p.join(dataDir, 'chat_history_$k.db'));
    final personasFile = File(p.join(dataDir, 'personas_$k.json'));
    final cfgFile = File(p.join(dataDir, 'config_$k.json'));
    return dbFile.existsSync() || personasFile.existsSync() || cfgFile.existsSync();
  }

  /// Đóng kết nối DB hiện tại khi đăng xuất mà không mở/tạo file DB dùng chung toàn cục
  Future<void> closeForLogout() {
    return _synchronized(() async {
      _currentUserKey = '';
      if (_db != null && _db!.isOpen) {
        try {
          await _db!.close();
        } catch (_) {}
      }
      _db = null;
      _resolvedPath = null;
    });
  }

  Future<void> switchUser(String userKey) {
    return _synchronized(() async {
      final sanitized = userKey.trim().isEmpty
          ? ''
          : (userKey.contains('@') ? StorageService.sanitizeUserKey(userKey) : userKey.trim().toLowerCase());
      if (sanitized.isEmpty) {
        _currentUserKey = '';
        if (_db != null && _db!.isOpen) {
          try {
            await _db!.close();
          } catch (_) {}
        }
        _db = null;
        _resolvedPath = null;
        return;
      }
      if (_currentUserKey == sanitized && _db != null && _db!.isOpen) return;
      _currentUserKey = sanitized;
      if (_db != null && _db!.isOpen) {
        try {
          await _db!.close();
        } catch (_) {}
        _db = null;
      }
      _resolvedPath = null;
      await _initLocked(userKey: _currentUserKey);
    });
  }

  Future<void> init({String? userKey}) {
    return _synchronized(() => _initLocked(userKey: userKey));
  }

  Future<void> _initLocked({String? userKey}) async {
    if (userKey != null && userKey.trim().isNotEmpty) {
      final sanitized = userKey.contains('@')
          ? StorageService.sanitizeUserKey(userKey)
          : userKey.trim().toLowerCase();
      if (_currentUserKey != sanitized && _db != null && _db!.isOpen) {
        try {
          await _db!.close();
        } catch (_) {}
        _db = null;
      }
      _currentUserKey = sanitized;
    } else if (_currentUserKey == null || _currentUserKey!.isEmpty) {
      final storedKey = await StorageService().getUserKey();
      if (storedKey.isNotEmpty) {
        _currentUserKey = storedKey;
      }
    }

    if (_db != null && _db!.isOpen) return;

    if (Platform.isLinux || Platform.isWindows || Platform.isMacOS) {
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
    }

    _resolvedPath = await _resolveDbPath(userKey: _currentUserKey);
    _db = await openDatabase(
      _resolvedPath!,
      version: 1,
      onCreate: (db, version) async {
        await db.execute('''
          CREATE TABLE IF NOT EXISTS chat_sessions (
            id TEXT PRIMARY KEY,
            title TEXT NOT NULL,
            is_pinned INTEGER DEFAULT 0,
            created_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
            updated_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP
          )
        ''');
        await db.execute('''
          CREATE TABLE IF NOT EXISTS chat_messages (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            session_id TEXT DEFAULT 'default',
            role TEXT NOT NULL,
            content TEXT NOT NULL,
            attachments_json TEXT,
            tool_calls_json TEXT,
            model TEXT,
            created_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP
          )
        ''');
        await db.execute('''
          CREATE TABLE IF NOT EXISTS persona_profiles (
            entry_key TEXT PRIMARY KEY,
            ip TEXT NOT NULL,
            name TEXT NOT NULL,
            age INTEGER DEFAULT 25,
            gender TEXT DEFAULT 'Nam',
            bio TEXT,
            avatar_prompt TEXT,
            external_device_address TEXT,
            use_external_device INTEGER DEFAULT 0,
            browser_profile_id TEXT,
            browser_profile_name TEXT,
            updated_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP
          )
        ''');
      },
    );

    // Đảm bảo bảng persona_profiles tồn tại nếu DB đã tạo từ trước
    await _db!.execute('''
      CREATE TABLE IF NOT EXISTS persona_profiles (
        entry_key TEXT PRIMARY KEY,
        ip TEXT NOT NULL,
        name TEXT NOT NULL,
        age INTEGER DEFAULT 25,
        gender TEXT DEFAULT 'Nam',
        bio TEXT,
        avatar_prompt TEXT,
        external_device_address TEXT,
        use_external_device INTEGER DEFAULT 0,
        browser_profile_id TEXT,
        browser_profile_name TEXT,
        updated_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP
      )
    ''');

    // Bảng quản lý kế hoạch lịch trình (Calendar schedule tasks)
    await _db!.execute('''
      CREATE TABLE IF NOT EXISTS schedule_tasks (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        title TEXT NOT NULL,
        task_type TEXT NOT NULL,
        execution_mode TEXT DEFAULT 'device',
        target_url TEXT NOT NULL,
        target_type TEXT DEFAULT 'post',
        actions TEXT DEFAULT '',
        max_items INTEGER DEFAULT 1,
        selection_strategy TEXT DEFAULT 'latest',
        recurrence_rule TEXT DEFAULT 'once',
        comment_style TEXT DEFAULT 'ai_contextual',
        comment_content TEXT,
        clicker_scenario_name TEXT,
        clicker_scenario_type TEXT DEFAULT 'auto',
        clicker_backup_path TEXT,
        clicker_duration_seconds INTEGER DEFAULT 120,
        clicker_broadcast_action TEXT,
        clicker_hide_menu INTEGER DEFAULT 0,
        persona_ips TEXT NOT NULL,
        completed_ips TEXT DEFAULT '',
        failed_ips TEXT DEFAULT '',
        scheduled_time TEXT NOT NULL,
        status TEXT DEFAULT 'pending',
        result_note TEXT,
        retry_count INTEGER DEFAULT 0,
        max_retries INTEGER DEFAULT 3,
        next_retry_at TEXT,
        started_at TEXT,
        completed_at TEXT,
        created_at TEXT DEFAULT CURRENT_TIMESTAMP
      )
    ''');

    // Migration: Thêm cột nếu bảng cũ chưa có
    try {
      await _db!.execute("ALTER TABLE schedule_tasks ADD COLUMN execution_mode TEXT DEFAULT 'device'");
    } catch (_) {}
    try {
      await _db!.execute("ALTER TABLE schedule_tasks ADD COLUMN target_type TEXT DEFAULT 'post'");
    } catch (_) {}
    try {
      await _db!.execute("ALTER TABLE schedule_tasks ADD COLUMN actions TEXT DEFAULT ''");
    } catch (_) {}
    try {
      await _db!.execute('ALTER TABLE schedule_tasks ADD COLUMN max_items INTEGER DEFAULT 1');
    } catch (_) {}
    try {
      await _db!.execute("ALTER TABLE schedule_tasks ADD COLUMN selection_strategy TEXT DEFAULT 'latest'");
    } catch (_) {}
    try {
      await _db!.execute("ALTER TABLE schedule_tasks ADD COLUMN recurrence_rule TEXT DEFAULT 'once'");
    } catch (_) {}
    try {
      await _db!.execute("ALTER TABLE schedule_tasks ADD COLUMN comment_style TEXT DEFAULT 'ai_contextual'");
    } catch (_) {}
    try {
      await _db!.execute('ALTER TABLE schedule_tasks ADD COLUMN clicker_scenario_name TEXT');
    } catch (_) {}
    try {
      await _db!.execute("ALTER TABLE schedule_tasks ADD COLUMN clicker_scenario_type TEXT DEFAULT 'auto'");
    } catch (_) {}
    try {
      await _db!.execute('ALTER TABLE schedule_tasks ADD COLUMN clicker_backup_path TEXT');
    } catch (_) {}
    try {
      await _db!.execute('ALTER TABLE schedule_tasks ADD COLUMN clicker_duration_seconds INTEGER DEFAULT 120');
    } catch (_) {}
    try {
      await _db!.execute('ALTER TABLE schedule_tasks ADD COLUMN clicker_broadcast_action TEXT');
    } catch (_) {}
    try {
      await _db!.execute('ALTER TABLE schedule_tasks ADD COLUMN clicker_hide_menu INTEGER DEFAULT 0');
    } catch (_) {}
    try {
      await _db!.execute("ALTER TABLE schedule_tasks ADD COLUMN completed_ips TEXT DEFAULT ''");
    } catch (_) {}
    try {
      await _db!.execute("ALTER TABLE schedule_tasks ADD COLUMN failed_ips TEXT DEFAULT ''");
    } catch (_) {}
    try {
      await _db!.execute('ALTER TABLE schedule_tasks ADD COLUMN retry_count INTEGER DEFAULT 0');
    } catch (_) {}
    try {
      await _db!.execute('ALTER TABLE schedule_tasks ADD COLUMN max_retries INTEGER DEFAULT 3');
    } catch (_) {}
    try {
      await _db!.execute('ALTER TABLE schedule_tasks ADD COLUMN next_retry_at TEXT');
    } catch (_) {}
    try {
      await _db!.execute('ALTER TABLE schedule_tasks ADD COLUMN started_at TEXT');
    } catch (_) {}
    try {
      await _db!.execute('ALTER TABLE persona_profiles ADD COLUMN external_device_address TEXT');
    } catch (_) {}
    try {
      await _db!.execute('ALTER TABLE persona_profiles ADD COLUMN use_external_device INTEGER DEFAULT 0');
    } catch (_) {}
    try {
      await _db!.execute('ALTER TABLE persona_profiles ADD COLUMN avatar_url TEXT');
    } catch (_) {}
    try {
      await _db!.execute('ALTER TABLE persona_profiles ADD COLUMN avd_name TEXT');
    } catch (_) {}
    try {
      await _db!.execute("ALTER TABLE persona_profiles ADD COLUMN device_type TEXT DEFAULT 'mobile'");
    } catch (_) {}
    try {
      await _db!.execute('ALTER TABLE persona_profiles ADD COLUMN auto_run_smart_clicker INTEGER DEFAULT 1');
    } catch (_) {}
    try {
      await _db!.execute('ALTER TABLE persona_profiles ADD COLUMN clicker_scenario_name TEXT');
    } catch (_) {}
    try {
      await _db!.execute('ALTER TABLE persona_profiles ADD COLUMN clicker_backup_path TEXT');
    } catch (_) {}
    try {
      await _db!.execute('ALTER TABLE persona_profiles ADD COLUMN clicker_target_app_or_url TEXT');
    } catch (_) {}
    try {
      await _db!.execute('ALTER TABLE persona_profiles ADD COLUMN clicker_hide_menu INTEGER DEFAULT 0');
    } catch (_) {}
    try {
      await _db!.execute('ALTER TABLE persona_profiles ADD COLUMN auto_reply_comment_enabled INTEGER DEFAULT 0');
    } catch (_) {}
    try {
      await _db!.execute("ALTER TABLE persona_profiles ADD COLUMN auto_reply_mode TEXT DEFAULT 'ai'");
    } catch (_) {}
    try {
      await _db!.execute("ALTER TABLE persona_profiles ADD COLUMN auto_reply_platform TEXT DEFAULT 'auto'");
    } catch (_) {}
    try {
      await _db!.execute("ALTER TABLE persona_profiles ADD COLUMN auto_reply_execution_target TEXT DEFAULT 'auto'");
    } catch (_) {}
    try {
      await _db!.execute('ALTER TABLE persona_profiles ADD COLUMN auto_reply_target_urls TEXT');
    } catch (_) {}
    try {
      await _db!.execute('ALTER TABLE persona_profiles ADD COLUMN auto_reply_prompt TEXT');
    } catch (_) {}
    try {
      await _db!.execute('ALTER TABLE persona_profiles ADD COLUMN auto_reply_templates TEXT');
    } catch (_) {}
    try {
      await _db!.execute('ALTER TABLE persona_profiles ADD COLUMN auto_reply_skip_keywords TEXT');
    } catch (_) {}
    try {
      await _db!.execute('ALTER TABLE persona_profiles ADD COLUMN auto_reply_interval_minutes INTEGER DEFAULT 5');
    } catch (_) {}
    try {
      await _db!.execute('ALTER TABLE persona_profiles ADD COLUMN auto_reply_max_per_run INTEGER DEFAULT 5');
    } catch (_) {}
    try {
      await _db!.execute('ALTER TABLE persona_profiles ADD COLUMN auto_post_video_enabled INTEGER DEFAULT 1');
    } catch (_) {}
    try {
      await _db!.execute('ALTER TABLE persona_profiles ADD COLUMN video_watch_folder TEXT');
    } catch (_) {}
    try {
      await _db!.execute("ALTER TABLE persona_profiles ADD COLUMN auto_post_video_platform TEXT DEFAULT 'facebook'");
    } catch (_) {}
    try {
      await _db!.execute("ALTER TABLE persona_profiles ADD COLUMN auto_post_video_execution_target TEXT DEFAULT 'auto'");
    } catch (_) {}
    try {
      await _db!.execute('ALTER TABLE persona_profiles ADD COLUMN auto_post_video_caption_template TEXT');
    } catch (_) {}
    try {
      await _db!.execute('ALTER TABLE persona_profiles ADD COLUMN auto_post_video_move_done INTEGER DEFAULT 1');
    } catch (_) {}

    // Đánh dấu các migration chạy một lần để nâng cấp profile cũ (v1.3.6/v1.3.7) sang mặc định bật thư mục thả video
    await _db!.execute('''
      CREATE TABLE IF NOT EXISTS app_migrations (
        migration_key TEXT PRIMARY KEY,
        applied_at TEXT DEFAULT CURRENT_TIMESTAMP
      )
    ''');
    try {
      const migKey = 'auto_video_watch_default_v138';
      final migRows = await _db!.query(
        'app_migrations',
        where: 'migration_key = ?',
        whereArgs: [migKey],
        limit: 1,
      );
      if (migRows.isEmpty) {
        await _db!.execute(
          'UPDATE persona_profiles SET auto_post_video_enabled = 1 WHERE (video_watch_folder IS NULL OR video_watch_folder = "") AND (auto_post_video_enabled IS NULL OR auto_post_video_enabled = 0)',
        );
        await _db!.insert(
          'app_migrations',
          {'migration_key': migKey},
          conflictAlgorithm: ConflictAlgorithm.ignore,
        );
      }
    } catch (_) {}

    // Bảng lưu lịch sử & chống trùng cho tính năng tự động đăng video từ thư mục theo từng profile
    await _db!.execute('''
      CREATE TABLE IF NOT EXISTS video_upload_logs (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        persona_key TEXT NOT NULL,
        persona_name TEXT NOT NULL,
        platform TEXT DEFAULT 'facebook',
        execution_mode TEXT DEFAULT 'device',
        file_path TEXT NOT NULL,
        file_name TEXT NOT NULL,
        file_fingerprint TEXT NOT NULL,
        caption TEXT DEFAULT '',
        status TEXT NOT NULL,
        evidence TEXT,
        error_note TEXT,
        created_at TEXT DEFAULT CURRENT_TIMESTAMP
      )
    ''');
    try {
      await _db!.execute(
        'CREATE INDEX IF NOT EXISTS idx_video_upload_persona_fp ON video_upload_logs(persona_key, file_fingerprint)',
      );
    } catch (_) {}

    // Bảng lưu lịch sử & chống trùng cho tính năng tự động trả lời bình luận theo từng profile
    await _db!.execute('''
      CREATE TABLE IF NOT EXISTS comment_reply_logs (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        persona_key TEXT NOT NULL,
        persona_name TEXT NOT NULL,
        platform TEXT DEFAULT 'facebook',
        execution_mode TEXT DEFAULT 'browser',
        target_url TEXT DEFAULT '',
        comment_fingerprint TEXT NOT NULL,
        comment_author TEXT DEFAULT '',
        comment_text TEXT NOT NULL,
        reply_text TEXT DEFAULT '',
        status TEXT NOT NULL,
        error_note TEXT,
        created_at TEXT DEFAULT CURRENT_TIMESTAMP
      )
    ''');
    try {
      await _db!.execute(
        'CREATE INDEX IF NOT EXISTS idx_comment_reply_persona_fp ON comment_reply_logs(persona_key, comment_fingerprint)',
      );
    } catch (_) {}

    // Bảng lưu kho tri thức & kịch bản Smart-AutoClicker đã tự học theo từng phần mềm/độ phân giải
    await _db!.execute('''
      CREATE TABLE IF NOT EXISTS clicker_learned_knowledge (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        platform TEXT NOT NULL,
        package_name TEXT NOT NULL,
        screen_resolution TEXT NOT NULL,
        ui_language TEXT DEFAULT 'unknown',
        scenario_name TEXT NOT NULL,
        scenario_zip_path TEXT NOT NULL,
        learned_elements_json TEXT DEFAULT '[]',
        device_serial TEXT,
        persona_key TEXT,
        usage_count INTEGER DEFAULT 0,
        success_count INTEGER DEFAULT 0,
        last_used_at TEXT,
        created_at TEXT DEFAULT CURRENT_TIMESTAMP,
        updated_at TEXT DEFAULT CURRENT_TIMESTAMP
      )
    ''');

    // Bảng lưu nhật ký mọi hoạt động đã học và đã làm của Smart-AutoClicker trên các phần mềm
    await _db!.execute('''
      CREATE TABLE IF NOT EXISTS clicker_activity_logs (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        persona_key TEXT,
        persona_name TEXT,
        device_serial TEXT NOT NULL,
        platform TEXT NOT NULL,
        package_name TEXT NOT NULL,
        scenario_name TEXT NOT NULL,
        action_type TEXT NOT NULL,
        status TEXT NOT NULL,
        duration_seconds INTEGER DEFAULT 0,
        summary TEXT NOT NULL,
        metadata_json TEXT,
        created_at TEXT DEFAULT CURRENT_TIMESTAMP
      )
    ''');
    try {
      await _db!.execute('ALTER TABLE persona_profiles ADD COLUMN agent_info TEXT');
    } catch (_) {}
    try {
      await _db!.execute('ALTER TABLE persona_profiles ADD COLUMN email TEXT');
    } catch (_) {}
    try {
      await _db!.execute('ALTER TABLE persona_profiles ADD COLUMN phone_number TEXT');
    } catch (_) {}
    try {
      await _db!.execute('ALTER TABLE persona_profiles ADD COLUMN auto_sync_phone_to_device INTEGER DEFAULT 0');
    } catch (_) {}
    try {
      await _db!.execute('ALTER TABLE persona_profiles ADD COLUMN sms_order_id TEXT');
    } catch (_) {}
    try {
      await _db!.execute('ALTER TABLE persona_profiles ADD COLUMN device_resolution TEXT');
    } catch (_) {}
    try {
      await _db!.execute('ALTER TABLE persona_profiles ADD COLUMN automation_macros_json TEXT');
    } catch (_) {}
    try {
      await _db!.execute("ALTER TABLE persona_profiles ADD COLUMN entry_key TEXT");
    } catch (_) {}
    try {
      await _db!.execute('ALTER TABLE persona_profiles ADD COLUMN browser_profile_id TEXT');
    } catch (_) {}
    try {
      await _db!.execute('ALTER TABLE persona_profiles ADD COLUMN browser_profile_name TEXT');
    } catch (_) {}
    try {
      await _db!.execute('ALTER TABLE chat_sessions ADD COLUMN cli_conv_id TEXT');
    } catch (_) {}

    // Migration da nhan vat: chuyen PRIMARY KEY tu ip sang entry_key
    // de ho tro nhieu nhan vat cung 1 IP. Chay 1 lan khi phat hien bang cu.
    try {
      final tblRows = await _db!.rawQuery(
          "SELECT sql FROM sqlite_master WHERE type = 'table' AND name = 'persona_profiles'");
      final tblSql = tblRows.isNotEmpty
          ? (tblRows.first['sql']?.toString() ?? '')
          : '';
      if (tblSql.contains('ip TEXT PRIMARY KEY')) {
        await _db!.execute('ALTER TABLE persona_profiles RENAME TO persona_profiles_old');
        await _db!.execute('''
          CREATE TABLE IF NOT EXISTS persona_profiles (
            entry_key TEXT PRIMARY KEY,
            ip TEXT NOT NULL,
            name TEXT NOT NULL,
            age INTEGER DEFAULT 25,
            gender TEXT DEFAULT 'Nam',
            bio TEXT,
            avatar_prompt TEXT,
            avatar_url TEXT,
            external_device_address TEXT,
            use_external_device INTEGER DEFAULT 0,
            avd_name TEXT,
            device_type TEXT DEFAULT 'mobile',
            agent_info TEXT,
            email TEXT,
            phone_number TEXT,
            auto_sync_phone_to_device INTEGER DEFAULT 0,
            sms_order_id TEXT,
            device_resolution TEXT,
            automation_macros_json TEXT,
            browser_profile_id TEXT,
            browser_profile_name TEXT,
            updated_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP
          )
        ''');
        await _db!.execute('''
          INSERT OR REPLACE INTO persona_profiles
            (entry_key, ip, name, age, gender, bio, avatar_prompt, avatar_url,
             external_device_address, use_external_device, avd_name, device_type,
             agent_info, email, phone_number, auto_sync_phone_to_device,
             sms_order_id, device_resolution, automation_macros_json,
             browser_profile_id, browser_profile_name, updated_at)
          SELECT COALESCE(entry_key, ip), ip, name, age, gender, bio, avatar_prompt, avatar_url,
             external_device_address, use_external_device, avd_name, device_type,
             agent_info, email, phone_number, auto_sync_phone_to_device,
             sms_order_id, device_resolution, automation_macros_json,
             browser_profile_id, browser_profile_name, updated_at
          FROM persona_profiles_old
        ''');
        await _db!.execute('DROP TABLE IF EXISTS persona_profiles_old');
      }
    } catch (_) {}
  }

  Future<String> _resolveDbPath({String? userKey}) async {
    final key = userKey ?? _currentUserKey ?? await StorageService().getUserKey();
    final dbFileName = key.isNotEmpty ? 'chat_history_$key.db' : 'chat_history.db';

    if (Platform.isLinux || Platform.isWindows || Platform.isMacOS) {
      final execDir = p.dirname(Platform.resolvedExecutable);
      final currentDir = Directory.current.path;
      final userProfile = Platform.environment['USERPROFILE']?.trim();
      final homeEnv = Platform.environment['HOME']?.trim();
      final appDataEnv = Platform.environment['APPDATA']?.trim();
      final homeDir = (userProfile != null && userProfile.isNotEmpty)
          ? userProfile
          : ((homeEnv != null && homeEnv.isNotEmpty)
              ? homeEnv
              : ((appDataEnv != null && appDataEnv.isNotEmpty) ? appDataEnv : Directory.systemTemp.path));

      final candidates = [
        p.join(currentDir, dbFileName),
        p.join(currentDir, '..', dbFileName),
        p.join(currentDir, '..', '..', dbFileName),
        p.join(currentDir, '..', '..', '..', dbFileName),
        p.join(homeDir, '.agent_mxh_auto', dbFileName),
        p.join(homeDir, '.tadu_ai_agent', dbFileName),
        if (appDataEnv != null && appDataEnv.isNotEmpty) p.join(appDataEnv, 'AgentMXHAuto', dbFileName),
        p.join(execDir, dbFileName),
        p.join(execDir, '..', dbFileName),
        p.join(execDir, '..', '..', dbFileName),
        p.join(execDir, '..', '..', '..', dbFileName),
        p.join(execDir, '..', '..', '..', '..', dbFileName),
        p.join(execDir, '..', '..', '..', '..', '..', dbFileName),
        '/home/yenai/Documents/Projects/Typing/apps/plugins/agent-client-server/$dbFileName',
      ];

      for (final candidate in candidates) {
        if (File(candidate).existsSync()) {
          return p.normalize(candidate);
        }
      }

      // Luôn lưu trữ DB của user mới vào ~/.agent_mxh_auto/ (đảm bảo quyền ghi cả trên Windows/Linux/macOS)
      final homeDataDir = Directory(p.join(homeDir, '.agent_mxh_auto'));
      if (!homeDataDir.existsSync()) {
        try {
          homeDataDir.createSync(recursive: true);
        } catch (_) {}
      }
      return p.join(homeDataDir.path, dbFileName);
    }

    try {
      final appDocDir = await getApplicationDocumentsDirectory();
      final dir = Directory(appDocDir.path);
      if (!dir.existsSync()) dir.createSync(recursive: true);
      final targetPath = p.join(appDocDir.path, dbFileName);

      return targetPath;
    } catch (_) {
      return dbFileName;
    }
  }

  Future<Database> _getDb() async {
    await init();
    return _db!;
  }

  Future<List<ChatSessionModel>> getSessions() async {
    try {
      final db = await _getDb();
      final rows = await db.rawQuery(
        'SELECT id, title, is_pinned, created_at, updated_at FROM chat_sessions ORDER BY is_pinned DESC, updated_at DESC, id DESC',
      );

      if (rows.isEmpty) {
        final defaultId = 'default';
        final encTitle = _enc.encryptValue('Cuộc hội thoại mới');
        await db.insert('chat_sessions', {
          'id': defaultId,
          'title': encTitle,
          'is_pinned': 0,
          'created_at': DateTime.now().toIso8601String(),
          'updated_at': DateTime.now().toIso8601String(),
        });
        return [
          ChatSessionModel(
            id: defaultId,
            title: 'Cuộc hội thoại mới',
            isPinned: false,
          ),
        ];
      }

      final result = <ChatSessionModel>[];
      for (final row in rows) {
        final id = row['id']?.toString() ?? '';
        final rawTitle = row['title']?.toString() ?? '';
        final decTitle = _enc.decryptValue(rawTitle);

        // Count messages
        final countRows = await db.rawQuery(
          'SELECT COUNT(*) as count FROM chat_messages WHERE session_id = ?',
          [id],
        );
        final msgCount = (countRows.isNotEmpty && countRows.first['count'] != null)
            ? int.tryParse(countRows.first['count'].toString()) ?? 0
            : 0;

        result.add(
          ChatSessionModel(
            id: id,
            title: decTitle.isNotEmpty ? decTitle : 'Cuộc hội thoại',
            isPinned: row['is_pinned'] == 1 || row['is_pinned'] == true,
            createdAt: DateTime.tryParse(row['created_at']?.toString() ?? ''),
            updatedAt: DateTime.tryParse(row['updated_at']?.toString() ?? ''),
            messageCount: msgCount,
          ),
        );
      }
      return result;
    } catch (e) {
      return [];
    }
  }

  Future<ChatSessionModel> createSession({String? id, String title = 'Cuộc hội thoại mới'}) async {
    final db = await _getDb();
    final sessId = id ?? 's_${DateTime.now().millisecondsSinceEpoch.toRadixString(16)}';
    final encTitle = _enc.encryptValue(title);
    final now = DateTime.now().toIso8601String();

    await db.insert(
      'chat_sessions',
      {
        'id': sessId,
        'title': encTitle,
        'is_pinned': 0,
        'created_at': now,
        'updated_at': now,
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );

    return ChatSessionModel(
      id: sessId,
      title: title,
      isPinned: false,
      createdAt: DateTime.now(),
      updatedAt: DateTime.now(),
    );
  }

  Future<bool> updateSessionTitle(String id, String title) async {
    try {
      final db = await _getDb();
      final encTitle = _enc.encryptValue(title);
      final now = DateTime.now().toIso8601String();
      await db.update(
        'chat_sessions',
        {
          'title': encTitle,
          'updated_at': now,
        },
        where: 'id = ?',
        whereArgs: [id],
      );
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<bool> togglePinSession(String id, {bool? isPinned}) async {
    try {
      final db = await _getDb();
      int newPin = 1;
      if (isPinned != null) {
        newPin = isPinned ? 1 : 0;
      } else {
        final row = await db.query('chat_sessions', columns: ['is_pinned'], where: 'id = ?', whereArgs: [id]);
        if (row.isNotEmpty) {
          final current = row.first['is_pinned'];
          newPin = (current == 1) ? 0 : 1;
        }
      }
      await db.update('chat_sessions', {'is_pinned': newPin}, where: 'id = ?', whereArgs: [id]);
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<bool> deleteSession(String id) async {
    try {
      final db = await _getDb();
      await db.delete('chat_messages', where: 'session_id = ?', whereArgs: [id]);
      await db.delete('chat_sessions', where: 'id = ?', whereArgs: [id]);
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<String?> getCliConversationId(String sessionId) async {
    try {
      final db = await _getDb();
      final rows = await db.query(
        'chat_sessions',
        columns: ['cli_conv_id'],
        where: 'id = ?',
        whereArgs: [sessionId],
      );
      if (rows.isNotEmpty && rows.first['cli_conv_id'] != null) {
        final val = rows.first['cli_conv_id']?.toString().trim() ?? '';
        return val.isNotEmpty ? val : null;
      }
      return null;
    } catch (_) {
      return null;
    }
  }

  Future<void> setCliConversationId(String sessionId, String cliConvId) async {
    try {
      final db = await _getDb();
      await db.update(
        'chat_sessions',
        {'cli_conv_id': cliConvId.trim()},
        where: 'id = ?',
        whereArgs: [sessionId],
      );
    } catch (_) {}
  }

  Future<ChatHistoryResult> getMessages(
    String sessionId, {
    int limit = 50,
    int? beforeId,
  }) async {
    try {
      final db = await _getDb();
      String query = 'SELECT id, session_id, role, content, attachments_json, tool_calls_json, model, created_at FROM chat_messages WHERE session_id = ?';
      final args = <dynamic>[sessionId];

      if (beforeId != null && beforeId > 0) {
        query += ' AND id < ?';
        args.add(beforeId);
      }

      query += ' ORDER BY id DESC LIMIT ?';
      args.add(limit + 1);

      final rows = await db.rawQuery(query, args);
      final hasMore = rows.length > limit;
      final displayRows = hasMore ? rows.sublist(0, limit) : rows;

      final messages = <ChatMessageModel>[];
      int oldestId = 0;

      for (final r in displayRows.reversed) {
        final id = int.tryParse(r['id']?.toString() ?? '0') ?? 0;
        if (oldestId == 0 || (id > 0 && id < oldestId)) {
          oldestId = id;
        }

        final rawContent = r['content']?.toString() ?? '';
        final decContent = _enc.decryptValue(rawContent);

        final rawToolCalls = r['tool_calls_json']?.toString();
        List<ToolExecutionItem> toolExecs = [];
        if (rawToolCalls != null && rawToolCalls.isNotEmpty) {
          final decTools = _enc.decryptValue(rawToolCalls);
          try {
            final parsed = jsonDecode(decTools);
            if (parsed is List) {
              toolExecs = parsed
                  .whereType<Map<String, dynamic>>()
                  .map((e) => ToolExecutionItem.fromJson(e))
                  .toList();
            }
          } catch (_) {}
        }

        final rawAttachments = r['attachments_json']?.toString();
        List<AttachmentItem> attachments = [];
        if (rawAttachments != null && rawAttachments.isNotEmpty) {
          final decAtt = _enc.decryptValue(rawAttachments);
          try {
            final parsed = jsonDecode(decAtt);
            if (parsed is List) {
              attachments = parsed
                  .whereType<Map<String, dynamic>>()
                  .map((e) => AttachmentItem.fromJson(e))
                  .toList();
            }
          } catch (_) {}
        }

        messages.add(
          ChatMessageModel(
            id: id,
            sessionId: r['session_id']?.toString() ?? sessionId,
            role: r['role']?.toString() ?? 'assistant',
            content: decContent,
            model: r['model']?.toString() ?? 'glm-5.3',
            createdAt: DateTime.tryParse(r['created_at']?.toString() ?? ''),
            toolExecutions: toolExecs,
            attachments: attachments,
          ),
        );
      }

      return ChatHistoryResult(
        messages: messages,
        hasMore: hasMore,
        oldestId: oldestId,
      );
    } catch (e) {
      return ChatHistoryResult(messages: [], hasMore: false, oldestId: 0);
    }
  }

  Future<int> insertMessage(ChatMessageModel msg) async {
    try {
      final db = await _getDb();
      final encContent = _enc.encryptValue(msg.content);
      String? encTools;
      if (msg.toolExecutions.isNotEmpty) {
        final toolsJson = jsonEncode(msg.toolExecutions.map((e) => e.toJson()).toList());
        encTools = _enc.encryptValue(toolsJson);
      }
      String? encAttachments;
      if (msg.attachments.isNotEmpty) {
        final attJson = jsonEncode(msg.attachments.map((e) => e.toJson()).toList());
        encAttachments = _enc.encryptValue(attJson);
      }

      final id = await db.insert('chat_messages', {
        'session_id': msg.sessionId,
        'role': msg.role,
        'content': encContent,
        'attachments_json': encAttachments,
        'tool_calls_json': encTools,
        'model': msg.model,
        'created_at': msg.createdAt.toIso8601String(),
      });

      // Update session updated_at
      final now = DateTime.now().toIso8601String();
      await db.update(
        'chat_sessions',
        {'updated_at': now},
        where: 'id = ?',
        whereArgs: [msg.sessionId],
      );

      // Auto update title if session title is still default
      if (msg.role == 'user') {
        final sessRows = await db.query(
          'chat_sessions',
          columns: ['title'],
          where: 'id = ?',
          whereArgs: [msg.sessionId],
        );
        if (sessRows.isNotEmpty) {
          final curTitle = _enc.decryptValue(sessRows.first['title']);
          if (curTitle == 'Cuộc hội thoại mới' || curTitle.isEmpty) {
            String smartTitle = msg.content.trim().split('\n').first.trim();
            if (smartTitle.length > 60) {
              smartTitle = '${smartTitle.substring(0, 60)}...';
            }
            if (smartTitle.isNotEmpty) {
              await updateSessionTitle(msg.sessionId, smartTitle);
            }
          }
        }
      }

      return id;
    } catch (e) {
      return 0;
    }
  }

  Future<bool> clearChat(String sessionId) async {
    try {
      final db = await _getDb();
      await db.delete('chat_messages', where: 'session_id = ?', whereArgs: [sessionId]);
      return true;
    } catch (_) {
      return false;
    }
  }

  // ================= PERSONA PROFILES CRUD =================

  /// Lấy toàn bộ danh sách nhân vật đã lưu trong database local
  Future<Map<String, PersonaProfile>> getPersonaProfiles() async {
    try {
      final db = await _getDb();
      final rows = await db.query('persona_profiles');
      final result = <String, PersonaProfile>{};
      for (final r in rows) {
        final ip = r['ip']?.toString() ?? '';
        // Khóa lưu trữ là entryKey (ip cho nhân vật gốc, 'ip##n' cho nhân vật phụ cùng IP)
        final entryKey = r['entry_key']?.toString() ?? '';
        final storageKey = entryKey.isNotEmpty ? entryKey : ip;
        if (ip.isNotEmpty) {
          result[storageKey] = PersonaProfile(
            ip: ip,
            entryKey: storageKey,
            name: _enc.decryptValue(r['name']?.toString() ?? ''),
            age: (r['age'] is num) ? (r['age'] as num).toInt() : 25,
            gender: r['gender']?.toString() ?? 'Nam',
            bio: _enc.decryptValue(r['bio']?.toString() ?? ''),
            avatarPrompt: _enc.decryptValue(r['avatar_prompt']?.toString() ?? ''),
            avatarUrl: r['avatar_url'] != null && r['avatar_url'].toString().isNotEmpty
                ? _enc.decryptValue(r['avatar_url'].toString())
                : null,
            externalDeviceAddress: r['external_device_address'] != null && r['external_device_address'].toString().isNotEmpty
                ? _enc.decryptValue(r['external_device_address'].toString())
                : null,
            useExternalDevice: r['use_external_device'] == 1,
            avdName: r['avd_name']?.toString(),
            deviceType: r['device_type']?.toString() ?? 'mobile',
            agentInfo: r['agent_info'] != null && r['agent_info'].toString().isNotEmpty
                ? _enc.decryptValue(r['agent_info'].toString())
                : null,
            email: r['email'] != null && r['email'].toString().isNotEmpty
                ? _enc.decryptValue(r['email'].toString())
                : null,
            phoneNumber: r['phone_number'] != null && r['phone_number'].toString().isNotEmpty
                ? _enc.decryptValue(r['phone_number'].toString())
                : null,
            autoSyncPhoneToDevice: r['auto_sync_phone_to_device'] == 1,
            smsOrderId: r['sms_order_id']?.toString(),
            deviceResolution: r['device_resolution']?.toString(),
            automationMacros: () {
              final raw = r['automation_macros_json']?.toString();
              if (raw != null && raw.isNotEmpty) {
                try {
                  final dec = _enc.decryptValue(raw);
                  final parsed = jsonDecode(dec);
                  if (parsed is Map) return Map<String, dynamic>.from(parsed);
                } catch (_) {}
              }
              return null;
            }(),
            browserProfileId: (r['browser_profile_id'] != null && r['browser_profile_id'].toString().trim().isNotEmpty)
                ? r['browser_profile_id'].toString().trim()
                : null,
            browserProfileName: (r['browser_profile_name'] != null && r['browser_profile_name'].toString().trim().isNotEmpty)
                ? r['browser_profile_name'].toString().trim()
                : null,
            autoRunSmartClicker: r['auto_run_smart_clicker'] == null ? true : r['auto_run_smart_clicker'] == 1,
            clickerScenarioName: (r['clicker_scenario_name'] != null && r['clicker_scenario_name'].toString().trim().isNotEmpty)
                ? r['clicker_scenario_name'].toString().trim()
                : null,
            clickerBackupPath: (r['clicker_backup_path'] != null && r['clicker_backup_path'].toString().trim().isNotEmpty)
                ? r['clicker_backup_path'].toString().trim()
                : null,
            clickerTargetAppOrUrl: (r['clicker_target_app_or_url'] != null && r['clicker_target_app_or_url'].toString().trim().isNotEmpty)
                ? r['clicker_target_app_or_url'].toString().trim()
                : null,
            clickerHideMenu: r['clicker_hide_menu'] == 1,
            autoReplyCommentEnabled: r['auto_reply_comment_enabled'] == 1,
            autoReplyMode: (r['auto_reply_mode']?.toString().trim().isNotEmpty == true)
                ? r['auto_reply_mode'].toString().trim()
                : 'ai',
            autoReplyPlatform: (r['auto_reply_platform']?.toString().trim().isNotEmpty == true)
                ? r['auto_reply_platform'].toString().trim()
                : 'auto',
            autoReplyExecutionTarget: (r['auto_reply_execution_target']?.toString().trim().isNotEmpty == true)
                ? r['auto_reply_execution_target'].toString().trim()
                : 'auto',
            autoReplyTargetUrls: (r['auto_reply_target_urls'] != null && r['auto_reply_target_urls'].toString().isNotEmpty)
                ? _enc.decryptValue(r['auto_reply_target_urls'].toString())
                : null,
            autoReplyPrompt: (r['auto_reply_prompt'] != null && r['auto_reply_prompt'].toString().isNotEmpty)
                ? _enc.decryptValue(r['auto_reply_prompt'].toString())
                : null,
            autoReplyTemplates: (r['auto_reply_templates'] != null && r['auto_reply_templates'].toString().isNotEmpty)
                ? _enc.decryptValue(r['auto_reply_templates'].toString())
                : null,
            autoReplySkipKeywords: (r['auto_reply_skip_keywords'] != null && r['auto_reply_skip_keywords'].toString().isNotEmpty)
                ? _enc.decryptValue(r['auto_reply_skip_keywords'].toString())
                : null,
            autoReplyIntervalMinutes: ((r['auto_reply_interval_minutes'] is num)
                    ? (r['auto_reply_interval_minutes'] as num).toInt()
                    : (int.tryParse(r['auto_reply_interval_minutes']?.toString() ?? '') ?? 5))
                .clamp(1, 1440),
            autoReplyMaxPerRun: ((r['auto_reply_max_per_run'] is num)
                    ? (r['auto_reply_max_per_run'] as num).toInt()
                    : (int.tryParse(r['auto_reply_max_per_run']?.toString() ?? '') ?? 5))
                .clamp(1, 50),
            autoPostVideoEnabled: r['auto_post_video_enabled'] == null ? true : r['auto_post_video_enabled'] == 1,
            videoWatchFolder: (r['video_watch_folder'] != null && r['video_watch_folder'].toString().isNotEmpty)
                ? _enc.decryptValue(r['video_watch_folder'].toString())
                : null,
            autoPostVideoPlatform: (r['auto_post_video_platform']?.toString().trim().isNotEmpty == true)
                ? r['auto_post_video_platform'].toString().trim()
                : 'facebook',
            autoPostVideoExecutionTarget: (r['auto_post_video_execution_target']?.toString().trim().isNotEmpty == true)
                ? r['auto_post_video_execution_target'].toString().trim()
                : 'auto',
            autoPostVideoCaptionTemplate: (r['auto_post_video_caption_template'] != null &&
                    r['auto_post_video_caption_template'].toString().isNotEmpty)
                ? _enc.decryptValue(r['auto_post_video_caption_template'].toString())
                : null,
            autoPostVideoMoveDone:
                r['auto_post_video_move_done'] == null ? true : r['auto_post_video_move_done'] == 1,
          );
        }
      }
      return result;
    } catch (e) {
      return {};
    }
  }

  /// Thêm mới hoặc cập nhật thông tin nhân vật cho 1 IP
  Future<bool> upsertPersonaProfile(PersonaProfile profile) async {
    try {
      final db = await _getDb();
      final row = {
        'ip': profile.ip,
        'entry_key': profile.effectiveEntryKey,
        'name': _enc.encryptValue(profile.name),
        'age': profile.age,
        'gender': profile.gender,
        'bio': _enc.encryptValue(profile.bio),
        'avatar_prompt': _enc.encryptValue(profile.avatarPrompt),
        'avatar_url': profile.avatarUrl != null && profile.avatarUrl!.isNotEmpty
            ? _enc.encryptValue(profile.avatarUrl!)
            : null,
        'external_device_address': profile.externalDeviceAddress != null && profile.externalDeviceAddress!.isNotEmpty
            ? _enc.encryptValue(profile.externalDeviceAddress!)
            : null,
        'use_external_device': profile.useExternalDevice ? 1 : 0,
        'avd_name': profile.avdName,
        'device_type': profile.deviceType,
        'agent_info': profile.agentInfo != null && profile.agentInfo!.isNotEmpty
            ? _enc.encryptValue(profile.agentInfo!)
            : null,
        'email': profile.email != null && profile.email!.isNotEmpty
            ? _enc.encryptValue(profile.email!)
            : null,
        'phone_number': profile.phoneNumber != null && profile.phoneNumber!.isNotEmpty
            ? _enc.encryptValue(profile.phoneNumber!)
            : null,
        'auto_sync_phone_to_device': profile.autoSyncPhoneToDevice ? 1 : 0,
        'sms_order_id': profile.smsOrderId,
        'device_resolution': profile.deviceResolution,
        'automation_macros_json': profile.automationMacros != null
            ? _enc.encryptValue(jsonEncode(profile.automationMacros))
            : null,
        'browser_profile_id': (profile.browserProfileId != null && profile.browserProfileId!.trim().isNotEmpty)
            ? profile.browserProfileId!.trim()
            : null,
        'browser_profile_name': (profile.browserProfileName != null && profile.browserProfileName!.trim().isNotEmpty)
            ? profile.browserProfileName!.trim()
            : null,
        'auto_run_smart_clicker': profile.autoRunSmartClicker ? 1 : 0,
        'clicker_scenario_name': (profile.clickerScenarioName != null && profile.clickerScenarioName!.trim().isNotEmpty)
            ? profile.clickerScenarioName!.trim()
            : null,
        'clicker_backup_path': (profile.clickerBackupPath != null && profile.clickerBackupPath!.trim().isNotEmpty)
            ? profile.clickerBackupPath!.trim()
            : null,
        'clicker_target_app_or_url': (profile.clickerTargetAppOrUrl != null && profile.clickerTargetAppOrUrl!.trim().isNotEmpty)
            ? profile.clickerTargetAppOrUrl!.trim()
            : null,
        'clicker_hide_menu': profile.clickerHideMenu ? 1 : 0,
        'auto_reply_comment_enabled': profile.autoReplyCommentEnabled ? 1 : 0,
        'auto_reply_mode': profile.autoReplyMode,
        'auto_reply_platform': profile.autoReplyPlatform,
        'auto_reply_execution_target': profile.autoReplyExecutionTarget,
        'auto_reply_target_urls': (profile.autoReplyTargetUrls != null && profile.autoReplyTargetUrls!.trim().isNotEmpty)
            ? _enc.encryptValue(profile.autoReplyTargetUrls!.trim())
            : null,
        'auto_reply_prompt': (profile.autoReplyPrompt != null && profile.autoReplyPrompt!.trim().isNotEmpty)
            ? _enc.encryptValue(profile.autoReplyPrompt!.trim())
            : null,
        'auto_reply_templates': (profile.autoReplyTemplates != null && profile.autoReplyTemplates!.trim().isNotEmpty)
            ? _enc.encryptValue(profile.autoReplyTemplates!.trim())
            : null,
        'auto_reply_skip_keywords': (profile.autoReplySkipKeywords != null && profile.autoReplySkipKeywords!.trim().isNotEmpty)
            ? _enc.encryptValue(profile.autoReplySkipKeywords!.trim())
            : null,
        'auto_reply_interval_minutes': profile.autoReplyIntervalMinutes.clamp(1, 1440),
        'auto_reply_max_per_run': profile.autoReplyMaxPerRun.clamp(1, 50),
        'auto_post_video_enabled': profile.autoPostVideoEnabled ? 1 : 0,
        'video_watch_folder': (profile.videoWatchFolder != null && profile.videoWatchFolder!.trim().isNotEmpty)
            ? _enc.encryptValue(profile.videoWatchFolder!.trim())
            : null,
        'auto_post_video_platform': profile.autoPostVideoPlatform,
        'auto_post_video_execution_target': profile.autoPostVideoExecutionTarget,
        'auto_post_video_caption_template': (profile.autoPostVideoCaptionTemplate != null &&
                profile.autoPostVideoCaptionTemplate!.trim().isNotEmpty)
            ? _enc.encryptValue(profile.autoPostVideoCaptionTemplate!.trim())
            : null,
        'auto_post_video_move_done': profile.autoPostVideoMoveDone ? 1 : 0,
        'updated_at': DateTime.now().toIso8601String(),
      };
      await db.insert(
        'persona_profiles',
        row,
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
      return true;
    } catch (e) {
      return false;
    }
  }

  /// Cập nhật hàng loạt danh sách nhân vật vào database local
  Future<void> batchUpsertPersonaProfiles(List<PersonaProfile> profiles) async {
    try {
      final db = await _getDb();
      final batch = db.batch();
      for (final p in profiles) {
        batch.insert(
          'persona_profiles',
          {
            'ip': p.ip,
            'entry_key': p.effectiveEntryKey,
            'name': _enc.encryptValue(p.name),
            'age': p.age,
            'gender': p.gender,
            'bio': _enc.encryptValue(p.bio),
            'avatar_prompt': _enc.encryptValue(p.avatarPrompt),
            'avatar_url': p.avatarUrl != null && p.avatarUrl!.isNotEmpty
                ? _enc.encryptValue(p.avatarUrl!)
                : null,
            'external_device_address': p.externalDeviceAddress != null && p.externalDeviceAddress!.isNotEmpty
                ? _enc.encryptValue(p.externalDeviceAddress!)
                : null,
            'use_external_device': p.useExternalDevice ? 1 : 0,
            'avd_name': p.avdName,
            'device_type': p.deviceType,
            'agent_info': p.agentInfo != null && p.agentInfo!.isNotEmpty
                ? _enc.encryptValue(p.agentInfo!)
                : null,
            'email': p.email != null && p.email!.isNotEmpty
                ? _enc.encryptValue(p.email!)
                : null,
            'phone_number': p.phoneNumber != null && p.phoneNumber!.isNotEmpty
                ? _enc.encryptValue(p.phoneNumber!)
                : null,
            'auto_sync_phone_to_device': p.autoSyncPhoneToDevice ? 1 : 0,
            'sms_order_id': p.smsOrderId,
            'device_resolution': p.deviceResolution,
            'automation_macros_json': p.automationMacros != null
                ? _enc.encryptValue(jsonEncode(p.automationMacros))
                : null,
            'browser_profile_id': (p.browserProfileId != null && p.browserProfileId!.trim().isNotEmpty)
                ? p.browserProfileId!.trim()
                : null,
            'browser_profile_name': (p.browserProfileName != null && p.browserProfileName!.trim().isNotEmpty)
                ? p.browserProfileName!.trim()
                : null,
            'auto_run_smart_clicker': p.autoRunSmartClicker ? 1 : 0,
            'clicker_scenario_name': (p.clickerScenarioName != null && p.clickerScenarioName!.trim().isNotEmpty)
                ? p.clickerScenarioName!.trim()
                : null,
            'clicker_backup_path': (p.clickerBackupPath != null && p.clickerBackupPath!.trim().isNotEmpty)
                ? p.clickerBackupPath!.trim()
                : null,
            'clicker_target_app_or_url': (p.clickerTargetAppOrUrl != null && p.clickerTargetAppOrUrl!.trim().isNotEmpty)
                ? p.clickerTargetAppOrUrl!.trim()
                : null,
            'clicker_hide_menu': p.clickerHideMenu ? 1 : 0,
            'auto_reply_comment_enabled': p.autoReplyCommentEnabled ? 1 : 0,
            'auto_reply_mode': p.autoReplyMode,
            'auto_reply_platform': p.autoReplyPlatform,
            'auto_reply_execution_target': p.autoReplyExecutionTarget,
            'auto_reply_target_urls': (p.autoReplyTargetUrls != null && p.autoReplyTargetUrls!.trim().isNotEmpty)
                ? _enc.encryptValue(p.autoReplyTargetUrls!.trim())
                : null,
            'auto_reply_prompt': (p.autoReplyPrompt != null && p.autoReplyPrompt!.trim().isNotEmpty)
                ? _enc.encryptValue(p.autoReplyPrompt!.trim())
                : null,
            'auto_reply_templates': (p.autoReplyTemplates != null && p.autoReplyTemplates!.trim().isNotEmpty)
                ? _enc.encryptValue(p.autoReplyTemplates!.trim())
                : null,
            'auto_reply_skip_keywords': (p.autoReplySkipKeywords != null && p.autoReplySkipKeywords!.trim().isNotEmpty)
                ? _enc.encryptValue(p.autoReplySkipKeywords!.trim())
                : null,
            'auto_reply_interval_minutes': p.autoReplyIntervalMinutes.clamp(1, 1440),
            'auto_reply_max_per_run': p.autoReplyMaxPerRun.clamp(1, 50),
            'auto_post_video_enabled': p.autoPostVideoEnabled ? 1 : 0,
            'video_watch_folder': (p.videoWatchFolder != null && p.videoWatchFolder!.trim().isNotEmpty)
                ? _enc.encryptValue(p.videoWatchFolder!.trim())
                : null,
            'auto_post_video_platform': p.autoPostVideoPlatform,
            'auto_post_video_execution_target': p.autoPostVideoExecutionTarget,
            'auto_post_video_caption_template': (p.autoPostVideoCaptionTemplate != null &&
                    p.autoPostVideoCaptionTemplate!.trim().isNotEmpty)
                ? _enc.encryptValue(p.autoPostVideoCaptionTemplate!.trim())
                : null,
            'auto_post_video_move_done': p.autoPostVideoMoveDone ? 1 : 0,
            'updated_at': DateTime.now().toIso8601String(),
          },
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }
      await batch.commit(noResult: true);
    } catch (_) {}
  }

  /// Xóa một nhân vật khỏi database theo khóa định danh (entryKey)
  Future<bool> deletePersonaProfile(String entryKey) async {
    try {
      final db = await _getDb();
      await db.delete(
        'persona_profiles',
        where: 'entry_key = ? OR (entry_key IS NULL AND ip = ?)',
        whereArgs: [entryKey, entryKey],
      );
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Xoa tat ca nhan vat thuoc mot San khau (server):
  /// - Xoa theo dung IP chinh cua server
  /// - Xoa theo cac IP alias lay tu storeSyncedIps (dai IP do nguoi dung them bang tay)
  /// Tra ve so dong da xoa (-1 neu loi).
  Future<int> deletePersonaProfilesByServer({
    required String serverIp,
    List<String> aliasIps = const [],
  }) async {
    final ips = <String>{serverIp, ...aliasIps.where((e) => e.trim().isNotEmpty)};
    ips.removeWhere((e) => e.trim().isEmpty);
    if (ips.isEmpty) return 0;
    try {
      final db = await _getDb();
      final placeholders = List.filled(ips.length, '?').join(', ');
      // Nhan vat cung San khau co the co entry_key dang 'ip##2' nen phai quet ca 2 cot
      final count = await db.delete(
        'persona_profiles',
        where: 'ip IN ($placeholders) OR entry_key IN ($placeholders)',
        whereArgs: [...ips, ...ips],
      );
      return count;
    } catch (_) {
      return -1;
    }
  }

  // ==================== SCHEDULE TASKS (CALENDAR) ====================

  /// Lấy toàn bộ danh sách tác vụ lịch trình
  Future<List<ScheduleTaskModel>> getScheduleTasks() async {
    try {
      final db = await _getDb();
      final maps = await db.query(
        'schedule_tasks',
        orderBy: 'scheduled_time DESC, created_at DESC, id DESC',
      );
      return maps.map((m) => ScheduleTaskModel.fromMap(m)).toList();
    } catch (_) {
      return [];
    }
  }

  /// Thêm một tác vụ lịch trình mới
  Future<int> insertScheduleTask(ScheduleTaskModel task) async {
    try {
      final db = await _getDb();
      await db.execute('''
        CREATE TABLE IF NOT EXISTS schedule_tasks (
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          title TEXT NOT NULL,
          task_type TEXT NOT NULL,
          execution_mode TEXT DEFAULT 'device',
          target_url TEXT NOT NULL,
          comment_content TEXT,
          clicker_scenario_name TEXT,
          clicker_scenario_type TEXT DEFAULT 'auto',
          clicker_backup_path TEXT,
          clicker_duration_seconds INTEGER DEFAULT 120,
          clicker_broadcast_action TEXT,
          clicker_hide_menu INTEGER DEFAULT 0,
          persona_ips TEXT NOT NULL,
          completed_ips TEXT DEFAULT '',
          failed_ips TEXT DEFAULT '',
          scheduled_time TEXT NOT NULL,
          status TEXT DEFAULT 'pending',
          result_note TEXT,
          retry_count INTEGER DEFAULT 0,
          max_retries INTEGER DEFAULT 3,
          next_retry_at TEXT,
          started_at TEXT,
          completed_at TEXT,
          created_at TEXT DEFAULT CURRENT_TIMESTAMP
        )
      ''');
      return await db.insert('schedule_tasks', task.toMap());
    } catch (e) {
      debugPrint('Lỗi insertScheduleTask: $e');
      return -1;
    }
  }

  /// Cập nhật tác vụ lịch trình
  Future<bool> updateScheduleTask(ScheduleTaskModel task) async {
    if (task.id == null) return false;
    try {
      final db = await _getDb();
      final count = await db.update(
        'schedule_tasks',
        task.toMap(),
        where: 'id = ?',
        whereArgs: [task.id],
      );
      return count > 0;
    } catch (_) {
      return false;
    }
  }

  /// Xóa tác vụ lịch trình theo ID
  Future<bool> deleteScheduleTask(int id) async {
    try {
      final db = await _getDb();
      final count = await db.delete(
        'schedule_tasks',
        where: 'id = ?',
        whereArgs: [id],
      );
      return count > 0;
    } catch (_) {
      return false;
    }
  }

  // ==================== SMART-AUTOCLICKER KNOWLEDGE & ACTIVITY LOGS ====================

  Future<int> upsertClickerKnowledge(ClickerLearnedKnowledge item) async {
    try {
      final db = await _getDb();
      final existing = await db.query(
        'clicker_learned_knowledge',
        where: 'platform = ? AND screen_resolution = ? AND scenario_name = ?',
        whereArgs: [item.platform, item.screenResolution, item.scenarioName],
        limit: 1,
      );
      if (existing.isNotEmpty) {
        final existingId = (existing.first['id'] as num).toInt();
        final existingUsage = (existing.first['usage_count'] as num?)?.toInt() ?? 0;
        final existingSuccess = (existing.first['success_count'] as num?)?.toInt() ?? 0;
        final map = item
            .copyWith(
              id: existingId,
              usageCount: item.usageCount > existingUsage ? item.usageCount : existingUsage,
              successCount: item.successCount > existingSuccess ? item.successCount : existingSuccess,
              updatedAt: DateTime.now(),
            )
            .toMap();
        await db.update(
          'clicker_learned_knowledge',
          map,
          where: 'id = ?',
          whereArgs: [existingId],
        );
        return existingId;
      }
      return await db.insert('clicker_learned_knowledge', item.toMap());
    } catch (e) {
      debugPrint('Lỗi upsertClickerKnowledge: $e');
      return -1;
    }
  }

  Future<List<ClickerLearnedKnowledge>> getClickerKnowledgeList({
    String? platform,
    String? screenResolution,
  }) async {
    try {
      final db = await _getDb();
      final whereParts = <String>[];
      final whereArgs = <Object?>[];
      if (platform != null && platform.trim().isNotEmpty) {
        whereParts.add('LOWER(platform) = ?');
        whereArgs.add(platform.trim().toLowerCase());
      }
      if (screenResolution != null && screenResolution.trim().isNotEmpty) {
        whereParts.add('screen_resolution = ?');
        whereArgs.add(screenResolution.trim());
      }
      final rows = await db.query(
        'clicker_learned_knowledge',
        where: whereParts.isEmpty ? null : whereParts.join(' AND '),
        whereArgs: whereArgs.isEmpty ? null : whereArgs,
        orderBy: 'updated_at DESC',
      );
      return rows.map((r) => ClickerLearnedKnowledge.fromMap(r)).toList();
    } catch (_) {
      return [];
    }
  }

  Future<ClickerLearnedKnowledge?> findBestClickerKnowledge({
    String? platform,
    String? packageName,
    String? screenResolution,
    String? scenarioName,
  }) async {
    final all = await getClickerKnowledgeList();
    if (all.isEmpty) return null;

    final cleanScenario = scenarioName?.trim().toLowerCase() ?? '';
    final cleanPlatform = platform?.trim().toLowerCase() ?? '';
    final cleanPkg = packageName?.trim().toLowerCase() ?? '';
    final cleanRes = screenResolution?.trim() ?? '';

    int score(ClickerLearnedKnowledge k) {
      int s = 0;
      if (cleanScenario.isNotEmpty && k.scenarioName.toLowerCase() == cleanScenario) s += 100;
      if (cleanPkg.isNotEmpty && k.packageName.toLowerCase() == cleanPkg) s += 40;
      if (cleanPlatform.isNotEmpty && k.platform.toLowerCase() == cleanPlatform) s += 30;
      if (cleanRes.isNotEmpty && k.screenResolution == cleanRes) s += 20;
      return s;
    }

    final ranked = all.where((k) {
      if (cleanScenario.isNotEmpty && k.scenarioName.toLowerCase() == cleanScenario) return true;
      if (cleanPkg.isNotEmpty && k.packageName.toLowerCase() == cleanPkg) return true;
      if (cleanPlatform.isNotEmpty && k.platform.toLowerCase() == cleanPlatform) return true;
      return false;
    }).toList();
    if (ranked.isEmpty) return null;

    ranked.sort((a, b) {
      final diff = score(b).compareTo(score(a));
      if (diff != 0) return diff;
      return b.updatedAt.compareTo(a.updatedAt);
    });
    return ranked.first;
  }

  Future<void> recordClickerKnowledgeUsage({
    String? scenarioName,
    String? platform,
    String? screenResolution,
    required bool success,
  }) async {
    try {
      final match = await findBestClickerKnowledge(
        scenarioName: scenarioName,
        platform: platform,
        screenResolution: screenResolution,
      );
      if (match == null || match.id == null) return;
      final db = await _getDb();
      await db.update(
        'clicker_learned_knowledge',
        {
          'usage_count': match.usageCount + 1,
          'success_count': match.successCount + (success ? 1 : 0),
          'last_used_at': DateTime.now().toIso8601String(),
          'updated_at': DateTime.now().toIso8601String(),
        },
        where: 'id = ?',
        whereArgs: [match.id],
      );
    } catch (_) {}
  }

  Future<bool> deleteClickerKnowledge(int id) async {
    try {
      final db = await _getDb();
      final count = await db.delete('clicker_learned_knowledge', where: 'id = ?', whereArgs: [id]);
      return count > 0;
    } catch (_) {
      return false;
    }
  }

  Future<int> insertClickerActivityLog(ClickerActivityLog log) async {
    try {
      final db = await _getDb();
      return await db.insert('clicker_activity_logs', log.toMap());
    } catch (e) {
      debugPrint('Lỗi insertClickerActivityLog: $e');
      return -1;
    }
  }

  Future<List<ClickerActivityLog>> getClickerActivityLogs({
    int limit = 80,
    String? platform,
    String? personaKey,
  }) async {
    try {
      final db = await _getDb();
      final whereParts = <String>[];
      final whereArgs = <Object?>[];
      if (platform != null && platform.trim().isNotEmpty && platform != 'all') {
        whereParts.add('LOWER(platform) = ?');
        whereArgs.add(platform.trim().toLowerCase());
      }
      if (personaKey != null && personaKey.trim().isNotEmpty) {
        whereParts.add('persona_key = ?');
        whereArgs.add(personaKey.trim());
      }
      final rows = await db.query(
        'clicker_activity_logs',
        where: whereParts.isEmpty ? null : whereParts.join(' AND '),
        whereArgs: whereArgs.isEmpty ? null : whereArgs,
        orderBy: 'created_at DESC, id DESC',
        limit: limit,
      );
      return rows.map((r) => ClickerActivityLog.fromMap(r)).toList();
    } catch (_) {
      return [];
    }
  }

  Future<void> clearClickerActivityLogs() async {
    try {
      final db = await _getDb();
      await db.delete('clicker_activity_logs');
    } catch (_) {}
  }

  // ================= AUTO-REPLY COMMENT LOGS CRUD =================

  /// Kiểm tra một bình luận (theo fingerprint) đã từng được profile này trả lời chưa (chống spam lặp).
  Future<bool> hasRepliedToComment(String personaKey, String commentFingerprint) async {
    try {
      final db = await _getDb();
      final rows = await db.query(
        'comment_reply_logs',
        columns: ['id'],
        where: "persona_key = ? AND comment_fingerprint = ? AND status = 'replied'",
        whereArgs: [personaKey.trim(), commentFingerprint.trim()],
        limit: 1,
      );
      return rows.isNotEmpty;
    } catch (_) {
      return false;
    }
  }

  Future<int> insertCommentReplyLog(CommentReplyLog log) async {
    try {
      final db = await _getDb();
      return await db.insert('comment_reply_logs', log.toMap());
    } catch (e) {
      debugPrint('Lỗi insertCommentReplyLog: $e');
      return -1;
    }
  }

  Future<List<CommentReplyLog>> getCommentReplyLogs({
    String? personaKey,
    int limit = 100,
  }) async {
    try {
      final db = await _getDb();
      final hasKey = personaKey != null && personaKey.trim().isNotEmpty;
      final rows = await db.query(
        'comment_reply_logs',
        where: hasKey ? 'persona_key = ?' : null,
        whereArgs: hasKey ? [personaKey.trim()] : null,
        orderBy: 'created_at DESC, id DESC',
        limit: limit,
      );
      return rows.map((r) => CommentReplyLog.fromMap(r)).toList();
    } catch (_) {
      return [];
    }
  }

  Future<int> countCommentRepliesForPersona(String personaKey) async {
    try {
      final db = await _getDb();
      final rows = await db.rawQuery(
        "SELECT COUNT(*) AS cnt FROM comment_reply_logs WHERE persona_key = ? AND status = 'replied'",
        [personaKey.trim()],
      );
      if (rows.isEmpty) return 0;
      final v = rows.first['cnt'];
      return (v is num) ? v.toInt() : (int.tryParse(v?.toString() ?? '') ?? 0);
    } catch (_) {
      return 0;
    }
  }

  Future<void> clearCommentReplyLogs({String? personaKey}) async {
    try {
      final db = await _getDb();
      if (personaKey != null && personaKey.trim().isNotEmpty) {
        await db.delete('comment_reply_logs', where: 'persona_key = ?', whereArgs: [personaKey.trim()]);
      } else {
        await db.delete('comment_reply_logs');
      }
    } catch (_) {}
  }

  // ================= AUTO VIDEO UPLOAD LOGS CRUD =================

  Future<bool> hasUploadedVideo(String personaKey, String fileFingerprint) async {
    try {
      final db = await _getDb();
      final rows = await db.query(
        'video_upload_logs',
        columns: ['id'],
        where: "persona_key = ? AND file_fingerprint = ? AND status = 'posted'",
        whereArgs: [personaKey.trim(), fileFingerprint.trim()],
        limit: 1,
      );
      return rows.isNotEmpty;
    } catch (_) {
      return false;
    }
  }

  Future<int> insertVideoUploadLog(VideoUploadLog log) async {
    try {
      final db = await _getDb();
      return await db.insert('video_upload_logs', log.toMap());
    } catch (e) {
      debugPrint('Lỗi insertVideoUploadLog: $e');
      return -1;
    }
  }

  Future<List<VideoUploadLog>> getVideoUploadLogs({
    String? personaKey,
    int limit = 100,
  }) async {
    try {
      final db = await _getDb();
      final hasKey = personaKey != null && personaKey.trim().isNotEmpty;
      final rows = await db.query(
        'video_upload_logs',
        where: hasKey ? 'persona_key = ?' : null,
        whereArgs: hasKey ? [personaKey.trim()] : null,
        orderBy: 'created_at DESC, id DESC',
        limit: limit,
      );
      return rows.map((r) => VideoUploadLog.fromMap(r)).toList();
    } catch (_) {
      return [];
    }
  }

  Future<void> clearVideoUploadLogs({String? personaKey}) async {
    try {
      final db = await _getDb();
      if (personaKey != null && personaKey.trim().isNotEmpty) {
        await db.delete('video_upload_logs', where: 'persona_key = ?', whereArgs: [personaKey.trim()]);
      } else {
        await db.delete('video_upload_logs');
      }
    } catch (_) {}
  }
}

