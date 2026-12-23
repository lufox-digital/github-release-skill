#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# SPDX-FileCopyrightText: Lufox Digital GmbH
# Self-test for the deletion of a version tag that no remote holds — no
# network: the remotes are bare repositories in a temporary directory.
#
# "git tag -d vX.Y.Z" on a tag that was never pushed changes nothing anyone
# else can see, and it is the way to redo a tag before the push. The guard
# allows it only when every remote answers "git ls-remote --tags" without the
# tag; everything it cannot establish keeps the deletion blocked.
set -uo pipefail

# An inherited repository location would send the fixture's commits, tags and
# push into the caller's repository instead of the temporary ones.
unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE GIT_NAMESPACE GIT_CONFIG_PARAMETERS GIT_CONFIG_COUNT
# The guard reads the whole Git configuration, so a rule in the caller's own
# (a pushInsteadOf, for example) would decide the cases.
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TAG_GUARD="${1:-$HERE/../guard-lightweight-tag.py}"

fail=0
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT

g() { git -c user.name=Test -c user.email=test@example.invalid -c tag.gpgSign=false -c commit.gpgSign=false "$@"; }

# Fixture setup stops at the first failure; the cases below must not.
set -e
# work: v1.0.0 pushed to origin, v1.0.1 only local.
g init -q --bare "$d/origin.git"
g init -q "$d/work"
g -C "$d/work" commit -q --allow-empty -m init
g -C "$d/work" remote add origin "$d/origin.git"
g -C "$d/work" tag -a v1.0.0 -m v1.0.0
g -C "$d/work" push -q origin v1.0.0
g -C "$d/work" tag -a v1.0.1 -m v1.0.1
# broken: a second remote that cannot be read.
g init -q "$d/broken"
g -C "$d/broken" commit -q --allow-empty -m init
g -C "$d/broken" remote add origin "$d/origin.git"
g -C "$d/broken" remote add gone "$d/does-not-exist.git"
g -C "$d/broken" tag -a v1.0.1 -m v1.0.1
# pushurl: origin fetches from an empty repository but pushes to the one
# that holds v1.0.0.
g init -q --bare "$d/empty.git"
g init -q "$d/pushurl"
g -C "$d/pushurl" commit -q --allow-empty -m init
g -C "$d/pushurl" remote add origin "$d/empty.git"
g -C "$d/pushurl" remote set-url --push origin "$d/origin.git"
g -C "$d/pushurl" tag -a v1.0.0 -m v1.0.0
# spaced: remotes "first", "second" and "first<U+00A0>second"; only the
# last one holds v1.0.0.
g init -q "$d/spaced"
g -C "$d/spaced" commit -q --allow-empty -m init
g -C "$d/spaced" remote add first "$d/empty.git"
g -C "$d/spaced" remote add second "$d/empty.git"
g -C "$d/spaced" remote add "first"$'\u00a0'"second" "$d/origin.git"
g -C "$d/spaced" tag -a v1.0.0 -m v1.0.0
# rewrite: origin is an alias that "insteadOf" resolves to the repository
# holding v1.0.0, and a second rule would turn that path into an empty
# repository: git applies one rewrite, so origin holds v1.0.0.
g init -q "$d/rewrite"
g -C "$d/rewrite" commit -q --allow-empty -m init
g -C "$d/rewrite" remote add origin alias:repo
g -C "$d/rewrite" config url."$d/origin.git".insteadOf alias:repo
g -C "$d/rewrite" config url."$d/empty.git".insteadOf "$d/origin.git"
g -C "$d/rewrite" tag -a v1.0.0 -m v1.0.0
# pushrewrite: a pushInsteadOf rule, which only push applies.
g init -q "$d/pushrewrite"
g -C "$d/pushrewrite" commit -q --allow-empty -m init
g -C "$d/pushrewrite" remote add origin "$d/empty.git"
g -C "$d/pushrewrite" config url."$d/origin.git".pushInsteadOf "$d/empty.git"
g -C "$d/pushrewrite" tag -a v1.0.1 -m v1.0.1
# linesep: a remote whose path holds U+2028.
mkdir "$d/line"$'\u2028'"sep"
g init -q --bare "$d/line"$'\u2028'"sep/held.git"
g init -q "$d/linesep"
g -C "$d/linesep" commit -q --allow-empty -m init
# Both halves of the path are readable repositories without the tag, so a reader
# that splits the URL at U+2028 would allow the deletion.
g init -q --bare "$d/line"
g init -q --bare "$d/linesep/sep/held.git"
g -C "$d/linesep" remote add origin "$d/line"$'\u2028'"sep/held.git"
g -C "$d/linesep" tag -a v1.0.0 -m v1.0.0
g -C "$d/linesep" push -q origin v1.0.0
# pushdefault, branchremote: "origin" is empty, and a plain "git push" goes to
# the URL in remote.pushDefault or in the branch's own remote setting ("gh pr
# checkout" writes such a URL for a fork).
for repo in pushdefault branchremote; do
  g init -q -b work "$d/$repo"
  g -C "$d/$repo" commit -q --allow-empty -m init
  g -C "$d/$repo" remote add origin "$d/empty.git"
  g -C "$d/$repo" tag -a v1.0.0 -m v1.0.0
  g -C "$d/$repo" tag -a v1.0.1 -m v1.0.1
