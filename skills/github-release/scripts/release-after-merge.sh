#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# SPDX-FileCopyrightText: Lufox Digital GmbH
#
# release-after-merge.sh - From the release pull request to the published
# release, in one call. Stops at the first thing that is not as expected.
#
# Usage: release-after-merge.sh -R OWNER/REPO --pr N --version X.Y.Z
#          [--notes FILE] [--install VENDOR/PACKAGE [--typo3 X.Y]...]
#          [--accept-warnings N] [--interval SEC] [--max-wait SEC] [--dry-run]
#
# It pushes a tag and so publishes a release. Call it only when the user ordered
# this release. It merges nothing: start it before or after the merge.
#
# Steps:
#   1 wait until the pull request is merged
#   2 the default branch, into which it went, still ends at the merge commit
#   3 wait until every check of that commit is finished; a red one of another app
#     than GitHub Actions, or a red commit status, stops the call
#   4 validate-pre-release.sh --before-tag in a fresh clone of it; a warning
#     stops the call until somebody read it: see --accept-warnings
#   5 sign the tag, check it, push it
#   6 wait for the publishing workflow (release-status.sh --watch)
#   7 with --notes: put FILE in front of the blocks that the workflow wrote into
#     the release text, and read the text back. It replaces a generated list of
#     changes only: any other heading or paragraph there stops the call, but a
#     changed list item does not. Without --notes the text stays.
#   8 release-status.sh says "ok": text complete, registries serve the version;
#     and the workflow succeeded
#   9 with --install: Composer installs the version in an empty directory, and it
#     is the tagged commit. With --typo3, once per TYPO3 version: a new TYPO3 on
#     SQLite starts with the extension and lists it as active. That runs in a
#     container without your files and variables, and needs docker.
#
# A tag that is on the remote already is not made again: when it marks the merge
# commit and GitHub verifies its signature, the call goes on at step 6. So run the
# same command again after a stop. When the repair was a commit, name the pull
# request that brought it in: it has to be the last one merged, and its title has
# to name the version. That works before the push of step 5 only. After it, the
# repair needs a new version, because a published tag never moves.
#
# The tagger comes from the global Git configuration, because the clone is fresh:
# a setting of your checkout does not count. The dry run names the tagger.
#
# --dry-run waits for nothing and changes nothing: it runs steps 1 to 4, checks
# the file of --notes and prints what would follow.
# --accept-warnings N  the number of warnings of step 4 that you read and accept.
#             Another number stops the call again.
# --interval  seconds between two reads (default 30)
# --max-wait  seconds for step 1 and again for step 3 (default 7200)
#
# Exit: 0 released (or the dry run found nothing), 1 stopped, 2 wrong call or a
# tool is missing, 75 the time of step 1 or 3 is over and nothing was refused. When
# the time of release-status.sh is over in step 6 or 8, that is a stop.

set -euo pipefail

usage_error() { echo "release-after-merge: $1" >&2; exit 2; }
say() { printf '%s %s\n' "$(date +%H:%M:%S)" "$1"; }
stop() { printf 'STOP at step %s: %s\n' "$STEP" "$1" >&2; exit 1; }
time_over() { printf 'TIME OVER at step %s: %s\n' "$STEP" "$1" >&2; exit 75; }

