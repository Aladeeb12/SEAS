#!/usr/bin/env python3
"""
SEAS OMR — Android Persistent Release Signing Configurator for CI.

Reads the 4 GitHub Actions Secrets from environment variables:
  - ANDROID_KEYSTORE_BASE64
  - ANDROID_KEYSTORE_PASSWORD
  - ANDROID_KEY_ALIAS
  - ANDROID_KEY_PASSWORD

When all 4 are configured, decodes the permanent keystore into
`mobile/android/app/seas-release-key.jks`, writes `mobile/android/key.properties`
(gitignored), and configures `signingConfigs.release` in Gradle (Kotlin DSL or Groovy DSL)
so every new APK upgrades cleanly in-place on Android devices without uninstalling!
"""

import base64
import os
import re
import sys
from pathlib import Path


def patch_kotlin_dsl(gradle_path: Path) -> None:
    text = gradle_path.read_text(encoding='utf-8')
    if 'keyPropertiesFile' in text:
        print('Kotlin build.gradle.kts already configured for release signing.')
        return

    top_imports = (
        'import java.io.FileInputStream\n'
        'import java.util.Properties\n\n'
    )

    props_loader = (
        'val keystoreProperties = Properties()\n'
        'val keyPropertiesFile = rootProject.file("key.properties")\n'
        'if (keyPropertiesFile.exists()) {\n'
        '    FileInputStream(keyPropertiesFile).use { keystoreProperties.load(it) }\n'
        '}\n\n'
    )

    signing_block = (
        '    signingConfigs {\n'
        '        create("release") {\n'
        '            keyAlias = keystoreProperties.getProperty("keyAlias")\n'
        '            keyPassword = keystoreProperties.getProperty("keyPassword")\n'
        '            storeFile = file(keystoreProperties.getProperty("storeFile"))\n'
        '            storePassword = keystoreProperties.getProperty("storePassword")\n'
        '        }\n'
        '    }\n\n'
        '    buildTypes {'
    )

    if 'buildTypes {' not in text:
        raise RuntimeError(f'Could not locate buildTypes block in {gradle_path}')

    # Kotlin requires `import` directives at the very top (BEFORE `plugins { ... }`)
    text = top_imports + text
    plugins_match = re.search(r'plugins\s*\{[\s\S]*?\n\}', text)
    if plugins_match:
        end_pos = plugins_match.end()
        text = text[:end_pos] + '\n\n' + props_loader + text[end_pos:].lstrip('\n')
    else:
        text = text + '\n' + props_loader

    text = text.replace('    buildTypes {', signing_block, 1)
    # Replace debug signingConfig inside release buildType with release signingConfig
    replaced, count = re.subn(
        r'signingConfig\s*=\s*signingConfigs\.getByName\("debug"\)',
        'signingConfig = signingConfigs.getByName("release")',
        text,
        count=1,
    )
    if count == 0:
        raise RuntimeError(f'Could not locate release signingConfig assignment in {gradle_path}')

    gradle_path.write_text(replaced, encoding='utf-8')
    print(f'Patched Kotlin Gradle release signing: {gradle_path}')


def patch_groovy_dsl(gradle_path: Path) -> None:
    text = gradle_path.read_text(encoding='utf-8')
    if 'keyPropertiesFile' in text:
        print('Groovy build.gradle already configured for release signing.')
        return

    header = (
        'def keystoreProperties = new java.util.Properties()\n'
        'def keyPropertiesFile = rootProject.file("key.properties")\n'
        'if (keyPropertiesFile.exists()) {\n'
        '    keyPropertiesFile.withInputStream { keystoreProperties.load(it) }\n'
        '}\n\n'
    )

    signing_block = (
        '    signingConfigs {\n'
        '        release {\n'
        '            keyAlias keystoreProperties["keyAlias"]\n'
        '            keyPassword keystoreProperties["keyPassword"]\n'
        '            storeFile file(keystoreProperties["storeFile"])\n'
        '            storePassword keystoreProperties["storePassword"]\n'
        '        }\n'
        '    }\n\n'
        '    buildTypes {'
    )

    if 'buildTypes {' not in text:
        raise RuntimeError(f'Could not locate buildTypes block in {gradle_path}')

    plugins_match = re.search(r'plugins\s*\{[\s\S]*?\n\}', text)
    if plugins_match:
        end_pos = plugins_match.end()
        text = text[:end_pos] + '\n\n' + header + text[end_pos:].lstrip('\n')
    else:
        text = header + text

    text = text.replace('    buildTypes {', signing_block, 1)
    replaced, count = re.subn(
        r'signingConfig\s*=\s*signingConfigs\.debug|signingConfig\s+signingConfigs\.debug',
        'signingConfig signingConfigs.release',
        text,
        count=1,
    )
    if count == 0:
        raise RuntimeError(f'Could not locate release signingConfig assignment in {gradle_path}')

    gradle_path.write_text(replaced, encoding='utf-8')
    print(f'Patched Groovy Gradle release signing: {gradle_path}')


def main() -> int:
    android_dir = Path(sys.argv[1]) if len(sys.argv) > 1 else Path('mobile/android')
    ks_b64 = os.environ.get('ANDROID_KEYSTORE_BASE64', '').strip()
    ks_pass = os.environ.get('ANDROID_KEYSTORE_PASSWORD', '').strip()
    key_alias = os.environ.get('ANDROID_KEY_ALIAS', '').strip()
    key_pass = os.environ.get('ANDROID_KEY_PASSWORD', '').strip()

    if not all([ks_b64, ks_pass, key_alias, key_pass]):
        print(
            '::warning::Persistent Android release signing secrets are not set yet '
            '(ANDROID_KEYSTORE_BASE64, ANDROID_KEYSTORE_PASSWORD, ANDROID_KEY_ALIAS, ANDROID_KEY_PASSWORD). '
            'Falling back to ephemeral CI debug signing. Configure these 4 GitHub Secrets to enable '
            'seamless in-place APK upgrades without uninstalling the previous version.'
        )
        return 0

    keystore_bytes = base64.b64decode(ks_b64)
    keystore_file = android_dir / 'app' / 'seas-release-key.jks'
    keystore_file.parent.mkdir(parents=True, exist_ok=True)
    keystore_file.write_bytes(keystore_bytes)

    key_props = android_dir / 'key.properties'
    key_props.write_text(
        f'storePassword={ks_pass}\n'
        f'keyPassword={key_pass}\n'
        f'keyAlias={key_alias}\n'
        f'storeFile=seas-release-key.jks\n',
        encoding='utf-8',
    )

    kts_path = android_dir / 'app' / 'build.gradle.kts'
    groovy_path = android_dir / 'app' / 'build.gradle'
    if kts_path.exists():
        patch_kotlin_dsl(kts_path)
    elif groovy_path.exists():
        patch_groovy_dsl(groovy_path)
    else:
        raise FileNotFoundError(f'Neither build.gradle.kts nor build.gradle found in {android_dir / "app"}')

    print('::notice::SEAS OMR Android APK configured with permanent Release Keystore (in-place upgrades enabled).')
    return 0


if __name__ == '__main__':
    sys.exit(main())
