#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# SPDX-FileCopyrightText: Lufox Digital GmbH
# Self-test for release-after-merge.sh: a real repository with a real signed
# tag, and stand-ins for gh, composer, sleep and the two scripts beside it.
# Each stop is one case, and no case after a stop may have pushed a tag.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
fail=0
ran=0

check() { # check <name> <expected> <actual>
  ran=$((ran + 1))
  if [[ "$2" == "$3" ]]; then printf 'ok   - %s\n' "$1"
  else printf 'FAIL - %s\n       expected: [%s]\n       actual:   [%s]\n' "$1" "$2" "$3"; fail=1; fi
}
has() { # has <name> <text>
  case "$OUT" in *"$2"*) check "$1" yes yes ;; *) check "$1" "$2" "$OUT" ;; esac
}

for tool in git jq ssh-keygen; do
  command -v "$tool" >/dev/null || { echo "SKIP - $tool not installed"; exit 0; }
done
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
ssh-keygen -q -t ed25519 -N '' -C test -f "$work/key"
cat >"$work/gitconfig" <<EOF
[user]
  name = Releaser
  email = releaser@example.invalid
  signingkey = $work/key.pub
[gpg]
  format = ssh
[init]
  defaultBranch = main
EOF
export GIT_CONFIG_GLOBAL="$work/gitconfig" GIT_CONFIG_SYSTEM=/dev/null HOME="$work"