REPO=""; PR=""; VERSION=""; NOTES=""; PACKAGE=""; INTERVAL=30; MAX_WAIT=7200; DRY=0; STEP=0; ACCEPTED=0
TYPO3=()
while (($#)); do
    case "$1" in
        -h|--help) sed -n '5,/^$/s/^# \{0,1\}//p' "$0"; exit 0 ;;
        --dry-run) DRY=1; shift; continue ;;
        -R|--repo|--pr|--version|--notes|--install|--interval|--max-wait|--accept-warnings|--typo3)
            [[ -n "${2:-}" && "$2" != -* ]] || usage_error "$1 needs a value" ;;
        *) usage_error "unknown option $1" ;;
    esac
    case "$1" in
        -R|--repo) REPO="$2" ;;
        --pr) PR="$2" ;;
        --version) VERSION="${2#v}" ;;
        --notes) NOTES="$2" ;;
        --install) PACKAGE="$2" ;;
        --interval) INTERVAL="$2" ;;
        --max-wait) MAX_WAIT="$2" ;;
        --accept-warnings) ACCEPTED="$2" ;;
        --typo3) [[ "$2" =~ ^[0-9]+\.[0-9]+$ ]] || usage_error "--typo3 needs X.Y, such as 14.3"
            TYPO3+=("$2") ;;
        *) ;;
    esac
    shift 2
done
[[ "$REPO" =~ ^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$ ]] || usage_error "-R needs OWNER/REPO"
[[ "$PR" =~ ^[1-9][0-9]*$ ]] || usage_error "--pr needs the number of the release pull request"
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.]+)?$ ]] || usage_error "--version needs X.Y.Z"
[[ "$INTERVAL" =~ ^[1-9][0-9]*$ && "$MAX_WAIT" =~ ^[0-9]+$ ]] || usage_error "--interval and --max-wait need seconds"
[[ "$ACCEPTED" =~ ^[0-9]+$ ]] || usage_error "--accept-warnings needs the number of warnings"
[[ -z "$PACKAGE" || "$PACKAGE" =~ ^[a-z0-9._-]+/[a-z0-9._-]+$ ]] || usage_error "--install needs VENDOR/PACKAGE"
# The first line of the release text that the workflow wrote. Everything from
# there on stays when --notes replaces the generated list of changes.
BLOCK='^##+ (Installation|Container image|Verify your download|Software Bill of Materials( \(SBOM\))?)[[:space:]]*$|^<!-- publication-status:start -->'
# What such a list consists of, as far as headings go.
GENERATED="^## (Changes|Changelog|What's Changed|New Contributors)[[:space:]]*$"
if [[ -n "$NOTES" ]]; then
    grep -q '[^[:space:]]' "$NOTES" 2>/dev/null || usage_error "the file of --notes is missing or empty: $NOTES"
    ! grep -qE "$BLOCK" "$NOTES" || usage_error "the file of --notes holds a heading or a mark of the workflow's blocks: $(grep -m 1 -E "$BLOCK" "$NOTES")"
    NOTES="$(cd "$(dirname "$NOTES")" && pwd)/$(basename "$NOTES")"
fi
if ((${#TYPO3[@]})); then
    [[ -n "$PACKAGE" ]] || usage_error "--typo3 needs --install"
    docker info >/dev/null 2>&1 || usage_error "docker is missing or not running, --typo3 needs it"
fi
for tool in gh git jq; do command -v "$tool" >/dev/null || usage_error "$tool is missing"; done
[[ -z "$PACKAGE" ]] || command -v composer >/dev/null || usage_error "composer is missing, --install needs it"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
for script in validate-pre-release.sh release-status.sh; do
    [[ -x "$HERE/$script" ]] || usage_error "$script is missing next to this script"
done
TAG="v$VERSION"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

pause() { # pause <seconds of the start> <what>: one interval, or the end of the time
    ((SECONDS - $1 + INTERVAL <= MAX_WAIT)) || time_over "$2 after ${MAX_WAIT}s"
    sleep "$INTERVAL"
}

# --- 1 ----------------------------------------------------------------------
STEP=1
start=$SECONDS
while :; do
    # One read that fails is no state of the pull request.
    if pull=$(gh pr view "$PR" -R "$REPO" --json state,baseRefName,mergeCommit,title); then
        state=$(jq -r .state <<<"$pull")
        case "$state" in
            MERGED) break ;;
            OPEN) ((DRY == 0)) || stop "#$PR is not merged yet" ;;
            *) stop "#$PR is $state, not merged" ;;
        esac
    else
        ((DRY == 0)) || stop "#$PR cannot be read"
    fi
    pause "$start" "#$PR is not merged"
