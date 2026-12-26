#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# SPDX-FileCopyrightText: Lufox Digital GmbH
# Self-test for the "TER upload comment complete" item of validate-pre-release.sh.
#
# publish-to-ter.yml sends the first 1900 characters of the CHANGELOG section
# to TER and reports no cut, so the comment of a longer section ends in the
# middle of a sentence on extensions.typo3.org. The validator must say so while
# the text can still change, count characters and not bytes, and stay silent in
# a repository that is no TYPO3 extension.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="$HERE/../validate-pre-release.sh"
fail=0

check() { # check <name> <expected line, empty for none> <actual>
  if [ "$3" = "$2" ]; then
    printf 'ok   - %s\n' "$1"
  else
    printf 'FAIL - %s\n       expected: [%s]\n       actual:   [%s]\n' "$1" "$2" "$3"; fail=1
  fi
}

git_path=$(command -v git 2>/dev/null) || { echo "SKIP - git not installed"; exit 0; }

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/bin" "$work/repo"
ln -sf "$git_path" "$work/bin/git"
# gh is not under test here: every lookup fails, which the script reports as a warning.
printf '#!/usr/bin/env bash\nexit 1\n' >"$work/bin/gh"
chmod +x "$work/bin/gh"
git -C "$work/repo" init -q -b main
git -C "$work/repo" -c user.name=t -c user.email=t@example.invalid \
  commit -q --allow-empty -m init

repeat() { # repeat <count> <character>
  local i; for ((i = 0; i < $1; i++)); do printf '%s' "$2"; done
}
changelog() { # changelog <section name> <text>: the text stands between two other sections
  printf '# Changelog\n\n## [9.0.0]\n\n%s\n\n## [%s] - 2026-12-26\n\n%s\n\n## [0.9.0]\n\n%s\n' \
    "$(repeat 2500 n)" "$1" "$2" "$(repeat 2500 o)" >"$work/repo/CHANGELOG.md"
}
ter_line() { # ter_line [option...]
  (cd "$work/repo" && env -i PATH="$work/bin:/usr/bin:/bin" HOME="$work" \
     bash --noprofile --norc "$SCRIPT" "$@" 2>&1) | grep "TER upload comment"
}
too_long() { # too_long <count> <section>
  printf '  WARN  TER upload comment complete (%s characters in CHANGELOG.md %s, publish-to-ter.yml sends the first 1900 — shorten the entries before the tag)' "$1" "$2"
}

changelog 1.0.0 "$(repeat 1901 a)"
check "a repository without ext_emconf.php has no TER comment" "" "$(ter_line --before-tag 1.0.0)"

printf '<?php\n' >"$work/repo/ext_emconf.php"
check "a section over the limit warns with its length" "$(too_long 1901 "[1.0.0]")" "$(ter_line --before-tag v1.0.0)"

changelog 1.0.0 "$(repeat 1900 a)"
check "a section at the limit passes" \
  "  PASS  TER upload comment complete (1900 of 1900 characters)" "$(ter_line --before-tag 1.0.0)"

changelog 1.0.0 "$(repeat 1900 ü)"
check "characters count, not bytes" \
  "  PASS  TER upload comment complete (1900 of 1900 characters)" "$(ter_line --before-tag 1.0.0)"

changelog 1.0.0 $'### Fixed\n\n- One.'
check "headings and blank lines inside the section count" \
  "  PASS  TER upload comment complete (17 of 1900 characters)" "$(ter_line --before-tag 1.0.0)"

changelog 1.0.0 $'- One [#1].\n\n[#1]: https://example.org/1'
check "link definitions inside the section count" \
  "  PASS  TER upload comment complete (40 of 1900 characters)" "$(ter_line --before-tag 1.0.0)"

changelog 1.0.0 $'```bash\n# a comment, no heading\nmake\n```\n\n'"$(repeat 1900 a)"
check "a # line in a code fence does not end the section" \
  "$(too_long 1942 "[1.0.0]")" "$(ter_line --before-tag 1.0.0)"

no_text='  WARN  TER upload comment complete (publish-to-ter.yml finds no text in CHANGELOG.md [%s] and takes the release notes or the release body, which are not counted here)'
# shellcheck disable=SC2059  # the format is the constant above
check "a version without a section warns that nothing was counted" \
  "$(printf "$no_text" 1.0.1)" "$(ter_line --before-tag 1.0.1)"

printf '# Changelog\n\n### [1.0.0] - 2026-12-26\n\n- One.\n' >"$work/repo/CHANGELOG.md"
# shellcheck disable=SC2059
check "publish-to-ter.yml does not read a version heading of level 3" \
  "$(printf "$no_text" 1.0.0)" "$(ter_line --before-tag 1.0.0)"

changelog Unreleased ''
check "without an option an empty [Unreleased] points to --before-tag" \
  "  WARN  TER upload comment complete (no text in CHANGELOG.md [Unreleased] — when the release commit already moved the entries, count them with --before-tag X.Y.Z)" "$(ter_line)"

changelog Unreleased "$(repeat 1000 a)"
check "without an option the unreleased entries count" \
  "  PASS  TER upload comment complete (1000 of 1900 characters)" "$(ter_line)"

mkdir "$work/repo/changelog.d"
repeat 3000 r >"$work/repo/changelog.d/README.md"
repeat 1000 f >"$work/repo/changelog.d/fix-a.fixed.md"
check "fragments count with the unreleased entries and are named" \
  "$(too_long 2002 "[Unreleased] and changelog.d/")" "$(ter_line)"

exit "$fail"
