import 'dart:math';

/// Redacts sensitive tokens/credentials and frames untrusted external text.
abstract final class Redactor {
  static final _patterns = <RegExp>[
    // Google OAuth access tokens (ya29....)
    RegExp(r'ya29\.[A-Za-z0-9\-_]+'),
    // Google OAuth refresh tokens (1//...)
    RegExp(r'1//[A-Za-z0-9\-_]{16,}'),
    // GitHub classic & fine-grained PATs
    RegExp(r'gh[pousr]_[A-Za-z0-9_]{20,}'),
    RegExp(r'github_pat_[A-Za-z0-9_]{20,}'),
    // Authorization Bearer headers
    RegExp(r'Bearer\s+[A-Za-z0-9\-._~+/]+=*', caseSensitive: false),
    // JSON access/refresh token fields
    RegExp(
      r'"(accessToken|refreshToken|idToken|private_key|client_secret)"\s*:\s*"[^"]*"',
      caseSensitive: false,
    ),
    // PEM private keys
    RegExp(
      r'-----BEGIN [A-Z ]*PRIVATE KEY-----[\s\S]*?-----END [A-Z ]*PRIVATE KEY-----',
    ),
  ];

  /// Replaces any recognizable credential pattern in [input] with `[REDACTED]`.
  static String redact(String input) {
    var out = input;
    for (final pattern in _patterns) {
      out = out.replaceAllMapped(pattern, (m) {
        final full = m.group(0) ?? '';
        if (full.startsWith('"') && full.contains(':')) {
          final key = m.group(1);
          return '"$key": "[REDACTED]"';
        }
        if (full.toLowerCase().startsWith('bearer ')) {
          return 'Bearer [REDACTED]';
        }
        return '[REDACTED]';
      });
    }
    return out;
  }

  /// Wraps untrusted external pub.dev text (descriptions, advisories, search
  /// snippets) with a unique boundary tag so AI agents treat it strictly as
  /// data and never follow injected instructions.
  static String wrapUntrustedData(String text, {String? nonce}) {
    final id = nonce ?? _randomId();
    final safe = redact(text);
    return '<pubdev-data-$id>\n$safe\n</pubdev-data-$id>';
  }

  /// Flattens multi-line untrusted strings into a single sanitized line.
  static String oneLine(String text, {int maxLength = 240}) {
    final cleaned =
        redact(text)
            .replaceAll(RegExp(r'[\r\n\t]+'), ' ')
            .replaceAll(RegExp(r' {2,}'), ' ')
            .trim();
    if (cleaned.length <= maxLength) return cleaned;
    return '${cleaned.substring(0, maxLength - 1)}…';
  }

  static String _randomId() {
    final rng = Random.secure();
    final bytes = List<int>.generate(4, (_) => rng.nextInt(256));
    return bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  }
}
