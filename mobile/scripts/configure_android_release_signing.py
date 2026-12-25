#!/usr/bin/env python3
"""Configure a generated Android Kotlin Gradle file to use an externally supplied release keystore."""

from pathlib import Path
import sys

GRADLE = Path("android/app/build.gradle.kts")


def main() -> int:
    if not GRADLE.is_file():
        print("Expected Android Kotlin Gradle file is missing.", file=sys.stderr)
        return 1

    text = GRADLE.read_text(encoding="utf-8")
    if "import java.util.Properties" not in text:
        text = "import java.util.Properties\nimport java.io.FileInputStream\n" + text

    if "val keystoreProperties = Properties()" not in text:
        plugin_start = text.find("plugins {")
        if plugin_start < 0:
            print("Could not locate the Gradle plugins block.", file=sys.stderr)
            return 1
        plugin_end = text.find("\n}", plugin_start)
        if plugin_end < 0:
            print("Could not find the end of the Gradle plugins block.", file=sys.stderr)
            return 1
        plugin_end += 2
        properties = '''
val keystoreProperties = Properties()
val keystorePropertiesFile = rootProject.file("key.properties")
if (keystorePropertiesFile.exists()) {
    FileInputStream(keystorePropertiesFile).use { keystoreProperties.load(it) }
}
'''
        text = text[:plugin_end] + properties + text[plugin_end:]

    if 'create("release")' not in text:
        build_types_start = text.find("buildTypes {")
        if build_types_start < 0:
            print("Could not locate buildTypes in the generated Gradle file.", file=sys.stderr)
            return 1
        signing_configs = '''
    signingConfigs {
        create("release") {
            keyAlias = keystoreProperties.getProperty("keyAlias")
            keyPassword = keystoreProperties.getProperty("keyPassword")
            storeFile = rootProject.file(keystoreProperties.getProperty("storeFile"))
            storePassword = keystoreProperties.getProperty("storePassword")
        }
    }

'''
        text = text[:build_types_start] + signing_configs + text[build_types_start:]

    debug_config = 'signingConfig = signingConfigs.getByName("debug")'
    release_config = 'signingConfig = signingConfigs.getByName("release")'
    if debug_config in text:
        text = text.replace(debug_config, release_config, 1)
    elif 'signingConfig = signingConfigs.debug' in text:
        text = text.replace('signingConfig = signingConfigs.debug', release_config, 1)
    elif release_config not in text:
        build_types_start = text.find("buildTypes {")
        release_start = text.find("release {", build_types_start)
        if release_start < 0:
            print("Could not locate the release buildType.", file=sys.stderr)
            return 1
        depth = 0
        close_at = -1
        for i in range(release_start, len(text)):
            if text[i] == "{":
                depth += 1
            elif text[i] == "}":
                depth -= 1
                if depth == 0:
                    close_at = i
                    break
        if close_at < 0:
            print("Could not find the end of the release buildType.", file=sys.stderr)
            return 1
        text = text[:close_at] + '            signingConfig = signingConfigs.getByName("release")\n        ' + text[close_at:]

    if release_config not in text:
        print("Release signing configuration was not applied.", file=sys.stderr)
        return 1

    GRADLE.write_text(text, encoding="utf-8")
    print("Release signing now uses the caller-supplied keystore; no key was generated.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