mkdir "$work/scripts" "$work/bin"
cp "$HERE/../release-after-merge.sh" "$work/scripts/"
cat >"$work/scripts/validate-pre-release.sh" <<'STUB'
#!/usr/bin/env bash
echo "validate $* in $(git rev-parse HEAD)" >>"$S/log"
echo '  PASS  Something'
echo '  WARN  Merged changes named'
echo '          #7 feat: thing'
echo 'OVERALL'
exit "$(cat "$S/validate.rc")"
STUB
cat >"$work/scripts/release-status.sh" <<'STUB'
#!/usr/bin/env bash
echo "status $*" >>"$S/log"
n=$(grep -c '^status' "$S/log")
echo "  workflow    : $(cat "$S/workflow")"
echo "NEXT: stand-in $n"
[ "$n" -ge 2 ] || exit 1
exit "$(cat "$S/status.rc")"
STUB
# gh answers from the files in $S; the repository itself is $S/origin.git.
cat >"$work/bin/gh" <<'STUB'
#!/usr/bin/env bash
args="$*"
jqf=.
while (($#)); do [[ "$1" == --jq ]] && jqf="$2"; shift; done
origin="$S/origin.git"
case "$args" in
  "pr view"*) cat "$S/pull"; if [[ -f "$S/pull.next" ]]; then mv "$S/pull.next" "$S/pull"; fi ;;
  *commits/main\ *) printf '{"sha":"%s"}' "$(git -C "$origin" rev-parse main)" | jq -r "$jqf" ;;
  *check-runs*) [[ ! -f "$S/checks.fail" ]] || { rm "$S/checks.fail"; exit 1; }
    jq -r "$jqf" "$S/checks"; if [[ -f "$S/checks.next" ]]; then mv "$S/checks.next" "$S/checks"; fi ;;
  "run list"*) jq -r "$jqf" "$S/runs" ;;
  *matching-refs*) [[ ! -f "$S/refs.fail" ]] || exit 1
    sha=$(git -C "$origin" rev-parse -q --verify refs/tags/v1.2.0) || { echo '[]' | jq -r "$jqf"; exit 0; }
    printf '[{"ref":"refs/tags/v1.2.0","object":{"type":"%s","sha":"%s"}}]' "$(git -C "$origin" cat-file -t "$sha")" "$sha" | jq -r "$jqf" ;;
  *git/tags/*) printf '{"object":{"sha":"%s"},"verification":{"verified":%s}}' "$(git -C "$origin" rev-parse 'v1.2.0^{commit}')" "$(cat "$S/verified")" | jq -r "$jqf" ;;
  *"/status?"*) jq -r "$jqf" "$S/statuses" ;;
  "api repos/o/r "*) printf '{"default_branch":"%s"}' "$(cat "$S/default")" | jq -r "$jqf" ;;
  "repo clone"*) set -- $args; git clone --quiet "$origin" "$4"
    if [[ -f "$S/merge-late" ]]; then git -C "$origin" update-ref refs/heads/main "$(cat "$S/merge-late")"; fi ;;
  "release view"*) [[ -f "$S/body" ]] || { echo 'release not found' >&2; exit 1; }
    jq -Rs --argjson draft "$(cat "$S/draft")" '{body: ., isDraft: $draft}' "$S/body" ;;
  "release edit"*) echo "edit" >>"$S/log"; cp "${args##*--notes-file }" "$S/body"
    if [[ -f "$S/mangle" ]]; then echo extra >>"$S/body"; fi ;;
  *) echo "gh stand-in: $args" >&2; exit 9 ;;
esac
STUB
cat >"$work/bin/composer" <<'STUB'
#!/usr/bin/env bash
case "$1" in
  init) echo '{}' >composer.json ;;
  require) echo "composer $*" >>"$S/log"; printf '{"packages":[{"name":"o/r","source":{"reference":"%s"},"extra":{"typo3/cms":{"extension-key":"%s"}}}]}' "$(cat "$S/installed")" "$(cat "$S/key")" >composer.lock ;;
esac
STUB
cat >"$work/bin/docker" <<'STUB'
#!/usr/bin/env bash
[[ "$1" == run ]] || exit "$(cat "$S/docker.rc")"
echo "docker ${*: -3}" >>"$S/log"
cat "$S/typo3"
exit "$(cat "$S/typo3.rc")"
STUB
cat >"$work/bin/sleep" <<'STUB'
#!/usr/bin/env bash
echo sleep >>"$S/log"
STUB
chmod +x "$work"/bin/* "$work"/scripts/*

workflow_body=$'## Changes\n\n* generated\n\n## Installation\n\ncomposer require o/r\n\n<!-- publication-status:start -->\nall fine'
setup() { # a repository whose main ends at the merge commit, all green
  export S="$work/state"
  rm -rf "$S"; mkdir "$S"
  git init -q "$S/src"
  git -C "$S/src" commit -q --allow-empty -m first
  git -C "$S/src" commit -q --allow-empty -m 'Merge release'
  SHA=$(git -C "$S/src" rev-parse HEAD)
  git clone -q --bare "$S/src" "$S/origin.git"
  printf '{"state":"MERGED","baseRefName":"main","mergeCommit":{"oid":"%s"},"title":"chore(release): 1.2.0"}' "$SHA" >"$S/pull"
  printf '{"check_runs":[{"name":"two\\nlines","status":"completed","conclusion":"failure","app":{"slug":"github-actions"}},{"name":"b","status":"completed","conclusion":"success","app":{"slug":"scanner"}}]}' >"$S/checks"
  echo '{"statuses":[]}' >"$S/statuses"; echo true >"$S/verified"
  echo '[{"status":"completed"}]' >"$S/runs"
  echo 0 >"$S/validate.rc"; echo 0 >"$S/status.rc"; echo false >"$S/draft"; echo "$SHA" >"$S/installed"
  printf '%s' "$workflow_body" >"$S/body"
  printf '## What is new\n\nText.\n\n\n' >"$S/notes"
  echo main >"$S/default"; echo completed/success >"$S/workflow"
  echo my_ext >"$S/key"; echo 0 >"$S/docker.rc"; echo 0 >"$S/typo3.rc"
  echo '| my_ext        | 1.2.0 | Local | active |' >"$S/typo3"
  : >"$S/log"
}
run() { # run [options]; sets OUT, RC. The stand-in of the validation warns once.
  bare_run --accept-warnings 1 "$@"
}
bare_run() {
  RC=0
  OUT=$(PATH="$work/bin:$PATH" bash "$work/scripts/release-after-merge.sh" -R o/r --pr 5 --version 1.2.0 "$@" 2>&1) || RC=$?
}
pushed() { git -C "$S/origin.git" rev-parse -q --verify 'v1.2.0^{commit}' || echo none; }
logged() { grep -c "^$1" "$S/log"; }

setup; run --notes "$S/notes" --install o/r
check "all nine steps: exit 0" 0 "$RC"
check "the tag marks the merge commit" "$SHA" "$(pushed)"
check "the tag is annotated and signed" "tag 1" \
  "$(git -C "$S/origin.git" cat-file -t v1.2.0) $(git -C "$S/origin.git" cat-file tag v1.2.0 | grep -c 'BEGIN SSH SIGNATURE')"
check "the validation ran on the merge commit" 1 "$(logged "validate --before-tag 1.2.0 in $SHA")"
has "its warnings are shown" '#7 feat: thing'
check "the notes stand in front of the blocks of the workflow, which are unchanged" \
  $'## What is new\n\nText.\n\n## Installation\n\ncomposer require o/r\n\n<!-- publication-status:start -->\nall fine' "$(cat "$S/body")"
check "the package was installed in this version" 1 "$(logged 'composer require .*o/r:1.2.0')"
run --notes "$S/notes"
check "the same call again: exit 0" 0 "$RC"
has "it goes on behind the tag" 'with a verified signature. Going on at step 6'
check "it writes the text once only" 1 "$(logged edit)"

setup; run --dry-run --notes "$S/notes" --install o/r
check "dry run: exit 0" 0 "$RC"
has "it says what would follow" "would sign v1.2.0 on ${SHA:0:12} as Releaser <releaser@example.invalid>"
check "it pushes nothing and writes nothing" "none 0 0" "$(pushed) $(logged edit) $(logged sleep)"
check "it validates" 1 "$(logged validate)"

stopped() { # stopped <name> <step> <text>: exit 1, the reason, and no tag
  check "$1: exit 1" 1 "$RC"
  has "$1: names step and reason" "STOP at step $2: $3"
  check "$1: no tag" none "$(pushed)"
}
setup; sed -i.bak 's/MERGED/CLOSED/' "$S/pull"; run
stopped "a closed pull request" 1 '#5 is CLOSED'
for other in 1.3.0 11.2.0 1.2.0-rc1 1.2.0.1 1.2.01; do
  setup; sed -i.bak "s/1\.2\.0/$other/" "$S/pull"; run
  stopped "the pull request of $other" 1 'the title of #5 does not name 1.2.0'
done
for same in 'v1.2.0' '1.2.0 (#5)' '1.2.0.'; do
  setup; sed -i.bak "s/1\.2\.0/$same/" "$S/pull"; run --dry-run
  check "a title that ends in $same names the version" 0 "$RC"
done
setup; echo develop >"$S/default"; run
stopped "a pull request that did not go into the default branch" 1 '#5 went into main, and the default branch is develop'
setup; bare_run
stopped "a warning that nobody read" 4 '1 warning(s) of validate-pre-release.sh, 0 accepted'
setup; bare_run --accept-warnings 2
stopped "another number of warnings than the accepted one" 4 '1 warning(s) of validate-pre-release.sh, 2 accepted'
setup; git -C "$S/origin.git" tag -a -m x 1.1.0 main~1; run
stopped "a repository that tags without v" 4 'o/r tags without "v" (1.1.0)'
setup; for i in $(seq 1 3000); do echo "create refs/tags/v0.$i.0 $SHA"; done | git -C "$S/origin.git" update-ref --stdin; run
check "a repository with many tags: exit 0" 0 "$RC"
setup; git -C "$S/origin.git" tag -a -m x 1.2.0 main; GIT_COMMITTER_DATE='2030-01-01T00:00:00Z' git -C "$S/origin.git" tag -a -m x v1.1.0 main~1; run
stopped "the version is there without v" 4 'o/r tags without "v"'
setup; run --install o/r --typo3 13.4 --typo3 14.3
check "TYPO3 starts in each version: exit 0" "0 1 1" "$RC $(logged 'docker o/r 1.2.0 13.4') $(logged 'docker o/r 1.2.0 14.3')"
setup; echo 1 >"$S/typo3.rc"; run --install o/r --typo3 14.3
check "TYPO3 does not start: exit 1" 1 "$RC"
has "TYPO3 does not start: reason" 'STOP at step 9: TYPO3 14.3 does not start with o/r 1.2.0'
setup; echo '| my_ext_two | 1.2.0 | Local | active |' >"$S/typo3"; run --install o/r --typo3 14.3
has "another extension is not this one" 'STOP at step 9: TYPO3 14.3 does not list my_ext as active'
setup; : >"$S/key"; run --install o/r --typo3 14.3
has "a package without an extension key" 'STOP at step 9: o/r names no extension key'
setup; echo 1 >"$S/docker.rc"; run --install o/r --typo3 14.3
check "no docker: refused before anything happens" "2 none" "$RC $(pushed)"
setup; run --typo3 14.3
check "--typo3 without --install is a wrong call" "2 none" "$RC $(pushed)"

# --notes replaces the generated list only.
for head in $'## Changes\r\n- x (abc)\r\n  more\r\n\r\n**Full Changelog**: y\r' $'## What\'s Changed\n### Features\n* x\n\n## New Contributors\n* @y' $'<!-- Release notes generated using configuration -->\n\n## What\'s Changed\n* x' '**Full Changelog**: https://x' $'## Changes\nInitial release' ''; do
  setup; printf '%s\n\n## Installation\n\ntail' "$head" >"$S/body"; run --notes "$S/notes"
  check "a generated list is replaced: ${head%%$'\n'*}" "0 1" "$RC $(logged edit)"
done
for head in $'## Changes\n* x\n\nA paragraph by hand.' $'## Changes\n* x\n\n## Licenses\n\nkeep' 'A text by hand.' $'## Highlights\n\nby hand'; do
  setup; printf '%s\n\n## Installation\n\ntail' "$head" >"$S/body"; run --notes "$S/notes"
  check "a text that is not generated stays: ${head##*$'\n'}" "1 0" "$RC $(logged edit)"
  has "it says so: ${head##*$'\n'}" 'STOP at step 7: the release text before the blocks is not the generated list of changes'
done
setup; printf '## Changes\n\n## Software Bill of Materials (SBOM)\n\nsbom\n\n## Installation\n' >"$S/body"; run --notes "$S/notes"
check "the block of the SBOM stays" "0 1" "$RC $(grep -c '^sbom' "$S/body")"
setup; run --notes "$S/notes"; sed -i.bak 's/Text\./Text. Reported by @a./' "$S/body"; run --notes "$S/notes"
check "a repair of the published text is not written over by the next call" "1 1" "$RC $(grep -c 'Reported by @a' "$S/body")"
for state in completed/failure completed/cancelled in_progress/- unknown none; do
  setup; echo "$state" >"$S/workflow"; run
  check "a workflow that ended with $state is no release: exit 1" 1 "$RC"
  has "a workflow that ended with $state: reason" 'STOP at step 8: the publishing workflow is not known to have succeeded'
done
for block in '## Installation' '### Verify your download' '<!-- publication-status:start -->'; do
  setup; printf 'Text.\n\n%s\n' "$block" >"$S/notes"; run --notes "$S/notes"
  check "notes that hold '$block' are refused before anything happens" "2 none" "$RC $(pushed)"
done
setup; git -C "$S/src" commit -q --allow-empty -m later; git -C "$S/src" push -q "$S/origin.git" main; run
stopped "a later merge" 2 'main ends at'
setup; git -C "$S/origin.git" tag -a -m x v1.2.0 main~1; run
check "a tag elsewhere: exit 1" 1 "$RC"
has "a tag elsewhere: reason" 'v1.2.0 is on the remote already and marks'
setup; git -C "$S/origin.git" tag v1.2.0 main; run
has "a lightweight tag is never taken as the release" 'is on the remote already and marks lightweight'
setup; touch "$S/refs.fail"; run
stopped "tags that cannot be read are not 'no tag'" 2 'the tags of o/r cannot be read'
setup; echo 1 >"$S/validate.rc"; run
stopped "a failed validation" 4 'validate-pre-release.sh --before-tag 1.2.0 ended with exit code 1'
setup; git -C "$S/src" commit -q --allow-empty -m late; git -C "$S/src" push -q "$S/origin.git" HEAD:refs/heads/late
git -C "$S/src" rev-parse HEAD >"$S/merge-late"; run
stopped "a merge while the validation ran" 5 'main ends at'
setup; sed -i.bak "s#key.pub#gone.pub#" "$work/gitconfig"; run; mv "$work/gitconfig.bak" "$work/gitconfig"
stopped "a key that is missing" 5 'v1.2.0 could not be signed'

setup; cp "$S/pull" "$S/pull.next"; sed -i.bak 's/MERGED/OPEN/' "$S/pull"; run
check "an open pull request is waited for" "0 yes" "$RC $([[ $(logged sleep) -ge 1 ]] && echo yes)"
setup; sed -i.bak 's/MERGED/OPEN/' "$S/pull"; run --dry-run
stopped "dry run with an open pull request" 1 '#5 is not merged yet'
setup; sed -i.bak 's/MERGED/OPEN/' "$S/pull"; run --max-wait 0
check "the time is over: exit 75" 75 "$RC"
setup; cp "$S/checks" "$S/checks.next"; sed -i.bak 's/completed/in_progress/' "$S/checks"; run
check "a running check is waited for, and the end is read twice" "0 2" "$RC $(logged sleep)"
setup; sed -i.bak 's/completed/queued/' "$S/checks"; run --dry-run
stopped "dry run with a queued check" 3 "checks of ${SHA:0:12}: 1 not finished, of 1 runs, 2 checks"
setup; sed -i.bak 's/"success"/"failure"/' "$S/checks"; run
stopped "a red check of another app, which the validation does not read" 3 "red on ${SHA:0:12}: b (failure)"
setup; echo '{"statuses":[{"state":"error","context":"ci/x"}]}' >"$S/statuses"; run
stopped "a red commit status" 3 "red on ${SHA:0:12}: ci/x (error)"
setup; echo '{"statuses":[{"state":"pending","context":"ci/x"}]}' >"$S/statuses"; run --dry-run
stopped "a pending commit status" 3 "checks of ${SHA:0:12}: 1 not finished, of 1 runs, 3 checks"
setup; run; echo false >"$S/verified"; run
check "a tag on the remote without a verified signature: exit 1" 1 "$RC"
has "a tag without a verified signature: reason" 'GitHub does not verify its signature'
setup; echo '[]' >"$S/runs"; run --dry-run
stopped "a commit without any run" 3 "checks of ${SHA:0:12}: no workflow ran for this commit"
setup; touch "$S/checks.fail"; run
check "one failed read of the checks is read again" 0 "$RC"

setup; rm "$S/body"; run
check "no release after the workflow: exit 1" 1 "$RC"
has "no release: shows the status" 'NEXT: stand-in 1'
has "no release: reason" 'STOP at step 6: v1.2.0 has no published release'
setup; echo true >"$S/draft"; run
has "a draft is no release" 'STOP at step 6'
setup; printf '## Changes\n\n* generated\n' >"$S/body"; run --notes "$S/notes"
has "a text without a known block is not replaced" 'STOP at step 7'
check "and stays as it is" "0 ## Changes" "$(logged edit) $(head -1 "$S/body")"
setup; touch "$S/mangle"; run --notes "$S/notes"
has "a text that comes back different" 'STOP at step 7: the release text differs'
setup; echo 1 >"$S/status.rc"; run
has "a status that is not ok" 'STOP at step 8'
setup; echo 0123 >"$S/installed"; run --install o/r
has "Packagist delivers another commit" 'STOP at step 9: o/r 1.2.0 is 0123 and not the tagged commit'

printf '%s cases\n' "$ran"
exit "$fail"
