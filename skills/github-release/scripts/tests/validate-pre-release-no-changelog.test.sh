#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# SPDX-FileCopyrightText: Lufox Digital GmbH
# Self-test for validate-pre-release.sh in a repository without a CHANGELOG.md.
#
# A repository can keep its history in the release notes alone: a missing file
# is a warning there. Where the last release had a changelog, or changelog.d/
# feeds one, a missing file is a failure.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="$HERE/../validate-pre-release.sh"
fail=0

check() { # check <name> <expected> <actual>
  local name="$1" expected="$2" actual="$3"
  if [[ "$actual" == "$expected" ]]; then
    printf 'ok   - %s\n' "$name"
  else
    printf 'FAIL - %s\n       expected: [%s]\n       actual:   [%s]\n' "$name" "$expected" "$actual"; fail=1
  fi
}

git_path=$(command -v git 2>/dev/null) || { echo "SKIP - git not installed"; exit 0; }

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/bin"
ln -sf "$git_path" "$work/bin/git"
# gh is not under test here: every lookup fails, which the script reports as a warning.
printf '#!/usr/bin/env bash\nexit 1\n' >"$work/bin/gh"
chmod +x "$work/bin/gh"

in_repo() { # in_repo <name> <git arguments>
  local repo="$1"; shift
  git -C "$work/$repo" -c user.name=t -c user.email=t@example.invalid "$@"
}

new_repo() { # new_repo <name>
  local repo="$1"
  git init -q -b main "$work/$repo"
  in_repo "$repo" commit -q --allow-empty -m init
}

changelog_line() { # changelog_line <repository> [script options]
  local repo="$1"; shift
  (cd "$work/$repo" && env -i PATH="$work/bin:/usr/bin:/bin" HOME="$work" \
     bash --noprofile --norc "$SCRIPT" "$@" 2>&1) | grep 'CHANGELOG.md' | sed 's/^ *//'
}

none="WARN  CHANGELOG.md exists (file not found: this repository keeps no changelog)"

new_repo never
check "no changelog and no release is a warning" "$none" "$(changelog_line never)"
in_repo never tag -a v1.0.0 -m v1.0.0
check "no changelog in the last release is a warning" "$none" "$(changelog_line never)"
check "no changelog in the last release is information before the tag" \
  "----  No CHANGELOG.md, as in v1.0.0: this repository keeps no changelog" "$(changelog_line never --before-tag 1.1.0)"
new_repo first
check "no changelog before the first tag is still a warning" "$none" "$(changelog_line first --before-tag 1.0.0)"

new_repo lost
printf '# Changelog\n' >"$work/lost/CHANGELOG.md"
in_repo lost add CHANGELOG.md
in_repo lost commit -q -m changelog
in_repo lost tag -a v1.0.0 -m v1.0.0
in_repo lost rm -q CHANGELOG.md
in_repo lost commit -q -m remove
check "a changelog that the last release had must not be missing" \
  "FAIL  CHANGELOG.md exists (file not found, but v1.0.0 has it)" "$(changelog_line lost --before-tag 1.1.0)"

in_repo lost commit -q --allow-empty -m later
in_repo lost tag -a checkpoint -m checkpoint
check "a later tag that is no release does not hide the loss" \
  "FAIL  CHANGELOG.md exists (file not found, but v1.0.0 has it)" "$(changelog_line lost --before-tag 1.1.0)"
in_repo lost tag -a 1.0.1 -m 1.0.1 v1.0.0^{}
in_repo lost tag -d v1.0.0 >/dev/null
check "a release tag without a leading v counts" \
  "FAIL  CHANGELOG.md exists (file not found, but 1.0.1 has it)" "$(changelog_line lost)"

new_repo fragments
mkdir "$work/fragments/changelog.d"
check "changelog.d/ needs a changelog" \
  "FAIL  CHANGELOG.md exists (file not found, but changelog.d/ feeds it)" "$(changelog_line fragments --before-tag 1.1.0)"

exit "$fail"
