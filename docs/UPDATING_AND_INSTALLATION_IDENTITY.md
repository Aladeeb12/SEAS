# SEAS OMR — Install identity, updates and local-data retention

**Current work branch:** `fix/strict-platform-role-scope`  
**Target release metadata:** `4.0.1+2`  
**No changes are made to `main` or production by this work.**

## Windows — verified repository state and new installer

The repository previously contained no Inno Setup, WiX, NSIS, MSI, MSIX or other Windows installer definition. The Windows workflow built `seas_mobile.exe` and uploaded the raw Release folder as an Actions artifact. It did not produce a setup program, a stable Windows product code, or an uninstall/upgrade registration contract. Consequently the duplicate installation behavior cannot be attributed to a tracked old installer: the installer that created the existing installation is outside this repository, so its product code and registry identity cannot be inspected from the repository.

A new Inno Setup installer is now defined in `mobile/installer/windows/seas_omr.iss`. It uses one stable AppId, publisher/display name, 64-bit Program Files location, and `UsePreviousAppDir=yes`. Later installers built from this same script update the installation registered by this AppId instead of registering a second SEAS OMR entry. It does not delete or package files from the user's Documents, AppData, Drift database, outbox or attachment directories.

**Compatibility boundary:** because no old installer script, setup executable, AppId or registry export was present in the repository, this new AppId cannot be asserted to match an older externally-created installation. The new installer/update chain is testable and stable going forward; migrating an unknown old installer identity requires its original setup metadata or a controlled registry/installation-path inspection on a device containing that old version. The script does not remove unknown uninstall records or delete legacy folders speculatively.

## Android — forensic facts from the generated APK

The APK artifact `seas-mobile-release.apk` from GitHub Actions run `51691815865` (25 Dec 2026) was downloaded and inspected as a binary APK, including its AndroidManifest and APK v2 signing block:

| Property | Observed value |
|---|---|
| applicationId / manifest package | `edu.seas.seas_mobile` |
| versionName | `4.0.0` |
| versionCode | `1` |
| minSdkVersion | `24` |
| targetSdkVersion | `36` |
| Native ABIs | `arm64-v8a`, `armeabi-v7a`, `x86_64` |
| Signer subject | `CN=Android Debug, O=Android, C=US` |
| Signer SHA-256 | `52349C39680A9B8131D422B5CA180E324AE2DC61E289C62F2EF918FBBAA80B3E` |

The APK workflow generated Android Gradle files using `flutter create --org edu.seas --project-name seas_mobile`, but it did not configure a durable release keystore or a release signing configuration. The generated Flutter release build type used the debug signing configuration. The artifact is therefore signed with an Android Debug certificate, not an established SEAS release certificate. A debug keystore on a GitHub-hosted runner may be ephemeral; a later runner can sign the same applicationId with a different debug certificate. Android rejects an in-place update when the installed APK and incoming APK have different signing certificates. This is the root cause supported by the inspected artifact and workflow configuration.

The public certificate embedded in an APK does **not** contain the corresponding private key. The repository has no tracked `key.properties` or keystore. The old private signing key must not be regenerated or guessed. The new workflow therefore:
- locks the already-observed applicationId to `edu.seas.seas_mobile` (it does not rename the package);
- increments the version from `4.0.0+1` to `4.0.1+2`;
- runs a same-runner emulator update smoke test with two debug APKs signed by the same temporary debug key, to verify package identity and Android's data-preserving update behavior;
- produces a distributable Release APK only when an owner-supplied keystore and expected SHA-256 certificate fingerprint are provided as GitHub Actions secrets, and refuses to upload the APK if the built certificate does not match the configured fingerprint.

Required Actions secrets for an official Release build:
- `ANDROID_KEYSTORE_BASE64`: base64-encoded existing `.jks` / `.keystore` file.
- `ANDROID_KEYSTORE_PASSWORD`
- `ANDROID_KEY_ALIAS`
- `ANDROID_KEY_PASSWORD`
- `ANDROID_SIGNING_CERT_SHA256`: expected signing certificate fingerprint, with or without colons.

Do not use the inspected debug fingerprint as proof that the private signing key is available. If the actual installed older APK was signed with a different local debug key, obtain that exact APK and the matching private keystore (if it still exists) and compare its fingerprint before publishing. If the private key has been lost, Android does not permit a signed in-place update under a replacement certificate; do not conceal this with a package rename or an unverified key.

## Local Drift database and files

The app opens Drift with `driftDatabase(name: 'seas_omr_offline_v3')`. The default `drift_flutter` native behavior stores `seas_omr_offline_v3.sqlite` under `getApplicationDocumentsDirectory()`. The existing app code comments explicitly preserve this database name because changing it creates a new empty database and strands unsynced data. This work does not change that name, move the database, reset the outbox, or delete local files.

Android in-place updates preserve the app's private files when the package name and signing certificate match. Windows install/update only replaces files under the Program Files installation directory; the test seeds the database in the Documents directory, plus an unsynced attachment and a settings marker, then verifies all survive the v1-to-v2 installer update. Drift schema migrations remain governed by `AppDatabase.schemaVersion` and its explicit migration strategy.

## Required evidence before calling distribution complete

1. Build and run the Windows v1-to-v2 Inno Setup upgrade test; verify one Add/Remove Programs entry and retained SQLite/outbox test data.
2. Build and run the Android emulator v1-to-v2 in-place update test; verify package-manager update succeeds without uninstall and the local SQLite/outbox probe survives.
3. Configure the actual existing Android private keystore and expected certificate fingerprint; verify the Release APK signer matches exactly.
4. Install the signed candidate over the actual previously distributed Android APK on a device/emulator and verify its Drift DB, outbox, attachments, sign-in and sync state.
5. If the historical Windows setup came from outside this repository, inspect it on a real installation before claiming that the new Inno Setup AppId upgrades that legacy installer.

The emulator test in CI is a reproducible package/data retention test, but it is not proof of compatibility with an old APK signed by an unavailable key or with an unknown external Windows installer.
