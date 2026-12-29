<!-- SPDX-License-Identifier: CC-BY-SA-4.0 -->
<!-- SPDX-FileCopyrightText: Lufox Digital GmbH -->

# TYPO3 TER Publishing Gotchas

This reference covers TYPO3-specific failure modes when publishing an
extension *for the first time* on a given version (initial publish, not
re-publish — for re-publishing without re-tagging, see
`ter-republish.md`).

## Version Match Required Between Tag and `ext_emconf.php`

`tailor ter:publish` validates that the version it is uploading matches
the `'version'` key in `ext_emconf.php`. If they disagree it aborts
with:

```
configured version does not match
```

`ext_emconf.php` is the **single source of truth** for this validation.
Bump it before tagging (e.g. `'version' => '0.6.0'` for tag `v0.6.0`).

`Documentation/guides.xml` (`version=` and `release=` attributes on the
`<project>` element) should also be kept in sync — not because TER
validates against it, but because docs.typo3.org renders the wrong
version banner if it drifts. Same release branch, same commit, same PR.

The Git tag (`v0.6.0`) is the second source of truth that must agree
with `ext_emconf.php` at the moment CI runs `tailor ter:publish`. The
release-prep PR pattern documented in `release-process.md` (Phase 1)
already enforces this ordering — bump version files in the release
branch, merge the PR, *then* tag the merge commit. The reason that
ordering exists, beyond clean history, is that any other ordering
produces a tag pointing at commits with stale version files and TER
refuses the upload.

**Don't tag first, bump second.** A signed tag at the wrong commit is
not free to fix: deleting and recreating a signed tag burns the GPG
signature on the new tag (different SHA), invalidates any provenance
attestation that referenced the old SHA, and on GitHub immutable
releases (GA Oct 2025) burns the tag name permanently if a release was
already created against it.

## `v` Prefix Mismatch in Custom Publish Workflows

Git tags conventionally use a `v` prefix (`v0.6.0`); `ext_emconf.php`
stores the bare version (`0.6.0`). A workflow that compares
`${GITHUB_REF#refs/tags/}` directly against the `ext_emconf.php` value
will compare `v0.6.0` against `0.6.0` and silently fail validation.

The fix is to derive the bare version in a `run:` step (GitHub Actions
`env:` blocks do **not** perform shell parameter expansion — `${TAG#v}`
in `env:` is taken literally), and read the tag name from `GITHUB_REF`
while checking out the commit itself:

```yaml
- uses: actions/checkout@<sha>          # no ref: bound to github.sha

- name: Resolve version
  run: |
    TAG="${GITHUB_REF#refs/tags/}"      # v0.6.0 — for human-facing logs
    VERSION="${TAG#v}"                  # 0.6.0  — for ext_emconf.php compare + tailor
    echo "TAG=$TAG" >> "$GITHUB_ENV"
    echo "VERSION=$VERSION" >> "$GITHUB_ENV"

- name: Publish
  env:
    COMMENT: ${{ steps.notes.outputs.comment }}  # upload comment from an earlier step
  run: |
    test "$VERSION" = "$(php -r '$EM_CONF=[]; include "ext_emconf.php"; echo $EM_CONF[basename(__DIR__)]["version"];')" \
      || { echo "::error::tag $TAG vs ext_emconf.php mismatch"; exit 1; }
    COMMENT="${COMMENT:-Updated extension to $VERSION}"  # never empty, see below
    tailor ter:publish --comment="$COMMENT" "$VERSION"
```

Do not pass `ref: ${{ github.ref }}` to the checkout. Without `ref`,
`actions/checkout` pairs the tag with `github.sha`, the commit the tag
pointed at when the run started (`src/input-helper.ts` at v7.0.1, lines
79-82), fetches the tag and fails with `The ref 'refs/tags/…' does not
point to the expected commit` when it has moved (`src/git-source-provider.ts`,
lines 221-229). A re-run of that run fails the same way: push a new tag,
or move the tag back to `github.sha` and re-run. An explicit `github.ref` carries no commit, so the same
step checks out whatever the tag points at by then, and a tag moved in
between puts a commit on TER that the build and any release gate never saw.
A called workflow that needs a ref passes `${{ github.sha }}`, which checks
out that commit whatever the tag does. Before
the GitHub release is created, check that the tag still points at
`github.sha` and stop otherwise: netresearch/typo3-ci-workflows#330 does
both in `release-typo3-extension.yml` and `release.yml`.

