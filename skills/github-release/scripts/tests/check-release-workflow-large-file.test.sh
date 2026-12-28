#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# SPDX-FileCopyrightText: Lufox Digital GmbH
# Regression test: check-release-workflow.sh finds its entries in a workflow
# text that is larger than a pipe buffer (64 KiB). With a pipe into grep -q
# under pipefail, the writer dies of SIGPIPE after a match, and the entry is
# reported as missing. With a pipe into head, many matches end the script
# before its summary.

set -euo pipefail

SCRIPT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/check-release-workflow.sh"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/.github/workflows"
{
    printf 'on:\n  workflow_dispatch:\n  push:\n    tags:\n      - "v*"\npermissions:\n  contents: write\n'
    for ((i = 0; i < 20000; i++)); do echo "# filler line: syft, cosign, actions/attest"; done
} > "$WORK/.github/workflows/release.yml"

out="$(cd "$WORK" && bash "$SCRIPT" 2>&1)" || true
fail=0
for entry in "Push tag trigger (v*)" "workflow_dispatch trigger" "contents: write" \
    "SBOM generation" "Signing" "Attestation"; do
    if grep -F "$entry" <<<"$out" | grep -F "PRESENT" >/dev/null; then
        echo "  ok   $entry"
    else
        echo "  FAIL $entry: not reported as PRESENT"
        fail=1
    fi
done
if grep -F "Results: " <<<"$out" >/dev/null; then
    echo "  ok   the summary is printed"
else
    echo "  FAIL the script ended before its summary"
    fail=1
fi
exit "$fail"
