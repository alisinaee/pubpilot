# Getting Started with `pubpilot`

`pubpilot` works identically for **single Dart/Flutter packages**, **Dart 3.6+ pub workspaces** (`workspace:`), and **Melos monorepos** (`melos.yaml` or `melos:` in `pubspec.yaml`).

---

## 1. Installation

### Option A — Native AOT Executable via `dart install` (Recommended, Dart 3.10+)

```bash
dart install pubpilot
```

### Option B — Global Activation (Dart 3.7+)

```bash
dart pub global activate pubpilot
```

### Option C — Compile from Source

```bash
git clone https://github.com/alisinaee/pubpilot.git
cd pubpilot
dart pub get
dart compile exe bin/pubpilot.dart -o ~/.local/bin/pubpilot
```

Verify the install:

```bash
pubpilot --version
pubpilot doctor
```

### Optional: Official `pana` Scoring

`pubpilot` runs its built-in 160-point static readiness rubric offline when `pana` is absent. Install `pana` for exact official pub.dev scoring:

```bash
dart pub global activate pana
```

---

## 2. Single-Package Release Walkthrough

```bash
# 1. Inspect local workspace & live pub.dev version
pubpilot status

# 2. Check auth readiness (never prints raw tokens)
pubpilot auth status

# 3. Preview and apply a lossless patch bump (preserves pubspec.yaml comments!)
pubpilot bump patch
pubpilot bump patch --apply --note "- Fix edge case in parser."
git commit -am "chore: release"   # preflight fails on a dirty tree

# 4. Run the full 11-point pre-publish gate suite
pubpilot preflight

# 5. Review the release plan and confirm once
pubpilot plan
pubpilot publish --dry-run
pubpilot publish --confirm --watch
```

---

## 3. Multi-Package Monorepo Walkthrough

Inside a Dart pub workspace or Melos monorepo, `pubpilot` automatically:

- Skips private packages (`publish_to: none`).
- Detects circular internal dependencies.
- Validates every sibling version constraint with `pub_semver`.
- Computes deterministic **topological publish waves** (Wave 1 finishes before Wave 2 dependents publish).

```bash
pubpilot status
pubpilot preflight
pubpilot bump minor --apply --note "- Synchronized workspace release."
git commit -am "chore: release"
pubpilot plan
pubpilot publish --confirm --watch
```

If your own GitHub workflow publishes all packages on one `v<version>` tag, you need no configuration: `plan` reads the workflow. After the tag is pushed, follow the release with:

```bash
pubpilot watch
```

It tells you when the run waits for your approval and where to give it. See [OIDC & Publishing](oidc-and-publishing.md#releases-that-wait-for-approval).

To target only one package in a workspace, pass its name:

```bash
pubpilot preflight my_core_pkg
pubpilot bump patch my_core_pkg --apply
pubpilot publish my_core_pkg --confirm
```

---

## 4. Configuration (`pubpilot.yaml`)

Create an optional `pubpilot.yaml` at your repository root (or add a `pubpilot:` section to the root `pubspec.yaml`):

```yaml
# Minimum pana / static rubric score required to pass preflight (0–160)
min_pana_score: 140

# Block publishing when git working tree has uncommitted changes
require_clean_git: true

# Require a CHANGELOG.md heading matching pubspec.yaml version (an empty section only warns)
require_changelog: true

# Preferred publish mode: auto | oidc | local | service-account
publish_mode: auto

# Tag pattern override:
# - Default for single package: v{{version}}
# - Default for multi-package:  {{name}}-v{{version}}
# - If a workflow already publishes on a tag, its pattern is used instead of the default.
# A multi-package pattern without {{name}} is one shared lockstep tag (see the OIDC guide).
# Used by `plan`, `publish`, `oidc init` and `auth admin-links`.
tag_pattern: v{{version}}

# Optional GitHub Actions deployment environment
# (used by `oidc init` and `auth admin-links`; --environment overrides it;
# read from an existing publish workflow when not set)
github_environment: pub.dev

# Exclude extra packages from release waves
ignore_packages:
  - internal_bench
```

---

## 5. Caching

Read-only pub.dev REST API responses (`package`, `score`, `advisories`, `publisher`, `search`) are cached locally on disk with a 5-minute TTL (zero background daemons):

- **macOS / Linux:** `$XDG_CACHE_HOME/pubpilot` or `~/.cache/pubpilot`
- **Windows:** `%LOCALAPPDATA%\pubpilot\cache`
- **Override:** `PUBPILOT_CACHE_DIR=/path/to/dir`
- **Bypass per command:** `--no-cache`
