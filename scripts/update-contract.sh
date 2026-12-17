#!/usr/bin/env bash
# Refresh the vendored InterlinedList API contract from production.
# Run at the start of every phase (SPECIFICATION.md 17.1) and commit the result.
set -euo pipefail
cd "$(dirname "$0")/.."
contracts=Packages/ILKit/Contracts
mkdir -p "$contracts"
curl -fsSL https://interlinedlist.com/v1/openapi.json -o "$contracts/openapi.raw.json"
curl -fsSL https://interlinedlist.com/v1/asyncapi.json -o "$contracts/asyncapi.json"
curl -fsSL https://interlinedlist.com/v1/doc-schema.json -o "$contracts/doc-schema.json"
python3 scripts/prepare_openapi.py "$contracts/openapi.raw.json" Packages/ILKit/Sources/ILAPI/openapi.json
rm "$contracts/openapi.raw.json"
echo "Contract updated. Review the diff before committing."
