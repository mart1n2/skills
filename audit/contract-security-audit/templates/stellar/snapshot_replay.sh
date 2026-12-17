#!/usr/bin/env bash
# snapshot_replay.sh — optional, fail-closed scaffold: capture a deployed
# Soroban contract and its storage at a ledger, then run a PoC test against it.
#
# Usage:
#   snapshot_replay.sh <contract-id> <evidence-dir> [network]
#
# What it establishes: the deployed code's identity (WASM hash) and a snapshot
# of the entries it was asked for, at one ledger. A PoC that loads the snapshot
# with Env::from_ledger_snapshot_file runs against that captured state.
# What it does not establish: anything about entries the snapshot does not
# hold (other contracts the path calls, classic accounts and trustlines), or
# about later ledgers. Name what was left out in the verification manifest;
# a PoC that needed state it did not capture is CONFIRMED-RECONSTRUCTION at
# most.
#
# Requires the stellar CLI and a configured network (STELLAR_RPC_URL or a
# network alias). Nothing is submitted to the network.

set -euo pipefail

CONTRACT_ID="${1:?Usage: snapshot_replay.sh <contract-id> <evidence-dir> [network]}"
EVIDENCE_DIR="${2:?Usage: snapshot_replay.sh <contract-id> <evidence-dir> [network]}"
NETWORK="${3:-mainnet}"

if [[ ! "$CONTRACT_ID" =~ ^C[A-Z2-7]{55}$ ]]; then
    echo "ERROR: not a Soroban contract ID (56-character strkey starting with C): $CONTRACT_ID" >&2
    exit 2
fi
if ! command -v stellar >/dev/null 2>&1; then
    echo "ERROR: the stellar CLI is required (https://developers.stellar.org/docs/tools/cli)." >&2
    exit 2
fi

mkdir -p "$EVIDENCE_DIR"
EVIDENCE_DIR="$(cd "$EVIDENCE_DIR" && pwd)"
WASM="$EVIDENCE_DIR/deployed-$CONTRACT_ID.wasm"
SNAPSHOT="$EVIDENCE_DIR/snapshot-$CONTRACT_ID.json"
RECORD="$EVIDENCE_DIR/snapshot-$CONTRACT_ID.md"

for existing in "$WASM" "$SNAPSHOT" "$RECORD"; do
    if [ -e "$existing" ]; then
        echo "ERROR: $existing exists; evidence is not overwritten. Use a new evidence directory." >&2
        exit 1
    fi
done

echo "[1/3] Fetching the deployed code for $CONTRACT_ID ($NETWORK)"
stellar contract fetch --id "$CONTRACT_ID" --out-file "$WASM" --network "$NETWORK"
if command -v shasum >/dev/null 2>&1; then
    WASM_HASH="$(shasum -a 256 "$WASM" | awk '{print $1}')"
else
    WASM_HASH="$(sha256sum "$WASM" | awk '{print $1}')"
fi

echo "[2/3] Capturing a ledger snapshot"
stellar snapshot create --address "$CONTRACT_ID" --output json --out "$SNAPSHOT" --network "$NETWORK"

echo "[3/3] Recording what was captured"
{
    echo "# Snapshot record: $CONTRACT_ID"
    echo ""
    echo "- Captured (UTC): $(date -u +%Y-%m-%dT%H:%M:%SZ)"
    echo "- Network: $NETWORK"
    echo "- Contract ID: $CONTRACT_ID"
    echo "- Deployed WASM SHA-256: $WASM_HASH"
    echo "- Deployed code file: $(basename "$WASM")"
    echo "- Snapshot file: $(basename "$SNAPSHOT")"
    echo "- Ledger sequence: TBD <!-- read it from the snapshot and use it as the LEDGER state anchor -->"
    echo "- Not captured: TBD <!-- other contracts the path calls, classic accounts, trustlines, issuer flags -->"
    echo "- Source match: TBD <!-- rebuild at the claimed commit and compare with the hash above, or cite a SEP-55 attestation -->"
} > "$RECORD"

cat <<EOF

Captured. Next, in the PoC test:

    let env = Env::from_ledger_snapshot_file("$SNAPSHOT");

Run it with the SDK version the target was built with, keep the log beside
$RECORD, and fill the two TBD lines before citing this as evidence.
EOF
