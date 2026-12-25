import '../agents/agent_setup.dart';
import '../core/exit_codes.dart';
import '../core/version.dart';

/// Builds the complete machine-readable CLI schema printed by `pubpilot schema --json`.
Map<String, Object?> buildCliSchema() => {
  'name': 'pubpilot',
  'version': pubpilotVersion,
  'description':
      'Pub.dev maintainer & publisher CLI and MCP server for humans and AI agents.',
  'globalFlags': {
    '--path': {
      'type': 'string',
      'default': '.',
      'description': 'Workspace or package root directory.',
    },
    '--json': {
      'type': 'bool',
      'default': false,
      'description': 'Emit structured JSON to stdout.',
    },
    '--no-cache': {
      'type': 'bool',
      'default': false,
      'description': 'Bypass local pub.dev disk cache.',
    },
    '--version': {
      'type': 'bool',
      'default': false,
      'description': 'Print pubpilot version.',
    },
    '--help': {
      'type': 'bool',
      'default': false,
      'description': 'Print usage information.',
    },
  },
  'exitCodes': {
    '${ExitCodes.ok}': 'Success',
    '${ExitCodes.error}': 'General or external tool failure',
    '${ExitCodes.notFound}':
        'Package, workspace, or target not found, or the watched release tag is not on GitHub',
    '${ExitCodes.timeout}':
        'Timeout waiting for pub.dev indexing, a release run or subprocess',
    '${ExitCodes.gateFailed}':
        'Pre-flight check, score threshold, or first-publish policy failed',
    '${ExitCodes.authOrConfirmationRequired}':
        'Authentication missing, --confirm approval required, or a GitHub run waits for approval by a person',
    '${ExitCodes.usage}': 'Invalid CLI arguments or usage error',
  },
  'commands': [
    {
      'name': 'doctor',
      'mutates': false,
      'description':
          'Check Dart/Flutter SDK, git, pana, auth, and workspace setup.',
      'options': const <String, Object?>{},
    },
    {
      'name': 'status',
      'mutates': false,
      'description':
          'Show workspace packages, publish waves, live pub.dev version drift, and the state of the GitHub release run.',
      'options': {'--offline': 'Skip live pub.dev API lookups.'},
    },
    {
      'name': 'health',
      'mutates': false,
      'usage': 'pubpilot health [package | --all]',
      'description':
          'Fetch live pub.dev score, downloads, publisher, and security advisories.',
      'options': {'--all': 'Inspect every publishable workspace package.'},
    },
    {
      'name': 'search',
      'mutates': false,
      'usage': 'pubpilot search <query>',
      'description':
          'Search pub.dev packages with live version and score enrichment.',
      'options': {'--limit': 'Max packages to return (default 10).'},
    },
    {
      'name': 'auth status',
      'mutates': false,
      'description':
          'Inspect local pub-credentials.json metadata (no raw tokens), CI env, and OIDC workflows.',
      'options': const <String, Object?>{},
    },
    {
      'name': 'auth admin-links',
      'mutates': false,
      'usage': 'pubpilot auth admin-links [package]',
      'description':
          'Generate exact pub.dev Web Admin deep-links and OIDC/retract/discontinue fields.',
      'options': {
        '--environment': 'Optional GitHub Actions environment name.',
        '--tag-pattern': 'Override suggested tag pattern.',
        '--retract-version': 'Version to highlight in retract instructions.',
        '--replaced-by': 'Replacement package name when discontinuing.',
      },
    },
    {
      'name': 'oidc init',
      'mutates': true,
      'usage': 'pubpilot oidc init [--write] [--force] [--environment <env>]',
      'description':
          'Preview or write official tag-triggered GitHub Actions OIDC publish workflow.',
      'options': {
        '--write':
            'Write .github/workflows/publish.yml (otherwise preview only).',
        '--force': 'Overwrite existing workflow file.',
        '--environment': 'Optional GitHub Actions deployment environment.',
        '--file': 'Workflow filename (default publish.yml).',
      },
    },
    {
      'name': 'preflight',
      'mutates': false,
      'usage': 'pubpilot preflight [package]',
      'description':
          'Run full pre-publish gate suite (git, pubspec, deps, changelog, format, analyze, tests, dry-run, pana/rubric, live check, release tag and GitHub run).',
      'options': {
        '--allow-dirty': 'Do not fail on uncommitted git changes.',
        '--skip-tests': 'Skip dart/flutter test step.',
        '--skip-dry-run': 'Skip pub publish --dry-run step.',
        '--skip-live-check':
            'Skip live pub.dev existence/duplicate version check.',
        '--skip-score': 'Skip pana/static score step.',
        '--require-pana': 'Fail if pana is not installed.',
        '--min-score': 'Minimum required score (0-160).',
      },
    },
    {
      'name': 'outdated',
      'mutates': false,
      'usage': 'pubpilot outdated [package] [--direct-only] [--no-transitive]',
      'description':
          'Audit outdated, discontinued, retracted, or advisory-affected dependencies via pub outdated --json.',
      'options': {
        '--direct-only': 'Show only direct and dev dependencies.',
        '--no-transitive': 'Exclude transitive dependencies.',
      },
    },
    {
      'name': 'notes',
      'mutates': false,
      'usage':
          'pubpilot notes [package] [--since <ref>] [--version <ver>] [--format markdown|github] [--date]',
      'description':
          'Draft categorized Keep a Changelog / GitHub release notes from Conventional Commits.',
      'options': {
        '--since': 'Base git ref or tag (defaults to latest git tag).',
        '--version': 'Version heading override.',
        '--format': 'markdown (default) or github.',
        '--date': 'Append YYYY-MM-DD to heading.',
        '--include-internal': 'Include chore/ci/style/test/build commits.',
      },
    },
    {
      'name': 'bump',
      'mutates': true,
      'usage':
          'pubpilot bump <patch|minor|major|pre|x.y.z> [package] [--apply]',
      'description':
          'Preview or apply lossless pubspec.yaml version bumps, sibling dep sync, and CHANGELOG updates.',
      'options': {
        '--apply': 'Write changes to disk (dry-run preview when omitted).',
        '--note': 'Release note line inserted into CHANGELOG.md.',
        '--from-git':
            'Draft changelog bullets from Conventional Commits since last tag.',
        '--no-changelog': 'Do not modify CHANGELOG.md.',
        '--no-sync-deps':
            'Do not synchronize intra-workspace sibling constraints.',
        '--pre-id': 'Prerelease identifier when using `pre` (default dev).',
      },
    },
    {
      'name': 'plan',
      'mutates': false,
      'usage': 'pubpilot plan [package]',
      'description':
          'Generate wave-ordered release plan with exact tags, first-publish notices, and modes, using the existing publish workflow and any release already under way.',
      'options': {'--offline': 'Skip live pub.dev version checks.'},
    },
    {
      'name': 'publish',
      'mutates': true,
      'usage':
          'pubpilot publish [package] [--mode auto|oidc|local|service-account] [--dry-run] [--confirm] [--watch]',
      'description':
          'Run mandatory preflight and execute gated pub.dev release.',
      'options': {
        '--mode': 'Publish mode: auto, oidc, local, or service-account.',
        '--dry-run':
            'Run preflight and preview publish plan without uploading or pushing tags.',
        '--confirm':
            'Explicit human approval required before mutating pub.dev or pushing tags.',
        '--watch': 'Poll pub.dev after publishing until version is live.',
        '--wait-score':
            'Also wait until pana score updates when --watch is set.',
        '--stop-on-approval':
            'With --watch, return (exit 5) when the GitHub run waits for approval.',
        '--timeout': 'Watch timeout in seconds (default 300).',
        '--remote': 'Git remote name for OIDC tag push (default origin).',
        '--allow-dirty': 'Allow dirty working tree during preflight.',
        '--skip-tests': 'Skip package test step during preflight.',
        '--min-score': 'Minimum required score (0-160).',
      },
    },
    {
      'name': 'watch',
      'mutates': false,
      'usage':
          'pubpilot watch [--tag <tag>] | pubpilot watch <package> <version>',
      'description':
          'Without arguments, follow the whole release: the GitHub run its tag started and every package until all are live. With a package and version, poll pub.dev for that one.',
      'options': {
        '--wait-score': 'Wait until pub.dev score updates.',
        '--tag': 'Release tag to follow (default: tag of the local versions).',
        '--stop-on-approval':
            'Return (exit 5) as soon as the run waits for approval.',
        '--timeout':
            'Timeout in seconds (default 300; up to 86400 for a release).',
        '--interval': 'Poll interval in seconds (default 5).',
      },
    },
    {
      'name': 'mcp',
      'mutates': false,
      'usage': 'pubpilot mcp [--allow-publish]',
      'description': 'Start the dart_mcp stdio server for AI coding agents.',
      'options': {
        '--allow-publish':
            'Enable confirmed publish_package mutations (or env PUBPILOT_ALLOW_PUBLISH=true).',
      },
    },
    {
      'name': 'setup-agents',
      'mutates': true,
      'usage': 'pubpilot setup-agents [targets... | --all]',
      'description':
          'Configure MCP server and install embedded Agent Skills for AI coding agents.',
      'supportedTargets':
          AgentSetupService.allTargets.map((t) => t.name).toList(),
      'options': {
        '--all': 'Configure all supported agents.',
        '--scope': 'project (default) or global.',
        '--dry-run': 'Preview file changes without writing.',
        '--force': 'Overwrite differing existing pubpilot entries/skills.',
        '--allow-publish':
            'Include --allow-publish in generated MCP server args.',
        '--no-skills': 'Skip installing SKILL.md files.',
        '--no-mcp': 'Skip writing MCP config files.',
      },
    },
    {
      'name': 'skills',
      'mutates': false,
      'usage': 'pubpilot skills <list | show <name> | export <dir>>',
      'description':
          'List, display, or export embedded universal Agent Skills.',
      'options': const <String, Object?>{},
    },
    {
      'name': 'agent-guide',
      'mutates': false,
      'description':
          'Print compact prompt-ready workflow cheat sheet for AI agents.',
      'options': const <String, Object?>{},
    },
    {
      'name': 'schema',
      'mutates': false,
      'description':
          'Print machine-readable JSON schema of all commands, flags, and exit codes.',
      'options': const <String, Object?>{},
    },
  ],
};
