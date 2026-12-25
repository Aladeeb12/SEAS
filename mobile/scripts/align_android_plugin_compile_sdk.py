#!/usr/bin/env python3
"""Align hosted Flutter plugin Android modules to the app compileSdk.

This only changes the compile-time Android API level. It does not change
minSdk, targetSdk, applicationId, signing configuration, or dependencies.
"""

from pathlib import Path
import os
import re
import sys

SDK_ROOT = Path(os.environ.get("PUB_CACHE", Path.home() / ".pub-cache"))
PLUGIN_ROOT = SDK_ROOT / "hosted" / "pub.dev"
SDK_PATTERN = re.compile(
    r"^(?P<indent>[ \t]*)(?P<key>compileSdkVersion|compileSdk)"
    r"[ \t]*(?:=[ \t]*)?(?P<value>\d+)(?P<tail>[ \t]*(?://.*)?)$",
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
            key = match.group("key")
            indent = match.group("indent")
            tail = match.group("tail")
            if is_kotlin:
                return f"{indent}compileSdk = 36{tail}"
            groovy_key = "compileSdkVersion" if key == "compileSdkVersion" else "compileSdk"
            return f"{indent}{groovy_key} 36{tail}"

        updated, count = SDK_PATTERN.subn(replace, source)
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
        numeric_sdk_values = [int(match.group("value")) for match in SDK_PATTERN.finditer(source)]
        if numeric_sdk_values and any(value < 36 for value in numeric_sdk_values):
            print(f"file_picker still has compile SDK below 36: {path}", file=sys.stderr)
            return 1
        if not numeric_sdk_values and not re.search(r"compileSdk\s*=\s*(?:flutter\.)?compileSdkVersion", source):
            print(f"Could not verify the file_picker compileSdk declaration: {path}", file=sys.stderr)
            return 1

    changed_count = sum(count for _, count in changed)
    print(
        f"Aligned {changed_count} numeric compileSdk declarations "
        f"across {len(changed)} hosted Android plugin Gradle files; "
        f"file_picker verified. minSdk and targetSdk were not changed."
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
