import 'dart:io';

import 'package:path/path.dart' as p;

/// Compiles every `skills/<name>/SKILL.md` into `lib/src/agents/skills.g.dart`
/// so native binaries and pub.dev installs carry all Agent Skills offline.
void main(List<String> args) {
  final checkOnly = args.contains('--check');
  final root = Directory.current.path;
  final skillsDir = Directory(p.join(root, 'skills'));
  if (!skillsDir.existsSync()) {
    stderr.writeln('skills/ directory not found in $root');
    exit(1);
  }

  final entries = <String, String>{};
  final dirs =
      skillsDir.listSync(followLinks: false).whereType<Directory>().toList()
        ..sort((a, b) => p.basename(a.path).compareTo(p.basename(b.path)));

  for (final dir in dirs) {
    final name = p.basename(dir.path);
    final skillFile = File(p.join(dir.path, 'SKILL.md'));
    if (!skillFile.existsSync()) continue;
    entries[name] = skillFile.readAsStringSync().replaceAll('\r\n', '\n');
  }

  final buf =
      StringBuffer()
        ..writeln('// GENERATED CODE - DO NOT MODIFY BY HAND.')
        ..writeln(
          '// Run `dart run tool/gen_skills.dart` to regenerate from skills/.',
        )
        ..writeln()
        ..writeln(
          '/// Embedded universal Agent Skills (`SKILL.md`) keyed by skill name.',
        )
        ..writeln('const Map<String, String> embeddedSkills = {');

  for (final entry in entries.entries) {
    final escaped = entry.value
        .replaceAll(r'\', r'\\')
        .replaceAll(r'$', r'\$')
        .replaceAll("'''", r"\'\'\'");
    buf
      ..writeln("  '${entry.key}': '''")
      ..write(escaped)
      ..writeln("''',");
  }
  buf.writeln('};');

  final outFile = File(p.join(root, 'lib', 'src', 'agents', 'skills.g.dart'));
  final generated = buf.toString();

  if (checkOnly) {
    final current = outFile.existsSync() ? outFile.readAsStringSync() : '';
    if (current != generated) {
      stderr.writeln(
        'lib/src/agents/skills.g.dart is out of date. '
        'Run `dart run tool/gen_skills.dart`.',
      );
      exit(1);
    }
    stdout.writeln('skills.g.dart is up to date (${entries.length} skills).');
    return;
  }

  outFile.parent.createSync(recursive: true);
  outFile.writeAsStringSync(generated);
  stdout.writeln(
    'Generated lib/src/agents/skills.g.dart with ${entries.length} skills: '
    '${entries.keys.join(', ')}',
  );
}
