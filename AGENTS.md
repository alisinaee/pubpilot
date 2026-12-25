# Notes for AI Agents Working on `pubpilot`

- Pure Dart `^3.7.0` single-package repository; zero Node.js or FFI dependencies.
- Keep `lib/src/agents/skills.g.dart` synchronized with `skills/*/SKILL.md` by running `dart run tool/gen_skills.dart` after editing any skill file.
- Verify changes with:
  - `dart run tool/gen_skills.dart --check`
  - `dart format --output=none --set-exit-if-changed .`
  - `dart analyze --fatal-infos`
  - `dart test`
  - `dart pub publish --dry-run`
- Never log, print, or serialize raw tokens from `pub-credentials.json`, `PUB_TOKEN`, or GCP keys. All external subprocess/HTTP errors must pass through `Redactor.redact`.
- Never allow silent publishing: `PublisherService` must always run `PreflightService` first, enforce explicit confirmation (`--confirm` / `confirm: true`), and block `oidc`/`service-account` for `isFirstPublish == true`.
- Preserve user YAML comments via `yaml_edit` in `VersionBumper`.
