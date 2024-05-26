"""Check effective Xcode settings, including overrides on individual targets."""

import json
import subprocess
from pathlib import Path


def check_project(project, configuration):
    result = subprocess.check_output([
        "xcodebuild", "-project", str(project), "-alltargets",
        "-configuration", configuration, "-showBuildSettings", "-json",
    ])
    targets = json.loads(result)
    if not targets:
        raise SystemExit(f"No targets found in {project}")
    verified = set()
    for target in targets:
        settings = target["buildSettings"]
        label = f"{project.name} / {target['target']} / {configuration}"
        if settings["CONFIGURATION"] != configuration:
            raise SystemExit(f"Unexpected build configuration for {label}")
        for compiler in ("GCC", "SWIFT", "MTL"):
            key = compiler + "_TREAT_WARNINGS_AS_ERRORS"
            if settings.get(key) != "YES":
                raise SystemExit(f"{label} requires {key}=YES")
        if "-Wl,-fatal_warnings" not in settings.get("OTHER_LDFLAGS", "").split():
            raise SystemExit(f"{label} requires fatal linker warnings")
        verified.add(label)
    for label in sorted(verified):
        print(f"Verified warnings as errors for {label}")


if __name__ == "__main__":
    files = subprocess.check_output(["git", "ls-files", "-z", "*.xcodeproj/project.pbxproj"])
    if not files:
        raise SystemExit("No Xcode projects found")
    for path in files.decode().rstrip("\0").split("\0"):
        for config in ("Debug", "Release"):
            check_project(Path(path).parent, config)
