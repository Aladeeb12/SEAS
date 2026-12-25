#!/usr/bin/env python3
"""Align hosted Flutter plugin Android modules to the app compileSdk.

This only changes compile-time Android API declarations in downloaded plugin
projects. It deliberately does not touch app identity, minSdk, targetSdk,
signing configuration, dependencies, or source-controlled Android settings.
"""

from pathlib import Path
import os
import re
import sys

SDK_ROOT = Path(os.environ.get("PUB_CACHE", Path.home() / ".pub-cache"))
PLUGIN_ROOT = SDK_ROOT / "hosted" / "pub.dev"
SDK_LINE = re.compile(
    r"^(?P<indent>[ \t]*)(?P<key>compileSdkVersion|compileSdk)\b.*$",
    re.MULTILINE,
)


def main() -> int:
    if not PLUGIN_ROOT.is_dir():
        print(f"Flutter Pub cache not found: {PLUGIN_ROOT}", file=sys.stderr)
        return 1

    gradle_files = sorted(
        path for path in PLUGIN_ROOT.glob("*/android/build.gradle*")
        if path.is_file()
    )
    if not gradle_files:
        print(f"No hosted plugin Android Gradle files found in {PLUGIN_ROOT}", file=sys.stderr)
        return 1

    changed = []
    for path in gradle_files:
        source = path.read_text(encoding="utf-8")
        is_kotlin = path.name.endswith(".kts")

        def replace(match: re.Match[str]) -> str:
            indent = match.group("indent")
            key = match.group("key")
            if is_kotlin:
                return f"{indent}compileSdk = 36"
            groovy_key = "compileSdkVersion" if key == "compileSdkVersion" else "compileSdk"
            return f"{indent}{groovy_key} 36"

        updated, count = SDK_LINE.subn(replace, source)
        if count:
            path.write_text(updated, encoding="utf-8")
            changed.append((path, count))

    picker_files = [
        path for path in gradle_files
        if path.parent.parent.name.startswith("file_picker-")
    ]
    if not picker_files:
        print("file_picker Android Gradle project was not found in Pub cache.", file=sys.stderr)
        return 1

    for path in picker_files:
        source = path.read_text(encoding="utf-8")
        lines = [
            line.strip() for line in source.splitlines()
            if re.match(r"^[ \t]*compileSdkVersion\b|^[ \t]*compileSdk\b", line)
        ]
        expected = "compileSdk = 36" if path.name.endswith(".kts") else None
        if not lines:
            print(f"file_picker has no explicit compileSdk line after alignment: {path}", file=sys.stderr)
            return 1
        if path.name.endswith(".kts"):
            valid = all(line == expected for line in lines)
        else:
            valid = all(
                re.fullmatch(r"(?:compileSdkVersion|compileSdk) 36", line) is not None
                for line in lines
            )
        if not valid:
            print(f"file_picker compileSdk was not aligned to 36: {path}: {lines}", file=sys.stderr)
            return 1

    print(
        f"Aligned {sum(count for _, count in changed)} compileSdk declarations "
        f"across {len(changed)} hosted Android plugin Gradle files; "
        f"file_picker verified. minSdk and targetSdk were not changed."
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
