import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:pubpilot/pubpilot.dart';

/// Recorded invocation made against [FakeProcessRunner].
class FakeInvocation {
  const FakeInvocation({
    required this.executable,
    required this.arguments,
    this.workingDirectory,
  });

  final String executable;
  final List<String> arguments;
  final String? workingDirectory;

  String get commandLine => '$executable ${arguments.join(' ')}'.trim();
}

/// Deterministic offline [ProcessRunner] for unit and integration tests.
class FakeProcessRunner implements ProcessRunner {
  FakeProcessRunner({
    this.availableExecutables = const {'dart', 'git'},
    this.handler,
  });

  final Set<String> availableExecutables;
  final ProcessRunResult Function(FakeInvocation invocation)? handler;
  final List<FakeInvocation> calls = [];

  @override
  Future<bool> hasExecutable(String executable) async =>
      availableExecutables.contains(executable);

  @override
  Future<ProcessRunResult> run(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String>? environment,
    String? stdinInput,
    Duration timeout = const Duration(minutes: 5),
  }) async {
    final inv = FakeInvocation(
      executable: executable,
      arguments: arguments,
      workingDirectory: workingDirectory,
    );
    calls.add(inv);
    if (handler != null) {
      return handler!(inv);
    }
    return ProcessRunResult(
      executable: executable,
      arguments: arguments,
      exitCode: 0,
      stdout: '',
      stderr: '',
      duration: const Duration(milliseconds: 5),
    );
  }
}

/// Creates a minimal valid publishable Dart package inside [dir].
Directory createFixturePackage(
  Directory dir, {
  required String name,
  String version = '1.0.0',
  String description =
      'A well-documented sample Dart package used for automated pubpilot test verification.',
  String? repository = 'https://github.com/example/sample',
  String? publishTo,
  Map<String, String> dependencies = const {},
  bool isFlutter = false,
  bool createChangelog = true,
  bool createLicense = true,
  bool createReadme = true,
  bool createExample = true,
  bool createTestDir = true,
  String? changelogBody,
  String? extraPubspecHeaderComment,
}) {
  dir.createSync(recursive: true);
  final buf = StringBuffer();
  if (extraPubspecHeaderComment != null) {
    buf.writeln(extraPubspecHeaderComment);
  }
  buf
    ..writeln('name: $name')
    ..writeln('description: $description')
    ..writeln('version: $version');
  if (publishTo != null) {
    buf.writeln('publish_to: $publishTo');
  }
  if (repository != null) {
    buf.writeln('repository: $repository');
  }
  buf
    ..writeln('topics:')
    ..writeln('  - dart')
    ..writeln('  - tooling')
    ..writeln('environment:')
    ..writeln('  sdk: ^3.7.0');
  if (dependencies.isNotEmpty || isFlutter) {
    buf.writeln('dependencies:');
    if (isFlutter) {
      buf
        ..writeln('  flutter:')
        ..writeln('    sdk: flutter');
    }
    for (final entry in dependencies.entries) {
      if (entry.value.startsWith('path:')) {
        buf
          ..writeln('  ${entry.key}:')
          ..writeln('    path: ${entry.value.substring(5)}');
      } else {
        buf.writeln('  ${entry.key}: ${entry.value}');
      }
    }
  }
  File(p.join(dir.path, 'pubspec.yaml')).writeAsStringSync(buf.toString());
  Directory(p.join(dir.path, 'lib')).createSync(recursive: true);
  File(p.join(dir.path, 'lib', '$name.dart')).writeAsStringSync('library;\n');
  if (createReadme) {
    File(p.join(dir.path, 'README.md')).writeAsStringSync('# $name\n');
  }
  if (createLicense) {
    File(p.join(dir.path, 'LICENSE')).writeAsStringSync('MIT License\n');
  }
  if (createChangelog) {
    File(p.join(dir.path, 'CHANGELOG.md')).writeAsStringSync(
      changelogBody ?? '# Changelog\n\n## $version\n\n- Initial release.\n',
    );
  }
  if (createExample) {
    Directory(p.join(dir.path, 'example')).createSync(recursive: true);
    File(
      p.join(dir.path, 'example', 'example.dart'),
    ).writeAsStringSync('void main() {}\n');
  }
  if (createTestDir) {
    Directory(p.join(dir.path, 'test')).createSync(recursive: true);
    File(
      p.join(dir.path, 'test', '${name}_test.dart'),
    ).writeAsStringSync('void main() {}\n');
  }
  return dir;
}

/// Writes a pub workspace with `core` and a dependent `ext` package.
void createFixtureWorkspace(
  Directory root, {
  String? tagPattern,
  String? githubEnvironment,
  String coreVersion = '1.1.0',
  bool isFlutter = false,
}) {
  File(p.join(root.path, 'pubspec.yaml')).writeAsStringSync('''
name: _ws
publish_to: none
environment:
  sdk: ^3.7.0
workspace:
  - packages/*
''');
  if (tagPattern != null || githubEnvironment != null) {
    File(p.join(root.path, 'pubpilot.yaml')).writeAsStringSync(
      [
        if (tagPattern != null) "tag_pattern: '$tagPattern'",
        if (githubEnvironment != null)
          "github_environment: '$githubEnvironment'",
        '',
      ].join('\n'),
    );
  }
  createFixturePackage(
    Directory(p.join(root.path, 'packages', 'core')),
    name: 'core',
    version: coreVersion,
    isFlutter: isFlutter,
  );
  createFixturePackage(
    Directory(p.join(root.path, 'packages', 'app_ext')),
    name: 'app_ext',
    version: '1.1.0',
    dependencies: {'core': '^1.0.0'},
  );
}
