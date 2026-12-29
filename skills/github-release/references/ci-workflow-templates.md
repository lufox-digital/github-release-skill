<!-- SPDX-License-Identifier: CC-BY-SA-4.0 -->
<!-- SPDX-FileCopyrightText: Lufox Digital GmbH -->

# CI Workflow Templates

## TYPO3 Projects

TYPO3 extensions at Lufox use shared CI workflows:

- **Repository**: [lufox-digital/typo3-ci-workflows](https://github.com/lufox-digital/typo3-ci-workflows)
- **Usage**: Reference via `uses: lufox-digital/typo3-ci-workflows/.github/workflows/release.yml@main`
- These workflows handle TER upload, documentation rendering, and release creation

## Organization-Wide Workflows

Lufox maintains org-level reusable workflows:

- **Repository**: [lufox-digital/.github](https://github.com/lufox-digital/.github)
- Contains shared release, CI, and quality workflows
- Projects should prefer org workflows over per-repo copies to reduce maintenance

## GitHub Release Only (No Package Registry)

A project installed straight from its repository — an application, a plugin, anything shipped as its tagged source tree — publishes nothing to PyPI, npm, Packagist or TER. Its release carries the source archive. Use the org reusable `release-source-archive.yml`; it is the whole release workflow:

```yaml
name: Release

on:
  push:
    tags: ["v*"]

permissions: {}

jobs:
  release:
    uses: lufox-digital/.github/.github/workflows/release-source-archive.yml@main
    permissions:
      contents: write        # create the release
      id-token: write        # Sigstore OIDC identity
      attestations: write    # file the attestations with GitHub

  # The release is created with GITHUB_TOKEN, so no `release` event starts
  # anything afterwards; checks on the published release run as jobs here.
  verify:
    needs: release
    uses: lufox-digital/.github/.github/workflows/verify-release.yml@main
    permissions:
      contents: read
      attestations: read
      id-token: write
    with:
      tag: ${{ github.ref_name }}
      identity-regexp: '^https://github\.com/lufox-digital/\.github/\.github/workflows/release-source-archive\.yml@'
      signer-workflow: lufox-digital/.github/.github/workflows/release-source-archive.yml
```

On the tag push it checks out the tag (refusing a lightweight one), builds `<repo>-<tag>-source.tar.gz` with `git archive --format=tar | gzip -9 -n`, generates SPDX and CycloneDX SBOMs, attests build provenance and the SBOM, writes `checksums.txt`, signs every file with Cosign, and creates the release last: a draft, every file uploaded with per-asset retries, then published. Because the build runs inside a reusable the project cannot edit, the provenance is **SLSA Build Level 3** — GitHub: "Artifact attestations by itself provides SLSA v1.0 Build Level 2. Reusable workflows can provide isolation between the build process and the calling workflow, to meet SLSA v1.0 Build Level 3." The first caller is [lufox-digital/timetracker](https://github.com/lufox-digital/timetracker/blob/main/.github/workflows/release.yml).

Verification names the reusable as the signer and the tag as the source. `--repo` alone checks the signer against the caller repository and fails. Without `--source-ref`, a genuine archive of an older release passes under a newer file name:

```bash
gh attestation verify <repo>-<tag>-source.tar.gz --repo <owner>/<repo> \
  --signer-workflow lufox-digital/.github/.github/workflows/release-source-archive.yml \
  --source-ref refs/tags/<tag>
```

This reusable runs on a tag push, so the certificate names the tag. When the check fails, read what `gh` got instead:

- `got refs/tags/<other tag>`: the file belongs to another release.
- `got refs/heads/<branch>`: somebody started the release workflow with `workflow_dispatch` on a branch. Repeat the check without `--source-ref`, and compare the hash of the file with the digest that `gh release view <tag> --repo <owner>/<repo> --json assets` shows. Only this comparison then ties the file to the release.

Releases published before the organisation rename (2026-12-04) are signed with the old identity `https://github.com/netresearch/…`. Do not widen the patterns above to the old name. Verify such a release against the immutable ID of our organisation (`151247`) and a signing time before the rename instead (tested on 2026-12-28 with gh 2.108.0 on `SHA256SUMS.txt` of github-release-skill v1.7.0):

```bash
set -o pipefail
TAG=v1.2.3
FILE=my-project-$TAG-source.tar.gz   # an archive; checksum and signature files can lack a build provenance
gh attestation download "$FILE" --owner lufox-digital
BUNDLE=$(ls sha256?"$(sha256sum "$FILE" | cut -d' ' -f1)".jsonl)   # the download wrote this file; ? is a colon, on Windows a dash
TZ=UTC gh attestation verify "$FILE" \
  --bundle "$BUNDLE" --repo netresearch/my-project --source-ref "refs/tags/$TAG" --format json \
  --signer-workflow netresearch/.github/.github/workflows/release-source-archive.yml \
  | jq -e 'length > 0 and all(.[]; .verificationResult.signature.certificate.sourceRepositoryOwnerIdentifier == "151247"
      and (.verificationResult.verifiedTimestamps | length > 0 and all(.[]; (.timestamp | sub("\\.[0-9]+"; "") | fromdateiso8601) < ("2026-12-04T07:05:24Z" | fromdateiso8601))))'
```

The file is ours when the last command prints `true` and exits 0. Without `--bundle`, `gh` does not find the attestation. `--signer-workflow` names the workflow that published the release: without it, a file that another workflow of the organisation attested passes too. For a skill it is `netresearch/skill-repo-skill/.github/workflows/release.yml` (used for the test), for a TYPO3 extension `netresearch/typo3-ci-workflows/.github/workflows/release-typo3-extension.yml`, for a Go application `netresearch/.github/.github/workflows/release-go-app.yml`. Extension releases from before that workflow existed (2026-04-23) name `netresearch/typo3-ci-workflows/.github/workflows/release.yml` or the extension's own `netresearch/<repo>/.github/workflows/release.yml`, and a project with its own release workflow names that file in the same form. Exit 4 can also mean that you named the wrong workflow: look up which one the repository used at that tag before you call the file foreign. If `gh` prints `got refs/heads/<branch>`, the release was started with `workflow_dispatch`; follow the step for that case above the block.

### Level 2 alternative: your own build command

`python-release.yml` with `publish-pypi: false` runs a `build-cmd` the caller supplies, and `attest-release-files.yml` attests its output. That is the shape [lufox-digital/herdr-bg-activity](https://github.com/lufox-digital/herdr-bg-activity/blob/main/.github/workflows/release.yml) uses. The build command lives in the calling repository, so the provenance is **Level 2**, however isolated the signer is. Use it only when the release has to carry something `release-source-archive.yml` does not build; for a plain source archive, switch to the reusable above. `attest-release-files.yml` needs `attestations: write`, which is why it is a separate reusable: a called workflow's job permissions are checked at startup, so adding that scope to `python-release.yml` would fail every caller that does not grant it. Verification names it as the signer:

```bash
gh attestation verify <file> --repo <owner>/<repo> \
  --signer-workflow lufox-digital/.github/.github/workflows/attest-release-files.yml \
  --source-ref refs/tags/<tag>
```

## Generic Release Workflow Structure

For projects that don't use shared workflows, use this template as a starting point:

```yaml
name: Release

on:
  push:
    tags:
      - 'v*'

permissions:
  contents: write
  id-token: write
  attestations: write

jobs:
  release:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4

      - name: Verify tag is annotated and signed
        run: |
          TAG_TYPE=$(git cat-file -t "${GITHUB_REF_NAME}")
          if [ "$TAG_TYPE" != "tag" ]; then
            echo "::error::Tag ${GITHUB_REF_NAME} is lightweight (type: $TAG_TYPE). Only annotated tags are allowed."
            exit 1
          fi
          # Verify signature (fails if unsigned)
          git tag -v "${GITHUB_REF_NAME}" 2>/dev/null || echo "::warning::Tag signature verification failed"

      - name: Build artifacts
        run: |
          # Project-specific build steps here
          echo "Build artifacts for ${GITHUB_REF_NAME}"

      - name: Generate SBOM
        uses: anchore/sbom-action@v0
        with:
          format: spdx-json
          output-file: sbom.spdx.json
          artifact-name: sbom

      - name: Create draft release
        uses: softprops/action-gh-release@v2
        with:
          draft: true
          generate_release_notes: true
          files: |
            dist/*
            sbom.spdx.json

      - name: Attest build provenance
        uses: actions/attest-build-provenance@v2
        with:
          subject-path: dist/*

      - name: Attest SBOM
        uses: actions/attest-sbom@v2
        with:
          subject-path: dist/*
          sbom-path: sbom.spdx.json

      - name: Sign with cosign
        uses: sigstore/cosign-installer@v3
      - run: |
          for f in dist/*; do
            cosign sign-blob --yes --oidc-issuer https://token.actions.githubusercontent.com "$f" > "${f}.sig"
          done
```

## Required Permissions

| Permission | Why | Required For |
|------------|-----|-------------|
| `contents: write` | Create releases, upload assets | `softprops/action-gh-release` |
| `id-token: write` | OIDC token for Sigstore keyless signing | `cosign sign-blob`, SLSA provenance |
| `attestations: write` | GitHub artifact attestations | `actions/attest-build-provenance`, `actions/attest-sbom` |
| `packages: write` | Push to container registry | Container image releases only |

## Triggers

### Tag Push (Recommended)

```yaml
on:
  push:
    tags:
      - 'v*'
```

This triggers on any tag matching `v*` (e.g., `v1.0.0`, `v2.0.0-rc.1`). This is the recommended trigger because:
- Only signed annotated tags should be pushed (enforced by workflow verification step)
- The tag commit is the exact commit that was reviewed and merged
- No ambiguity about what is being released

### Manual Dispatch (Supplementary)

```yaml
on:
  workflow_dispatch:
    inputs:
      tag:
        description: 'Tag to release'
        required: true
```

Useful as a fallback when re-running a failed release workflow.

## Draft-First Pattern

The key line in the workflow template is:

```yaml
draft: true
```

This ensures:
1. The release is created as a draft — mutable and not yet permanent
2. Artifacts are attached to the draft for review
3. A human reviews and publishes via the GitHub UI
4. Immutability only locks in when the human clicks "Publish"

**Never set `draft: false`** in automated workflows. The publish step is an intentional human gate that prevents accidental tag burning and ensures release quality.

## Ecosystem-Specific Steps

### PHP / Composer

```yaml
- name: Validate composer.json
  run: composer validate --strict

- name: Build (if applicable)
  run: composer install --no-dev --optimize-autoloader
```

### Node.js

```yaml
- uses: actions/setup-node@v4
  with:
    node-version: 'lts/*'

- name: Build
  run: npm ci && npm run build
```

### Go

```yaml
- uses: actions/setup-go@v5
  with:
    go-version: 'stable'

- name: Build binaries
  run: |
    GOOS=linux GOARCH=amd64 go build -o dist/app-linux-amd64
    GOOS=darwin GOARCH=arm64 go build -o dist/app-darwin-arm64
```

### Rust

```yaml
- uses: dtolnay/rust-toolchain@stable

- name: Build release binary
  run: cargo build --release
```
