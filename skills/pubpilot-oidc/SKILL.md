---
name: pubpilot-oidc
description: Configures zero-secret automated publishing to pub.dev using GitHub Actions OpenID Connect (OIDC) or Google Cloud Service Accounts, and produces exact pub.dev Web Admin deep-links for human-only admin actions (enabling OIDC, retracting, discontinuing, uploaders). Use when setting up automated pub.dev releases or handling pub.dev authentication.
---

# Set Up Automated Publishing (OIDC) & Pub.dev Auth

Goal: **zero stored credentials and minimum human verification** for every release after v1.

## Pub.dev Platform Rules to Respect

- **v1 must be published manually** via local `dart pub login` + `dart pub publish`. OIDC and GCP Service Accounts only work for *existing* packages.
- **Admin changes are Web-UI-only:** Enabling OIDC, retracting a version (7-day window), discontinuing, adding uploaders, or transferring to a Verified Publisher require an authenticated browser session on `https://pub.dev/packages/<pkg>/admin`. Never attempt to automate or scrape Google Sign-In cookies.
- **Tag-triggered only:** pub.dev rejects GitHub Actions OIDC publish attempts unless triggered by a matching Git tag push (`v{{version}}` or `<pkg>-v{{version}}`).

## Step 1: Inspect Current Auth & Workflow State

- MCP: `auth_status`
- CLI: `pubpilot auth status --json`

Check:
- `localCredentials.isUsable` (true when `pub-credentials.json` has an active or refreshable OAuth token).
- `oidcWorkflowFiles` (existing `.github/workflows/*.yml` with `id-token: write` + `pub publish`).
- `recommendedMode`.

If `oidcWorkflowFiles` is not empty, the repository already publishes this way. Keep that workflow and skip Step 2: a second one would compete for the same version. `release_plan` / `pubpilot plan` shows its tag, environment and any problem.

## Step 2: Generate `.github/workflows/publish.yml`

Preview first:
- MCP: `oidc_workflow` (`write: false`)
- CLI: `pubpilot oidc init --json`

Write to repo when ready:
- MCP: `oidc_workflow` (`write: true`, optional `environment: "pub.dev"`)
- CLI: `pubpilot oidc init --write --json`

`pubpilot` automatically tailors the workflow for single Dart packages, Flutter packages, or multi-package workspaces (routing `<pkg>-v*` tags to the right package directory). It follows config `tag_pattern` and `github_environment`, else the existing publish workflow; a multi-package pattern without `{{name}}` yields one lockstep workflow that publishes every package at the tagged version in dependency order.

## Step 3: Hand Off Exact One-Time Pub.dev Admin Values

- MCP: `admin_links`
- CLI: `pubpilot auth admin-links --json`

Give the user the exact clickable `adminUrl` (`https://pub.dev/packages/<pkg>/admin`) and copy-paste fields (`Repository`, `Tag pattern`, optional `Environment`) so the one-time setup takes under 30 seconds.

After that one-time link, future releases only require pushing the verified Git tag (`pubpilot publish --mode oidc --confirm`).
