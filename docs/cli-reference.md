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
| `2` | `notFound` | Package, skill, or workspace directory not found, or the watched release tag is not on GitHub |
| `3` | `timeout` | Timed out waiting for pub.dev indexing, a release run or subprocess |
| `4` | `gateFailed` | Pre-flight gate, score threshold, or first-publish policy failed |
| `5` | `authOrConfirmationRequired` | Missing credentials, missing `--confirm` approval, or a GitHub run waits for approval by a person |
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
Shows workspace kind, git remote slug, topological publish waves, internal dependency issues, and local vs live pub.dev version drift + scores. When a workflow publishes this repository on a tag, it also shows the state of the release run on GitHub (`release` in JSON).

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
- Enable GitHub Actions OIDC (`--environment`, `--tag-pattern`; default to config `github_environment`, `tag_pattern`, then to the existing publish workflow)
- Enable GCP Service Account
- Retract version (`--retract-version`, 7-day window)
- Discontinue package (`--replaced-by`)
- Manage uploaders & Verified Publisher transfer

### `oidc init`
Previews (default) or writes (`--write`) an official tag-triggered `.github/workflows/publish.yml` tailored for single Dart, Flutter, or multi-package workspaces. Triggers follow config `tag_pattern` (a multi-package pattern without `{{name}}` produces one lockstep workflow); the environment comes from `--environment`, else `github_environment`. When either is not set, it is read from an existing publish workflow.

If another workflow already publishes the repository, `--write` writes nothing unless you add `--force`: two workflows would compete for the same version.

```bash
pubpilot oidc init
pubpilot oidc init --write --environment pub.dev
pubpilot oidc init --write --force --file release.yml
```

### `preflight [package]`
Runs the 11-point pre-publish gate suite:
1. `git_clean` — Working tree clean (`--allow-dirty` to warn instead of fail)
2. `pubspec_metadata` — Valid semver, description (warns outside 60–180 chars), `LICENSE`, `README.md`
3. `workspace_deps` — Sibling `pub_semver` constraints, cycle check, rejects sibling `path:`/`git:` deps
4. `changelog` — `CHANGELOG.md` heading matching package version (empty section only warns)
5. `format` — `dart format --output=none --set-exit-if-changed .`
6. `analyze` — `dart analyze` (or `flutter analyze`)
7. `tests` — `dart test` (or `flutter test`, skip via `--skip-tests`)
8. `dry_run` — Parsed `dart pub publish --dry-run` (file list, compressed bytes, warnings, errors; handles Dart 3.12+ tree & exit 65 warnings)
9. `score` — `pana --json` when installed, or built-in 160-point static rubric (`--min-score N`, `--require-pana`). Warns and lists what costs points, because a published version cannot change
10. `pub_dev_live` — Checks live pub.dev for `isFirstPublish`, blocks duplicate version uploads, warns on non-monotonic versions
11. `release_tag` — Fails when a release of the same version is already running or waiting on GitHub. Warns when the tag was released before, starts no workflow, or when versions, workflow order or workflow package list do not fit

Individual gates can also be skipped with `--skip-dry-run`, `--skip-score`, and `--skip-live-check` (which also skips the GitHub lookup).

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
Computes deterministic topological waves, exact git tags, first-publish warnings, and recommended publish mode (`oidc`, `local`, `service-account`, `manual-first-publish`, `wait-for-running-release`, or `skip-already-published`). It uses the tag and workflow the repository already has, and warns when they do not fit. `--offline` skips the live pub.dev and GitHub lookups.

### `publish [package]`
Runs mandatory preflight, enforces the pub.dev v1 manual-publish rule, requires `--confirm` (unless `--dry-run`), and publishes wave-by-wave:

- `--mode auto|oidc|local|service-account`
- `--dry-run` — Validate & preview only
- `--confirm` — Single explicit approval gate
- `--watch` — Wait until live. In `oidc` mode this follows the GitHub run too
- `--stop-on-approval` — While watching, return (exit `5`) as soon as the run waits for approval
- `--wait-score` — While watching, also wait for the score update
- `--timeout <sec>` — Watch timeout (default `300`)
- `--remote <name>` — Git remote for OIDC tag push (default `origin`)
- `--allow-dirty`, `--skip-tests`, `--min-score N` — Passed to preflight

In `oidc` mode it refuses a tag that is already on GitHub or that would start no workflow. Outcome states: `tag_pushed`, `published`, `waiting_for_approval`, `failed`, `timed_out`, and `blocked` (not started, because an earlier release did not finish).

### `watch`
Follows the whole release of the workspace: the GitHub Actions run that the release tag started, and every package until all are live on pub.dev. Then it shows their scores. It is read-only.

```bash
pubpilot watch                          # the release of the local versions
pubpilot watch --timeout 3600           # keep waiting, also for the approval
pubpilot watch --stop-on-approval --json
pubpilot watch --tag v1.3.0
```

| State | Meaning | Exit code |
| :--- | :--- | :---: |
| `live` | Every package is on pub.dev | `0` |
| `waiting_for_approval` | A person must approve the run. The output has the environment, the link and the steps | `5` |
| `failed`, `rejected`, `cancelled` | The run ended without publishing everything. The output names the failed step and the missing packages | `1` |
| `not_started` | The tag is not on GitHub | `2` |
| `starting`, `running`, `indexing`, `not_live`, `unknown` | Not finished when the time was over. `indexing`: the run is done, pub.dev is not. `not_live`: there is no run to follow. `unknown`: GitHub could not be read | `3` |

- Progress goes to `stderr`, the result to `stdout`.
- `--wait-score` also waits until pub.dev has scored the new version. pub.dev reports this only for the latest stable version, so it cannot work for a prerelease.
- `--timeout <sec>` (default `300`, up to `86400`) and `--interval <sec>` (default `5`) control polling. Short network failures are retried.
- GitHub is read through the `gh` CLI when it is installed and logged in, else over HTTPS with `GH_TOKEN` or `GITHUB_TOKEN`. Public repositories also work without a login, but then GitHub is asked only once per minute.

### `watch <package> <version>`
Polls pub.dev until one `<version>` is live. If it is not live when the time is over and its release run waits for approval, the answer says so (exit `5`). `--timeout` goes up to `1800` here.

### `mcp`
Starts the `dart_mcp` stdio server. Add `--allow-publish` (or set `PUBPILOT_ALLOW_PUBLISH=true`) to enable confirmed `publish_package` mutations.

### `setup-agents [targets... | --all]`
Non-destructively configures MCP server entries and installs all 4 embedded `SKILL.md` skills for `claude`, `codex`, `cursor`, `antigravity`, `gemini`, `vscode`, `windsurf`, `opencode`, and `cline`. Supports `--scope project|global`, `--dry-run`, `--force`, `--allow-publish`, `--no-skills`, and `--no-mcp`.

### `skills <list | show <name> | export <dir>>`
Lists, prints, or exports the 4 embedded universal Agent Skills (`pubpilot-release`, `pubpilot-audit`, `pubpilot-oidc`, `pubpilot-cli`).

### `agent-guide` & `schema`
- `pubpilot agent-guide` — Ultra-compact prompt cheat sheet for any LLM.
- `pubpilot schema --json` — Full machine-readable JSON schema of commands, options, and exit codes.