done
BASE=$(jq -r .baseRefName <<<"$pull")
SHA=$(jq -r '.mergeCommit.oid // empty' <<<"$pull")
[[ "$SHA" =~ ^[0-9a-f]{40}$ ]] || stop "GitHub names no merge commit of #$PR"
title=$(jq -r .title <<<"$pull")
# As a whole: 1.2.0 stands neither in 11.2.0 nor in 1.2.0-rc1.
[[ "$title" =~ (^|[^0-9.])"$VERSION"([^0-9A-Za-z.-]|[.]?$) ]] || stop "the title of #$PR does not name $VERSION: $title"
default=$(gh api "repos/$REPO" --jq .default_branch) || stop "the default branch of $REPO cannot be read"
[[ "$BASE" == "$default" ]] || stop "#$PR went into $BASE, and the default branch is $default. Tag a maintenance release by hand"
say "1 #$PR is merged as ${SHA:0:12} into $BASE"

# --- 2 ----------------------------------------------------------------------
STEP=2
# The commit that the tag on the remote marks: empty without a tag, and an
# error when the remote did not answer.
remote_tag() {
    local refs
    refs=$(gh api "repos/$REPO/git/matching-refs/tags/$TAG" --jq ".[] | select(.ref == \"refs/tags/$TAG\") | .object | [.type, .sha] | @tsv") || return 1
    [[ -n "$refs" ]] || return 0
    [[ "$refs" == tag$'\t'* ]] || { echo lightweight; return 0; }
    gh api "repos/$REPO/git/tags/${refs#tag$'\t'}" --jq .object.sha
}
tip_is_merge() {
    local tip
    tip=$(gh api "repos/$REPO/commits/$BASE" --jq .sha) || stop "the tip of $BASE cannot be read"
    [[ "$tip" == "$SHA" ]] \
        || stop "$BASE ends at ${tip:0:12} and not at the merge commit ${SHA:0:12}: read what was merged after the release pull request (release-process.md, Phase 3)"
}
tagged=$(remote_tag) || stop "the tags of $REPO cannot be read"
if [[ -n "$tagged" && "$tagged" != "$SHA" ]]; then
    stop "$TAG is on the remote already and marks ${tagged:0:12}"
