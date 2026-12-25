import 'dart:convert';

import '../agents/agent_setup.dart';
import '../auth/admin_links.dart';
import '../auth/auth_inspector.dart';
import '../auth/oidc_generator.dart';
import '../checks/doctor_service.dart';
import '../checks/outdated_service.dart';
import '../checks/preflight_service.dart';
import '../pub_api/models.dart';
import '../release/publisher_service.dart';
import '../release/release_notes.dart';
import '../release/release_planner.dart';
import '../release/release_tracker.dart';
import '../release/version_bumper.dart';
import '../workspace/models.dart';

/// Formats structured domain results into either pretty JSON (`--json`) or
/// concise, scannable plain-text tables.
abstract final class CliRenderer {
  static String json(Object? data) =>
      const JsonEncoder.withIndent('  ').convert(data);

  static String doctor(DoctorReport report) {
    final buf =
        StringBuffer()..writeln(
          'pubpilot ${report.pubpilotVersion} — doctor (${report.ok ? 'OK' : 'ISSUES FOUND'})',
        );
    for (final c in report.checks) {
      final icon = c.ok ? '[ok]' : '[!!]';
      buf.writeln('  $icon ${c.name}: ${c.summary}');
      if (c.hint != null) buf.writeln('       -> ${c.hint}');
    }
    return buf.toString().trimRight();
  }

  static String status(
    WorkspaceInfo ws,
    Map<String, PackageHealthReport> liveByName, {
    ReleaseReport? release,
  }) {
    final buf =
        StringBuffer()
          ..writeln(
            'Workspace (${ws.kind.name}): ${ws.rootPath}'
            '${ws.gitRemoteSlug != null ? ' [${ws.gitRemoteSlug}]' : ''}',
          )
          ..writeln(
            'Publishable: ${ws.publishablePackages.length}/${ws.packages.length} '
            '| Waves: ${ws.publishWaves.length}',
          );
    for (var i = 0; i < ws.publishWaves.length; i++) {
      buf.writeln('  Wave ${i + 1}: ${ws.publishWaves[i].join(', ')}');
    }
    buf.writeln();
    for (final pkg in ws.packages) {
      final live = liveByName[pkg.name];
      final liveVer =
          live == null
              ? 'offline'
              : (live.existsOnPubDev
                  ? (live.packageInfo?.latestVersion ?? '?')
                  : 'unpublished');
      final score =
          live?.score != null
              ? ' (${live!.score!.grantedPoints}/${live.score!.maxPoints} pts)'
              : '';
      final pubTag = pkg.isPublishable ? '' : ' [private]';
      buf.writeln(
        '  - ${pkg.name} (${pkg.relativePath})$pubTag: '
        'local=${pkg.version ?? '-'} | pub.dev=$liveVer$score',
      );
    }
    if (ws.dependencyIssues.isNotEmpty) {
      buf.writeln('\nDependency issues:');
      for (final issue in ws.dependencyIssues) {
        buf.writeln('  [${issue.severity}] ${issue.message}');
      }
    }
    if (release != null) buf.writeln('\n${CliRenderer.release(release)}');
    return buf.toString().trimRight();
  }

  static String health(List<PackageHealthReport> reports) {
    final buf = StringBuffer();
    for (final r in reports) {
      if (!r.existsOnPubDev) {
        buf.writeln('${r.name}: not published on pub.dev (${r.pubDevUrl})');
        continue;
      }
      final pkg = r.packageInfo!;
      final score = r.score;
      buf.writeln('${r.name} ${pkg.latestVersion} (${r.pubDevUrl})');
      if (score != null) {
        buf.writeln(
          '  score: ${score.grantedPoints}/${score.maxPoints} | '
          'likes: ${score.likeCount} | 30d downloads: ${score.downloadCount30Days}',
        );
      }
      if (r.publisherId != null) {
        buf.writeln('  publisher: ${r.publisherId}');
      }
      if (pkg.isDiscontinued) {
        buf.writeln(
          '  DISCONTINUED${pkg.replacedBy != null ? ' (replaced by ${pkg.replacedBy})' : ''}',
        );
      }
      if (r.advisories.isNotEmpty) {
        buf.writeln('  advisories (${r.advisories.length}):');
        for (final adv in r.advisories) {
          buf.writeln('    - ${adv.id}: ${adv.summary}');
        }
      }
    }
    return buf.toString().trimRight();
  }

