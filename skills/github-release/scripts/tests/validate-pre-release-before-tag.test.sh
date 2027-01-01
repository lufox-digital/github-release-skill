#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# SPDX-FileCopyrightText: Lufox Digital GmbH
# Self-test for the changelog item of "validate-pre-release.sh --before-tag".
#
# The merged release commit has an empty [Unreleased] section, because its
# entries moved under the new version. The check before the release pull
# request fails there; the one before the tag needs the section of the version.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="$HERE/../validate-pre-release.sh"
fail=0

check() { # check <name> <expected-substring> <actual>
  case "$3" in
    *"$2"*) printf 'ok   - %s\n' "$1" ;;
    *) printf 'FAIL - %s\n       expected to contain: [%s]\n       actual:   [%s]\n' "$1" "$2" "$3"; fail=1 ;;
  esac
}

command -v git >/dev/null 2>&1 || { echo "SKIP - git not installed"; exit 0; }

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/bin" "$work/repo"
printf '#!/usr/bin/env bash\nexit 1\n' >"$work/bin/gh"
chmod +x "$work/bin/gh"
git -C "$work/repo" init -q -b main
git -C "$work/repo" -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m init

changelog() { # changelog <CHANGELOG.md content> [script options]
  printf '%s' "$1" >"$work/repo/CHANGELOG.md"; shift
  (cd "$work/repo" && env -i PATH="$work/bin:$PATH" HOME="$work" bash --noprofile --norc "$SCRIPT" "$@" 2>&1) \
    | grep 'CHANGELOG.md \['
}

released=$'# Changelog\n\n## [Unreleased]\n\n## [1.15.0] - 2026-12-25\n\n### Fixed\n\n- A fix.\n\n## [1.14.0] - 2026-12-01\n\n- Older.\n'
check "without the option the empty [Unreleased] still fails" \
  "FAIL  CHANGELOG.md [Unreleased] has content (section is empty)" "$(changelog "$released")"
check "the section of the version passes before its tag" \
  "PASS  CHANGELOG.md [1.15.0] has content (1 line(s))" "$(changelog "$released" --before-tag v1.15.0)"
check "a version without a section fails" \
  "FAIL  CHANGELOG.md [1.15.1] has content" "$(changelog "$released" --before-tag 1.15.1)"
check "a section of headings only fails" \
  "FAIL  CHANGELOG.md [1.15.0] has content" "$(changelog $'## [1.15.0]\n\n### Fixed\n\n## [1.14.0]\n\n- Older.\n' --before-tag 1.15.0)"
check "a section with only the link definitions of the file footer fails" \
  "FAIL  CHANGELOG.md [1.0.0] has content" "$(changelog $'## [Unreleased]\n\n## [1.0.0]\n\n[1.0.0]: https://github.com/o/r/releases/tag/v1.0.0\n' --before-tag 1.0.0)"
check "an entry in front of the footer passes" \
  "PASS  CHANGELOG.md [1.0.0] has content (1 line(s))" "$(changelog $'## [1.0.0]\n\n- [Link](https://example.org) first.\n\n[1.0.0]: https://github.com/o/r/releases/tag/v1.0.0\n' --before-tag 1.0.0)"
check "a pre-release section does not stand in for the version" \
  "FAIL  CHANGELOG.md [1.15.0] has content" "$(changelog $'## [1.15.0-rc.1]\n\n- A fix.\n' --before-tag 1.15.0)"
check "a heading without brackets is read" \
  "PASS  CHANGELOG.md [1.15.0] has content" "$(changelog $'## v1.15.0\n\n- A fix.\n' --before-tag 1.15.0)"

# The version files have to state the version of the tag.
files() { # files <version in composer.json> <version of the tag>
  printf '{"name":"o/r","version":"%s"}\n' "$1" >"$work/repo/composer.json"
  (cd "$work/repo" && env -i PATH="$work/bin:$PATH" HOME="$work" bash --noprofile --norc "$SCRIPT" --before-tag "$2" 2>&1) \
    | grep -c 'FAIL  Version files state the version of the tag'
}
check "version files of another version fail" 1 "$(files 1.14.0 1.15.0)"
check "version files of this version pass" 0 "$(files 1.15.0 v1.15.0)"
check "a pre-release may keep the plain number" 0 "$(files 1.15.0 1.15.0-rc.1)"

# The merged version is ahead of its tag in every release: no warning then.
ahead() { # ahead <version in composer.json> [script options]
  printf '{"name":"o/r","version":"%s"}\n' "$1" >"$work/repo/composer.json"; shift
  (cd "$work/repo" && env -i PATH="$work/bin:$PATH" HOME="$work" bash --noprofile --norc "$SCRIPT" "$@" 2>&1) \
    | grep -c 'WARN  Version files ahead of latest tag'
}
git -C "$work/repo" -c user.name=t -c user.email=t@example.invalid tag -a -m x v1.14.0
check "the version that gets the tag is not ahead" 0 "$(ahead 1.15.0 --before-tag 1.15.0)"
check "nor is the plain number of a pre-release" 0 "$(ahead 1.15.0 --before-tag 1.15.0-rc.1)"
check "another version is" 1 "$(ahead 1.16.0 --before-tag 1.15.0)"
check "without the option it is, too" 1 "$(ahead 1.15.0)"
git -C "$work/repo" tag -d v1.14.0 >/dev/null
rm "$work/repo/composer.json"

(cd "$work/repo" && bash --noprofile --norc "$SCRIPT" --before-tag >/dev/null 2>&1)
check "the option without a version is refused" 2 "$?"

exit "$fail"
