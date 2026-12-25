import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../core/exceptions.dart';
import 'skills.g.dart';

/// Supported AI coding agent ecosystems for one-command MCP + Skills setup.
enum AgentTarget {
  claude,
  codex,
  cursor,
  antigravity,
  gemini,
  vscode,
  windsurf,
  opencode,
  cline,
}

/// One planned or applied file change during `setup-agents`.
class SetupAction {
  const SetupAction({
    required this.target,
    required this.path,
    required this.action,
    required this.status,
    this.content,
  });

  final String target;
  final String path;
  final String action;

  /// `'planned'`, `'written'`, `'unchanged'`, `'skipped'`, or `'refused'`.
  final String status;
  final String? content;

  Map<String, Object?> toJson() => {
    'target': target,
    'path': path,
    'action': action,
    'status': status,
  };
}

/// Aggregated result of configuring one or more AI agents.
class AgentSetupResult {
  const AgentSetupResult({
    required this.dryRun,
    required this.scope,
    required this.targets,
    required this.actions,
  });

  final bool dryRun;
  final String scope;
  final List<String> targets;
  final List<SetupAction> actions;

  bool get hasRefusals => actions.any((a) => a.status == 'refused');

  Map<String, Object?> toJson() => {
    'dryRun': dryRun,
    'scope': scope,
    'targets': targets,
    'hasRefusals': hasRefusals,
    'actions': actions.map((a) => a.toJson()).toList(),
  };
}

/// Safely configures MCP server entries and installs embedded `SKILL.md` files
/// across 9 AI coding agents without clobbering existing user settings.
class AgentSetupService {
  const AgentSetupService();

  static const allTargets = AgentTarget.values;

  /// Parses CLI target names (or `'all'`).
  static List<AgentTarget> parseTargets(List<String> names) {
    if (names.isEmpty || names.any((n) => n.toLowerCase() == 'all')) {
      return List<AgentTarget>.from(allTargets);
    }
    final out = <AgentTarget>[];
    for (final raw in names) {
      final norm = raw.trim().toLowerCase();
      final match = allTargets.where((t) => t.name == norm).firstOrNull;
      if (match == null) {
        final allowed = allTargets.map((t) => t.name).join(', ');
        throw UsageException(
          'Unknown agent target "$raw". Supported: $allowed, all',
        );
      }
      if (!out.contains(match)) out.add(match);
    }
    return out;
  }

  /// Plans or applies MCP + Skill installation for [targets].
  AgentSetupResult setup({
    required String projectRoot,
    required List<AgentTarget> targets,
    String scope = 'project',
    bool dryRun = false,
    bool force = false,
    bool allowPublish = false,
    bool installSkills = true,
    bool installMcp = true,
    String? homeOverride,
    String command = 'pubpilot',
  }) {
    if (scope != 'project' && scope != 'global') {
      throw UsageException(
        'Invalid scope "$scope". Use "project" or "global".',
      );
    }

    final home =
        homeOverride ??
        Platform.environment['HOME'] ??
        Platform.environment['USERPROFILE'] ??
        '.';
    final base = scope == 'global' ? home : projectRoot;
    final mcpArgs = ['mcp', if (allowPublish) '--allow-publish'];

    final planned = <SetupAction>[];
    final seenPaths = <String>{};

    for (final target in targets) {
      if (installMcp) {
        final mcpAction = _planMcp(
          target: target,
          base: base,
          home: home,
          scope: scope,
          command: command,
          args: mcpArgs,
          force: force,
        );
        if (mcpAction != null && seenPaths.add(p.normalize(mcpAction.path))) {
          planned.add(mcpAction);
        }
      }

      if (installSkills) {
        final skillsBase = _skillsDirFor(
          target,
          base: base,
          home: home,
          scope: scope,
        );
        for (final entry in embeddedSkills.entries) {
          final skillFile = File(p.join(skillsBase, entry.key, 'SKILL.md'));
          final normPath = p.normalize(skillFile.path);
          if (!seenPaths.add(normPath)) continue;
          planned.add(
            _planSkillFile(
              target: target.name,
              file: skillFile,
              content: entry.value,
              force: force,
            ),
          );
        }
      }
    }

    final results = <SetupAction>[];
    for (final item in planned) {
      if (dryRun || item.content == null || item.status != 'planned') {
        results.add(item);
        continue;
      }
      final file = File(item.path);
      file.parent.createSync(recursive: true);
      file.writeAsStringSync(item.content!);
      results.add(
        SetupAction(
          target: item.target,
          path: item.path,
          action: item.action,
          status: 'written',
        ),
      );
    }

    return AgentSetupResult(
      dryRun: dryRun,
      scope: scope,
      targets: targets.map((t) => t.name).toList(),
      actions: results,
    );
  }