done
g -C "$d/pushdefault" config remote.pushDefault "$d/origin.git"
g -C "$d/branchremote" config branch.work.remote "$d/origin.git"
# tracking: a branch that follows origin and one that follows a local branch.
g init -q -b work "$d/tracking"
g -C "$d/tracking" commit -q --allow-empty -m init
g -C "$d/tracking" remote add origin "$d/empty.git"
g -C "$d/tracking" config branch.work.remote origin
g -C "$d/tracking" config branch.other.remote .
g -C "$d/tracking" tag -a v1.0.1 -m v1.0.1
# crossname: the URL of "one" is the relative path "two", which is also the
# name of an empty remote; ls-remote reads "two" as that remote.
g init -q "$d/crossname"
g -C "$d/crossname" commit -q --allow-empty -m init
cp -R "$d/origin.git" "$d/crossname/two"
g -C "$d/crossname" config remote.one.url two
g -C "$d/crossname" remote add two "$d/empty.git"
g -C "$d/crossname" tag -a v1.0.0 -m v1.0.0
g -C "$d/tracking" config branch.pushing.pushRemote "$d/origin.git"
g -C "$d/tracking" tag -a v1.0.0 -m v1.0.0
# option: a remote URL that git would read as an option; nourl: a remote
# section without a URL; oddname: a remote name the guard does not read, with
# an empty repository behind it.
for repo in option nourl oddname slow latin1; do
  g init -q "$d/$repo"
  g -C "$d/$repo" commit -q --allow-empty -m init
  g -C "$d/$repo" tag -a v1.0.0 -m v1.0.0
  g -C "$d/$repo" tag -a v1.0.1 -m v1.0.1
done
g -C "$d/option" config remote.origin.url "--upload-pack=true"
g -C "$d/nourl" config remote.origin.fetch '+refs/heads/*:refs/remotes/origin/*'
g -C "$d/oddname" remote add "first"$'\u00a0'"second" "$d/empty.git"
# slow: an ssh remote whose connection never answers.
g -C "$d/slow" remote add origin ssh://git@example.invalid/x.git
g -C "$d/slow" config core.sshCommand "exec sleep 20 #"
# latin1: a byte in the configuration that is not UTF-8.
g -C "$d/latin1" remote add origin "$d/origin.git"
printf '[user]\n\tname = M\374ller\n' >> "$d/latin1/.git/config"
# denied: a remote that ends the connection without a listing, as a server does
# that refuses access.
g init -q "$d/denied"
g -C "$d/denied" commit -q --allow-empty -m init
g -C "$d/denied" tag -a v1.0.1 -m v1.0.1
g -C "$d/denied" remote add origin ssh://git@example.invalid/x.git
g -C "$d/denied" config core.sshCommand "exit 255 #"
# layout, layoutwtc, layoutremote: a bare repository with a linked worktree.
# The first two have no remote, the second keeps core.bare in the bare
# repository's own config.worktree; the third has origin, which holds v1.0.0.
for repo in layout layoutwtc layoutremote; do
  g clone -q --bare "$d/work" "$d/$repo/.bare"
  g -C "$d/$repo/.bare" remote remove origin
  g -C "$d/$repo/.bare" worktree add -q --detach "$d/$repo/tree"
