import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:yaml/yaml.dart';

import '../auth/auth_inspector.dart';
import '../core/config.dart';
import '../workspace/models.dart';
import 'release_planner.dart';

/// An existing GitHub Actions workflow that publishes to pub.dev on a tag.
class PublishWorkflow {
  const PublishWorkflow({
    required this.file,
    required this.tagTriggers,
    this.environment,
    this.publishOrder = const [],
  });

  /// Path relative to the repository root.
  final String file;

  /// Tag globs from `on.push.tags`; empty when tags do not start it.
  final List<String> tagTriggers;

  /// GitHub environment of the publishing job.
  final String? environment;

  /// Workspace packages in the order the publish steps name them. Empty when
  /// the workflow does not name them.
  final List<String> publishOrder;

  /// Whether pushing [tag] starts this workflow (the last matching glob wins).
  bool startsOn(String tag) {
    var matched = false;
    for (final glob in tagTriggers) {
      final negative = glob.startsWith('!');
      if (_globRegex(negative ? glob.substring(1) : glob)?.hasMatch(tag) ??
          false) {
        matched = !negative;
      }
    }
    return matched;
  }

  // GitHub's filter syntax: `?` and `+` repeat the character before them.
  static RegExp? _globRegex(String glob) {
    final buf = StringBuffer('^');
    for (var i = 0; i < glob.length; i++) {
      final c = glob[i];
      if (c == '*') {
        final double = i + 1 < glob.length && glob[i + 1] == '*';
        if (double) i++;
        buf.write(double ? '.*' : '[^/]*');
      } else if (c == r'\' && i + 1 < glob.length) {
        buf.write(RegExp.escape(glob[++i]));
      } else {
        buf.write('+?[]-'.contains(c) ? c : RegExp.escape(c));
      }
    }
    try {
      return RegExp('$buf\$');
    } on FormatException {
      return null;
    }
  }

  Map<String, Object?> toJson() => {
    'file': file,
    'tagTriggers': tagTriggers,
    if (environment != null) 'environment': environment,
    if (publishOrder.isNotEmpty) 'publishOrder': publishOrder,
  };
}

/// How this repository releases: its tag pattern and publish workflows.
class ReleaseSetup {
  const ReleaseSetup({
    required this.tagPattern,
    required this.tagPatternSource,
    required this.sharedTag,
    required this.workflows,
    required this.warnings,
  });

  final String tagPattern;

  /// `'config'`, `'workflow'` (read from its tag trigger), or `'default'`.
  final String tagPatternSource;

  /// One tag releases every package of the workspace.
  final bool sharedTag;
  final List<PublishWorkflow> workflows;
  final List<String> warnings;

  /// The workflow that pushing [tag] starts.
  PublishWorkflow? workflowFor(String tag) {
    for (final w in workflows) {
      if (w.startsOn(tag)) return w;
    }
    return null;
  }

  /// GitHub environment used by the publish workflows, when there is only one.
  String? get environment {
    final names = {for (final w in workflows) w.environment};
    return names.length == 1 ? names.single : null;
  }

  String tagFor(WorkspaceInfo workspace, PackageInfo package) =>
      ReleasePlanner.formatTag(
        workspace,
        package,
        tagPatternOverride: tagPattern,
      );

  /// Publishable packages grouped by release tag, in publish order.
  Map<String, List<PackageInfo>> packagesByTag(WorkspaceInfo workspace) {
    final groups = <String, List<PackageInfo>>{};
    for (final pkg in _ordered(workspace)) {
      groups.putIfAbsent(tagFor(workspace, pkg), () => []).add(pkg);
    }
    return groups;
  }

  Map<String, Object?> toJson() => {
    'tagPattern': tagPattern,
    'tagPatternSource': tagPatternSource,
    'sharedTag': sharedTag,
    'workflows': workflows.map((w) => w.toJson()).toList(),
    'warnings': warnings,
  };

  static List<PackageInfo> _ordered(WorkspaceInfo ws) => [
    for (final name in ws.publishOrder)
      if (ws.findPublishable(name) != null) ws.findPublishable(name)!,
    // Packages in a dependency cycle have no wave.
    for (final pkg in ws.publishablePackages)
      if (!ws.publishOrder.contains(pkg.name)) pkg,
  ];

  /// Reads the publish workflows of [workspace] and works out its tag pattern.
  static ReleaseSetup detect(WorkspaceInfo workspace, PubpilotConfig config) {
    final workflows =
        const AuthInspector()
            .detectOidcWorkflows(workspace.rootPath)
            .map((file) => _parseWorkflow(workspace, file))
            .whereType<PublishWorkflow>()
            .toList();
    final packages = workspace.publishablePackages;

    bool startsAll(String pattern) =>
        packages.isNotEmpty &&
        packages.every((pkg) {
          final tag = ReleasePlanner.formatTag(
            workspace,
            pkg,
            tagPatternOverride: pattern,
          );
          return workflows.any((w) => w.startsOn(tag));
        });

    const named = '{{name}}-v{{version}}';
    const plain = 'v{{version}}';
    final fallback = workspace.isMultiPackage ? named : plain;
    var pattern = config.tagPattern;
    var source = 'config';
    if (pattern == null) {
      final found = [
        fallback,
        plain,
        named,
        '{{version}}',
        '{{name}}-{{version}}',
        '{{name}}/v{{version}}',
        ..._patternsFromTriggers(workflows),
      ].where(startsAll);
      pattern = found.isEmpty ? fallback : found.first;
      source = found.isEmpty ? 'default' : 'workflow';
    }

    final setup = ReleaseSetup(
      tagPattern: pattern,
      tagPatternSource: source,
      sharedTag: workspace.isMultiPackage && !pattern.contains('{{name}}'),
      workflows: workflows,
      warnings: const [],
    );
    return ReleaseSetup(
      tagPattern: pattern,
      tagPatternSource: source,
      sharedTag: setup.sharedTag,
      workflows: workflows,
      warnings: setup._findProblems(workspace),
    );
  }

