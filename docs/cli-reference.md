# CLI Reference

Every `pubpilot` command supports these global flags (placed before or after the subcommand):

| Flag | Short | Description |
| :--- | :---: | :--- |
| `--path <dir>` | `-p` | Workspace or package root directory (defaults to current directory) |
| `--json` | — | Emit structured, machine-readable JSON to `stdout` |
| `--no-cache` | — | Bypass the local 5-minute pub.dev disk TTL cache |
| `--version` | `-V` | Print `pubpilot` version |
| `--help` | `-h` | Print usage help |

---

## Exit Codes

| Code | Constant | Meaning |
| :---: | :--- | :--- |
| `0` | `ok` | Command succeeded |
| `1` | `error` | Unexpected or external tool failure |
| `2` | `notFound` | Package, skill, or workspace directory not found |
| `3` | `timeout` | Timed out waiting for pub.dev indexing or subprocess |
| `4` | `gateFailed` | Pre-flight gate, score threshold, or first-publish policy failed |
| `5` | `authOrConfirmationRequired` | Missing credentials or missing `--confirm` approval |
| `64` | `usage` | Invalid CLI arguments or option values |

---

## Commands

### `doctor`
Checks Dart SDK, Flutter SDK (when the workspace uses Flutter or `flutter` is on `PATH`), `git`, `pana`, workspace layout, and auth readiness.

```bash
pubpilot doctor
pubpilot doctor --json
```

### `status`
Shows workspace kind, git remote slug, topological publish waves, internal dependency issues, and local vs live pub.dev version drift + scores.

```bash
pubpilot status
pubpilot status --offline --json
```

### `health [package | --all]`
Fetches live pub.dev score (granted/max points, likes, 30-day downloads), verified publisher, version list, discontinuation status, and OSV security advisories.

```bash
pubpilot health logspy
pubpilot health --all --json
```

### `search <query>`
Searches pub.dev and enriches hits with latest version, score, likes, and description.

```bash
pubpilot search "flutter logger" --limit 10 --json
```

### `auth status`
Inspects local `pub-credentials.json` metadata (**never** outputs raw tokens), CI/OIDC env vars (`GITHUB_ACTIONS`, `ACTIONS_ID_TOKEN_REQUEST_URL`, `PUB_TOKEN`, `GOOGLE_APPLICATION_CREDENTIALS`), `dart pub token list`, and existing `.github/workflows/`.

### `auth admin-links [package]`
Outputs direct `https://pub.dev/packages/<pkg>/admin` deep-links and copy-pasteable config fields for web-cookie-only actions:
- Enable GitHub Actions OIDC (`--environment`, `--tag-pattern`; default to config `github_environment`, `tag_pattern`)
- Enable GCP Service Account
- Retract version (`--retract-version`, 7-day window)
- Discontinue package (`--replaced-by`)
- Manage uploaders & Verified Publisher transfer

### `oidc init`
Previews (default) or writes (`--write`) an official tag-triggered `.github/workflows/publish.yml` tailored for single Dart, Flutter, or multi-package workspaces. Triggers follow config `tag_pattern` (a multi-package pattern without `{{name}}` produces one lockstep workflow); the environment comes from `--environment`, else `github_environment`.

```bash
pubpilot oidc init
pubpilot oidc init --write --environment pub.dev
pubpilot oidc init --write --force --file release.yml
```

### `preflight [package]`
Runs the 10-point pre-publish gate suite:
1. `git_clean` — Working tree clean (`--allow-dirty` to warn instead of fail)
2. `pubspec_metadata` — Valid semver, description (warns outside 60–180 chars), `LICENSE`, `README.md`
3. `workspace_deps` — Sibling `pub_semver` constraints, cycle check, rejects sibling `path:`/`git:` deps
4. `changelog` — `CHANGELOG.md` heading matching package version (empty section only warns)
5. `format` — `dart format --output=none --set-exit-if-changed .`
6. `analyze` — `dart analyze` (or `flutter analyze`)
7. `tests` — `dart test` (or `flutter test`, skip via `--skip-tests`)
8. `dry_run` — Parsed `dart pub publish --dry-run` (file list, compressed bytes, warnings, errors; handles Dart 3.12+ tree & exit 65 warnings)
9. `score` — `pana --json` when installed, or built-in 160-point static rubric (`--min-score N`, `--require-pana`)
10. `pub_dev_live` — Checks live pub.dev for `isFirstPublish`, blocks duplicate version uploads, warns on non-monotonic versions