fi
if [[ -z "$tagged" ]]; then
    tip_is_merge
    say "2 $BASE ends at the merge commit"

    # --- 3 ------------------------------------------------------------------
    STEP=3
    start=$SECONDS
    before=""
    while :; do
        # Checks of other apps and commit statuses count too: the validation
        # of step 4 reads the workflow runs only. Names can hold line breaks.
        if checks=$(gh api --paginate "repos/$REPO/commits/$SHA/check-runs?per_page=100" \
                --jq '.check_runs[] | [.status, .conclusion // "-", .app.slug // "-", (.name | gsub("\\s+"; " "))] | @tsv') \
            && statuses=$(gh api --paginate "repos/$REPO/commits/$SHA/status?per_page=100" \
                --jq '.statuses[] | [(if .state == "pending" then "pending" else "completed" end), .state, "status", (.context | gsub("\\s+"; " "))] | @tsv') \
            && runs=$(gh run list -R "$REPO" --commit "$SHA" --limit 500 --json status --jq '.[].status'); then
            checks=$(printf '%s\n%s\n' "$checks" "$statuses" | grep . || true)
            # A red workflow job can have a green repeat, and step 4 knows that.
            red=$(awk -F'\t' '$1 == "completed" && $3 != "github-actions" && $2 !~ /^(success|neutral|skipped)$/ {print $4 " (" $2 ")"}' <<<"$checks")
            [[ -z "$red" ]] || stop "red on ${SHA:0:12}: ${red//$'\n'/, }"
            total=$(grep -c . <<<"$runs" || true)
            open=$(printf '%s\n%s\n' "$checks" "$runs" | grep . | grep -cv '^completed' || true)
            now="$total runs, $(grep -c . <<<"$checks" || true) checks"
            # GitHub adds the jobs of a run one after the other. So the same
            # finished numbers have to show twice. validate-pre-release.sh
            # then reads the results, with the rules for a repeated run.
            if ((total > 0 && open == 0)) && { [[ "$now" == "$before" ]] || ((DRY)); }; then break; fi
            if ((open == 0)); then before="$now"; else before=""; fi
            waiting="$open not finished, of $now"
            ((total > 0)) || waiting="no workflow ran for this commit"
            ((DRY == 0)) || stop "checks of ${SHA:0:12}: $waiting"
            pause "$start" "$waiting"
        else
            ((DRY == 0)) || stop "the checks of ${SHA:0:12} cannot be read"
            pause "$start" "the checks cannot be read"
        fi
    done
    say "3 finished: $now"

    # --- 4 ------------------------------------------------------------------
    STEP=4
    clone="$WORK/clone"
    gh repo clone "$REPO" "$clone" -- --quiet --branch "$BASE" || stop "$REPO cannot be cloned"
    [[ "$(git -C "$clone" rev-parse HEAD)" == "$SHA" ]] || stop "the clone does not end at the merge commit"
    # A second tag in another form would be a second release for the registries.
    newest=$(git -C "$clone" for-each-ref --count=1 --sort=-creatordate --format='%(refname:strip=2)' \
        'refs/tags/v[0-9]*.[0-9]*.[0-9]*' 'refs/tags/[0-9]*.[0-9]*.[0-9]*')
    if [[ "$newest" == [0-9]* ]] || git -C "$clone" rev-parse -q --verify "refs/tags/$VERSION" >/dev/null; then
        stop "$REPO tags without \"v\" (${newest:-$VERSION}), and this script only makes $TAG. Tag by hand"
    fi
    rc=0
    (cd "$clone" && bash "$HERE/validate-pre-release.sh" --before-tag "$VERSION") >"$WORK/validate" 2>&1 || rc=$?
    # Each warning with the lines that belong to it.
    awk '/^  (WARN|FAIL)  /{f=1; print; next} /^          /{if (f) print; next} {f=0}' "$WORK/validate"
    ((rc == 0)) || stop "validate-pre-release.sh --before-tag $VERSION ended with exit code $rc: $(tail -n 3 "$WORK/validate" | tr '\n' ' ')"
    warnings=$(grep -c '^  WARN  ' "$WORK/validate" || true)
    [[ "$warnings" == "$ACCEPTED" ]] \
        || stop "$warnings warning(s) of validate-pre-release.sh, $ACCEPTED accepted. Read each one, repair what a user would miss, and then add --accept-warnings $warnings"
    say "4 validate-pre-release.sh passed, $warnings warning(s) accepted"
    tagger=$(git -C "$clone" var GIT_COMMITTER_IDENT | sed 's/ [0-9]* [+-][0-9]*$//')

    if ((DRY)); then
        say "dry run: would sign $TAG on ${SHA:0:12} as $tagger and push it${NOTES:+, then write $NOTES into the release text}${PACKAGE:+, then install $PACKAGE}"
        exit 0
    fi

    # --- 5 ------------------------------------------------------------------
    STEP=5
    git -C "$clone" tag -s "$TAG" -m "$TAG" "$SHA" || stop "$TAG could not be signed as $tagger"
    if [[ "$(git -C "$clone" rev-parse "$TAG^{commit}")" != "$SHA" ]] \
        || ! git -C "$clone" cat-file tag "$TAG" | grep -c '^-----BEGIN .*SIGNATURE-----$' >/dev/null; then
        stop "$TAG is no signed tag on the merge commit"
    fi
    # The steps before took time. Nothing can take the tag back.
    tip_is_merge
    git -C "$clone" push --quiet origin "refs/tags/$TAG" || stop "$TAG could not be pushed"
    tagged=$(remote_tag) || stop "$TAG is pushed, but the remote could not be read. Run the same command again"
    [[ "$tagged" == "$SHA" ]] || stop "the remote does not show $TAG on the merge commit: ${tagged:-no tag}"
    say "5 $TAG is pushed, signed as $tagger"