  static String search(String query, List<PubSearchItem> items) {
    if (items.isEmpty) return 'No packages found for "$query".';
    final buf = StringBuffer('pub.dev search "$query" (${items.length}):\n');
    for (final item in items) {
      final ver = item.latestVersion ?? '-';
      final pts =
          item.grantedPoints != null
              ? ' [${item.grantedPoints}/${item.maxPoints ?? 160} pts, ${item.likeCount ?? 0} likes]'
              : '';
      buf.writeln('  - ${item.name} $ver$pts');
      if (item.description != null && item.description!.isNotEmpty) {
        final short =
            item.description!.length > 100
                ? '${item.description!.substring(0, 99)}…'
                : item.description!;
        buf.writeln('    $short');
      }
    }
    return buf.toString().trimRight();
  }

  static String authStatus(AuthStatusReport report) {
    final c = report.localCredentials;
    final buf =
        StringBuffer()
          ..writeln('Recommended publish mode: ${report.recommendedMode}')
          ..writeln(
            'Local credentials: ${c.exists ? (c.isUsable ? 'USABLE' : 'EXPIRED/INVALID') : 'MISSING'} (${c.path})',
          );
    if (c.exists && c.validJson) {
      buf.writeln(
        '  refreshToken: ${c.hasRefreshToken ? 'present' : 'absent'} | '
        'accessToken expired: ${c.isExpired}'
        '${c.expiresAt != null ? ' (${c.expiresAt!.toIso8601String()})' : ''}',
      );
    }
    buf
      ..writeln(
        'CI env: GitHub Actions=${report.inGithubActions}, '
        'OIDC endpoint=${report.hasGithubOidcEndpoint}, '
        'PUB_TOKEN=${report.hasPubTokenEnv}, '
        'GCP creds=${report.hasGcpCredentialsEnv}',
      )
      ..writeln(
        'OIDC workflows: ${report.oidcWorkflowFiles.isEmpty ? 'none' : report.oidcWorkflowFiles.join(', ')}',
      );
    if (report.configuredTokenRepos.isNotEmpty) {
      buf.writeln(
        'Configured pub tokens: ${report.configuredTokenRepos.join(', ')}',
      );
    }
    if (report.hints.isNotEmpty) {
      buf.writeln('Hints:');
      for (final h in report.hints) {
        buf.writeln('  - $h');
      }
    }
    return buf.toString().trimRight();
  }

  static String adminLinks(List<AdminLinksBundle> bundles) {
    final buf = StringBuffer();
    for (final b in bundles) {
      buf
        ..writeln('${b.packageName} Admin: ${b.adminUrl}')
        ..writeln(
          '  GitHub OIDC -> Repo: ${b.githubRepository ?? '<owner>/<repo>'} '
          '| Tag pattern: ${b.suggestedTagPattern}'
          '${b.githubEnvironment != null ? ' | Env: ${b.githubEnvironment}' : ''}',
        )
        ..writeln('  Retract / Discontinue / Uploaders -> ${b.adminUrl}');
    }
    return buf.toString().trimRight();
  }

  static String oidcWorkflow(OidcWorkflowResult res) {
    final status =
        res.written
            ? 'Wrote ${res.relativePath}'
            : (res.alreadyExisted
                ? 'Preview only (${res.relativePath} already exists; pass --write --force to overwrite)'
                : res.otherWorkflows.isNotEmpty
                ? 'Preview only'
                : 'Preview only (pass --write to save ${res.relativePath})');
    final others =
        res.otherWorkflows.isEmpty
            ? ''
            : '\nThis repository already publishes with '
                '${res.otherWorkflows.join(', ')}. A second workflow would '
                'compete with it, so keep only one '
                '(--write needs --force here).';
    return '$status$others\nTag triggers: ${res.tagTriggers.join(', ')}\n\n${res.yaml}'
        .trimRight();
  }