done
g -C "$d/layoutwtc/.bare" config extensions.worktreeConfig true
g -C "$d/layoutwtc/.bare" config --unset core.bare
g -C "$d/layoutwtc/.bare" config --worktree core.bare true
g -C "$d/layoutremote/.bare" remote add origin "$d/origin.git"
# service: origin runs its service commands on another repository, the one that
# holds v1.0.0; asking the URL alone would find the empty one.
g init -q "$d/service"
g -C "$d/service" commit -q --allow-empty -m init
g -C "$d/service" tag -a v1.0.0 -m v1.0.0
g -C "$d/service" remote add origin "$d/empty.git"
g -C "$d/service" config remote.origin.uploadpack "git-upload-pack '$d/origin.git' #"
g init -q "$d/service2"
g -C "$d/service2" commit -q --allow-empty -m init
g -C "$d/service2" tag -a v1.0.0 -m v1.0.0
g -C "$d/service2" remote add origin "$d/empty.git"
g -C "$d/service2" config remote.origin.receivepack "git-receive-pack '$d/origin.git' #"
# return: a remote path with a carriage return; the same path with a newline
# is an empty repository.
g init -q --bare "$d/ret"$'\r'"urn.git"
g init -q --bare "$d/ret"$'\n'"urn.git"
g init -q "$d/return"
g -C "$d/return" commit -q --allow-empty -m init
g -C "$d/return" remote add origin "$d/ret"$'\r'"urn.git"
g -C "$d/return" tag -a v1.0.0 -m v1.0.0
g -C "$d/return" push -q origin v1.0.0
# alone: no remote at all.
g init -q "$d/alone"
g -C "$d/alone" commit -q --allow-empty -m init
g -C "$d/alone" tag -a v1.0.1 -m v1.0.1
g -C "$d/alone" worktree add -q --detach "$d/alone-tree"
set +e

delete_unpushed='git tag -d v1.0.1'
delete_pushed='git tag -d v1.0.0'

