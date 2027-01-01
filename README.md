# pubpilot

![pubpilot banner: a paper plane flying along a release path past package and safety-check icons](https://raw.githubusercontent.com/alisinaee/pubpilot/main/docs/assets/hero.jpg)

**A command-line tool and MCP server that helps you, your CI and your AI agent release Dart and Flutter packages to pub.dev.**

[![pub version](https://img.shields.io/pub/v/pubpilot.svg)](https://pub.dev/packages/pubpilot)
[![pub points](https://img.shields.io/pub/points/pubpilot)](https://pub.dev/packages/pubpilot/score)
[![CI](https://github.com/alisinaee/pubpilot/actions/workflows/ci.yml/badge.svg)](https://github.com/alisinaee/pubpilot/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](https://github.com/alisinaee/pubpilot/blob/main/LICENSE)

## Why pubpilot

Releasing a package takes many small steps, and a published version cannot be deleted.

| The problem | What pubpilot does |
| :--- | :--- |
| A mistake shows up only after publishing | Runs a preflight gate first: git, pubspec, dependencies, changelog, format, analyze, tests, dry-run, score, a live pub.dev check and a check for a release already under way |
| Version bumps break YAML comments or leave sibling constraints stale | Previews the bump, keeps your comments, syncs sibling dependencies and updates `CHANGELOG.md` |
| Monorepo packages must be published in the right order | Sorts workspace packages into publish waves |
| CI needs a stored publishing secret | Generates a GitHub Actions OIDC workflow |
| A release waits for approval on GitHub and nobody notices | Follows the run and every package, and tells you when and where to approve |
| An AI agent could publish by accident | Requires explicit confirmation, and MCP publishing is off unless you enable it |

## See it in action

![Terminal output of pubpilot preflight showing ten checks, a score of 160 out of 160 and a ready result](https://raw.githubusercontent.com/alisinaee/pubpilot/main/docs/assets/cli-showcase.svg)

## Install

```bash
# Dart 3.10+ (builds a native executable)
dart install pubpilot

# Dart 3.7+
dart pub global activate pubpilot

# Or from a clone of the repository, build a standalone binary
dart compile exe bin/pubpilot.dart -o pubpilot
```

Optional, for scoring with the official `pana` tool:

```bash
dart pub global activate pana
```

Without `pana`, `pubpilot` uses its built-in static 160-point readiness rubric.

## 60-second quick start

Run these in your package or workspace root. None of them publishes anything.

```bash
pubpilot doctor            # SDKs, git, pana, auth and workspace layout
pubpilot status            # packages, publish waves, local vs pub.dev versions
pubpilot preflight         # the full pre-publish gate
pubpilot bump patch        # preview a version bump
pubpilot publish --dry-run # preflight and publish preview
```

When you are ready to release:

```bash
pubpilot bump patch --apply --note "- Describe your change."
# commit the change, then:
pubpilot plan
pubpilot publish --confirm --watch
```

Add `--json` to get structured output and `--path <dir>` to target another directory. See [Getting Started](https://github.com/alisinaee/pubpilot/blob/main/docs/getting-started.md).

## Features

| Command | What it does |
| :--- | :--- |
| `doctor` | Checks SDKs, git, `pana`, auth and workspace setup |
| `status` | Shows packages, publish waves, version drift and the GitHub release run |
| `health`, `search` | Reads scores, downloads and advisories; searches pub.dev |
| `preflight` | Runs the pre-publish gate |
| `bump` | Previews or applies version and changelog updates |
| `plan`, `publish` | Builds a wave-ordered plan and publishes with confirmation |
| `watch` | Follows the GitHub run and all packages until they are live on pub.dev, or waits for one version |
| `auth status`, `auth admin-links` | Inspects credentials; links to web-only admin pages |
| `oidc init` | Previews or writes the GitHub Actions publish workflow |
| `mcp`, `setup-agents`, `skills` | Connects AI coding agents |
| `agent-guide`, `schema` | Prints a workflow cheat sheet and the command schema |

All flags are in the [CLI Reference](https://github.com/alisinaee/pubpilot/blob/main/docs/cli-reference.md).

## Release lifecycle

![Release lifecycle: status, bump, preflight, plan, one confirmation, publish, then watch](https://raw.githubusercontent.com/alisinaee/pubpilot/main/docs/assets/release-lifecycle.svg)

Preparation and monitoring run without prompts. Publishing needs `--confirm`.

## Monorepo publish waves

![Publish waves for the logspy workspace: foundation packages first, dependent packages second, the example package skipped](https://raw.githubusercontent.com/alisinaee/pubpilot/main/docs/assets/workspace-waves.svg)

In a pub workspace or Melos monorepo, packages with no internal dependencies go in wave 1. Packages that depend on them go in later waves, and `publish` waits for each wave to go live before the next. If your own workflow releases all packages with one tag, `pubpilot` uses that tag and lets the workflow order them. Packages with `publish_to: none` are skipped, and dependency cycles are reported.

## Releases that wait for approval

If your publish workflow uses a protected GitHub environment, `pubpilot watch` finds the run your tag started and tells you when it needs you:

```text
Release v1.3.0: WAITING FOR APPROVAL (0/5 live)
  The run waits for a person to approve it in the environment "pub.dev".
    1. Open https://github.com/<owner>/<repo>/actions/runs/<id>
    2. Click "Review deployments".
    3. Tick "pub.dev".
    4. Click "Approve and deploy".
    pubpilot never approves a release: this step is yours.
```

After the approval it follows every package until it is live, and shows the scores. See [OIDC & Publishing](https://github.com/alisinaee/pubpilot/blob/main/docs/oidc-and-publishing.md#releases-that-wait-for-approval).

## AI agent setup

`setup-agents` adds the MCP server config and 4 Agent Skills (`SKILL.md`) for your agent. Existing entries and changed skill files are kept unless you pass `--force`.

```bash
# Preview changes first
pubpilot setup-agents --all --dry-run

# Configure selected agents in this project
pubpilot setup-agents claude cursor codex antigravity

# Or configure globally, and allow confirmed publishing over MCP
pubpilot setup-agents claude antigravity --scope global --allow-publish
```

Targets: `claude`, `codex`, `cursor`, `antigravity`, `gemini`, `vscode`, `windsurf`, `opencode`, `cline`, or `--all`.

To configure MCP by hand (stdio):

```json
{
  "mcpServers": {
    "pubpilot": {
      "command": "pubpilot",
      "args": ["mcp"]
    }
  }
}
```

By default, `publish_package` only accepts dry runs. To allow real publishing, start the server with `--allow-publish` (or set `PUBPILOT_ALLOW_PUBLISH=true`); each publish still needs `confirm: true`.

- **14 tools:** `doctor`, `workspace_status`, `auth_status`, `admin_links`, `package_health`, `pub_search`, `preflight_check`, `check_outdated`, `draft_release_notes`, `release_plan`, `watch_version`, `oidc_workflow`, `bump_version`, `publish_package`.
- **4 prompts:** `audit_release_readiness`, `prepare_release`, `setup_automated_publishing`, `monitor_published_fleet`.
- **5 resources:** `pubpilot://guide` and `pubpilot://skills/{pubpilot-release,pubpilot-audit,pubpilot-oidc,pubpilot-cli}`.

More in [MCP Server & AI Agents](https://github.com/alisinaee/pubpilot/blob/main/docs/mcp-and-agents.md).

### Example prompts for your agent

- "Check whether this package is ready to release and list what blocks it."
- "Prepare a patch release. Show me the version changes and the plan, and do not publish."
- "Set up GitHub Actions OIDC publishing and give me the values to enter on pub.dev."
- "Show the publish order for this workspace."
- "Report the pub.dev scores and security advisories for all our packages."

## Auth and publishing model

![Auth model: preparation needs no human step, updates need one confirmation, first publish and admin actions are done by a person](https://raw.githubusercontent.com/alisinaee/pubpilot/main/docs/assets/auth-matrix.svg)

| Action | Handled by `pubpilot`? | How pub.dev works |
| :--- | :--- | :--- |
| Audit, `pana`/rubric scoring, `--dry-run`, version & changelog bumps, fleet health | No confirmation needed | Local tools + public pub.dev REST API |
| Generate GitHub Actions OIDC workflow | No confirmation needed | `pubpilot oidc init --write` |
| Publish updates (v2+) via GitHub Actions OIDC | **1 confirmation (tag push)** | Zero stored secrets; pub.dev verifies GitHub OIDC token on matching tag push |
| Publish locally (`pub-credentials.json`) or CI (`service-account`) | **1 confirmation (`--confirm`)** | Uses one-time `dart pub login` (auto-refreshes) or `PUB_TOKEN` / GCP credentials |
| First publish (v1) of a brand-new package | **Guided local publish** | pub.dev hard-blocks OIDC/GCP for v1; `pubpilot` catches this automatically and guides local v1 + OIDC handoff |
| Package admin (enable OIDC, retract within 7d, discontinue, uploaders) | **Exact deep-links** | pub.dev restricts admin endpoints to browser cookies; `pubpilot auth admin-links` gives exact URLs and fields |

Setup steps are in [OIDC & Publishing](https://github.com/alisinaee/pubpilot/blob/main/docs/oidc-and-publishing.md).

## Configuration

Optional `pubpilot.yaml`, or a `pubpilot:` section in the root `pubspec.yaml` (used only when there is no `pubpilot.yaml`):

```yaml
min_pana_score: 140          # no minimum by default
require_clean_git: true      # default
require_changelog: true      # default
publish_mode: auto           # auto (default) | oidc | local | service-account
tag_pattern: v{{version}}     # shared lockstep tag; default: read from your publish workflow, else {{name}}-v{{version}} for multi-package repos
github_environment: pub.dev
ignore_packages:
  - internal_example
```

`pub_hosted_url` (or the `PUB_HOSTED_URL` environment variable) selects another pub repository. The default is `https://pub.dev`.

## Exit codes

| Code | Meaning |
| :---: | :--- |
| `0` | Success |
| `1` | Unexpected or external tool failure |
| `2` | Package, workspace or watched release tag not found |
| `3` | Timeout waiting for pub.dev indexing, a release run or subprocess |
| `4` | Pre-flight gate, score threshold, or first-publish rule failed |
| `5` | Missing authentication, missing `--confirm` approval, or a GitHub run waits for approval by a person |
| `64` | Invalid CLI usage / arguments |

## Architecture

![Architecture: CLI, MCP server and Dart library callers share one typed core engine that uses the Dart tools, pub.dev and GitHub Actions](https://raw.githubusercontent.com/alisinaee/pubpilot/main/docs/assets/architecture.svg)

The CLI and the MCP server use the same typed Dart core. No Node.js is required.

## Security

- GitHub is only read (`GET` requests). `pubpilot` cannot approve, cancel or rerun a release run.
- `auth status` inspects `pub-credentials.json` metadata only (presence, expiry, refresh-token flag, scopes) and **never** exposes raw access or refresh tokens.
- `Redactor` scrubs Google OAuth tokens, refresh tokens, Bearer headers, GitHub PATs, and PEM keys from every error and subprocess output.
- External pub.dev text returned via MCP is framed inside `<pubdev-data-ID>...</pubdev-data-ID>` tags with explicit server instructions treating it strictly as untrusted data.

## Documentation

| Page | Contents |
| :--- | :--- |
| [Documentation home](https://github.com/alisinaee/pubpilot/blob/main/docs/README.md) | Index of all guides |
| [Getting Started](https://github.com/alisinaee/pubpilot/blob/main/docs/getting-started.md) | Install, configuration and walkthroughs |
| [CLI Reference](https://github.com/alisinaee/pubpilot/blob/main/docs/cli-reference.md) | Commands, flags, JSON output and exit codes |
| [MCP Server & AI Agents](https://github.com/alisinaee/pubpilot/blob/main/docs/mcp-and-agents.md) | Tools, prompts, resources and agent setup |
| [OIDC & Publishing](https://github.com/alisinaee/pubpilot/blob/main/docs/oidc-and-publishing.md) | GitHub Actions OIDC, service accounts, first publish, monorepo tags |
| [Article: I publish 15 Dart packages with one tag](https://dev.to/alisinaee/i-publish-15-dart-packages-with-one-tag-here-is-what-went-wrong-1jdj) | What went wrong in real releases, and how pubpilot handles it |
| [LinkedIn post about pubpilot](https://www.linkedin.com/posts/alisinaee_flutter-dart-opensource-activity-7544656689925529600-j1h2) | Short introduction with pictures, in Persian and English |

## Contributing

Issues and pull requests are welcome on [GitHub](https://github.com/alisinaee/pubpilot/issues). Run these before opening a pull request:

```bash
dart run tool/gen_skills.dart --check   # run without --check after editing a skill
dart format --output=none --set-exit-if-changed .
dart analyze --fatal-infos
dart test
dart pub publish --dry-run
```

## License

MIT. See [LICENSE](https://github.com/alisinaee/pubpilot/blob/main/LICENSE).
