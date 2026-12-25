import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

/// Lightweight on-disk TTL JSON cache (zero background daemon required).
///
/// Corrupt or unreadable cache files are ignored and treated as cache misses.
class DiskCache {
  DiskCache({
    Directory? directory,
    this.defaultTtl = const Duration(minutes: 5),
    this.enabled = true,
    DateTime Function()? clock,
  }) : directory = directory ?? defaultCacheDirectory(),
       _clock = clock ?? DateTime.now;

  final Directory directory;
  final Duration defaultTtl;
  final bool enabled;
  final DateTime Function() _clock;

  /// Resolves the OS-appropriate cache directory for pubpilot.
  static Directory defaultCacheDirectory({Map<String, String>? env}) {
    final environment = env ?? Platform.environment;
    final override = environment['PUBPILOT_CACHE_DIR'];
    if (override != null && override.trim().isNotEmpty) {
      return Directory(override.trim());
    }
    if (Platform.isWindows) {
      final localAppData = environment['LOCALAPPDATA'] ?? environment['TEMP'];
      if (localAppData != null && localAppData.isNotEmpty) {
        return Directory(p.join(localAppData, 'pubpilot', 'cache'));
      }
    }
    final xdg = environment['XDG_CACHE_HOME'];
    if (xdg != null && xdg.isNotEmpty) {
      return Directory(p.join(xdg, 'pubpilot'));
    }
    final home = environment['HOME'] ?? environment['USERPROFILE'] ?? '.';
    return Directory(p.join(home, '.cache', 'pubpilot'));
  }

  File _fileFor(String key) {
    final safe = key
        .replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_')
        .replaceAll(RegExp(r'_{2,}'), '_');
    final hash = _fnv1aHex(key);
    final prefix = safe.length > 48 ? safe.substring(0, 48) : safe;
    return File(p.join(directory.path, '${prefix}_$hash.json'));
  }

  /// Reads a cached JSON object if present and not expired; returns `null`
  /// on miss, expiry, disabled cache, or corrupt data.
  Future<Object?> get(String key) async {
    if (!enabled) return null;
    final file = _fileFor(key);
    if (!await file.exists()) return null;
    try {
      final raw = await file.readAsString();
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, Object?>) return null;
      final expiresAtMs = decoded['expiresAtMs'];
      if (expiresAtMs is! int) return null;
      if (_clock().millisecondsSinceEpoch >= expiresAtMs) {
        return null;
      }
      return decoded['value'];
    } on Exception {
      return null;
    }
  }

  /// Stores [value] under [key] for [ttl] (defaults to [defaultTtl]).
  /// Write errors are silently ignored because caching is best-effort.
  Future<void> set(String key, Object? value, {Duration? ttl}) async {
    if (!enabled) return;
    try {
      if (!await directory.exists()) {
        await directory.create(recursive: true);
      }
      final file = _fileFor(key);
      final expiresAt = _clock().add(ttl ?? defaultTtl).millisecondsSinceEpoch;
      final payload = jsonEncode({
        'key': key,
        'expiresAtMs': expiresAt,
        'value': value,
      });
      await file.writeAsString(payload);
    } on Exception {
      // Cache failures must never fail user commands.
    }
  }

  /// Deletes all cached entries.
  Future<void> clear() async {
    if (await directory.exists()) {
      await directory.delete(recursive: true);
    }
  }

  static String _fnv1aHex(String input) {
    var hash = 0x811c9dc5;
    for (final byte in utf8.encode(input)) {
      hash ^= byte;
      hash = (hash * 0x01000193) & 0xffffffff;
    }
    return hash.toRadixString(16).padLeft(8, '0');
  }
}