Attach the comment with `=`. Passed as a separate word
(`--comment "$COMMENT"`), a comment that starts with `-` — a Markdown
bullet, or `git log --format='- %s'` output — is parsed as an option,
and tailor aborts with `The "- " option does not exist.` before it
sends anything to TER — no HTTP status is involved. Set `COMMENT`
through `env:`, never via `${{ }}` inside `run:`.

Never let `COMMENT` be empty. tailor substitutes `Updated extension
to <version>` only when `--comment` is absent; `--comment=""` is a
value, and tailor sends it as an empty `description`. TER rejects an
empty upload comment and stores nothing. Before TER's fix of
2026-09-30 that rejection reached tailor as a bare
`Reason: Unknown (Status 500)`; a TER carrying the fix answers 400
with `Value for form data 'description' must not be empty.` A commit
range with no subjects in it is enough to get there. Give `COMMENT` a
fallback before the call:
`COMMENT="${COMMENT:-Updated extension to $VERSION}"`.

`actions/checkout` wants the raw ref so it can find the tag; the
`ext_emconf.php` comparison and the `tailor ter:publish` argument want
the bare version. Conflating them produces the same `configured version
does not match` failure as section 1 above, but for a different reason
— the comparison is wrong, not the file content.

**If you use the shared reusable workflow you get this for free.**
`netresearch/typo3-ci-workflows`'s `publish-to-ter.yml` already
implements the strip pattern (see the regex and `VERSION="${TAG#v}"`
snippet in `ter-republish.md` § Tag Format Compatibility). Both
`templates/release-typo3.yml` and `templates/ter-publish.yml` in this
skill repo wire that workflow up correctly.

This gotcha only bites if you write your own per-project publish
workflow that bypasses the shared reusable workflow. If you do, mirror
the three-variable pattern.

## The Upload Comment Is the CHANGELOG Section, Cut at 1,900 Characters

`publish-to-ter.yml` in `lufox-digital/typo3-ci-workflows` takes the upload
comment from the first of these sources that has text:

1. the section of the version in `CHANGELOG.md` at the released commit
2. the `release-notes` input of the caller
3. the body of the GitHub release
4. the commit subjects since the previous tag, or the tag annotation

It keeps the first 1,900 characters of that text and reports no cut. A longer
section therefore ends in the middle of a sentence on extensions.typo3.org:
`t3_cowriter` 3.28.12 has a section of 2,653 characters, and its comment
stops at ``missing `.harness/checkpoin``. In the changelogs of 25 extensions,
156 of 646 sections are over the limit (counted 2026-12-26).

The release run reads the section at the tag, so check it before the tag.
`scripts/validate-pre-release.sh` prints "TER upload comment complete" with the
length for a repository with `ext_emconf.php`. Run it twice:

1. Without an option, before the release commit renames `[Unreleased]`: it
   counts that section and the fragments in `changelog.d/`. The collect step adds
   headings, so a text just below the limit can pass here and exceed it
   afterwards.
2. With `--before-tag X.Y.Z`, before the tag: it counts the final section.

When it warns about the length, shorten the entries: one sentence per change,
details in the manual or the pull request. When it finds no text with
`--before-tag`, the comment comes from source 2, 3 or 4, and nothing counted
that text.

## The TER API Answers 500 to a Request Without an `Accept` Header

`https://extensions.typo3.org/api/v1/` answers HTTP 500 with an HTML page
when the request has no `Accept` header (measured 2026-12-26 with `news`,
`nr_llm` and `t3_cowriter`). `curl` sends `Accept: */*` on its own.
`urllib.request` in Python sends none, so set the header there:

```python
urllib.request.Request(url, headers={"Accept": "application/json"})
```

Read a 500 from a script as an outage of TER only after the same request
with the header failed too.

