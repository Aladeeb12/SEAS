#!/usr/bin/env python3
"""Apply an explicitly supplied Android release keystore to the generated Kotlin Gradle file."""

from pathlib import Path
import re
import sys

GRADLE = Path("android/app/build.gradle.kts")


def main() -> int:
    if not GRADLE.is_file():
        print("Expected Android Kotlin Gradle file is missing.", file=sys.stderr)
        return 1
    text = GRADLE.read_text(encoding="utf-8")

    imports = "import java.util.Properties\nimport java.io.FileInputStream\n"
    if "import java.util.Properties" not in text:
        text = imports + text

    if "val keystoreProperties = Properties()" not in text:
        plugin_match = re.search(r"plugins\\s*\\{[\\s\\S]*?\\}\\s*", text)
        if not plugin_match:
            print("Could not locate the Gradle plugins block.", file=sys.stderr)
            return 1
        properties = '''
val keystoreProperties = Properties()
val keystorePropertiesFile = rootProject.file("key.properties")
if (keystorePropertiesFile.exists()) {
    FileInputStream(keystorePropertiesFile).use { keystoreProperties.load(it) }
}
'''
        text = text[:plugin_match.end()] + properties + text[plugin_match.end():]

    if "create(\\"release\\")" not in text:
        android_match = re.search(r"android\\s*\\{", text)
        build_types_match = re.search(r"buildTypes\\s*\\{", text)
        if not android_match or not build_types_match:
            print("Could not locate android/buildTypes blocks in Gradle.", file=sys.stderr)
            return 1
        signing = '''
    signingConfigs {
        create("release") {
            keyAlias = keystoreProperties.getProperty("keyAlias")
            keyPassword = keystoreProperties.getProperty("keyPassword")
            storeFile = rootProject.file(keystoreProperties.getProperty("storeFile"))
            storePassword = keystoreProperties.getProperty("storePassword")
        }
    }

'''
        text = text[:build_types_match.start()] + signing + text[build_types_match.start():]

    release_block = re.search(r"(release\\s*\\{)([\\s\\S]*?)(\\n\\s*\\})", text)
    if not release_block:
        print("Could not locate the generated release buildType.", file=sys.stderr)
        return 1
    body = release_block.group(2)
    if re.search(r"signingConfig\\s*=", body):
        body = re.sub(r"signingConfig\\s*=\\s*signingConfigs[^\\n]*", 'signingConfig = signingConfigs.getByName("release")', body, count=1)
    else:
        body += '\\n            signingConfig = signingConfigs.getByName("release")'
    text = text[:release_block.start(2)] + body + text[release_block.end(2):]

    GRADLE.write_text(text, encoding="utf-8")
    print("Android release buildType now uses the supplied keystore; no key was generated.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