  /// Exports all embedded `SKILL.md` files into [outputDir].
  List<String> exportSkills(String outputDir) {
    final written = <String>[];
    for (final entry in embeddedSkills.entries) {
      final file = File(p.join(outputDir, entry.key, 'SKILL.md'));
      file.parent.createSync(recursive: true);
      file.writeAsStringSync(entry.value);
      written.add(file.path);
    }
    return written;
  }

  String _skillsDirFor(
    AgentTarget target, {
    required String base,
    required String home,
    required String scope,
  }) {
    final isGlobal = scope == 'global';
    return switch (target) {
      AgentTarget.claude => p.join(base, '.claude', 'skills'),
      AgentTarget.codex => p.join(base, '.agents', 'skills'),
      AgentTarget.cursor => p.join(base, '.cursor', 'skills'),
      AgentTarget.antigravity =>
        isGlobal
            ? p.join(home, '.gemini', 'config', 'skills')
            : p.join(base, '.agent', 'skills'),
      AgentTarget.gemini => p.join(base, '.gemini', 'skills'),
      AgentTarget.vscode =>
        isGlobal
            ? p.join(home, '.copilot', 'skills')
            : p.join(base, '.github', 'skills'),
      AgentTarget.windsurf =>
        isGlobal
            ? p.join(home, '.codeium', 'windsurf', 'skills')
            : p.join(base, '.windsurf', 'skills'),
      AgentTarget.opencode => p.join(base, '.agents', 'skills'),
      AgentTarget.cline => p.join(base, '.agents', 'skills'),
    };
  }

  SetupAction? _planMcp({
    required AgentTarget target,
    required String base,
    required String home,
    required String scope,
    required String command,
    required List<String> args,
    required bool force,
  }) {
    final isGlobal = scope == 'global';
    switch (target) {
      case AgentTarget.claude:
        final path =
            isGlobal ? p.join(home, '.claude.json') : p.join(base, '.mcp.json');
        return _planJsonMcp(
          target: target.name,
          file: File(path),
          containerKey: 'mcpServers',
          entry: {'command': command, 'args': args},
          force: force,
        );
      case AgentTarget.cursor:
        return _planJsonMcp(
          target: target.name,
          file: File(p.join(base, '.cursor', 'mcp.json')),
          containerKey: 'mcpServers',
          entry: {'command': command, 'args': args},
          force: force,
        );
      case AgentTarget.antigravity:
        final path =
            isGlobal
                ? p.join(home, '.gemini', 'antigravity', 'mcp_config.json')
                : p.join(base, '.agent', 'mcp.json');
        return _planJsonMcp(
          target: target.name,
          file: File(path),
          containerKey: 'mcpServers',
          entry: {'command': command, 'args': args},
          force: force,
        );
      case AgentTarget.gemini:
        return _planJsonMcp(
          target: target.name,
          file: File(p.join(base, '.gemini', 'settings.json')),
          containerKey: 'mcpServers',
          entry: {'command': command, 'args': args},
          force: force,
        );
      case AgentTarget.vscode:
        return _planJsonMcp(
          target: target.name,
          file: File(p.join(base, '.vscode', 'mcp.json')),
          containerKey: 'servers',
          entry: {'type': 'stdio', 'command': command, 'args': args},
          force: force,
        );
      case AgentTarget.windsurf:
        final path =
            isGlobal
                ? p.join(home, '.codeium', 'windsurf', 'mcp_config.json')
                : p.join(base, '.windsurf', 'mcp.json');
        return _planJsonMcp(
          target: target.name,
          file: File(path),
          containerKey: 'mcpServers',
          entry: {'command': command, 'args': args},
          force: force,
        );
      case AgentTarget.opencode:
        final path =
            isGlobal
                ? p.join(home, '.config', 'opencode', 'opencode.json')
                : p.join(base, 'opencode.json');
        return _planJsonMcp(
          target: target.name,
          file: File(path),
          containerKey: 'mcp',
          entry: {
            'type': 'local',
            'command': [command, ...args],
            'enabled': true,
          },
          force: force,
        );
      case AgentTarget.cline:
        return _planJsonMcp(
          target: target.name,
          file: File(p.join(base, '.roo', 'mcp.json')),
          containerKey: 'mcpServers',
          entry: {'command': command, 'args': args},
          force: force,
        );
      case AgentTarget.codex:
        return _planTomlMcp(
          target: target.name,
          file: File(p.join(base, '.codex', 'config.toml')),
          command: command,
          args: args,
          force: force,
        );
    }
  }

