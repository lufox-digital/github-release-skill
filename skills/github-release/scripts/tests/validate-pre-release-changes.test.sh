#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# SPDX-FileCopyrightText: Lufox Digital GmbH
# Self-test for the item "Merged changes named in CHANGELOG.md" of
# validate-pre-release.sh.
#
# The first case is the release 1.9.0 of ldap-selfservice-password-changer:
# its section had content, so the content item passed, but it left out the pull
# requests 753, 754 and 755.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="$HERE/../validate-pre-release.sh"
fail=0

check() { # check <name> <expected-substring> <actual>
  local name="$1" expected="$2" actual="$3"
  case "$actual" in
    *"$expected"*) printf 'ok   - %s\n' "$name" ;;
    *) printf 'FAIL - %s\n       expected to contain: [%s]\n       actual:   [%s]\n' "$name" "$expected" "$actual"; fail=1 ;;
  esac
}
refute() { # refute <name> <unexpected-substring> <actual>
  local name="$1" unexpected="$2" actual="$3"
  case "$actual" in
    *"$unexpected"*) printf 'FAIL - %s\n       expected NOT to contain: [%s]\n       actual:   [%s]\n' "$name" "$unexpected" "$actual"; fail=1 ;;
    *) printf 'ok   - %s\n' "$name" ;;
  esac
}

command -v git >/dev/null 2>&1 || { echo "SKIP - git not installed"; exit 0; }

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/bin"
printf '#!/usr/bin/env bash\nexit 1\n' >"$work/bin/gh"
chmod +x "$work/bin/gh"

g() { git -C "$repo" -c user.name=t -c user.email=t@example.invalid -c commit.gpgSign=false -c tag.gpgSign=false "$@"; }
new_repo() { # new_repo <name> [tag]
  local name="$1" tag="${2:-}"
  repo="$work/$name"
  mkdir "$repo"
  git -C "$repo" init -q -b main
  g commit -q --allow-empty -m init
  if [[ -n "$tag" ]]; then g tag "$tag"; fi
}
merge() { g commit -q --allow-empty "$@"; }
report() { # report <CHANGELOG.md content> [script options]
  local content="$1"; shift
  printf '%s' "$content" >"$repo/CHANGELOG.md"
  (cd "$repo" && env -i PATH="$work/bin:$PATH" HOME="$work" bash --noprofile --norc "$SCRIPT" "$@" 2>&1) \
    | sed -n '/^Changelog:/,/^$/p'
}

