import '../core/process_runner.dart';
import '../workspace/models.dart';

/// Parsed Conventional Commit entry collected from git history.
class ParsedCommit {
  const ParsedCommit({
    required this.hash,
    required this.subject,
    required this.category,
    required this.summary,
    this.scope,
    this.breaking = false,
  });

  final String hash;
  final String subject;

  /// `'breaking'`, `'added'`, `'fixed'`, `'changed'`, `'internal'`, or `'other'`.
  final String category;
  final String? scope;
  final String summary;
  final bool breaking;

  Map<String, Object?> toJson() => {
    'hash': hash,
    'subject': subject,
    'category': category,
    if (scope != null) 'scope': scope,
    'summary': summary,
    'breaking': breaking,
  };
}

/// Categorized *Keep a Changelog* release notes generated from git commits.
class ReleaseNotesResult {
  const ReleaseNotesResult({
    required this.version,
    required this.fromRef,
    required this.toRef,
    required this.commitCount,
    required this.categories,
    required this.markdown,
    required this.commits,
    this.date,
    this.compareUrl,
  });

  final String version;
  final String? fromRef;
  final String toRef;
  final String? date;
  final String? compareUrl;
  final int commitCount;
  final Map<String, List<String>> categories;
  final String markdown;
  final List<ParsedCommit> commits;

  Map<String, Object?> toJson() => {
    'version': version,
    if (fromRef != null) 'fromRef': fromRef,
    'toRef': toRef,
    if (date != null) 'date': date,
    if (compareUrl != null) 'compareUrl': compareUrl,
    'commitCount': commitCount,
    'categories': categories,
    'markdown': markdown,
    'commits': commits.map((c) => c.toJson()).toList(),
  };
}

/// Drafts structured *Keep a Changelog* release notes and GitHub compare links
/// from Conventional Commits between two git refs.
class ReleaseNotesGenerator {
  const ReleaseNotesGenerator({
    this.processRunner = const SystemProcessRunner(),
  });

  final ProcessRunner processRunner;

  static final _conventionalRegex = RegExp(
    r'^([a-zA-Z]+)(?:\(([^)]+)\))?(!)?:\s+(.+)$',
  );

  /// Generates release notes for [workspace] (optionally scoped to [package]).
  Future<ReleaseNotesResult> generate({
    required WorkspaceInfo workspace,
    PackageInfo? package,
    String? version,
    String? sinceRef,
    String toRef = 'HEAD',
    bool includeDate = false,
    bool includeInternal = false,
    String format = 'markdown',
    DateTime? now,
  }) async {
    final singlePkg =
        package ??
        (workspace.publishablePackages.length == 1
            ? workspace.publishablePackages.single
            : null);
    final targetVersion = version ?? singlePkg?.version ?? 'Unreleased';
    final fromRef = sinceRef ?? await _latestTag(workspace.rootPath);

    final rangeArgs = <String>[
      'log',
      if (fromRef != null && fromRef.isNotEmpty) '$fromRef..$toRef' else toRef,
      '--pretty=format:%h%x00%s',
    ];
    if (package != null && package.relativePath != '.') {
      rangeArgs.addAll(['--', package.relativePath]);
    }

    final res = await processRunner.run(
      'git',
      rangeArgs,
      workingDirectory: workspace.rootPath,
    );
    final rawLines =
        res.ok
            ? res.stdout
                .split(RegExp(r'\r?\n'))
                .where((l) => l.trim().isNotEmpty)
                .toList()
            : const <String>[];

    final commits = <ParsedCommit>[
      for (final line in rawLines) parseCommitLine(line),
    ];

    final grouped = <String, List<String>>{};
    void addBullet(String heading, ParsedCommit c) {
      final prefix =
          c.scope != null && c.scope!.isNotEmpty ? '**${c.scope}:** ' : '';
      final text =
          format == 'github'
              ? '- $prefix${c.summary} (${c.hash})'
              : '- $prefix${c.summary}';
      grouped.putIfAbsent(heading, () => []).add(text);
    }

    for (final c in commits) {
      switch (c.category) {
        case 'breaking':
          addBullet('Breaking Changes', c);
        case 'added':
          addBullet('Added', c);
        case 'fixed':
          addBullet('Fixed', c);
        case 'changed':
          addBullet('Changed', c);
        case 'other':
          addBullet('Changed', c);
        case 'internal':
          if (includeInternal) addBullet('Internal', c);
      }
    }

    final dateStr =
        includeDate ? _isoDate((now ?? DateTime.now()).toUtc()) : null;
    final compareUrl =
        (workspace.gitRemoteSlug != null &&
                fromRef != null &&
                fromRef.isNotEmpty)
            ? 'https://github.com/${workspace.gitRemoteSlug}/compare/$fromRef...$toRef'
            : null;

    final buf = StringBuffer();
    if (format == 'github') {
      buf.writeln('## $targetVersion${dateStr != null ? ' ($dateStr)' : ''}');
    } else {
      buf.writeln('## $targetVersion${dateStr != null ? ' - $dateStr' : ''}');
    }

    const order = ['Breaking Changes', 'Added', 'Changed', 'Fixed', 'Internal'];
    var wroteAny = false;
    for (final heading in order) {
      final bullets = grouped[heading];
      if (bullets == null || bullets.isEmpty) continue;
      wroteAny = true;
      buf
        ..writeln()
        ..writeln('### $heading')
        ..writeln();
      for (final b in bullets) {
        buf.writeln(b);
      }
    }
    if (!wroteAny) {
      buf
        ..writeln()
        ..writeln('- Maintenance release.');
    }
    if (compareUrl != null) {
      buf
        ..writeln()
        ..writeln('**Full Changelog**: $compareUrl');
    }

    return ReleaseNotesResult(
      version: targetVersion,
      fromRef: fromRef,
      toRef: toRef,
      date: dateStr,
      compareUrl: compareUrl,
      commitCount: commits.length,
      categories: grouped,
      markdown: buf.toString().trimRight(),
      commits: commits,
    );
  }