Individual gates can also be skipped with `--skip-dry-run`, `--skip-score`, and `--skip-live-check`.

### `outdated [package]`
Wraps `dart pub outdated --json` (or `flutter pub outdated --json`) to flag stale, major-behind, discontinued, retracted, and advisory-affected dependencies. Returns exit code `4` when any risk is detected.

```bash
pubpilot outdated
pubpilot outdated --direct-only --json
```

### `notes [package]`
Drafts categorized *Keep a Changelog* or GitHub release notes from Conventional Commits since the last git tag (`--since`, `--version`, `--format markdown|github`, `--date`, `--include-internal`).

```bash
pubpilot notes --date
pubpilot notes --format github --since v0.1.0 --json
```

### `bump <patch|minor|major|pre|x.y.z> [package]`
Dry-run preview by default. Pass `--apply` to write changes losslessly via `yaml_edit` (preserving YAML comments), synchronize intra-workspace sibling constraints, and promote `## Unreleased` in `CHANGELOG.md` (a `--note` is appended after its existing entries).

```bash
pubpilot bump patch
pubpilot bump minor --apply --note "- Add streaming API."
pubpilot bump pre --pre-id beta --apply
pubpilot bump 2.0.0 my_pkg --apply --no-sync-deps
```

`--no-changelog` leaves `CHANGELOG.md` untouched.

### `plan [package]`
Computes deterministic topological waves, exact git tags, first-publish warnings, and recommended publish mode (`oidc`, `local`, `service-account`, `manual-first-publish`, or `skip-already-published`). `--offline` skips the live pub.dev lookups.

### `publish [package]`
Runs mandatory preflight, enforces the pub.dev v1 manual-publish rule, requires `--confirm` (unless `--dry-run`), and publishes wave-by-wave:

- `--mode auto|oidc|local|service-account`
- `--dry-run` — Validate & preview only
- `--confirm` — Single explicit approval gate
- `--watch` — Poll pub.dev until live
- `--wait-score` — While watching, also wait for the score update
- `--timeout <sec>` — Watch timeout (default `300`)
- `--remote <name>` — Git remote for OIDC tag push (default `origin`)
- `--allow-dirty`, `--skip-tests`, `--min-score N` — Passed to preflight

### `watch <package> <version>`
Polls pub.dev until `<version>` is live (and optionally until its `pana` score updates with `--wait-score`). `--timeout <sec>` (default `300`) and `--interval <sec>` (default `5`) control polling.

### `mcp`
Starts the `dart_mcp` stdio server. Add `--allow-publish` (or set `PUBPILOT_ALLOW_PUBLISH=true`) to enable confirmed `publish_package` mutations.

### `setup-agents [targets... | --all]`
Non-destructively configures MCP server entries and installs all 4 embedded `SKILL.md` skills for `claude`, `codex`, `cursor`, `antigravity`, `gemini`, `vscode`, `windsurf`, `opencode`, and `cline`. Supports `--scope project|global`, `--dry-run`, `--force`, `--allow-publish`, `--no-skills`, and `--no-mcp`.

### `skills <list | show <name> | export <dir>>`
Lists, prints, or exports the 4 embedded universal Agent Skills (`pubpilot-release`, `pubpilot-audit`, `pubpilot-oidc`, `pubpilot-cli`).

### `agent-guide` & `schema`
- `pubpilot agent-guide` — Ultra-compact prompt cheat sheet for any LLM.
- `pubpilot schema --json` — Full machine-readable JSON schema of commands, options, and exit codes.