  static String preflight(WorkspacePreflightReport report) {
    final buf =
        StringBuffer()..writeln(
          'Preflight (${report.ready ? 'READY' : 'BLOCKED'}): '
          '${report.packages.where((p) => p.ready).length}/${report.packages.length} package(s) ready',
        );
    for (final pkg in report.packages) {
      buf.writeln(
        '\n${pkg.packageName} ${pkg.version ?? '-'} — ${pkg.ready ? 'READY' : 'BLOCKED'}'
        '${pkg.score != null ? ' | score ${pkg.score!.grantedPoints}/${pkg.score!.maxPoints} (${pkg.score!.source})' : ''}',
      );
      for (final c in pkg.checks) {
        final icon = switch (c.status) {
          'pass' => '[PASS]',
          'warn' => '[WARN]',
          'skip' => '[SKIP]',
          _ => '[FAIL]',
        };
        buf.writeln('  $icon ${c.id}: ${c.message}');
      }
      if (pkg.nextActions.isNotEmpty) {
        buf.writeln('  Next: ${pkg.nextActions.join(' | ')}');
      }
    }
    return buf.toString().trimRight();
  }

  static String bump(BumpResult res) {
    final header =
        res.applied
            ? 'Applied version bump (${res.spec}):'
            : 'Dry-run version bump preview (${res.spec}) — pass --apply to write:';
    final buf = StringBuffer('$header\n');
    for (final item in res.items) {
      final depsNote =
          item.updatedInternalDeps.isEmpty
              ? ''
              : ' | synced deps: ${item.updatedInternalDeps.entries.map((e) => '${e.key} ${e.value}').join(', ')}';
      buf.writeln(
        '  - ${item.packageName}: ${item.previousVersion} -> ${item.nextVersion}'
        '${item.changelogUpdated ? ' (+CHANGELOG)' : ''}$depsNote',
      );
    }
    return buf.toString().trimRight();
  }

  static String plan(ReleasePlan plan) {
    final buf =
        StringBuffer()..writeln(
          'Release Plan (${plan.workspaceKind}) | OIDC workflow: ${plan.hasOidcWorkflow ? 'yes' : 'no'}',
        );
    final setup = plan.setup;
    for (final w in setup?.workflows ?? const []) {
      buf.writeln(
        '  Workflow ${w.file} | tags: ${w.tagTriggers.join(', ')}'
        '${w.environment != null ? ' | environment: ${w.environment}' : ''}',
      );
    }
    if (setup != null && setup.sharedTag) {
      buf.writeln('  One shared tag releases every package.');
    }
    for (final p in plan.packages) {
      final live =
          p.latestPublishedVersion ?? (p.isFirstPublish ? 'unpublished' : '?');
      buf.writeln(
        '  Wave ${p.wave} | ${p.packageName} ${p.localVersion} (pub.dev: $live) '
        '| mode: ${p.recommendedMode} | tag: ${p.gitTag}',
      );
      if (p.note != null) buf.writeln('         ${p.note}');
    }
    for (final run in plan.runs) {
      if (run.state.isActive) _writeRun(buf, run);
    }
    for (final warning in plan.warnings) {
      buf.writeln('  [WARN] $warning');
    }
    return buf.toString().trimRight();
  }

