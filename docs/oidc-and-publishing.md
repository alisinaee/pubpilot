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
   `admin-links` does not read `tag_pattern` or `github_environment` from config; pass `--tag-pattern` / `--environment` if you override them.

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
- **Shared lockstep tag (e.g., [`logspy`](https://github.com/alisinaee/logspy)):** `tag_pattern: v{{version}}` in `pubpilot.yaml` changes the tags shown by `plan` and `publish`, but `oidc init` still generates `<pkg>-v*` triggers, and `publish --mode oidc` creates one tag per package (a shared name fails on the second). For lockstep releases, write the workflow yourself and push the single tag manually (`git tag v1.2.0 && git push origin v1.2.0`).
