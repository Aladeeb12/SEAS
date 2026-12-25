# SEAS OMR Android Release Signing Baseline — 4.1.0

## Approved distribution identity

- Android `applicationId` and namespace: `edu.seas.seas_mobile` (unchanged).
- First official Release baseline: `4.1.0`.
- Release signing: one owner-generated JKS keystore, retained outside Git, supplied to GitHub Actions through repository Secrets.
- Release certificate SHA-256 is checked on every Release APK before it is uploaded.
- Release `versionCode` is derived from the monotonically increasing Android workflow run number plus one. Skipped run numbers are permitted; a published code must never be reused or decreased.
- Windows keeps its legacy Inno Setup AppId (`SEAS OMR`), publisher, product name and installation directory so that a newer setup updates the existing installation.

## Create the one permanent Android Release key

The GitHub connection used for repository edits cannot write the repository's Secrets API. Do not put a keystore or password in Git, an issue, a PR, a workflow log, or an Actions artifact.

On the Windows machine that will retain the signing-key backup:

1. Install JDK 17+ and GitHub CLI (`gh`).
2. Run `gh auth login` with an account allowed to manage repository Actions secrets.
3. From a clean checkout of this branch, run:

```powershell
pwsh -NoProfile -ExecutionPolicy Bypass -File .\mobile\scripts\bootstrap_android_release_signing.ps1
```

4. Choose a strong password of at least 24 characters when prompted. Store it in a password manager.
5. The script creates exactly one JKS keystore at `%USERPROFILE%\SEAS-Signing\seas-release-key.jks`, reads its SHA-256 certificate fingerprint, and writes these five GitHub Actions secrets through `gh secret set`:

   - `ANDROID_KEYSTORE_BASE64`
   - `ANDROID_KEYSTORE_PASSWORD`
   - `ANDROID_KEY_ALIAS`
   - `ANDROID_KEY_PASSWORD`
   - `ANDROID_SIGNING_CERT_SHA256`

The script refuses to overwrite an existing keystore. Keep at least two encrypted backups of the JKS file in separate secure locations. The GitHub secret is the CI copy, not the only backup. Losing the private key permanently prevents Android updates signed by that identity.

## Release validation

The Android workflow builds two Release APKs signed by the same supplied key:

- the official `4.1.0` baseline APK, which is the only APK uploaded as the distributable release;
- a higher-version `4.1.1` validation candidate, used only to verify the next in-place update.

Both builds use the same owner-supplied keystore and are checked against `ANDROID_SIGNING_CERT_SHA256`. The emulator installs `4.1.0` first, then runs `adb install -r` on `4.1.1` without uninstalling. It verifies that the candidate `versionCode` is strictly greater than the baseline. The Debug update test separately verifies Drift schema version 10, a real pending `sync_outbox` record, a pending `media_upload_queue` record, retry metadata, and a local attachment across the update.

The Debug update test is a separate smoke test only. A Debug APK is never described or uploaded as a distributable Release.

If the five Secrets are absent, CI intentionally emits no official Release APK. It may still complete the Debug validation job; that is not evidence that a Release was produced.

## One-time transition from the previous Debug-signed APK

The previously inspected APK used:

- package id: `edu.seas.seas_mobile`;
- version: `4.0.0 (versionCode 1)`;
- Android Debug signing certificate SHA-256: `52349C39680A9B8131D422B5CA180E324AE2DC61E289C62F2EF918FBBAA80B3E`.

The private key corresponding to that certificate is not recoverable from the APK, and the new official Release key is intentionally different. Android therefore will not install the first official Release over that old Debug-signed package. This is a one-time identity transition, not a defect in the new baseline.

Before removing the old Debug-signed app, open it while it still works, connect it to the institution's cloud, wait until its pending sync/outbox and media-upload queues are empty, and verify the synced records from another trusted session. Then install the first official Release baseline as a fresh installation and sign in again. Secure session tokens are not exported into a Release APK.

**Do not uninstall the old app if it contains unsynchronized offline-only data.** Such data is inside Android's private app sandbox and cannot be read by a differently signed package. Those devices require a supported device-level extraction or successful sync before transition; this repository cannot honestly guarantee preservation after uninstall. The permanent signing key prevents this problem for every subsequent update.

## Windows transition

The Inno Setup script preserves `AppId=SEAS OMR`, the publisher/product identity, and `{autopf}\SEAS OMR` install path. The Windows upgrade test builds a legacy-style first installer with no explicit AppId (Inno's default is the same `AppName`), then installs the current installer without `/DIR`. It verifies one Add/Remove Programs entry, the new display version, the previous path, and retained SQLite, attachment, and preferences probes.

The legacy Windows installer itself was not present in the repository or published Release assets during this audit. Before treating the AppId match as proven for an already-installed external build, run this read-only diagnostic on that Windows machine:

```powershell
pwsh -NoProfile -ExecutionPolicy Bypass -File .\\mobile\\scripts\\inspect_windows_install_identity.ps1
```

It reports matching Add/Remove Programs registry keys, versions, publisher, install path, and Inno Setup App Path without modifying the machine. For an Inno Setup uninstall key ending in `_is1`, the key name before that suffix is the installed AppId. The new installer uses `SEAS OMR`; if the existing key shows a different explicit AppId, reconcile the new installer to that value before installing over that specific historical build.