  static String publish(PublishReport report) {
    final buf =
        StringBuffer()..writeln(
          'Publish (${report.dryRun ? 'DRY-RUN' : report.mode.toUpperCase()}): '
          '${switch (report.exitCode) {
            0 => 'OK',
            3 => 'NOT FINISHED',
            5 => 'WAITING FOR APPROVAL',
            _ => 'FAILED',
          }}',
        );
    for (final o in report.outcomes) {
      buf.writeln(
        '  [${o.status}] ${o.packageName} ${o.version} (${o.mode}): ${o.message}',
      );
      if (o.pubDevUrl != null) buf.writeln('    url: ${o.pubDevUrl}');
    }
    for (final r in report.releases) {
      if (r.run != null && !r.allLive) _writeRun(buf, r.run!);
    }
    return buf.toString().trimRight();
  }

  /// Run link and approval steps of [run].
  static void _writeRun(StringBuffer buf, ReleaseRun run) {
    buf.writeln('  ${run.message}');
    if (run.approvalSteps.isEmpty) {
      if (run.url != null) buf.writeln('  Run: ${run.url}');
      return;
    }
    for (final (i, step) in run.approvalSteps.indexed) {
      buf.writeln('    ${i + 1}. $step');
    }
    buf.writeln('    pubpilot never approves a release: this step is yours.');
  }

  static String release(ReleaseReport report) {
    final buf = StringBuffer();
    for (final r in report.releases) {
      buf.writeln(
        'Release ${r.tag}: ${r.state.replaceAll('_', ' ').toUpperCase()} '
        '(${r.liveCount}/${r.packages.length} live)',
      );
      if (r.run != null) _writeRun(buf, r.run!);
      for (final p in r.packages) {
        final score = p.score;
        final note =
            p.error != null
                ? 'could not be checked: ${p.error}'
                : !p.live
                ? 'not live yet'
                : p.scoreReady && score != null
                ? 'live | score ${score.grantedPoints}/${score.maxPoints}'
                : 'live | no score for this version yet';
        buf.writeln('  - ${p.name} ${p.version}: $note');
      }
    }
    for (final warning in report.setup.warnings) {
      buf.writeln('  [WARN] $warning');
    }
    return buf.toString().trimRight();
  }

  /// One progress line for a release that is being followed.
  static String releaseProgress(TagRelease release) => [
    '${release.tag}: ${release.message}',
    ...?release.run?.approvalSteps.map((step) => '  $step'),
  ].join('\n');

  static String watch(WatchResult res) =>
      '${res.packageName} ${res.version} is LIVE at ${res.url} '
      '(${res.attempts} check(s), ${res.elapsed.inSeconds}s)'
      '${res.score != null ? ' | score ${res.score!.grantedPoints}/${res.score!.maxPoints}' : ''}';

  static String outdated(OutdatedReport report) {
    final buf =
        StringBuffer()..writeln(
          'Outdated (${report.packageName} via ${report.tool}): '
          '${report.directOutdatedCount} direct, '
          '${report.transitiveOutdatedCount} transitive, '
          '${report.riskCount} risk(s)',
        );
    if (report.packages.isEmpty) {
      buf.writeln('  All dependencies are up to date.');
      return buf.toString().trimRight();
    }
    for (final item in report.packages) {
      final flags = <String>[
        if (item.isCurrentAffectedByAdvisory) 'ADVISORY',
        if (item.isCurrentRetracted) 'RETRACTED',
        if (item.isDiscontinued) 'DISCONTINUED',
        if (item.isMajorBehind) 'MAJOR',
      ];
      final badge = flags.isEmpty ? '' : ' [${flags.join(', ')}]';
      buf.writeln(
        '  - ${item.name} (${item.kind}): '
        '${item.currentVersion ?? '-'} -> '
        'resolvable=${item.resolvableVersion ?? '-'}, '
        'latest=${item.latestVersion ?? '-'}$badge',
      );
    }
    return buf.toString().trimRight();
  }

  static String releaseNotes(ReleaseNotesResult res) => res.markdown;

  static String setupAgents(AgentSetupResult res) {
    final buf =
        StringBuffer()..writeln(
          'setup-agents (${res.scope}${res.dryRun ? ', dry-run' : ''}): '
          '${res.targets.join(', ')}',
        );
    for (final a in res.actions) {
      buf.writeln('  [${a.status}] (${a.target}) ${a.path} — ${a.action}');
    }
    return buf.toString().trimRight();
  }
}
