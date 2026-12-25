import 'exit_codes.dart';

/// Base exception for all domain errors in pubpilot.
class PubpilotException implements Exception {
  /// Creates a [PubpilotException] with a user-readable [message],
  /// deterministic [exitCode], and optional structured [details].
  const PubpilotException(
    this.message, {
    this.exitCode = ExitCodes.error,
    this.details,
  });

  /// Human- and agent-readable explanation (already redacted).
  final String message;

  /// Deterministic exit code associated with this error class.
  final int exitCode;

  /// Optional structured error details for `--json` output.
  final Map<String, Object?>? details;

  /// Converts this error to a JSON-encodable map.
  Map<String, Object?> toJson() => {
    'error': message,
    'exitCode': exitCode,
    if (details != null) 'details': details,
  };

  @override
  String toString() => message;
}

/// Invalid CLI options, arguments, or configuration syntax.
class UsageException extends PubpilotException {
  const UsageException(super.message, {super.details})
    : super(exitCode: ExitCodes.usage);
}

/// Target package, workspace, or resource could not be located.
class NotFoundException extends PubpilotException {
  const NotFoundException(super.message, {super.details})
    : super(exitCode: ExitCodes.notFound);
}

/// Waiting for pub.dev indexing or a subprocess timed out.
class PubpilotTimeoutException extends PubpilotException {
  const PubpilotTimeoutException(super.message, {super.details})
    : super(exitCode: ExitCodes.timeout);
}

/// One or more pre-flight or release gates failed.
class GateFailedException extends PubpilotException {
  const GateFailedException(super.message, {super.details})
    : super(exitCode: ExitCodes.gateFailed);
}

/// Authentication is missing or explicit publish confirmation is required.
class AuthOrConfirmationException extends PubpilotException {
  const AuthOrConfirmationException(super.message, {super.details})
    : super(exitCode: ExitCodes.authOrConfirmationRequired);
}