check() { # <expected-rc> <description> <cwd or empty> <command>
  local want="$1" desc="$2" cwd="$3" command="$4" payload got
  payload=$(CMD="$command" CWD="$cwd" python3 -c '
import json, os
p = {"tool_name": "Bash", "tool_input": {"command": os.environ["CMD"]}}
if os.environ["CWD"]:
    p["cwd"] = os.environ["CWD"]
print(json.dumps(p))')
  printf '%s' "$payload" | uv run "$TAG_GUARD" >/dev/null 2>&1
  got=$?
  if [[ "$got" == "$want" ]]; then
    printf 'ok   - %s\n' "$desc"
  else
    printf 'FAIL - %s\n       expected rc: %s\n       actual rc:   %s\n' "$desc" "$want" "$got"
    fail=1
  fi
}

check 0 'deleting a tag no remote holds' "$d/work" "$delete_unpushed"
check 0 'the same through --delete' "$d/work" 'git tag --delete v1.0.1'
check 0 'the same through git -C from another directory' "$d" 'git -C work tag -d v1.0.1'
check 0 'a repository without any remote' "$d/alone" "$delete_unpushed"
check 2 'deleting a tag the remote holds' "$d/work" "$delete_pushed"
check 2 'refs/tags/ spelling of a pushed tag' "$d/work" 'git tag -d refs/tags/v1.0.0'
check 2 'one pushed tag among unpushed ones' "$d/work" 'git tag -d v1.0.1 v1.0.0'
check 2 'a remote that cannot be read' "$d/broken" "$delete_unpushed"
check 2 'no working directory in the payload' '' "$delete_unpushed"
check 2 'the push URL holds the tag' "$d/pushurl" "$delete_pushed"
check 2 'a remote name with a no-break space' "$d/spaced" "$delete_pushed"
check 2 'an insteadOf alias that resolves to the remote holding the tag' "$d/rewrite" "$delete_pushed"
check 2 'a pushInsteadOf rule' "$d/pushrewrite" "$delete_unpushed"
check 2 'a remote path with U+2028 that holds the tag' "$d/linesep" "$delete_pushed"
check 2 'a no-break space after the last name' "$d/work" "git tag -d v1.0.1"$'\u00a0'
check 0 'a trailing newline' "$d/work" "git tag -d v1.0.1"$'\n'
check 2 'remote.pushDefault is a URL that holds the tag' "$d/pushdefault" "$delete_pushed"
check 0 'remote.pushDefault is a URL without the tag' "$d/pushdefault" "$delete_unpushed"
check 2 'a branch remote is a URL that holds the tag' "$d/branchremote" "$delete_pushed"
check 0 'a branch remote is a URL without the tag' "$d/branchremote" "$delete_unpushed"
check 0 'branches that follow a named remote and a local branch' "$d/tracking" "$delete_unpushed"
check 2 'a branch pushRemote is a URL that holds the tag' "$d/tracking" "$delete_pushed"
check 2 'a remote URL that reads as an option' "$d/option" "$delete_unpushed"
check 2 'a remote without a URL' "$d/nourl" "$delete_unpushed"
check 2 'a remote name the guard does not read' "$d/oddname" "$delete_unpushed"
check 2 'a remote that does not answer' "$d/slow" "$delete_unpushed"
check 2 'a pushed tag, with a configuration that is not UTF-8' "$d/latin1" "$delete_pushed"
check 0 'an unpushed tag, with a configuration that is not UTF-8' "$d/latin1" "$delete_unpushed"
check 2 'a bare repository without a remote' "$d/origin.git" "$delete_pushed"
check 2 'a worktree of a bare repository without a remote' "$d/layout/tree" "$delete_unpushed"
check 2 'the same with core.bare in config.worktree' "$d/layoutwtc/tree" "$delete_unpushed"
check 0 'a worktree of a bare repository whose remote lacks the tag' "$d/layoutremote/tree" "$delete_unpushed"
check 0 'the bare repository of that worktree itself' "$d/layoutremote/.bare" "$delete_unpushed"
check 2 'a worktree of a bare repository whose remote holds the tag' "$d/layoutremote/tree" "$delete_pushed"
check 0 'a worktree of a non-bare repository without a remote' "$d/alone-tree" "$delete_unpushed"
check 2 'a remote with its own service command' "$d/service" "$delete_pushed"
check 2 'the same for the command a push starts' "$d/service2" "$delete_pushed"
check 2 'a remote path with a carriage return that holds the tag' "$d/return" "$delete_pushed"
check 2 'a remote that refuses access' "$d/denied" "$delete_unpushed"
check 2 'a tag name that reads as an option' "$d/work" 'git tag -d v1.0.1 --no-such-option'
check 2 'a remote URL that is the name of another remote' "$d/crossname" "$delete_pushed"
# These three start in "alone", whose missing remote would allow anything: only
# the repository check itself keeps them blocked.
check 2 'a cd moves the repository the payload names' "$d/alone" 'cd ../work && git tag -d v1.0.0'
check 2 'GIT_DIR moves the repository' "$d/alone" 'GIT_DIR=../work/.git git tag -d v1.0.0'
check 2 'a --git-dir option moves the repository' "$d/alone" 'git --git-dir=../work/.git tag -d v1.0.0'
# shellcheck disable=SC2016 # the guard must see the unexpanded name
check 2 'a name the shell would still expand' "$d/work" 'git tag -d "v1.0.$N"'
check 2 'a glob in the name' "$d/work" "git tag -d 'v1.0.*'"
check 2 'a directory that does not exist' "$d" 'git -C nowhere tag -d v1.0.1'
# Found in review (lufox-digital/github-release-skill#285). Each starts where a
# literal reading would allow the deletion, and the shell would delete v1.0.0,
# which origin holds.
check 2 'a quoted cd' "$d/alone" 'c""d ../work && git tag -d v1.0.0'
check 2 'a remote set through -c' "$d/alone" "git -c remote.origin.url=$d/origin.git tag -d v1.0.0"
# shellcheck disable=SC2016 # the guard must see the unexpanded name
check 2 'an expansion next to a literal' "$d/work" 'TAG=v1.0.0; git tag -d v1.0.1 "$TAG"'
check 2 'brace expansion' "$d/work" 'git tag -d v1.0.{0,1}'
check 2 'a push before the deletion' "$d/work" 'git push origin v1.0.1 && git tag -d v1.0.1'
check 2 'a second command on the next line' "$d/work" 'git tag -d v1.0.1
git tag -d v1.0.0'

# The positive cases are only worth something if the tag really is unpushed
# and the pushed one really is on the remote: check the fixture itself.
if [[ -n "$(git -C "$d/work" ls-remote --tags origin refs/tags/v1.0.1)" ||
      -z "$(git -C "$d/work" ls-remote --tags origin refs/tags/v1.0.0)" ]]; then
  printf 'FAIL - fixture: v1.0.1 must be local only, v1.0.0 on origin\n'
  fail=1
fi

exit "$fail"
