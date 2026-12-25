import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'exceptions.dart';
import 'redactor.dart';

/// Output captured from a completed subprocess.
class ProcessRunResult {
  const ProcessRunResult({
    required this.executable,
    required this.arguments,
    required this.exitCode,
    required this.stdout,
    required this.stderr,
    required this.duration,
  });

  final String executable;
  final List<String> arguments;
  final int exitCode;
  final String stdout;
  final String stderr;
  final Duration duration;

  bool get ok => exitCode == 0;

  String get combinedOutput {
    final out = stdout.trim();
    final err = stderr.trim();
    if (out.isEmpty) return err;
    if (err.isEmpty) return out;
    return '$out\n$err';
  }

  Map<String, Object?> toJson() => {
    'command': '$executable ${arguments.join(' ')}'.trim(),
    'exitCode': exitCode,
    'durationMs': duration.inMilliseconds,
  };
}

/// Injectable subprocess runner so all CLI/check/publish operations can be
/// unit-tested offline.
abstract interface class ProcessRunner {
  Future<ProcessRunResult> run(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String>? environment,
    String? stdinInput,
    Duration timeout = const Duration(minutes: 5),
  });

  /// Checks whether [executable] is available on PATH.
  Future<bool> hasExecutable(String executable);
}

/// Production [ProcessRunner] backed by `dart:io` [Process].
class SystemProcessRunner implements ProcessRunner {
  const SystemProcessRunner();

  @override
  Future<ProcessRunResult> run(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String>? environment,
    String? stdinInput,
    Duration timeout = const Duration(minutes: 5),
  }) async {
    final sw = Stopwatch()..start();
    Process process;
    try {
      process = await Process.start(
        executable,
        arguments,
        workingDirectory: workingDirectory,
        environment: environment,
        runInShell: Platform.isWindows,
      );
    } on ProcessException catch (e) {
      sw.stop();
      return ProcessRunResult(
        executable: executable,
        arguments: arguments,
        exitCode: 127,
        stdout: '',
        stderr: Redactor.redact('Failed to start "$executable": ${e.message}'),
        duration: sw.elapsed,
      );
    }

    if (stdinInput != null) {
      process.stdin.write(stdinInput);
    }
    await process.stdin.close();

    final stdoutFuture =
        process.stdout
            .transform(const Utf8Decoder(allowMalformed: true))
            .join();
    final stderrFuture =
        process.stderr
            .transform(const Utf8Decoder(allowMalformed: true))
            .join();

    int code;
    try {
      code = await process.exitCode.timeout(timeout);
    } on TimeoutException {
      process.kill(ProcessSignal.sigterm);
      sw.stop();
      throw PubpilotTimeoutException(
        'Command "$executable ${arguments.join(' ')}" timed out after '
        '${timeout.inSeconds}s.',
      );
    }

    final out = await stdoutFuture;
    final err = await stderrFuture;
    sw.stop();

    return ProcessRunResult(
      executable: executable,
      arguments: arguments,
      exitCode: code,
      stdout: Redactor.redact(out),
      stderr: Redactor.redact(err),
      duration: sw.elapsed,
    );
  }

  @override
  Future<bool> hasExecutable(String executable) async {
    final cmd = Platform.isWindows ? 'where' : 'which';
    final res = await run(cmd, [
      executable,
    ], timeout: const Duration(seconds: 10));
    return res.ok && res.stdout.trim().isNotEmpty;
  }
}