## A 500 From the Publish Is Not a Failed Publish

TER can apply the upload and still answer with an error. `tailor` reports
what it received, so the job goes red:

```
Publishing version 5.0.2 of extension contexts
==============================================

 [WARNING] Could not publish version 5.0.2 of extension contexts.
           Reason: Unknown (Status 500)

##[error]Process completed with exit code 1.
```

The version was on TER anyway. Ask the API before concluding anything —
never re-cut a version off the exit code alone:

```bash
curl -s -H 'Accept: application/json' \
  https://extensions.typo3.org/api/v1/extension/<key>/versions \
  | jq -r '[.[0][].number] | sort_by(split(".")|map(tonumber? // 0)) | reverse | .[0:5]'
```

(That response is a nested array and its numbers carry no `v` prefix —
see `release-process.md`, which covers the parsing trap separately.)

Not every 500 is an applied upload. An empty upload comment drew the
same `Unknown (Status 500)` from a TER without its 2026-09-30 fix, and
there nothing was stored (see the `COMMENT` fallback above). The API
query is what tells the two cases apart.

**The expensive part is the second-order damage.** In
`netresearch/typo3-ci-workflows`'s `release-typo3-extension.yml`,
`create-release` has `needs: publish-to-ter` and requires it to be
`success` or `skipped`. A red TER job therefore **skips the GitHub
release**, and anyone checking GitHub sees no release and reads the
whole thing as failed — while TER and Packagist are both serving the
version.

Recovery is a re-run of the failed jobs, not a new tag: the
`Check if version is already on TER` step now finds the version, the
publish step is skipped, and `create-release` runs.

```bash
gh run rerun <run-id> --repo <owner/repo> --failed
```

Before declaring a release broken, check all four targets separately —
Packagist, TER, the rendered docs, and the GitHub release object. They
fail independently, and one red job in the run does not tell you which.

*Observed 2026-08-21 on a TYPO3 extension release, run 32534659449.*

To find which extension of an organisation is missing on TER — "one of
ours failed to upload, which one?" — measure every repository instead
of searching old sessions or job logs. The latest GitHub release next
to TER's `current_version` names it in one pass:

```bash
gh repo list <org> --limit 300 --no-archived --json name --jq '.[].name' \
  | grep '^t3x-' | while read -r r; do
    key=$(gh api "repos/<org>/$r/contents/composer.json" --jq .content \
      | base64 -d | jq -r '.extra["typo3/cms"]["extension-key"] // empty')
    rel=$(gh release list -R "<org>/$r" --limit 1 --exclude-drafts \
      --exclude-pre-releases --json tagName --jq '.[0].tagName')
    ter=$([ -n "$key" ] && curl -sL "https://extensions.typo3.org/api/v1/extension/$key" \
      | jq -r '(.[0]?.current_version | objects | .number) // "-"')
    printf '%s\t%s\t%s\t%s\n' "$r" "${key:--}" "${rel:--}" "${ter:--}"
  done | column -t
```

