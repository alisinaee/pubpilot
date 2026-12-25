# Changelog

All notable changes to `pubpilot` are documented in this file.

## Unreleased

### Added
- **Follow a whole release:** `pubpilot watch` without arguments (MCP: `watch_version` without `package`) finds the GitHub Actions run that the release tag started and follows every package until all are live on pub.dev, then shows their scores. `--tag` picks another release.
- **Waiting for approval is its own state:** when the run waits on a protected environment, `watch`, `status`, `plan` and `publish --watch` name the environment and give the run link and the steps to approve it. This is exit code `5`, not a timeout. pubpilot only reads from GitHub and never approves. `--stop-on-approval` returns at once (the default over MCP).
- **`release_tag` preflight check:** fails when a release of the same version is already running or waiting on GitHub, so nobody publishes twice. Warns when the tag starts no workflow, the workspace versions differ, or the workflow leaves out or misorders packages.
- `status` shows the state of the release run: running, waiting for approval, failed, rejected, cancelled or done.

### Changed
- `plan`, `publish`, `oidc init` and `auth admin-links` read the tag pattern and environment from an existing publish workflow when `tag_pattern` and `github_environment` are not set. A workspace released by one `v<version>` tag no longer gets one tag per package.
- `oidc init --write` does not add a second workflow when another one already publishes the repository, unless you pass `--force`.
- `publish` refuses a tag that is already on GitHub, that would start no workflow, or that also releases packages you did not select. With one shared tag and no `--watch`, it no longer waits between waves, because the workflow orders the packages.
- `publish` returns exit code `5` when the run waits for approval and `3` when it is not finished in time.
- The preflight `score` check lists what costs points, and warns when `pana` reports less than the full score.

### Fixed
- `--wait-score` never finished, because pub.dev no longer sends the field it waited for. It now waits until pub.dev has scored the new version itself.
- `watch` and `publish --watch` no longer stop at the first short network failure.

## 0.2.1

### Changed
- Upgraded GitHub Actions workflows and generated OIDC templates to `actions/checkout@v7`, `actions/upload-artifact@v7`, and `actions/download-artifact@v8`.

## 0.2.0

### Added
- **`pubpilot outdated` (CLI) & `check_outdated` (MCP):** Audits outdated, discontinued, retracted, and advisory-affected dependencies via `pub outdated --json` (returning exit code `4` on risk findings).
- **`pubpilot notes` (CLI) & `draft_release_notes` (MCP):** Drafts categorized *Keep a Changelog* or GitHub release notes from Conventional Commits (`feat`, `fix`, `perf`/`refactor`/`docs`, `!` breaking) with optional `--date` and compare URLs; added `--from-git` to `pubpilot bump`.
- **2026 static rubric checks:** Added HTTPS-only URL checks (including `funding`), `dartdoc` public-type coverage (≥ 20%), Wasm readiness scan (flags `dart:html`, `dart:js`, `dart:js_util`), Swift Package Manager `Package.swift` check for iOS/macOS Flutter plugins, strict `topics` regex validation, and `screenshots` existence/format/4 MB checks.

### Changed
- Upgraded generated GitHub Actions OIDC templates and repo workflows to Node.js 24 actions (`actions/checkout@v6`, `actions/upload-artifact@v6`, `actions/download-artifact@v7`).
- Isolated `macos-arm64` release build in `.github/workflows/release.yml` so Apple Silicon queue saturation never blocks `linux-x64`, `macos-x64`, and `windows-x64` GitHub Releases.
- Added grouped weekly `.github/dependabot.yml` updates for `pub` and `github-actions`.
- Dark-padded `screenshots/cli-showcase.png` so pub.dev's `190x190` sidebar thumbnail blends cleanly in dark mode.

## 0.1.1

- New README with a hero image, diagrams and example agent prompts, plus guides for getting started, the CLI, MCP and agents, and OIDC publishing. Screenshots now show on pub.dev.
- `oidc init`, `auth admin-links` and their MCP tools now use `tag_pattern` and `github_environment` from config.
- Shared lockstep tags (such as `v{{version}}`) now work in multi-package workspaces: `oidc init` generates one ordered workflow, and `publish --mode oidc` creates each tag once.
- Generated Flutter workflows now run `dart-lang/setup-dart`, which sets up the pub.dev OIDC token.
- `bump --note` is no longer dropped when `## Unreleased` already has entries, and `###` subsections and CRLF files are handled.
- `schema --json` now lists `--retract-version` and `--replaced-by` for `auth admin-links`.

## 0.1.0

- Initial release of `pubpilot` — unified pure-Dart Pub.dev Maintainer & Publisher CLI and MCP server.
- Automatic workspace resolution for single packages, Dart pub workspaces (`workspace:`), and Melos monorepos with deterministic topological publish waves and intra-workspace constraint checks.
- Typed `pub.dev` REST client (`package`, `score`, `metrics`, `advisories`, `publisher`, `search`, `health`, and live version/score `watch`) with on-disk TTL caching.
- Safe auth inspector (`pub-credentials.json` metadata without token leakage), CI/OIDC detector, `.github/workflows/publish.yml` OIDC generator, and exact pub.dev Web Admin deep-link builder.
- Pre-flight gate suite (`git`, `pubspec`, workspace deps, `CHANGELOG.md`, `dart format`, `dart analyze`, `dart test`, parsed `dart pub publish --dry-run`, `pana` JSON scorer with static rubric fallback, and live pub.dev version validation).
- Lossless `yaml_edit` version bumper, changelog updater, release planner, and hybrid gated publisher (`oidc`, `local`, `service-account`) with first-publish protection.
- Full CLI (`--json`, deterministic exit codes, `schema --json`, `agent-guide`) + `dart_mcp` stdio MCP server (`pubpilot mcp`) with 12 tools, 4 prompts, resources, and prompt-injection framing.
- Embedded universal Agent Skills (`pubpilot-release`, `pubpilot-audit`, `pubpilot-oidc`, `pubpilot-cli`) and `pubpilot setup-agents` auto-installer for Claude Code, Codex, Cursor, Antigravity, Gemini CLI, VS Code Copilot, Windsurf, OpenCode, and Cline/Roo.
