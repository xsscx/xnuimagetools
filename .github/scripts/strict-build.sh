#!/bin/bash
# Xcode's build system and packaging tools can warn even with -Werror.
set -euo pipefail

log=$(mktemp "${TMPDIR:-/tmp}/strict-build.XXXXXXXX")
trap 'rm -f "$log"' EXIT
"$@" 2>&1 | tee "$log"

awk '
    tolower($0) ~ /(^|[[:space:]])warning:|^cmake (deprecation )?warning([ :]|$)/ {
        warnings++
    }
    END {
        if (warnings) {
            printf "error: build emitted %d warning(s)\n", warnings
            exit 1
        }
    }
' "$log" >&2