else
    object=$(gh api "repos/$REPO/git/matching-refs/tags/$TAG" --jq ".[] | select(.ref == \"refs/tags/$TAG\") | .object.sha") \
        || stop "$TAG cannot be read"
    verified=$(gh api "repos/$REPO/git/tags/$object" --jq .verification.verified) || stop "the signature of $TAG cannot be read"
    [[ "$verified" == true ]] || stop "$TAG is on the remote already, and GitHub does not verify its signature"
    say "2 $TAG marks the merge commit on the remote already, with a verified signature. Going on at step 6, without the checks of step 3 and 4"
    if ((DRY)); then say "dry run: would wait for the release${NOTES:+ and write $NOTES into its text}"; exit 0; fi
fi

# --- 6 ----------------------------------------------------------------------
STEP=6
# Exit 1 is normal here: the text is not written yet. What counts is the release.
"$HERE/release-status.sh" -R "$REPO" --tag "$TAG" --watch >"$WORK/status" || true
body() { # the text exactly as stored; --jq would add a line break
    local json
    json=$(gh release view "$TAG" -R "$REPO" --json body,isDraft) || return 1
    [[ "$(jq -r .isDraft <<<"$json")" == false ]] || { echo "the release is a draft" >&2; return 1; }
    jq -j .body <<<"$json"
}
body >"$WORK/body" || { cat "$WORK/status" >&2; stop "$TAG has no published release"; }
say "6 the release is published"

# --- 7 ----------------------------------------------------------------------
if [[ -n "$NOTES" ]]; then
    STEP=7
    first=$(grep -n -m 1 -E "$BLOCK" "$WORK/body" | cut -d : -f 1 || true)
    [[ -n "$first" ]] \
        || stop "the release text has no block of the workflow that this script knows. Edit the text by hand (release-process.md, Phase 5), and then run this again without --notes"
    tail -n "+$first" "$WORK/body" >"$WORK/tail"
    { printf '%s\n\n' "$(cat "$NOTES")"; cat "$WORK/tail"; } >"$WORK/final"
    if ! cmp -s "$WORK/final" "$WORK/body"; then
        # Only the generated list is replaced: its headings, items and the line with
        # the link of the comparison. A changed item is not noticed.
        head -n "$((first - 1))" "$WORK/body" | grep -v '^<!--.*-->[[:space:]]*$' | grep '[^[:space:]]' >"$WORK/head" || true
        if [[ -s "$WORK/head" ]] && { ! head -n 1 "$WORK/head" | grep -E "$GENERATED|^\*\*Full Changelog\*\*" >/dev/null \
            || grep -vE "$GENERATED|^### |^[*-] |^[[:space:]]+[^[:space:]]|^\*\*Full Changelog\*\*|^Initial release[[:space:]]*$" "$WORK/head" >/dev/null; }; then
            stop "the release text before the blocks is not the generated list of changes: somebody edited it, or a block is there that this script does not know. Edit the text by hand, and then run this again without --notes"
        fi
        gh release edit "$TAG" -R "$REPO" --notes-file "$WORK/final" >/dev/null || stop "the release text could not be written"
        body >"$WORK/back" || stop "the release text could not be read back"
        cmp -s "$WORK/final" "$WORK/back" || stop "the release text differs from the one that was sent"
    fi
    say "7 the release text is written and read back"
fi