A row whose release (minus a `v`) is newer than the TER version is
either a failed publish or a release without a TER job; the release
run's `Publish to TER` job says which. A row with `-` for TER can also be
an extension that TER lists from Packagist, see
[A key that a Packagist package already uses](#a-key-that-a-packagist-package-already-uses-cannot-be-registered). Old gaps on unmaintained
extensions are noise — sort by release date. *Found 2026-10-05:
`nr_temporal_cache` 1.0.1 released, TER still on 1.0.0, see below.*

### A reserved key answers 200 with nothing published

An extension key can be registered on TER without any upload. The API
then answers **200** for it, with `version_count: 0` and
`current_version` as an empty **array** instead of an object
(`nr_mcp_agent`, measured 2026-11-04). A status-code check therefore
reports "on TER" for an extension nobody can install. Before stating
that an extension is published, or linking to its TER page from a
README, a landing page or a manifest, read the count:

```bash
curl -sS "https://extensions.typo3.org/api/v1/extension/<key>" \
  | jq -e 'type == "array" and .[0].version_count > 0' >/dev/null \
  && echo published || echo "not published (reserved, unknown, or error)"
```

The response is a **list** with one element, not an object, even for a
single key. Code that indexes it as an object (`.version_count`,
`data["version_count"]`) raises, and an `except` around that turns every
extension into "not on TER" without a trace. An unknown key answers 404
with an error object. The `/versions` endpoint used above answers 404
for a reserved key too ("No versions could be found"), so the checks in
this skill that query it are not fooled; the trap is the plain
`/extension/<key>` endpoint. The fleet table above reads that endpoint,
so it takes `current_version` only when it is an object: indexing the
empty array with `.number` makes jq exit 5 with "Cannot index array".

"Not published" can also be an extension that TER lists from Packagist,
see the next section.

Do not build the repository URL from the extension key either: TER's
`meta.repository_url` names it (key `contexts`, repository
`t3x-contexts`).

### A key that a Packagist package already uses cannot be registered

TER refuses `ter:register` for the extension key of a package that was on
Packagist first, also when both belong to the same owner:

```
An extension with the key 'nr_landingpage' already exists
```

The rule is in the [FAQ of TER](https://extensions.typo3.org/faq), section
"Can not register an extension key of an existing Packagist package". There is
nothing to repair, and no upload is needed: TER lists such an extension from
Packagist by itself, at
`https://extensions.typo3.org/package/<vendor>/<package>`. An upload would add
only the installation without Composer. The page can lack versions: of 51
versions of `nr_landingpage` on Packagist it showed 36, the newest included
(measured 2026-12-29, cause unknown). So read the version on the page after a
release, and do not promise it before.

Look at that page before you propose to register a key. The checks by
extension key miss it: for `nr_landingpage`, both
`/api/v1/extension/<key>` and `/extension/<key>` answered 404 while the
package page answered 200 (measured 2026-12-29). Read the page with the
default user agent of curl: with the name of a browser, TER answers 200 with
the page of its bot check. So the status alone proves nothing, and the title
decides:

```bash
url="https://extensions.typo3.org/package/<vendor>/<package>"
if ! page=$(curl -sS -w '\nHTTP %{http_code}\n' "$url"); then echo "unknown: request failed"
elif grep -q "<title>Composer package" <<<"$page"; then echo "listed from Packagist"
elif grep -q '^HTTP 404$' <<<"$page"; then echo "not listed"
else echo "unknown: bot check or another page, conclude nothing"; fi
```

An older refusal, "The user is not allowed to access this extension", has a
different cause: the access token is limited to a list of extensions, and such
a token cannot register a new key.

## `release: published` Never Fires When CI Created the Release

A workflow action performed with the default `GITHUB_TOKEN` does not
create a new workflow run. Only `workflow_dispatch` and
`repository_dispatch` are exempt unconditionally; a `pull_request`
opened, synchronized or reopened this way does create a run, but in an
approval-required state. `release: published` has no exemption at all
([docs](https://docs.github.com/en/actions/how-tos/write-workflows/choose-when-workflows-run/trigger-a-workflow#triggering-a-workflow-from-a-workflow)).

So a release-creation workflow calling `gh release create` with
`GH_TOKEN: ${{ github.token }}` does publish a real, non-draft Release
— and a separate publish workflow listening on `release: published`
never sees it. The failure is quiet in an unhelpful way: every manual
`workflow_dispatch` test of the publish workflow keeps succeeding,
because that trigger was never subject to the restriction, so the
pipeline looks healthy while its advertised automatic path has never
run once.

**Our pipelines avoid this by construction, not by configuration.**
`netresearch/typo3-ci-workflows/.github/workflows/release-typo3-extension.yml`
calls `publish-to-ter.yml` as a `needs:` job inside the same run and
creates the GitHub Release afterwards. There is no event hop, so there
is nothing to fail. The gotcha only applies to a hand-rolled workflow
that chains two runs together — a repository outside the org, or one
that copied a standalone publish workflow instead of calling the
reusable one.

If you are maintaining such a workflow, trigger it on the tag push
itself rather than on the Release:

```yaml
on:
  push:
    tags:
      - 'v[0-9]+.[0-9]+.[0-9]+'
  release:
    types: [published]
```

Keep `release: published` as a secondary trigger: it still covers a
Release created by hand in the UI for a tag whose push never published.
Two triggers mean the same version can be attempted twice, so make the
workflow idempotent first — `curl -I` the version's TER download URL and
skip the upload on `200`. Do not assume that guard exists; the reusable
`publish-to-ter.yml` has it in a precheck step, a copied standalone
workflow may not.

Mind the pattern grammar: branch and tag filters support `*`, `**`,
`?`, `+`, `[]` and `!` — there is **no** `{n,m}` quantifier
([filter pattern cheat sheet](https://docs.github.com/en/actions/reference/workflows-and-actions/workflow-syntax#filter-pattern-cheat-sheet)).
A pattern like `v[0-9]{1,3}.[0-9]{1,3}.[0-9]{1,3}` matches `{1,3}`
literally and therefore matches no real tag at all, which reproduces
the exact silence this section is about.

## `.gitattributes` Has No Effect on the TER Artifact

`tailor ter:publish` packs the **working directory**, not the git tree.
Given neither `--path` nor `--artefact`,
`UploadExtensionVersionCommand` hands `getcwd()` to
`VersionService::createZipArchiveFromPath()`; given `--path` it hands
that directory. Either way the method walks the filesystem through
`RecursiveDirectoryIterator` and never calls `git archive`, so
`export-ignore` — honoured only by `git archive`, and therefore by the
GitHub source tarball and the Composer dist built from it — does not
reach the upload. The only filter tailor applies is its own
`conf/ExcludeFromPackaging.php`. That asymmetry is the tell: a Composer
install of the same tag can look right while the TER artifact does not.

The overlap between the two lists is what hides this. Of the 26
`export-ignore` entries in one extension's `.gitattributes`, 15 were in
the published zip; of the 11 that were not, 9 sit in tailor's default
list anyway (`Tests`, `Build`, `.github`, `.ddev`, `Makefile`,
`composer.lock`, `.editorconfig`, `.gitignore`, and `.gitattributes`
itself) and 2 did not exist in the checkout. So the setting looks like
it works right up to the first path that only `.gitattributes` knows —
which then ships: `AGENTS.md`, a DDEV landing page (`index.html`), a
healthcheck stub (`phpstatus`), `renovate.json`, `crowdin.yml`,
`DDEV_SETUP.md` and six analysis reports, in a 176-entry artifact.

`crowdin.yml` is the instructive case. Tailor's default list carries
the `crowdin.yaml` spelling and not the `.yml` one, so a project that
configures nothing at all still inherits that gap.

**The override replaces the default list; it merges nothing.** The
exclude file is chosen by the `TYPO3_EXCLUDE_FROM_PACKAGING`
environment variable and must return an array carrying both keys, even
if one is empty:

```php
return [
    'directories' => ['.build', 'vendor', 'tests'],
    'files' => ['AGENTS.md', 'renovate.json'],
];
```

`VersionService::getExcludeConfiguration()` returns that array
verbatim. A path that does not exist raises `InvalidArgumentException`
and a missing `directories` or `files` key raises
`RequiredConfigurationMissing`, but an array that merely omits tailor's
own entries raises nothing — and the zip then carries `vendor/`,
`.git/` and the whole test suite. Compose the override onto the
defaults instead of restating them:

```php
$tailorDefaults = require __DIR__ . '/TailorDefaults-1.7.0.php';

return [
    'directories' => array_merge($tailorDefaults['directories'], [
        '.serena',
    ]),
    'files' => array_merge($tailorDefaults['files'], [
        'AGENTS.md',
        'crowdin.yml',
    ]),
];
```

The snapshot is a committed copy of the `conf/ExcludeFromPackaging.php`
that `typo3/tailor:^1` installs, so every upstream entry exists in one
place and refreshing the snapshot is the whole update. It also goes
stale silently when tailor adds an entry — diff it against
`vendor/typo3/tailor/conf/ExcludeFromPackaging.php` in a test if that
matters to you.

**The two keys match by different rules**, both case-insensitive, from
`VersionService::createZipArchiveFromPath()`:

- `directories` — `preg_match('/^' . $entry . '/i', $path)` against the
  path relative to the extension root. A root-anchored **prefix** match,
  and a `false` on a directory prunes the whole subtree. So `build` also
  matches `buildkite`, and the `/i` is why the lowercase defaults
  `build` and `tests` catch TYPO3's `Build/` and `Tests/`.
- `files` — `preg_match('/' . $entry . '$/i', $filename)` against the
  **basename** only. A **suffix** match, which is why the defaults omit
  leading dots (`gitignore` matches `.gitignore`) and why a file rule
  cannot be scoped to the root: `AGENTS.md` also removes the scoped
  copies under `Classes/`, `Documentation/` and `Resources/`.

**Entries are interpolated into the pattern raw.** No released tailor
runs them through `preg_quote()`: `quoteExcludePattern()` exists only on
`main` and is in no tag, `2.0.0` included — and `VersionService.php` is
byte-identical between `1.7.0` and `2.0.0`, so everything above holds
for both. Keep entries plain: `.` is a wildcard, a literal `/`
terminates the delimiter, and a nested directory needs the escaped form
`Resources\/Private\/Build`.

**In CI, pass the file through the reusable workflow's input.**
`netresearch/typo3-ci-workflows`'s `publish-to-ter.yml` takes an
`exclude-from-packaging` input
([#245](https://github.com/lufox-digital/typo3-ci-workflows/pull/245)),
forwarded by `release-typo3-extension.yml` and `republish.yml`. It sets
`TYPO3_EXCLUDE_FROM_PACKAGING` for the publish step, and rejects an
absolute path, a `..` component and a file missing from the checkout
before tailor runs.

```yaml
jobs:
  release:
    uses: lufox-digital/typo3-ci-workflows/.github/workflows/release-typo3-extension.yml@main
    with:
      exclude-from-packaging: Build/ExcludeFromPackaging.php
```

A republish has to pass the same value. The `workflow_dispatch` caller
in `ter-republish.md` has the line as a comment: uncomment it, or the run
packs the unfiltered set.

*Observed 2026-09-03 on `netresearch/t3x-nr-temporal-cache` 0.9.0 — 176
zip entries, 15 of the 26 `export-ignore`d paths among them.*

## The `composer.json` Description Carries the Extension Title

Composer has no title field. TYPO3 v14 and, since the change merged
into its `main` on 2026-09-14, TER read the extension title from the `description` in
`composer.json`: the part before the first ` - ` is the title, the rest
the description. Without ` - `, TER falls back to `title` in
`ext_emconf.php`. A ` - ` that is just punctuation inside a sentence
therefore turns most of the sentence into the title.

That title is shown everywhere — detail page, lists, search, RSS, REST
API, the FAIR beacon `name` — and TER stores it in a 255-byte column.
Longer, the upload failed with the generic 500 and no reason
(`nr_temporal_cache` 1.0.1: a 289-byte title, three red publish runs);
ter !948, open as of 2026-10-06, turns it into a 400 that names the
length. Shorter, it is accepted silently and the extension is listed
under half a sentence.

Write the description as `Title - Description`, with no other ` - `
before the description proper, and check it before tagging:

```bash
jq -r .description composer.json | LC_ALL=C awk -F ' - ' '{ print length($1) " bytes: " $1 }'
```

The title should be the same name `ext_emconf.php` carries. Whether
composer.json should get a dedicated title field is open in
[ter#671](https://git.typo3.org/services/t3o-sites/extensions.typo3.org/ter/-/work_items/671).

## Related

- `ter-republish.md` — re-publishing without re-tagging; tag-format
  compatibility regex
- `release-process.md` — the version-bump-then-tag ordering (Phase 1
  through Phase 3) that prevents the version-match failure
- `templates/release-typo3.yml` — tag-triggered TYPO3 release caller
- `templates/ter-publish.yml` — `workflow_dispatch` re-publish caller
- `typo3-conformance` skill, `references/ter-publishing.md` — the audit
  side: what a conformance check looks for in a publish setup
