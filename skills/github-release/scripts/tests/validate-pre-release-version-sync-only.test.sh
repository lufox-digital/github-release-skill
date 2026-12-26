#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# SPDX-FileCopyrightText: Lufox Digital GmbH
# Self-test for the options of validate-pre-release.sh.
#
# Checkpoint GR-7 calls the script with --version-sync-only and reads the exit
# code. The script did not know the option and ran the whole checklist, so
# GR-7 failed for an empty [Unreleased] section although the versions agreed.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="$HERE/../validate-pre-release.sh"
CHECKPOINTS="$HERE/../../checkpoints.yaml"
fail=0

check() { # check <name> <expected> <actual>
  local name="$1" expected="$2" actual="$3"
  if [[ "$expected" == "$actual" ]]; then printf 'ok   - %s\n' "$name"; else
    printf 'FAIL - %s: expected [%s], got [%s]\n' "$name" "$expected" "$actual"; fail=1; fi
}

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
git -C "$work" init -q -b feature
printf '# Changelog\n\n## [Unreleased]\n\n## [1.2.3]\n' > "$work/CHANGELOG.md"

versions() { # versions <package.json version> <plugin.json version>
  mkdir -p "$work/.claude-plugin"
  printf '{"name": "x", "version": "%s"}\n' "$1" > "$work/package.json"
  printf '{"name": "x", "version": "%s"}\n' "$2" > "$work/.claude-plugin/plugin.json"
}
run() { out=$(cd "$work" && bash "$SCRIPT" "$@" 2>&1); rc=$?; }

versions 1.2.3 1.2.3
run
check "the whole checklist fails in this repository" 1 "$rc"
run --version-sync-only
check "equal versions pass" 0 "$rc"
check "only the version check runs" "PASS" "$(grep -oE '^  (PASS|FAIL|WARN)' <<<"$out" | tr -d ' ' | paste -sd' ')"
check "both version files were read" 1 "$(grep -c 'across 2 file' <<<"$out")"

versions 1.2.3 1.2.4
run --version-sync-only
check "different versions fail" 1 "$rc"

run --no-such-option
check "an unknown option is refused" 2 "$rc"
run --version-sync-only --before-tag 1.2.3
check "two modes are refused" 2 "$rc"
run --before-tag 1.2.3 --no-such-option
check "an unknown option after the version is refused" 2 "$rc"

# Without the script that finds the version files, nothing is compared, and
# GR-7 would read exit 0 as agreement. The two versions differ here.
mkdir -p "$work/vendor/bin"
cp "$SCRIPT" "$work/vendor/bin/"
out=$(cd "$work" && bash vendor/bin/validate-pre-release.sh --version-sync-only 2>&1); rc=$?
check "a copy without detect-ecosystem.sh does not report agreement" 1 "$rc"
check "it names the missing file" 1 "$(grep -c 'FAIL.*detect-ecosystem.sh' <<<"$out")"
rm "$work/vendor/bin/validate-pre-release.sh"

# The checkpoint must call the script with an option that it knows.
option=$(grep -oE 'validate-pre-release\.sh --[a-z-]+' "$CHECKPOINTS" | head -1 | cut -d' ' -f2)
versions 1.2.3 1.2.3
run "$option"
check "GR-7 calls a known option ($option)" 0 "$rc"

exit "$fail"