# --- 8 ----------------------------------------------------------------------
STEP=8
if ! "$HERE/release-status.sh" -R "$REPO" --tag "$TAG" --watch >"$WORK/status"; then
    cat "$WORK/status" >&2
    stop "release-status.sh is not ok"
fi
# The release can be there although a later job of the workflow failed or still runs.
if ! grep -E '^  workflow +: completed/success' "$WORK/status" >/dev/null; then
    grep -E '^  workflow +:' "$WORK/status" >&2 || true
    stop "the publishing workflow is not known to have succeeded. Read its run: a part of the release can be missing"
fi
say "8 release-status.sh: ok"

# --- 9 ----------------------------------------------------------------------
if [[ -n "$PACKAGE" ]]; then
    STEP=9
    mkdir "$WORK/install"
    # No scripts and no plugins: this asks what Packagist delivers.
    (cd "$WORK/install" && composer init --quiet --no-interaction --name=release/check --stability=stable \
        && composer require --quiet --no-interaction --no-scripts --no-plugins --ignore-platform-reqs "$PACKAGE:$VERSION") \
        || stop "Composer cannot install $PACKAGE $VERSION"
    installed=$(jq -r --arg p "$PACKAGE" '.packages[] | select(.name == $p) | .source.reference // empty' "$WORK/install/composer.lock")
    [[ "$installed" == "$SHA" ]] || stop "$PACKAGE $VERSION is ${installed:-unknown} and not the tagged commit $SHA"
    say "9 Composer installs $PACKAGE $VERSION from the tagged commit"
    key=$(jq -r --arg p "$PACKAGE" '.packages[] | select(.name == $p) | .extra["typo3/cms"]["extension-key"] // empty' "$WORK/install/composer.lock")
    for line in ${TYPO3[@]+"${TYPO3[@]}"}; do
        [[ -n "$key" ]] || stop "$PACKAGE names no extension key, so TYPO3 cannot start with it"
        mkdir "$WORK/typo3-$line"
        # The code of the release and of its dependencies runs here.
        # shellcheck disable=SC2016 # expands in the container
        docker run --rm --user "$(id -u):$(id -g)" -v "$WORK/typo3-$line:/app" -w /app -e HOME=/app/home \
            ghcr.io/typo3/core-testing-php84:latest bash -euc '
                composer init --quiet --no-interaction --name=release/check --stability=stable
                composer config allow-plugins.typo3/cms-composer-installers true
                composer config allow-plugins.typo3/class-alias-loader true
                # Composer refuses versions with a known vulnerability, and that is every free version of TYPO3 12.
                case "$3" in 12.*) export COMPOSER_NO_SECURITY_BLOCKING=1 ;; esac
                composer require --quiet --no-interaction "$1:$2" "typo3/cms-install:^$3" "typo3/cms-backend:^$3" "typo3/cms-frontend:^$3"
                TYPO3_SETUP_ADMIN_PASSWORD="Aa1!$(head -c 12 /dev/urandom | od -An -tx1 | tr -d " \n")"
                export TYPO3_SETUP_ADMIN_PASSWORD
                vendor/bin/typo3 setup --no-interaction --no-ansi --force --driver=sqlite --server-type=other \
                    --admin-username=admin --admin-email=admin@example.org --project-name=check
                vendor/bin/typo3 extension:list --no-ansi' \
            bash "$PACKAGE" "$VERSION" "$line" >"$WORK/typo3.log" 2>&1 </dev/null \
            || { tail -n 30 "$WORK/typo3.log" >&2; stop "TYPO3 $line does not start with $PACKAGE $VERSION"; }
        grep -E "^\| $key +\|.*\| active +\|" "$WORK/typo3.log" >/dev/null \
            || { tail -n 30 "$WORK/typo3.log" >&2; stop "TYPO3 $line does not list $key as active"; }
        say "9 TYPO3 $line starts with $PACKAGE $VERSION"
    done
fi
say "released: https://github.com/$REPO/releases/tag/$TAG"
