import 'dart:io';

/// Abstracted stdout/stderr streams so CLI commands can be tested cleanly.
class CliIo {
  CliIo({StringSink? out, StringSink? err})
    : out = out ?? stdout,
      err = err ?? stderr;

  final StringSink out;
  final StringSink err;

  void writeln(Object? message) => out.writeln(message ?? '');
  void writeErr(Object? message) => err.writeln(message ?? '');
}
