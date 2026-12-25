import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../core/process_runner.dart';
import '../workspace/models.dart';

/// A single scored section from `pana` or the built-in static readiness rubric.
class ScoreSection {
  const ScoreSection({
    required this.id,
    required this.title,
    required this.grantedPoints,
    required this.maxPoints,
    required this.status,
    this.summary,
  });

  final String id;
  final String title;
  final int grantedPoints;
  final int maxPoints;

  /// `'passed'`, `'partial'`, or `'failed'`.
  final String status;
  final String? summary;

  Map<String, Object?> toJson() => {
    'id': id,
    'title': title,
    'grantedPoints': grantedPoints,
    'maxPoints': maxPoints,
    'status': status,
    if (summary != null) 'summary': summary,
  };
}

/// Package quality score result from `pana` (when installed) or the built-in
/// static readiness fallback rubric.
class PackageScoreResult {
  const PackageScoreResult({
    required this.source,
    required this.grantedPoints,
    required this.maxPoints,
    required this.sections,
    required this.recommendations,
    this.panaInstalled = false,
  });

  /// `'pana'` when real `pana` executed, or `'static-rubric'` when `pana` is absent.
  final String source;
  final bool panaInstalled;
  final int grantedPoints;
  final int maxPoints;
  final List<ScoreSection> sections;
  final List<String> recommendations;

  Map<String, Object?> toJson() => {
    'source': source,
    'panaInstalled': panaInstalled,
    'grantedPoints': grantedPoints,
    'maxPoints': maxPoints,
    'sections': sections.map((s) => s.toJson()).toList(),
    'recommendations': recommendations,
  };
}

/// Runs `pana --json` when installed, or falls back cleanly to a deterministic
/// static pub.dev readiness rubric mirroring pub.dev's 160-point criteria.
class PanaRunner {
  const PanaRunner({this.processRunner = const SystemProcessRunner()});

  final ProcessRunner processRunner;

  /// Detects whether `pana` is available on PATH or via `dart pub global run pana`.
  Future<String?> detectPanaMode() async {
    if (await processRunner.hasExecutable('pana')) {
      return 'direct';
    }
    final globalCheck = await processRunner.run('dart', const [
      'pub',
      'global',
      'list',
    ], timeout: const Duration(seconds: 15));
    if (globalCheck.ok &&
        RegExp(r'^pana\s+', multiLine: true).hasMatch(globalCheck.stdout)) {
      return 'global';
    }
    return null;
  }

  /// Evaluates [package] using `pana` if available, else the built-in rubric.
  Future<PackageScoreResult> evaluate(
    PackageInfo package, {
    bool formatPassed = true,
    bool analyzePassed = true,
    bool allowStaticFallback = true,
  }) async {
    final mode = await detectPanaMode();
    if (mode != null) {
      final res =
          mode == 'direct'
              ? await processRunner.run(
                'pana',
                ['--json', '--no-warning', package.path],
                workingDirectory: package.path,
                timeout: const Duration(minutes: 4),
              )
              : await processRunner.run(
                'dart',
                [
                  'pub',
                  'global',
                  'run',
                  'pana',
                  '--json',
                  '--no-warning',
                  package.path,
                ],
                workingDirectory: package.path,
                timeout: const Duration(minutes: 4),
              );

      final parsed = parsePanaJson(res.stdout);
      if (parsed != null) {
        return parsed;
      }
      if (!allowStaticFallback) {
        return PackageScoreResult(
          source: 'pana',
          panaInstalled: true,
          grantedPoints: 0,
          maxPoints: 160,
          sections: const [],
          recommendations: [
            'pana exited with code ${res.exitCode}: ${res.stderr.trim()}',
          ],
        );
      }
    }

    return evaluateStaticRubric(
      package,
      formatPassed: formatPassed,
      analyzePassed: analyzePassed,
      panaInstalled: mode != null,
    );
  }

  /// Parses JSON output produced by `pana --json`.
  static PackageScoreResult? parsePanaJson(String stdout) {
    final trimmed = stdout.trim();
    if (trimmed.isEmpty) return null;
    final start = trimmed.indexOf('{');
    if (start < 0) return null;

    Object? decoded;
    try {
      decoded = jsonDecode(trimmed.substring(start));
    } on FormatException {
      return null;
    }
    if (decoded is! Map<String, Object?>) return null;

    final scores = decoded['scores'];
    final report = decoded['report'];
    if (scores is! Map<String, Object?>) return null;

    final granted = (scores['grantedPoints'] as num?)?.toInt() ?? 0;
    final maxPts = (scores['maxPoints'] as num?)?.toInt() ?? 160;

    final sections = <ScoreSection>[];
    final recommendations = <String>[];

    if (report is Map<String, Object?> && report['sections'] is List) {
      for (final rawSec in report['sections']! as List) {
        if (rawSec is! Map<String, Object?>) continue;
        final id = rawSec['id']?.toString() ?? 'unknown';
        final title = rawSec['title']?.toString() ?? id;
        final g = (rawSec['grantedPoints'] as num?)?.toInt() ?? 0;
        final m = (rawSec['maxPoints'] as num?)?.toInt() ?? 0;
        final status =
            rawSec['status']?.toString() ?? (g == m ? 'passed' : 'partial');
        final summary = rawSec['summary']?.toString();
        sections.add(
          ScoreSection(
            id: id,
            title: title,
            grantedPoints: g,
            maxPoints: m,
            status: status,
            summary: summary,
          ),
        );
        if (g < m) {
          recommendations.add('$title ($g/$m pts): review pana section "$id".');
        }
      }
    }

    return PackageScoreResult(
      source: 'pana',
      panaInstalled: true,
      grantedPoints: granted,
      maxPoints: maxPts,
      sections: sections,
      recommendations: recommendations,
    );
  }