# --- the release that caused this item -------------------------------------
new_repo released v1.8.0
while IFS= read -r subject; do merge -m "$subject"; done <<'EOF'
fix(deps): update module github.com/valyala/fasthttp to v1.81.0 (#745)
chore: switch references to the lufox-digital organisation (#748)
fix(web): give errors and success states a clear way forward (#754)
feat(branding): add a Lufox theme preset and fix the page header and footer (#755)
fix(web): meet contrast, name and target-size rules on the forms (#753)
fix(rpc): answer input errors with 4xx instead of 500 (#763)
fix(web): make the username example in the hints configurable (#764)
feat(web)!: show no username example by default (#768)
chore(deps): update alpine docker tag to v3.25.1 (#779)
docs: use the current GitHub organisation name (#785)
feat(web): show a configurable hint for a new password (#791)
feat(web): show a configurable notice on the start page (#792)
chore(release): 1.9.0 (#793)
EOF
merge -m 'fix(rpc): answer 503 only when the directory cannot be reached (#769)' -m 'Fixes #765'
section='# Changelog

## [Unreleased]

---

## [v1.9.0] - 2026-12-30

### Added

- A hint for a new password ([#791](https://github.com/o/r/pull/791)).
- A notice on the start page ([#792](https://github.com/o/r/pull/792)).
- The example in the hint is a setting (https://github.com/o/r/pull/764, #768).

### Changed

- 503 when the directory could not be reached ([#765](https://github.com/o/r/issues/765)).
- An input error answers 422 instead of 500 (#763).

## [v1.8.0] - 2026-11-30

- Older, with #755 in the wrong section.
'
out=$(report "$section" --before-tag 1.9.0)
check "a section with content can still miss changes" \
  "WARN  Merged changes named in CHANGELOG.md [1.9.0] (3 of 9 since v1.8.0 have no entry" "$out"
check "a missing change is printed with its title" "#753 fix(web): meet contrast" "$out"
check "so is the second one" "#754 fix(web): give errors" "$out"
check "a number in the section of another version does not count" "#755 feat(branding)" "$out"
refute "an entry that names the closed issue counts" "#769" "$out"
refute "a dependency update needs no entry" "#745" "$out"
refute "documents need no entry" "#785" "$out"
refute "the release commit needs no entry" "#793" "$out"

entries() { local see="$1"; printf '%s' "${section/- An input/- See $see.${nl}- An input}"; }
nl=$'\n'
check "a complete section passes" "PASS  Merged changes named in CHANGELOG.md [1.9.0] (9 since v1.8.0)" \
  "$(report "$(entries '#753, #754 and https://github.com/o/r/pull/755')" --before-tag 1.9.0)"
check "a longer number is another pull request" "(1 of 9 since v1.8.0 have no entry" \
  "$(report "$(entries '#7530, #754 and #755')" --before-tag 1.9.0)"

g tag v1.9.0
check "after the tag the same range is compared" "(3 of 9 since v1.8.0 have no entry" "$(report "$section" --before-tag 1.9.0)"

# --- entries that name no number -------------------------------------------
# A pull request that brings its own entry often cannot name its number there.
new_repo entries v2.0.0
merge -m 'feat: one (#11)'
touching() { # touching <path> <subject>
  local path="$1" subject="$2"
  mkdir -p "$(dirname "$repo/$path")"; printf '%s\n' "$subject" >>"$repo/$path"; g add "$path"; g commit -q -m "$subject"
}
unreleased=$'## [Unreleased]\n\n- One (#11).\n\n## [2.0.0]\n\n- Two (#12) is older.\n'
touching changelog.d/README.md 'fix: two (#12)'
check "without the option [Unreleased] is compared, and the README is no fragment" \
  "[Unreleased] (1 of 2 since v2.0.0 have no entry" "$(report "$unreleased")"
touching changelog.d/three.fixed.md 'fix: three (#13)'
touching CHANGELOG.md 'fix: four (#14)'
out=$(report "$unreleased")
check "a change that touches a fragment or CHANGELOG.md has its entry" "(1 of 4 since v2.0.0 have no entry" "$out"
check "the one without an entry stays in the list" "#12 fix: two" "$out"

# --- merge commits of GitHub -----------------------------------------------
new_repo merges v3.0.0
merge -m 'Merge pull request #21 from o/feature' -m 'feat: a title from the pull request'
merge -m 'Merge pull request #22 from o/docs' -m 'docs: explain it'
merge -m 'Merge pull request #23 from o/plain' -m 'Add a button without a type'
merge -m 'Merge pull request #24 from o/refactor' -m 'refactor(api)!: drop the old call'
merge -m 'fix: pushed without a pull request'
out=$(report $'## [3.1.0]\n\n- Something (#1).\n' --before-tag 3.1.0)
check "the title of a merge commit is in its body" "#21 feat: a title from the pull request" "$out"
refute "the type of that title decides" "#22" "$out"
check "a title without a type is listed" "#23 Add a button" "$out"
check "a breaking change is listed for every type" "#24 refactor(api)!: drop the old call" "$out"
check "a commit without a number is not counted" "(3 of 3 since v3.0.0 have no entry" "$out"

# --- what the commit messages say ------------------------------------------
new_repo messages v4.0.0
merge -m 'refactor: remove the old API (#31)' -m 'BREAKING CHANGE: callers use the new one.'
merge -m 'chore: raise the minimum version (#32)' -m 'BREAKING-CHANGE: version 7 is gone.'
merge -m 'refactor: rename a variable (#33)' -m 'This is no BREAKING CHANGE: nothing moves.'
merge -m 'fix: four (#34)' -m 'Fixes owner/repo#51'
merge -m 'fix: five (#35)' -m 'Closes: https://github.com/owner/repo/issues/52'
merge -m 'fix: six (#36)' -m 'Fixes 53 typing errors.'
out=$(report $'## [4.1.0]\n\n- Three changes (#51, #52, #53).\n' --before-tag 4.1.0)
check "a footer marks a breaking change of every type" "#31 refactor: remove the old API" "$out"
check "so does its form with a hyphen" "#32 chore: raise the minimum version" "$out"
refute "the words inside a sentence are no footer" "#33" "$out"
refute "an issue with the name of its repository counts" "#34" "$out"
refute "the address of an issue counts" "#35" "$out"
check "a plain number is no issue" "#36 fix: six" "$out"

# git still writes a body of more than one pipe buffer when the title is found.
new_repo large v5.0.0
{ printf 'Merge pull request #41 from o/large\n\nfeat: a very long description\n\n'
  for ((i = 0; i < 1500; i++)); do printf '%060d\n' "$i"; done; } >"$work/message"
g commit -q --allow-empty -F "$work/message"
out=$(cd "$repo" && printf '## [5.1.0]\n\n- Something.\n' >CHANGELOG.md \
  && env -i PATH="$work/bin:$PATH" HOME="$work" bash --noprofile --norc "$SCRIPT" --before-tag 5.1.0 2>&1)
check "a merge message of 90 KB is read" "#41 feat: a very long description" "$out"
check "and the script reaches its end" "OVERALL:" "$out"

# --- nothing to compare ----------------------------------------------------
new_repo first
merge -m 'feat: one (#1)'
out=$(report $'## [1.0.0]\n\n- One.\n' --before-tag 1.0.0)
refute "a first release has no earlier tag" "Merged changes" "$out"
check "the rest of the report still comes" "PASS  CHANGELOG.md [1.0.0] has content" "$out"

exit "$fail"
