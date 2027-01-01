#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# SPDX-FileCopyrightText: Lufox Digital GmbH
# Self-test for the item "No lightweight version tags" of validate-pre-release.sh.
#
# A published tag stays as it is, so old lightweight tags cannot be repaired.
# They warn. Only the newest version tag fails: it shows that the present way of
# tagging is wrong.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="$HERE/../validate-pre-release.sh"
fail=0
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid

# tag_line <tag>... prints the line of the item. A name with a leading "=" is a
# lightweight tag, any other an annotated one.
options=()
tag_line() {
  rm -rf "$work/repo" && git init -q -b main "$work/repo" && git -C "$work/repo" commit -q --allow-empty -m init
  local t
  for t in "$@"; do
    if [[ "$t" == =* ]]; then git -C "$work/repo" tag "${t#=}"; else git -C "$work/repo" tag -a "$t" -m "$t"; fi
  done
  (cd "$work/repo" && bash --noprofile --norc "$SCRIPT" ${options[@]+"${options[@]}"} 2>/dev/null) | grep 'lightweight'
}

check() { # check <name> <expected> <actual>
  if [[ "$3" == "$2" ]]; then
    printf 'ok   - %s\n' "$1"
  else
    printf 'FAIL - %s\n       expected: [%s]\n       actual:   [%s]\n' "$1" "$2" "$3"
    fail=1
  fi
}

old='published tags stay as they are, the newest one is annotated'
check "no tag passes" "  PASS  No lightweight version tags" "$(tag_line)"
check "annotated tags pass" "  PASS  No lightweight version tags" "$(tag_line v1.9.0 v1.10.0)"
check "old lightweight tags warn" \
  "  WARN  No lightweight version tags (2 lightweight tag(s) found: $old)" "$(tag_line '=v1.8.0' '=v1.9.0' v1.10.0)"
check "the newest tag is found by version, not by name" \
  "  FAIL  No lightweight version tags (1 lightweight tag(s) found, the newest version tag v1.10.0 among them)" \
  "$(tag_line v1.9.0 '=v1.10.0')"
check "a prerelease is older than its version" \
  "  WARN  No lightweight version tags (1 lightweight tag(s) found: $old)" "$(tag_line '=v5.0.0-alpha4' v5.0.0)"
check "a moving major tag is not the newest version" \
  "  WARN  No lightweight version tags (1 lightweight tag(s) found: $old)" "$(tag_line '=v2' v2.0.0)"

# release-after-merge.sh stops at each warning, and nobody can repair an old tag.
options=(--before-tag 9.0.0)
check "before a tag, an old lightweight tag is information" \
  "  ----  1 old lightweight tag(s): $old" "$(tag_line '=v1.8.0' v1.10.0)"
check "before a tag, the newest lightweight tag still fails" \
  "  FAIL  No lightweight version tags (1 lightweight tag(s) found, the newest version tag v1.10.0 among them)" \
  "$(tag_line v1.9.0 '=v1.10.0')"

exit "$fail"