  /// Built-in static approximation of pub.dev's 160-point rubric when `pana`
  /// is not installed locally.
  static PackageScoreResult evaluateStaticRubric(
    PackageInfo package, {
    required bool formatPassed,
    required bool analyzePassed,
    bool panaInstalled = false,
  }) {
    final sections = <ScoreSection>[];
    final recs = <String>[];

    // 1. Follow Dart file conventions (30 pts)
    var convPts = 0;
    final convMissing = <String>[];
    if (package.hasReadme) {
      convPts += 10;
    } else {
      convMissing.add('Add README.md');
    }
    if (package.hasChangelog) {
      convPts += 5;
    } else {
      convMissing.add('Add CHANGELOG.md');
    }
    if (package.hasLicense) {
      convPts += 10;
    } else {
      convMissing.add('Add an OSI-approved LICENSE file');
    }
    final descLen = package.description?.length ?? 0;
    if (descLen >= 60 && descLen <= 180) {
      convPts += 5;
    } else {
      convMissing.add(
        'Keep pubspec.yaml description between 60 and 180 characters (currently $descLen).',
      );
    }
    sections.add(
      ScoreSection(
        id: 'convention',
        title: 'Follow Dart file conventions',
        grantedPoints: convPts,
        maxPoints: 30,
        status: convPts == 30 ? 'passed' : 'partial',
        summary:
            convMissing.isEmpty
                ? 'All core files present.'
                : convMissing.join(' '),
      ),
    );
    recs.addAll(convMissing);

    // 2. Provide documentation (20 pts)
    var docPts = 0;
    final docNotes = <String>[];
    if (package.hasExample) {
      docPts += 10;
    } else {
      docNotes.add('Add an example/ directory with a runnable example.');
    }
    if ((package.repository ?? package.homepage ?? '').isNotEmpty) {
      docPts += 10;
    } else {
      docNotes.add('Set repository: or homepage: in pubspec.yaml.');
    }
    sections.add(
      ScoreSection(
        id: 'documentation',
        title: 'Provide documentation',
        grantedPoints: docPts,
        maxPoints: 20,
        status: docPts == 20 ? 'passed' : 'partial',
        summary:
            docNotes.isEmpty
                ? 'Example and repository URL present.'
                : docNotes.join(' '),
      ),
    );
    recs.addAll(docNotes);

    // 3. Platform & metadata completeness (20 pts)
    var metaPts = 10; // Base platform support assumption
    if (package.platforms.isNotEmpty ||
        Directory(p.join(package.path, 'lib')).existsSync()) {
      metaPts += 5;
    }
    if (package.topics.isNotEmpty && package.topics.length <= 5) {
      metaPts += 5;
    } else if (package.topics.length > 5) {
      recs.add('Limit pubspec.yaml topics to at most 5 entries.');
    } else {
      recs.add(
        'Add 1–5 topics in pubspec.yaml for better pub.dev discoverability.',
      );
    }
    sections.add(
      ScoreSection(
        id: 'platform',
        title: 'Platform & pub.dev metadata',
        grantedPoints: metaPts,
        maxPoints: 20,
        status: metaPts == 20 ? 'passed' : 'partial',
      ),
    );

    // 4. Pass static analysis (50 pts)
    final analysisPts = (analyzePassed ? 40 : 0) + (formatPassed ? 10 : 0);
    if (!analyzePassed) {
      recs.add('Fix all `dart analyze` errors/warnings.');
    }
    if (!formatPassed) {
      recs.add('Run `dart format .` to satisfy pub.dev formatting check.');
    }
    sections.add(
      ScoreSection(
        id: 'analysis',
        title: 'Pass static analysis & formatting',
        grantedPoints: analysisPts,
        maxPoints: 50,
        status:
            analysisPts == 50
                ? 'passed'
                : (analysisPts > 0 ? 'partial' : 'failed'),
      ),
    );

    // 5. Up-to-date dependencies & SDK constraint (40 pts)
    final hasSdk = (package.sdkConstraint ?? '').isNotEmpty;
    final depPts = hasSdk ? 40 : 20;
    if (!hasSdk) {
      recs.add('Declare environment.sdk constraint in pubspec.yaml.');
    }
    sections.add(
      ScoreSection(
        id: 'dependency',
        title: 'Support up-to-date dependencies & SDK',
        grantedPoints: depPts,
        maxPoints: 40,
        status: depPts == 40 ? 'passed' : 'partial',
      ),
    );

    if (!panaInstalled) {
      recs.add(
        'Install `pana` (`dart pub global activate pana`) for exact official pub.dev scoring.',
      );
    }

    final totalGranted = sections.fold<int>(
      0,
      (acc, s) => acc + s.grantedPoints,
    );
    final totalMax = sections.fold<int>(0, (acc, s) => acc + s.maxPoints);

    return PackageScoreResult(
      source: 'static-rubric',
      panaInstalled: panaInstalled,
      grantedPoints: totalGranted,
      maxPoints: totalMax,
      sections: sections,
      recommendations: recs,
    );
  }
}
