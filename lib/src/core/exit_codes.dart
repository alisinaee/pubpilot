/// Deterministic process exit codes for CLI and scripting automation.
abstract final class ExitCodes {
  /// Command completed successfully.
  static const int ok = 0;

  /// General runtime or external tool failure.
  static const int error = 1;

  /// Package, target, or workspace not found (or ambiguous match).
  static const int notFound = 2;

  /// Timed out waiting for pub.dev indexing or subprocess completion.
  static const int timeout = 3;

  /// Pre-flight check, validation gate, or score threshold failed.
  static const int gateFailed = 4;

  /// Authentication missing or explicit publish confirmation required.
  static const int authOrConfirmationRequired = 5;

  /// Invalid CLI arguments or usage error.
  static const int usage = 64;
}
