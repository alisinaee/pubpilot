# Changelog

All notable changes to `pubpilot` are documented in this file.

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