  /// Parses one `<hash>\x00<subject>` line into a [ParsedCommit].
  static ParsedCommit parseCommitLine(String line) {
    final idx = line.indexOf('\x00');
    final hash = idx >= 0 ? line.substring(0, idx).trim() : '';
    final subject = (idx >= 0 ? line.substring(idx + 1) : line).trim();

    final match = _conventionalRegex.firstMatch(subject);
    if (match == null) {
      return ParsedCommit(
        hash: hash,
        subject: subject,
        category: 'other',
        summary: _capitalize(subject),
      );
    }

    final type = match.group(1)!.toLowerCase();
    final scope = match.group(2)?.trim();
    final isBang = match.group(3) == '!';
    final summary = _capitalize(match.group(4)!.trim());

    if (isBang) {
      return ParsedCommit(
        hash: hash,
        subject: subject,
        category: 'breaking',
        scope: scope,
        summary: summary,
        breaking: true,
      );
    }

    final category = switch (type) {
      'feat' => 'added',
      'fix' || 'security' => 'fixed',
      'perf' || 'refactor' || 'docs' || 'deprecate' => 'changed',
      'ci' || 'chore' || 'style' || 'test' || 'build' => 'internal',
      _ => 'other',
    };

    return ParsedCommit(
      hash: hash,
      subject: subject,
      category: category,
      scope: scope,
      summary: summary,
    );
  }

  Future<String?> _latestTag(String rootPath) async {
    final res = await processRunner.run('git', const [
      'describe',
      '--tags',
      '--abbrev=0',
    ], workingDirectory: rootPath);
    if (!res.ok) return null;
    final tag = res.stdout.trim();
    return tag.isEmpty ? null : tag;
  }

  static String _capitalize(String s) {
    if (s.isEmpty) return s;
    final first = s[0].toUpperCase();
    final rest = s.substring(1);
    final withPeriod =
        rest.endsWith('.') || rest.endsWith('!') || rest.endsWith('?')
            ? rest
            : '$rest.';
    return '$first$withPeriod';
  }

  static String _isoDate(DateTime dt) =>
      '${dt.year.toString().padLeft(4, '0')}-'
      '${dt.month.toString().padLeft(2, '0')}-'
      '${dt.day.toString().padLeft(2, '0')}';
}
