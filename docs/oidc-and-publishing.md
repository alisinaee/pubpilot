# Zero-Secret Publishing (OIDC) & Auth Guide

`pubpilot` stays strictly within pub.dev's officially sanctioned authentication mechanisms — **never** automating or scraping Google Sign-In cookies.

---

## How Pub.dev Authentication Works

| Action | Allowed by pub.dev? | How `pubpilot` handles it |
| :--- | :---: | :--- |
| Audit, score, dry-run, bump, monitor | Public API / local | Fully autonomous |
| First publish (`v1`) of a new package | **Manual local only** | `pubpilot` detects HTTP 404, blocks OIDC/GCP, and guides `pubpilot publish --mode local --confirm` |
| Updating existing packages (`v2+`) via GitHub Actions | **Yes (OIDC)** | `pubpilot oidc init --write` generates tag-triggered workflow; push tag to publish with zero stored secrets |
| Updating via GCP / CI token | **Yes (`service-account`)** | Detects `PUB_TOKEN`, `GOOGLE_APPLICATION_CREDENTIALS`, or `dart pub token list` |
| Updating locally | **Yes (`local`)** | Uses one-time `dart pub login` (auto-refreshes from `pub-credentials.json`) behind `--confirm` |
| Admin tab (enable OIDC, retract within 7d, discontinue, uploaders, publisher transfer) | **Web session cookie only** | `pubpilot auth admin-links` prints direct `https://pub.dev/packages/<pkg>/admin` URLs and exact fields |

---

## Setting Up GitHub Actions OIDC (One Time per Package)

1. **Publish v1 manually (if brand new):**
   ```bash
   dart pub login
   pubpilot publish --mode local --confirm --watch
   ```

2. **Generate `.github/workflows/publish.yml`:**
   ```bash
   pubpilot oidc init --write
   ```
   `pubpilot` detects whether your repo is pure Dart, Flutter, or a multi-package workspace and configures `permissions: { id-token: write, contents: read }` with a matching tag trigger.

3. **Print the exact pub.dev Admin values:**
   ```bash
   pubpilot auth admin-links
   ```
   `oidc init` and `admin-links` read `tag_pattern` and `github_environment` from config, or from the publish workflow you already have. `admin-links --tag-pattern` / `--environment` override them; `oidc init` accepts `--environment`.

4. **Link on pub.dev (once per package):**
   Open `https://pub.dev/packages/<pkg>/admin` → **Automated publishing** → **Enable publishing from GitHub Actions**, paste the exact **Repository** (`owner/repo`), **Tag pattern** (`v{{version}}` or `<pkg>-v{{version}}`), and optional **Environment**.

5. **Ship every future version with one confirmation:**
   ```bash
   pubpilot bump patch --apply --note "- Summary of changes."
   git commit -am "chore: release 1.0.1" && git push
   pubpilot publish --mode oidc --confirm --watch
   ```

---

## Multi-Package Tag Patterns

- **Per-package tags (default for multi-package repos):** `<pkg>-v{{version}}` (e.g., `my_core-v1.2.0`). Ideal when packages version independently.
- **Shared lockstep tag (e.g., [`logspy`](https://github.com/alisinaee/logspy)):** `tag_pattern: v{{version}}` in `pubpilot.yaml`, or an existing workflow with a tag trigger such as `v[0-9]+.[0-9]+.[0-9]+*`. `oidc init` generates one workflow with one trigger. It goes through publishable packages in publish-wave order, skips those whose `pubspec.yaml` version differs from the tag or is already on pub.dev, publishes the rest, and waits up to about 15 minutes for each to become live before the next. `publish --mode oidc` creates and pushes each distinct tag once.

The tag releases **every** package at that version, so `publish <package>` is refused in `oidc` mode when the tag also releases packages that were not checked. Run `publish` without a package name. Set the same tag pattern (`v{{version}}`) on each package's pub.dev admin page.

A tag pattern must contain `{{version}}` once, may contain `{{name}}`, and otherwise only letters, digits, `_`, `.`, `/` and `-`. Re-run `pubpilot oidc init --write --force` after changing it.

Flutter workflows run `dart-lang/setup-dart` (which configures the pub.dev OIDC token) before `subosito/flutter-action`.

---

## Releases That Wait for Approval

A GitHub environment with a required reviewer is a good safety lock: the tag starts the run, but nothing is published until a person approves. `pubpilot` works with this, also when the workflow is your own:

1. **Before the tag:** `pubpilot preflight` checks every package in one go. It also fails when a release of the same version is already running or waiting.
2. **The tag:** push it yourself, or run `pubpilot publish --mode oidc --confirm --watch`.
3. **Follow it:** `pubpilot watch` shows the state of the run and of every package.

```text
Release v1.3.0: WAITING FOR APPROVAL (0/5 live)
  The run waits for a person to approve it in the environment "pub.dev".
    1. Open https://github.com/<owner>/<repo>/actions/runs/<id>
    2. Click "Review deployments".
    3. Tick "pub.dev".
    4. Click "Approve and deploy".
    pubpilot never approves a release: this step is yours.
```

`pubpilot` can only read from GitHub. It cannot approve, cancel or rerun anything.

If a run fails after some packages went live, `watch` names the missing ones. The live versions are permanent, so a rerun must skip them. The workflow from `oidc init` does this; a plain `dart pub publish --force` loop stops at the first package that is already live.
