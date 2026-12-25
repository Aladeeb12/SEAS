# SEAS OMR — Security and Quality Tooling Baseline

**Review date:** 25 December 2026  
**Repository visibility:** Public  
**Working branch:** `fix/strict-platform-role-scope`

This file records the security and quality controls configured for the repository. A configured workflow is not counted as a successful check until its run completes successfully on the commit under review.

## Tool coverage

| Tool | State in this change | Scope | Direct tool/license cost |
|---|---|---|---|
| GitHub CodeQL | Added | Python, JavaScript/TypeScript, GitHub Actions workflow analysis | Free for public repositories |
| Dependabot | Added | Pub/Dart, pip/Python, npm/JavaScript, GitHub Actions | Free |
| GitHub Secret Scanning | Native public-repository capability; repository alert setting not verified by the API | Supported credentials in repository history and new pushes | Free for public repositories |
| Dependency Review Action | Added for pull requests and manual base/head comparison | Newly introduced vulnerable dependencies, runtime and development scopes | No separate action fee for this public-repository setup |
| OpenSSF Scorecard | Added | Repository supply-chain practices and SARIF results | Free/open source |
| Trivy | Added | Filesystem, dependency manifests, secrets, misconfiguration; conditional container image scan | Free/open source |
| actionlint | Added | Workflow syntax, expressions, and common GitHub Actions mistakes | Free/open source |
| zizmor | Added | GitHub Actions security patterns and dangerous workflow constructs | Free/open source |
| pgTAP | Added to local PostgreSQL CI | PostgreSQL schema/RLS policy invariants; complemented by fixture-driven tenant-isolation tests | Free/open source |
| Flutter Integration Tests | Added | Cold app launch, actual Drift schema creation, unified login gate | Flutter SDK component; no separate license fee |
| Android Emulator + ADB | Already present; integration test added to the emulator run | APK installation/update and local database/outbox preservation | Android SDK tooling; standard public GitHub runner is free |
| Windows CI | Already present | Inno Setup identity and in-place upgrade/data preservation | Standard public Windows runner is free |

GitHub states that standard hosted runners are free and unlimited for public repositories. Artifact storage remains subject to the account's included storage allowance; the GitHub Free allowance is shared with GitHub Packages. No paid runner, hosted scanner, marketplace subscription, or external SaaS has been introduced.

## CodeQL language boundary

CodeQL is configured for:

- `actions`: GitHub Actions workflow source.
- `javascript-typescript`: the React/Vite frontend and Supabase Edge Functions.
- `python`: the FastAPI backend and Python utilities.

**Dart is not a supported CodeQL language.** SEAS Flutter/Dart remains checked by `dart analyze`, `flutter test`, and the new device-side Integration Test. CodeQL is not used as a substitute for those checks.

## Dependency update coverage and current gap

Dependabot is configured for:

- `/mobile` using the Pub ecosystem.
- `/backend` using pip requirements.
- `/frontend` using npm lockfile.
- `/` for GitHub Actions references.

The repository currently has `frontend/package-lock.json` and pinned `backend/requirements.txt`, but **does not contain `mobile/pubspec.lock`**. Dependabot's Pub ecosystem is configured, but the absence of the lockfile limits complete transitive dependency inventory and repeatable Dart dependency review. The lockfile should be generated with the repository's pinned Flutter toolchain and committed as a normal source change; this workflow does not silently manufacture or auto-push it.

No Deno dependency manifest/lockfile is present, so URL-imported Edge Function dependencies are not currently covered by a dedicated Dependabot ecosystem. Deno type-check remains in the existing CI; Trivy scans repository dependency/configuration files.

## Secret scanning and push protection

The repository is public. GitHub documents native secret scanning as free and automatic for public repositories; push protection for public repositories is also available at no charge. The GitHub repository metadata endpoint used for this audit did not return a `security_and_analysis` settings object, so the exact repository-level alert toggle could not be verified or changed through the available GitHub connection.

A second Trivy secret scan is included in CI. This does not replace GitHub's native secret-scanning alerts. Verify in **Settings → Code security and analysis** that secret-scanning alerts and push protection are enabled for this repository/account. Do not put signing material or tokens in workflow files; the existing Android Release signing values remain GitHub Secrets only.

## Initial scanner execution findings (25 December 2026)\n\nThe first run on the feature branch exposed these configuration issues and limitations:\n\n- actionlint and zizmor initially found a YAML syntax error in the PostgreSQL step. The complete step was replaced and the follow-up change corrected double-escaped tab separators that could otherwise invalidate TSV assertion parsing. actionlint also found a ShellCheck SC2129 style issue in GitHub output writes; the writes are now grouped into one redirection.\n- OpenSSF Scorecard v2.6.0 refused the feature branch with “Only the default branch main is supported”. Its workflow is restricted to `main`, scheduled runs, and manual default-branch runs. The Scorecard job is not expected to run on this unmerged feature branch.\n- Trivy completed the filesystem scan and successfully uploaded SARIF, but its blocking scan returned exit code 1. The first SARIF output did not print the finding details into the job log. A diagnostic-only table rerun has been added when the blocking scan fails; the enforcing HIGH/CRITICAL gate is unchanged.\n\n## Container scan applicability

No Dockerfile, Containerfile, Compose file, or built self-hosted server image is present in the current repository tree. Trivy filesystem and misconfiguration scanning is enabled now. The Trivy image job detects a Dockerfile and builds/scans an image when one exists; on the current tree it reports that image scanning is not applicable. No synthetic Dockerfile or container image has been invented merely to make the check appear green.

## PostgreSQL and tenant-isolation testing

A pgTAP suite checks RLS activation and the guardian read-policy wiring for `students`, `student_guardians`, and `student_exam_results`. It complements—not replaces—the existing transactional PostgreSQL suites, especially `verify_rev5_direct_api_invariants.sql`, whose T10 fixture verifies actual linked/unlinked student rows while running as `authenticated`.

## Current Windows update-test finding

The latest completed Windows attempt built the Release EXE and Inno Setup installer, but the upgrade-validation script failed at the precondition that waits for the Drift database file to appear after launching version 1. The app process remained open, but no first database query had forced Drift's lazy connection to create the file. The test therefore stopped **before installing version 2**; no Windows installer Artifact was uploaded. This is a real incomplete test, not a pass. The existing Windows test must be corrected to initialize the actual database through an application operation before seeding it; do not create a fake empty database to bypass the precondition.

## Workflow token permissions and action pinning

All repository workflows set a top-level empty permission set and grant only job-specific read permissions. Only SARIF publication jobs receive `security-events: write`; Scorecard additionally receives `id-token: write`. Checkouts disable credential persistence. Third-party actions are pinned to reviewed full commit SHAs and include release tags in comments; Dependabot is configured to maintain those pins.

The Dependency Review workflow runs for pull requests. A completed review requires a real pull request or a manual workflow-dispatch comparison. The existing open draft PR #4 targets `feature/stage3-functional-workflows` from a different head branch; the current working branch is not its head, so the action will not review this working branch until it is attached to a PR or a manual comparison is dispatched. No merge to `main` is performed by this tooling configuration.