  SetupAction _planJsonMcp({
    required String target,
    required File file,
    required String containerKey,
    required Map<String, Object?> entry,
    required bool force,
  }) {
    var root = <String, Object?>{};
    final exists = file.existsSync();
    if (exists) {
      String text;
      try {
        text = file.readAsStringSync();
      } on Exception {
        return SetupAction(
          target: target,
          path: file.path,
          action: 'Refused: file cannot be read as UTF-8 text.',
          status: 'refused',
        );
      }
      if (text.trim().isNotEmpty) {
        Object? parsed;
        try {
          parsed = jsonDecode(text);
        } on FormatException {
          return SetupAction(
            target: target,
            path: file.path,
            action:
                'Refused: existing file is not valid JSON (left untouched).',
            status: 'refused',
          );
        }
        if (parsed is! Map<String, Object?>) {
          return SetupAction(
            target: target,
            path: file.path,
            action: 'Refused: JSON root is not an object (left untouched).',
            status: 'refused',
          );
        }
        root = Map<String, Object?>.of(parsed);
      }
    }

    final existingContainer = root[containerKey];
    if (existingContainer != null &&
        existingContainer is! Map<String, Object?>) {
      return SetupAction(
        target: target,
        path: file.path,
        action: 'Refused: "$containerKey" is not a JSON object.',
        status: 'refused',
      );
    }

    final servers = Map<String, Object?>.of(
      (existingContainer as Map<String, Object?>?) ?? const {},
    );
    final current = servers['pubpilot'];
    if (current != null) {
      if (jsonEncode(current) == jsonEncode(entry)) {
        return SetupAction(
          target: target,
          path: file.path,
          action: 'Already configured with matching pubpilot MCP entry.',
          status: 'unchanged',
        );
      }
      if (!force) {
        return SetupAction(
          target: target,
          path: file.path,
          action:
              'Existing pubpilot MCP entry preserved (pass --force to replace).',
          status: 'skipped',
        );
      }
    }

    servers['pubpilot'] = entry;
    root[containerKey] = servers;
    final formatted = '${const JsonEncoder.withIndent('  ').convert(root)}\n';
    return SetupAction(
      target: target,
      path: file.path,
      action:
          exists
              ? (current == null
                  ? 'Add pubpilot MCP server'
                  : 'Replace pubpilot MCP server')
              : 'Create MCP config with pubpilot server',
      status: 'planned',
      content: formatted,
    );
  }

  SetupAction _planTomlMcp({
    required String target,
    required File file,
    required String command,
    required List<String> args,
    required bool force,
  }) {
    final exists = file.existsSync();
    var text = '';
    if (exists) {
      try {
        text = file.readAsStringSync();
      } on Exception {
        return SetupAction(
          target: target,
          path: file.path,
          action: 'Refused: TOML config cannot be read as UTF-8 text.',
          status: 'refused',
        );
      }
    }

    // Refuse if unterminated multi-line TOML string could corrupt appends.
    if ('"""'.allMatches(text).length.isOdd ||
        "'''".allMatches(text).length.isOdd) {
      return SetupAction(
        target: target,
        path: file.path,
        action:
            'Refused: TOML file contains an unterminated multi-line string.',
        status: 'refused',
      );
    }

    final sectionRegex = RegExp(
      r'''^\s*\[\s*["']?mcp_servers["']?\s*\.\s*["']?pubpilot["']?\s*\]''',
      multiLine: true,
    );
    if (sectionRegex.hasMatch(text)) {
      return SetupAction(
        target: target,
        path: file.path,
        action:
            force
                ? 'Existing [mcp_servers.pubpilot] section kept to avoid TOML rewrite.'
                : 'Already has [mcp_servers.pubpilot] section.',
        status: 'unchanged',
      );
    }

    final quotedArgs = args.map((a) => jsonEncode(a)).join(', ');
    final block = '''[mcp_servers.pubpilot]
command = ${jsonEncode(command)}
args = [$quotedArgs]
''';
    final nextContent =
        text.trim().isEmpty ? block : '${text.trimRight()}\n\n$block';

    return SetupAction(
      target: target,
      path: file.path,
      action:
          exists
              ? 'Append [mcp_servers.pubpilot] to Codex TOML config'
              : 'Create Codex TOML config with [mcp_servers.pubpilot]',
      status: 'planned',
      content: nextContent,
    );
  }

  SetupAction _planSkillFile({
    required String target,
    required File file,
    required String content,
    required bool force,
  }) {
    if (file.existsSync()) {
      final current = file.readAsStringSync().replaceAll('\r\n', '\n');
      if (current == content) {
        return SetupAction(
          target: target,
          path: file.path,
          action: 'Skill already up to date.',
          status: 'unchanged',
        );
      }
      if (!force) {
        return SetupAction(
          target: target,
          path: file.path,
          action: 'Existing skill differs (pass --force to update).',
          status: 'skipped',
        );
      }
    }

    return SetupAction(
      target: target,
      path: file.path,
      action: file.existsSync() ? 'Update embedded skill' : 'Install skill',
      status: 'planned',
      content: content,
    );
  }
}