  /// `release-v[0-9]+…` -> `release-v{{version}}`.
  static Iterable<String> _patternsFromTriggers(
    List<PublishWorkflow> workflows,
  ) sync* {
    for (final glob in workflows.expand((w) => w.tagTriggers)) {
      final m = RegExp(
        r'^([A-Za-z0-9_][A-Za-z0-9_./-]*)(\[|\*)',
      ).firstMatch(glob);
      if (m == null) continue;
      final prefix = m.group(1)!;
      if (m.group(2) == '[' || prefix.endsWith('v')) {
        yield '$prefix{{version}}';
      }
    }
  }

  List<String> _findProblems(WorkspaceInfo ws) {
    final problems = <String>[];
    final groups = packagesByTag(ws);
    if (sharedTag && groups.length > 1) {
      problems.add(
        'One tag releases every package, but the versions differ: '
        '${[for (final pkg in _ordered(ws)) '${pkg.name} ${pkg.version}'].join(', ')}.',
      );
    }
    final triggered = workflows.where((w) => w.tagTriggers.isNotEmpty);
    if (triggered.isEmpty) return problems;
    for (final tag in groups.keys) {
      final matching = [
        for (final w in triggered)
          if (w.startsOn(tag)) w.file,
      ];
      if (matching.isEmpty) {
        problems.add(
          'Tag "$tag" does not start any publish workflow '
          '(${triggered.map((w) => '${w.file}: ${w.tagTriggers.join(', ')}').join('; ')}). '
          'Check `tag_pattern`.',
        );
      } else if (matching.length > 1) {
        problems.add(
          'Tag "$tag" starts ${matching.length} publish workflows at once: '
          '${matching.join(', ')}. Keep only one.',
        );
      }
    }
    if (!sharedTag) return problems;
    for (final w in triggered) {
      final order = w.publishOrder;
      if (order.isEmpty) continue;
      final missing = [
        for (final pkg in ws.publishablePackages)
          if (!order.contains(pkg.name)) pkg.name,
      ];
      if (missing.isNotEmpty) {
        problems.add(
          'The publish steps in ${w.file} do not name ${missing.join(', ')}, '
          'so the release may leave them out.',
        );
      }
      for (final pkg in ws.publishablePackages) {
        for (final dep in pkg.internalDependencies) {
          if (order.contains(dep) &&
              order.contains(pkg.name) &&
              order.indexOf(dep) > order.indexOf(pkg.name)) {
            problems.add(
              '${w.file} publishes ${pkg.name} before $dep, which it needs.',
            );
          }
        }
      }
    }
    return problems;
  }

  static PublishWorkflow? _parseWorkflow(WorkspaceInfo ws, String file) {
    final Object? doc;
    try {
      doc = loadYaml(File(p.join(ws.rootPath, file)).readAsStringSync());
    } on Exception {
      return null;
    }
    if (doc is! Map) return null;
    final on = doc['on'];
    final push = on is Map ? on['push'] : null;
    final tags = push is Map ? push['tags'] : null;
    final jobs = doc['jobs'];

    String? environment;
    final text = StringBuffer();
    if (jobs is Map) {
      for (final job in jobs.values) {
        if (job is! Map) continue;
        final parts = _publishText(job);
        if (parts.isEmpty) continue;
        text.write(parts);
        final inputs = job['with'];
        final env =
            job['environment'] ??
            (inputs is Map ? inputs['environment'] : null);
        final name = (env is Map ? env['name'] : env)?.toString();
        if (name != null && name.isNotEmpty && !name.contains(r'${{')) {
          environment ??= name;
        }
      }
    }
    // A workflow that only runs `pub publish --dry-run` does not publish.
    if (text.isEmpty) return null;

    return PublishWorkflow(
      file: file,
      tagTriggers: [
        if (tags is String) tags,
        if (tags is List)
          for (final t in tags) '$t',
      ],
      environment: environment,
      publishOrder: _namedPackages(ws, text.toString()),
    );
  }

  static final _publishes = RegExp(
    r'pub publish(?![^\n]*(?:--dry-run|\s-n\b))',
  );

  /// Text of the steps in [job] that really publish; empty when none do.
  static String _publishText(Map<Object?, Object?> job) {
    if ('${job['uses']}'.contains('setup-dart/.github/workflows/publish.yml')) {
      return 'publish ${job['with'] ?? ''}\n';
    }
    final steps = job['steps'];
    if (steps is! List) return '';
    return [
      for (final step in steps)
        if (step is Map && _publishes.hasMatch('${step['run']}'))
          '${step['working-directory'] ?? ''}\n${step['run']}\n',
    ].join();
  }

  static List<String> _namedPackages(WorkspaceInfo ws, String text) {
    final firstUse = <String, int>{};
    for (final pkg in ws.publishablePackages) {
      final names = {pkg.name, p.basename(pkg.path)}.map(RegExp.escape);
      final m = RegExp(
        '(?<![A-Za-z0-9_-])(?:${names.join('|')})(?![A-Za-z0-9_-])',
      ).firstMatch(text);
      if (m != null) firstUse[pkg.name] = m.start;
    }
    return firstUse.keys.toList()
      ..sort((a, b) => firstUse[a]!.compareTo(firstUse[b]!));
  }
}
