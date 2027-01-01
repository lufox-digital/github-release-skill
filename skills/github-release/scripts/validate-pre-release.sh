#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# SPDX-FileCopyrightText: Lufox Digital GmbH
#
# validate-pre-release.sh - Pre-release validation checklist.
#
# Output: checklist with PASS/FAIL per item and overall status.
#
# Usage: validate-pre-release.sh [--before-tag X.Y.Z | --version-sync-only]
#   Without an option: before the release pull request.
#   --before-tag X.Y.Z: on the merged default branch, directly before the tag.
#     CHANGELOG.md needs the section of X.Y.Z instead of [Unreleased] content,
#     and CI results that cannot be read fail instead of warning.
#   --version-sync-only: check only that the version files agree (checkpoint
#     GR-7). Exit 0 when they do, 1 when they do not.
#
set -euo pipefail

usage() { echo "Usage: ${0##*/} [--before-tag X.Y.Z | --version-sync-only]" >&2; exit 2; }

before_tag=""
version_sync_only=0
case "${1:-}" in
    "") ;;
    --before-tag)
        (($# == 2)) || usage
        before_tag="$2"
        before_tag="${before_tag#v}"
        [[ "$before_tag" =~ ^[0-9]+\.[0-9]+ ]] || usage
        ;;
    --version-sync-only)
        (($# == 1)) || usage
        version_sync_only=1
        ;;
    *) usage ;;
esac

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
pass_count=0
fail_count=0
warn_count=0

check() {
    local status="$1" label="$2" detail="${3:-}"
    if [[ "$status" == "PASS" ]]; then
        ((pass_count++)) || true
        printf "  PASS  %s" "$label"
    elif [[ "$status" == "WARN" ]]; then
        ((warn_count++)) || true
        printf "  WARN  %s" "$label"
    else
        ((fail_count++)) || true
        printf "  FAIL  %s" "$label"
    fi
    if [[ -n "$detail" ]]; then
        printf " (%s)" "$detail"
    fi
    printf "\n"
}

echo "Pre-release validation"
echo "======================"
echo ""

# ---------------------------------------------------------------------------
# 1. Version files in sync
# ---------------------------------------------------------------------------
echo "Version consistency:"
versions=()
version_files=()

if [[ -x "${SCRIPT_DIR}/detect-ecosystem.sh" ]]; then
    while IFS= read -r line; do
        case "$line" in
            version-file:*)
                file="${line#version-file:}"
                path="${file%%:*}"
                ver="${file#*:}"
                # A "private": true package.json is local tooling, not a
                # publishable release surface — its version never tracks the
                # release and would fail the sync check on every run.
                if [[ "$path" == package.json || "$path" == package-lock.json ]] \
                    && [[ -f package.json ]] \
                    && grep -qE '"private"[[:space:]]*:[[:space:]]*true' package.json; then
                    continue
                fi
                if [[ -n "$ver" ]]; then
                    versions+=("$ver")
                    version_files+=("${path}=${ver}")
                fi
                ;;
        esac
    done < <("${SCRIPT_DIR}/detect-ecosystem.sh" 2>/dev/null)
fi

if [[ ! -x "${SCRIPT_DIR}/detect-ecosystem.sh" ]]; then
    # Nothing was compared, and the caller of --version-sync-only reads the exit code.
    status=WARN
    ((version_sync_only)) && status=FAIL
    check "$status" "Version files detected" "detect-ecosystem.sh is missing next to this script"
elif ((${#versions[@]} == 0)); then
    check "WARN" "Version files detected" "no version files found"
else
    # Check all versions are the same
    unique_versions=$(printf '%s\n' "${versions[@]}" | sort -u | wc -l)
    if ((unique_versions == 1)); then
        check "PASS" "Version files in sync" "${versions[0]} across ${#versions[@]} file(s)"
        # A pre-release keeps the plain number in files that allow no suffix.
        if [[ -n "$before_tag" && "${versions[0]#v}" != "$before_tag" && "${versions[0]#v}" != "${before_tag%%-*}" ]]; then
            check "FAIL" "Version files state the version of the tag" "they say ${versions[0]}, the tag will be $before_tag"
        fi
    else
        detail=$(printf '%s, ' "${version_files[@]}")
        check "FAIL" "Version files in sync" "mismatch: ${detail%, }"
    fi
fi

if ((version_sync_only)); then
    ((fail_count == 0)) || exit 1
    exit 0
fi

# ---------------------------------------------------------------------------
# 1b. Version files ahead of the latest tag (phantom / untagged release)
# ---------------------------------------------------------------------------
# A "chore: release X.Y.Z" commit that was merged but never tagged leaves the
# version files ahead of the newest tag — the prepared release silently never
# shipped (e.g. its tag-triggered workflow was cancelled). Surface it so the
# releaser decides deliberately whether to tag it or roll it into the next
# version. With --before-tag and that version, this call is the decision.
if ((${#versions[@]} > 0)); then
    # Highest file version, semver-sorted — when files are out of sync the
    # sync check above already FAILed; comparing the highest against the tag
    # still yields the correct "a prepared release was never tagged" signal.
    file_version=$(printf '%s\n' "${versions[@]}" | sort -uV | tail -1)
    latest_tag=$(git tag --list 'v[0-9]*' --sort=-v:refname | head -1)
    being_tagged=0
    if [[ -n "$before_tag" && ("${file_version#v}" == "$before_tag" || "${file_version#v}" == "${before_tag%%-*}") ]]; then
        being_tagged=1
    fi
    if ((being_tagged == 0)) && [[ -n "$latest_tag" && "v${file_version}" != "$latest_tag" ]]; then
        if [[ "$(printf '%s\n' "${latest_tag#v}" "$file_version" | sort -V | tail -1)" == "$file_version" ]]; then
            check "WARN" "Version files ahead of latest tag" \
                "files say ${file_version}, newest tag is ${latest_tag} — a prepared release was never tagged"
        fi
    fi
fi

# ---------------------------------------------------------------------------
# 2. CHANGELOG.md has [Unreleased] section with content
# ---------------------------------------------------------------------------
echo ""
echo "Changelog:"
# Fragments: one file per change in changelog.d/, folded into [Unreleased] by
# the repository's collect step in the release commit. README.md documents the
# format and is no fragment.
fragment_count=0
if [[ -d changelog.d ]]; then
    fragment_count=$(find changelog.d -maxdepth 1 -type f -name '*.md' ! -name README.md | wc -l)
fi
if ((fragment_count > 0)); then
    check "WARN" "Changelog fragments collected" \
        "${fragment_count} fragment(s) in changelog.d/ — run the collect step in the release commit before renaming [Unreleased] (composer changelog:collect where composer.json defines it; roll-changelog.py CHANGELOG.md <version> from the skill-repo skill in a skill repository, which also renames it)"
fi

# The lines of one section of CHANGELOG.md, without headings and blank lines.
changelog_section() { # changelog_section <version, or Unreleased>
    local title="$1"
    awk -v version="$title" '
        /^#+ / {
            level = index($0, " ") - 1
            if (inside && level <= depth) exit
            title = $0
            sub(/^#+ +\[?v?/, "", title)
            if (!inside && index(title, version) == 1 && substr(title, length(version) + 1) ~ /^([] (]|$)/) {
                inside = 1; depth = level
            }
            next
        }
        /^\[[^]]+\]:/ { next }  # link definitions of the file footer
        inside && NF' CHANGELOG.md
}

# Content is no proof that every change has its entry. This item lists each
# merged feature and fix that the section does not name. An entry can name the
# pull request or an issue that it closes; a change that touches CHANGELOG.md or
# a fragment brought its entry along. It warns only, because a change can have
# an entry without a number, or need none.
check_changes_named() { # check_changes_named <version, or Unreleased>
    local version="$1" base section sha subject title messages number ref refs total=0
    local unnamed=()
    # Without its own tag, so that the comparison also works after the release.
    base=$(git describe --tags --abbrev=0 --exclude "v$version" --exclude "$version" \
        --match 'v[0-9]*.[0-9]*.[0-9]*' --match '[0-9]*.[0-9]*.[0-9]*' 2>/dev/null) || return 0
    section=$(changelog_section "$version")
    while IFS=$'\t' read -r sha subject; do
        title="$subject"
        if [[ "$subject" =~ ^Merge\ pull\ request\ \#([0-9]+)\  ]]; then
            number="${BASH_REMATCH[1]}"
            # awk reads to the end: git fails when the reader of a long text stops.
            title=$(git log -1 --format=%b "$sha" | awk 'NF && !seen++')
        elif [[ "$subject" =~ \ \(\#([0-9]+)\)$ ]]; then
            number="${BASH_REMATCH[1]}"
        else
            continue
        fi
        messages=$(git log --format=%B "$sha^1..$sha" 2>/dev/null || true)
        # Types that change nothing for a user, dependency updates and the
        # release itself need no entry. A breaking change does, marked in the
        # title ("refactor!:") or in a footer.
        if ! grep -qE '^BREAKING[ -]CHANGE: ' <<<"$messages" && [[ "$title" =~ ^((build|chore|ci|docs|refactor|release|style|test)(\([^\)]*\))?:|[a-z]+\(deps[^\)]*\):) ]]; then
            continue
        fi
        ((total++)) || true
        if git diff --name-only "$sha^1" "$sha" 2>/dev/null \
            | grep -xE 'CHANGELOG\.md|changelog\.d/.+\.md' | grep -vx 'changelog\.d/README\.md' >/dev/null; then
            continue
        fi
        refs=$(grep -oiE '(close[sd]?|fix(e[sd])?|resolve[sd]?):? +(([a-z0-9._-]+/[a-z0-9._-]+)?#|https?://[^ ]+/issues/)[0-9]+' \
            <<<"$messages" | grep -oE '[0-9]+$' || true)
        for ref in "$number" $refs; do
            if grep -qE "(#|/pull/|/issues/)${ref}([^0-9]|\$)" <<<"$section"; then
                continue 2
            fi
        done
        unnamed+=("#${number} ${title% (#"$number")}")
    done < <(git log --first-parent --format='%H%x09%s' "$base..HEAD" 2>/dev/null)
    ((total > 0)) || return 0
    if ((${#unnamed[@]} == 0)); then
        check "PASS" "Merged changes named in CHANGELOG.md [$version]" "${total} since ${base}"
        return 0
    fi
    check "WARN" "Merged changes named in CHANGELOG.md [$version]" \
        "${#unnamed[@]} of ${total} since ${base} have no entry, read each one and add what a user can notice"
    printf '          %s\n' "${unnamed[@]}"
}

if [[ -n "$before_tag" && -f CHANGELOG.md ]]; then
    # The release commit moved the entries out of [Unreleased].
    section_lines=$(changelog_section "$before_tag" | wc -l)
    section_lines=$((section_lines))  # wc pads the number on some systems
    if ((section_lines > 0)); then
        check "PASS" "CHANGELOG.md [${before_tag}] has content" "${section_lines} line(s)"
    else
        check "FAIL" "CHANGELOG.md [${before_tag}] has content" "section not found or empty"
    fi
    check_changes_named "$before_tag"
elif [[ -f CHANGELOG.md ]]; then
    if grep -qiE '^#+ *\[?Unreleased\]?' CHANGELOG.md; then
        # Check if there is content between [Unreleased] and the next heading
        unreleased_content=$(sed -n '/^\#\+ *\[*Unreleased\]*/,/^\#\+ *\[*[0-9]/{ /^\#/d; /^$/d; p; }' CHANGELOG.md 2>/dev/null)
        if [[ -n "$unreleased_content" ]]; then
            lines=$(echo "$unreleased_content" | wc -l)
            check "PASS" "CHANGELOG.md [Unreleased] has content" "${lines} line(s)"
        elif ((fragment_count > 0)); then
            check "PASS" "CHANGELOG.md [Unreleased] has content" "empty, but ${fragment_count} fragment(s) in changelog.d/"
        else
            check "FAIL" "CHANGELOG.md [Unreleased] has content" "section is empty"
        fi
        check_changes_named Unreleased
    else
        check "FAIL" "CHANGELOG.md [Unreleased] section" "section not found"
    fi
else
    # A repository can keep its history in the release notes alone. A changelog
    # that the last release had, or that changelog.d/ feeds, must not be missing.
    changelog_source=""
    last_tag=$(git describe --tags --abbrev=0 \
        --match 'v[0-9]*.[0-9]*.[0-9]*' --match '[0-9]*.[0-9]*.[0-9]*' 2>/dev/null || true)
    if [[ -d changelog.d ]]; then
        changelog_source="changelog.d/ feeds it"
    elif [[ -n "$last_tag" ]] && git cat-file -e "${last_tag}:./CHANGELOG.md" 2>/dev/null; then
        changelog_source="${last_tag} has it"
    fi
    if [[ -n "$changelog_source" ]]; then
        check "FAIL" "CHANGELOG.md exists" "file not found, but ${changelog_source}"
    elif [[ -n "$before_tag" && -n "$last_tag" ]]; then
        # The last release had none either, so there is nothing to decide.
        echo "  ----  No CHANGELOG.md, as in ${last_tag}: this repository keeps no changelog"
    else
        check "WARN" "CHANGELOG.md exists" "file not found: this repository keeps no changelog"
    fi
fi

# publish-to-ter.yml of typo3-ci-workflows sends the first 1900 characters of
# this section to TER as the upload comment and does not report a cut. The text
# is fixed at the tag, so a longer section has to be shortened before it.
if [[ -f ext_emconf.php && -f CHANGELOG.md ]]; then
    ter_limit=1900
    ter_source="CHANGELOG.md [${before_tag:-Unreleased}]"
    # The code that finds the section is the code of the workflow (step "Get
    # release comment"), so both count the same text. Keep them equal.
    ter_chars=$(python3 -I - "$before_tag" 2>/dev/null <<'PY'
import glob, re, sys
version = sys.argv[1]
text = open('CHANGELOG.md', encoding='utf-8').read()
heading = re.compile(
    r'^(#{1,2})\s+\[?v?' + (re.escape(version) or 'Unreleased') + r'(?![\w.+-])\]?.*$',
    re.M if version else re.M | re.I,
)
found = heading.search(text)
lines, fence = [], None
if found:
    ending = re.compile(r'^#{1,%d}\s+' % len(found.group(1)))
    for line in text[found.end():].splitlines():
        marker = re.match(r'^ {0,3}(`{3,}|~{3,})(.*)$', line)
        if fence is None and marker:
            fence = marker.group(1)
        elif (
            fence is not None and marker
            and marker.group(1)[0] == fence[0]
            and len(marker.group(1)) >= len(fence)
            and not marker.group(2).strip()
        ):
            fence = None
        elif fence is None and ending.match(line):
            break
        lines.append(line)
if not version:  # the entries that the collect step will add
    for path in sorted(glob.glob('changelog.d/*.md')):
        if path != 'changelog.d/README.md':
            lines.append(open(path, encoding='utf-8').read())
print(len('\n'.join(lines).strip()))
PY
    ) || ter_chars=""
    ((fragment_count == 0)) || [[ -n "$before_tag" ]] || ter_source+=" and changelog.d/"
    if [[ -z "$ter_chars" ]]; then
        check "WARN" "TER upload comment complete" "not counted: python3 is missing or CHANGELOG.md is not valid UTF-8"
    elif ((ter_chars == 0)) && [[ -z "$before_tag" ]]; then
        check "WARN" "TER upload comment complete" \
            "no text in ${ter_source} — when the release commit already moved the entries, count them with --before-tag X.Y.Z"
    elif ((ter_chars == 0)); then
        check "WARN" "TER upload comment complete" \
            "publish-to-ter.yml finds no text in ${ter_source} and takes the release notes or the release body, which are not counted here"
    elif ((ter_chars > ter_limit)); then
        check "WARN" "TER upload comment complete" \
            "${ter_chars} characters in ${ter_source}, publish-to-ter.yml sends the first ${ter_limit} — shorten the entries before the tag"
    else
        check "PASS" "TER upload comment complete" "${ter_chars} of ${ter_limit} characters"
    fi
fi

# ---------------------------------------------------------------------------
# 3. No uncommitted changes
# ---------------------------------------------------------------------------
echo ""
echo "Working tree:"
if git diff --quiet 2>/dev/null && git diff --cached --quiet 2>/dev/null; then
    untracked=$(git ls-files --others --exclude-standard 2>/dev/null | head -1)
    if [[ -z "$untracked" ]]; then
        check "PASS" "Working tree clean"
    else
        check "WARN" "Working tree clean" "untracked files present"
    fi
else
    check "FAIL" "Working tree clean" "uncommitted changes detected"
fi

# ---------------------------------------------------------------------------
# 4. On main/master branch
# ---------------------------------------------------------------------------
echo ""
echo "Branch:"
current_branch=$(git rev-parse --abbrev-ref HEAD 2>/dev/null || echo "unknown")
if [[ "$current_branch" == "main" || "$current_branch" == "master" ]]; then
    check "PASS" "On main/master branch" "$current_branch"
else
    check "FAIL" "On main/master branch" "currently on $current_branch"
fi

# ---------------------------------------------------------------------------
# 5. CI checks passing
# ---------------------------------------------------------------------------
echo ""
echo "CI status:"
# On the default branch the next step is the tag, and a registry such as
# Packagist publishes the tag at once, before any run could still stop it. So
# runs that are missing or not finished fail there, and with --before-tag on
# every branch. On a release branch the pull request waits for them, so they
# only warn.
ci_open=WARN
[[ -n "$before_tag" || "$current_branch" == "main" || "$current_branch" == "master" ]] && ci_open=FAIL
ci_unknown=WARN
[[ -n "$before_tag" ]] && ci_unknown=FAIL
if command -v gh &>/dev/null; then
    # Grade the runs of the commit that gets tagged (HEAD) on the current
    # branch and in its merge queue: the queue tests that commit on
    # gh-readonly-queue/<branch>/..., and the push run that follows may skip
    # what the queue run tested. Without --commit, a green feature branch would
    # pass a red main. Runs of a tag or another branch do not count: a failed
    # release run of an earlier tag on HEAD says nothing about the branch.
    head_sha=$(git rev-parse HEAD 2>/dev/null || true)
    ci_limit=500
    # A failed run counts until a later run of the same workflow succeeds. A
    # skipped run tested nothing, so it does not replace a failure. The fourth
    # field lists each failed run with its later successes, because those runs
    # may have skipped the job that failed; the loop below compares the jobs.
    # shellcheck disable=SC2016  # $runs and $r are jq variables
    ci_filter='
        def ok: .conclusion | IN("success", "skipped", "neutral");
        length as $fetched
        | map(select(.headBranch == env.CI_BRANCH
                     or (.headBranch | startswith("gh-readonly-queue/" + env.CI_BRANCH + "/")))) as $runs
        | [$fetched,
           ($runs | length),
           ([$runs[] | select(.status != "completed") | .workflowName]
            | "\(length) \(unique | join(", "))"),
           ([$runs[] | select(.status == "completed" and (ok | not))
                     | . as $r
                     | select(any($runs[]; .workflowDatabaseId == $r.workflowDatabaseId
                                           and .conclusion == "success"
                                           and .startedAt > $r.startedAt) | not)
                     | .workflowName + "=" + .conclusion] | unique | join(", ")),
           ([$runs[] | select(.status == "completed" and (ok | not))
                     | . as $r
                     | [$runs[] | select(.workflowDatabaseId == $r.workflowDatabaseId
                                         and .conclusion == "success"
                                         and .startedAt > $r.startedAt)]
                     | select(length > 0)
                     | "\($r.databaseId):\(map(.databaseId | tostring) | join(","))"] | join(" "))]
        | @tsv'
    if ci_summary=$(CI_BRANCH="$current_branch" gh run list --commit "$head_sha" --limit "$ci_limit" \
            --json databaseId,workflowName,workflowDatabaseId,headBranch,status,conclusion,startedAt \
            --jq "$ci_filter" 2>/dev/null); then
        IFS=$'\t' read -r ci_fetched ci_total ci_pending ci_failed ci_cleared <<<"${ci_summary//$'\t\t'/$'\t-\t'}"
        [[ "$ci_failed" == - ]] && ci_failed=""
        ci_unread=""
        ci_jobless=""
        for pair in $ci_cleared; do
            # Jobs that failed in the first run and succeeded in none of the later ones.
            if red=$(gh run view "${pair%%:*}" --json jobs \
                       --jq '.jobs[] | select(.conclusion | IN("success", "skipped", "neutral") | not) | .name' 2>/dev/null) \
               && green=$(for later in $(tr ',' ' ' <<<"${pair##*:}"); do
                       gh run view "$later" --json jobs \
                           --jq '.jobs[] | select(.conclusion == "success") | .name' 2>/dev/null || exit 1
                   done); then
                # A run that failed before any job started names no job to compare.
                [[ -n "$red" ]] || ci_jobless="${pair%%:*}"
                while IFS= read -r job; do
                    [[ -z "$job" ]] || grep -qxF -- "$job" <<<"$green" \
                        || ci_failed="${ci_failed:+$ci_failed, }$job=failed, then not run again"
                done <<<"$red"
            else
                ci_unread="${pair%%:*}"
            fi
        done
        where="${head_sha:0:7} on ${current_branch}"
        if [[ -n "$ci_failed" ]]; then
            check "FAIL" "CI checks passing" "${where}: ${ci_failed}"
        elif [[ "${ci_total:-0}" == 0 ]]; then
            check "$ci_open" "CI checks passing" "no workflow runs for ${where} — pushed yet?"
        elif [[ "${ci_pending%% *}" != 0 ]]; then
            check "$ci_open" "CI checks passing" "${ci_pending%% *} of ${ci_total} run(s) for ${where} not finished: ${ci_pending#* }"
        elif [[ -n "$ci_unread" ]]; then
            check "$ci_unknown" "CI checks passing" "failed run ${ci_unread}: its jobs or those of a later run could not be read"
        elif (( ci_fetched >= ci_limit )); then
            # The list may be cut at the limit, so an unseen run could be red.
            check "$ci_unknown" "CI checks passing" "${ci_fetched} run(s) for ${where} — list may be truncated at ${ci_limit}"
        elif [[ -n "$ci_jobless" ]]; then
            # No later run can clear this one, so it never fails the check.
            check "WARN" "CI checks passing" "failed run ${ci_jobless} names no failed job, a later run of its workflow succeeded"
        else
            check "PASS" "CI checks passing" "${ci_total} run(s) for ${where}"
        fi
    else
        check "$ci_unknown" "CI checks passing" "run lookup failed for ${current_branch}@${head_sha:0:7}"
    fi
else
    check "$ci_unknown" "CI checks passing" "gh CLI not available"
fi

# ---------------------------------------------------------------------------
# 6. Release workflow exists
# ---------------------------------------------------------------------------
echo ""
echo "Release infrastructure:"
if [[ -f .github/workflows/release.yml ]]; then
    check "PASS" "Release workflow exists" ".github/workflows/release.yml"

    # Check required permissions
    has_id_token=false
    has_attestations=false
    if grep -qE 'id-token[[:space:]]*:[[:space:]]*write' .github/workflows/release.yml 2>/dev/null; then
        has_id_token=true
    fi
    if grep -qE 'attestations[[:space:]]*:[[:space:]]*write' .github/workflows/release.yml 2>/dev/null; then
        has_attestations=true
    fi

    if $has_id_token && $has_attestations; then
        check "PASS" "Release workflow permissions" "id-token:write, attestations:write"
    else
        missing=""
        $has_id_token || missing="id-token:write"
        $has_attestations || missing="${missing:+$missing, }attestations:write"
        check "FAIL" "Release workflow permissions" "missing: $missing"
    fi
else
    check "FAIL" "Release workflow exists" ".github/workflows/release.yml not found"
    check "FAIL" "Release workflow permissions" "no workflow file"
fi

# ---------------------------------------------------------------------------
# 6b. The version ranges that the texts name
# ---------------------------------------------------------------------------
# README.md of an extension said "<0.56" beside a composer.json that allowed
# 0.56. Readers install by the README.
if [[ -f composer.json ]]; then
    echo ""
    echo "Dependencies:"
    ranges_rc=0
    ranges=$(python3 -I "${SCRIPT_DIR}/check-dependency-ranges.py" 2>&1) || ranges_rc=$?
    # The last line counts; a difference stands on a line of its own before it.
    ranges_count="${ranges##*$'\n'}"
    if ((ranges_rc == 0)) && [[ "$ranges_count" == "0 range"* ]]; then
        echo "  ----  No version range behind the name of a dependency in README.md and Documentation/, nothing compared"
    elif ((ranges_rc == 0)); then
        check "PASS" "Version ranges in README.md and Documentation/" "$ranges_count"
    elif ((ranges_rc == 1)) && [[ "$ranges_count" == *"difference(s)" ]]; then
        check "FAIL" "Version ranges in README.md and Documentation/" \
            "$ranges_count: correct the text, or mark an old range that is meant with the comment \"dependency-range: ignore\""
        ranges="${ranges%$'\n'*}"
        printf '          %s\n' "${ranges//$'\n'/$'\n'          }"
    else
        check "WARN" "Version ranges in README.md and Documentation/" "not compared: ${ranges_count:-python3 is missing}"
    fi
fi

# ---------------------------------------------------------------------------
# 7. No lightweight version tags
# ---------------------------------------------------------------------------
echo ""
echo "Tag integrity:"
lightweight_tags=0
while IFS= read -r ref; do
    [[ -z "$ref" ]] && continue
    objtype=$(git cat-file -t "$ref" 2>/dev/null || echo "unknown")
    if [[ "$objtype" != "tag" ]]; then
        ((lightweight_tags++)) || true
    fi
done < <(git for-each-ref --format='%(refname)' 'refs/tags/v*' 2>/dev/null)

# A published tag stays as it is, so an old lightweight one would fail every
# later release. Only the newest version tag fails.
newest_tag=$(git -c versionsort.suffix=- for-each-ref --count=1 --sort=-v:refname --format='%(objecttype) %(refname:strip=2)' 'refs/tags/v[0-9]*' 2>/dev/null)
if ((lightweight_tags == 0)); then
    check "PASS" "No lightweight version tags"
elif [[ "$newest_tag" == "tag "* && -n "$before_tag" ]]; then
    # Nobody can repair it before this tag, and release-after-merge.sh stops at
    # each warning.
    echo "  ----  ${lightweight_tags} old lightweight tag(s): published tags stay as they are, the newest one is annotated"
elif [[ "$newest_tag" == "tag "* ]]; then
    check "WARN" "No lightweight version tags" \
        "${lightweight_tags} lightweight tag(s) found: published tags stay as they are, the newest one is annotated"
else
    check "FAIL" "No lightweight version tags" \
        "${lightweight_tags} lightweight tag(s) found, the newest version tag ${newest_tag#* } among them"
fi

# ---------------------------------------------------------------------------
# 8. Git signing configured
# ---------------------------------------------------------------------------
echo ""
echo "Signing:"
signing_key=$(git config user.signingkey 2>/dev/null || true)
gpg_format=$(git config gpg.format 2>/dev/null || true)
if [[ -n "$signing_key" ]] || [[ -n "$gpg_format" ]]; then
    detail=""
    [[ -n "$gpg_format" ]] && detail="format=$gpg_format"
    [[ -n "$signing_key" ]] && detail="${detail:+$detail, }key configured"
    check "PASS" "Git signing configured" "$detail"
else
    check "FAIL" "Git signing configured" "no signingkey or gpg.format set"
fi

# ---------------------------------------------------------------------------
# Summary
# ---------------------------------------------------------------------------
echo ""
echo "======================"
total=$((pass_count + fail_count + warn_count))
echo "Results: ${pass_count} passed, ${fail_count} failed, ${warn_count} warnings (${total} checks)"
echo ""
if ((fail_count == 0)); then
    echo "OVERALL: PASS"
    exit 0
else
    echo "OVERALL: FAIL"
    exit 1
fi
