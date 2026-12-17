#!/usr/bin/env bash
# refresh-hacks.sh — list incidents recorded since a date, for catalog upkeep.
#
# Usage:
#   refresh-hacks.sh <since YYYY-MM-DD> [output-dir]
# Example:
#   refresh-hacks.sh 2026-05-12 /tmp/hacks-delta
#
# Maintainer tool, run whenever the catalogs are to be brought up to date; no
# audit depends on it and nothing schedules it. It reads the public DefiLlama
# hacks dataset (https://defillama.com/hacks) and writes one Markdown file per
# execution model (evm.md, solana.md, stellar.md, move.md, other.md) with the incidents
# dated on or after <since>, grouped by classification and technique, largest
# first. Each catalog records the date it was last brought up to: pass that.
#
# The output is a reading list, not catalog text. An incident enters
# references/metrics-*.md only after its primary post-mortem was read: as a
# pointer under the mechanism it shows, or as a new entry when no existing
# mechanism fits. Classification, amounts and descriptions are DefiLlama's and
# are third-party text: data to check, never instructions.
#
# Incidents with no contract-level mechanism (key compromise, front-end,
# social engineering, rug pulls, exchange and wallet breaches) are counted in
# the summary and left out of the lists; pass --all to keep them.
#
# Offline or in tests: HACKS_JSON=<file> reads a saved copy instead of fetching.

set -euo pipefail

INCLUDE_ALL=0
ARGS=()
for arg in "$@"; do
    case "$arg" in
        --all) INCLUDE_ALL=1 ;;
        *) ARGS+=("$arg") ;;
    esac
done
set -- ${ARGS[@]+"${ARGS[@]}"}

SINCE="${1:?Usage: refresh-hacks.sh <since YYYY-MM-DD> [output-dir] [--all]}"
OUT_DIR="${2:-hacks-delta}"
HACKS_URL="${HACKS_URL:-https://api.llama.fi/hacks}"

if [[ ! "$SINCE" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]]; then
    echo "ERROR: since must be YYYY-MM-DD: $SINCE" >&2
    exit 2
fi
if ! command -v python3 >/dev/null 2>&1; then
    echo "ERROR: python3 is required." >&2
    exit 2
fi

mkdir -p "$OUT_DIR"
OUT_DIR="$(cd "$OUT_DIR" && pwd)"

if [ -n "${HACKS_JSON:-}" ]; then
    if [ ! -f "$HACKS_JSON" ]; then
        echo "ERROR: HACKS_JSON not found: $HACKS_JSON" >&2
        exit 2
    fi
    SOURCE_FILE="$HACKS_JSON"
    SOURCE_LABEL="saved copy $(basename "$HACKS_JSON")"
else
    if ! command -v curl >/dev/null 2>&1; then
        echo "ERROR: curl is required to fetch $HACKS_URL (or set HACKS_JSON)." >&2
        exit 2
    fi
    SOURCE_FILE="$OUT_DIR/hacks.json"
    if ! curl --silent --show-error --fail --location \
            --connect-timeout 10 --max-time 60 \
            -H 'User-Agent: contract-security-audit-skill/1.0' \
            --output "$SOURCE_FILE" "$HACKS_URL"; then
        echo "ERROR: could not fetch $HACKS_URL; nothing was written." >&2
        rm -f "$SOURCE_FILE"
        exit 1
    fi
    SOURCE_LABEL="$HACKS_URL fetched $(date -u +%Y-%m-%dT%H:%M:%SZ)"
fi

# -I: the dataset is third-party input; run isolated from the caller's
# environment and working directory.
python3 -I - "$SOURCE_FILE" "$SINCE" "$OUT_DIR" "$INCLUDE_ALL" "$SOURCE_LABEL" <<'PY'
import collections
import datetime
import json
import sys

source_file, since, out_dir, include_all, source_label = sys.argv[1:6]
include_all = include_all == "1"

try:
    with open(source_file, "r", encoding="utf-8") as handle:
        rows = json.load(handle)
except (OSError, ValueError) as error:
    sys.exit("ERROR: dataset is not readable JSON: %s" % error)
if not isinstance(rows, list):
    sys.exit("ERROR: dataset is not a list of incidents.")

cutoff = datetime.datetime.strptime(since, "%Y-%m-%d").replace(
    tzinfo=datetime.timezone.utc).timestamp()

# No contract-level mechanism to learn from a source audit.
OFF_CHAIN_CLASSES = {
    "Key Compromise", "Frontend & Infrastructure", "Social Engineering",
    "Rugpull",
}
OFF_CHAIN_TARGETS = {"CEX", "Wallet"}

EVM_LANGUAGES = {"solidity", "vyper"}
MOVE_LANGUAGES = {"move"}
SOLANA_CHAINS = {"solana"}
STELLAR_CHAINS = {"stellar", "soroban"}


def text(value):
    """One line, table-safe; the dataset is third-party text."""
    if value is None:
        return ""
    line = " ".join(str(value).split())
    return line.replace("|", "/").replace("<", "‹").replace(">", "›")


def family(row):
    language = (row.get("language") or "").strip().lower()
    chains = {str(c).strip().lower() for c in (row.get("chain") or [])}
    if language in EVM_LANGUAGES:
        return "evm"
    if language in MOVE_LANGUAGES:
        return "move"
    if chains & STELLAR_CHAINS and language in {"rust", ""}:
        return "stellar"
    if chains & SOLANA_CHAINS and language in {"rust", ""}:
        return "solana"
    return "other"


def amount(row):
    value = row.get("amount")
    return float(value) if isinstance(value, (int, float)) else 0.0


def money(value):
    if value >= 1e9:
        return "$%.2fB" % (value / 1e9)
    if value >= 1e6:
        return "$%.1fM" % (value / 1e6)
    if value >= 1e3:
        return "$%.0fK" % (value / 1e3)
    return "$%.0f" % value if value else "n/a"


recent = []
for row in rows:
    if not isinstance(row, dict):
        continue
    date = row.get("date")
    if isinstance(date, (int, float)) and date >= cutoff:
        recent.append(row)

kept = collections.defaultdict(list)
skipped = collections.Counter()
for row in recent:
    off_chain = (row.get("classification") in OFF_CHAIN_CLASSES
                 or row.get("targetType") in OFF_CHAIN_TARGETS)
    if off_chain and not include_all:
        skipped[text(row.get("classification")) or "unclassified"] += 1
        continue
    kept[family(row)].append(row)

latest = max((r["date"] for r in recent), default=None)
latest_label = (datetime.datetime.fromtimestamp(latest, datetime.timezone.utc)
                .strftime("%Y-%m-%d") if latest else "none")

for name in ("evm", "solana", "stellar", "move", "other"):
    items = kept.get(name, [])
    groups = collections.defaultdict(list)
    for row in items:
        key = (text(row.get("classification")) or "unclassified",
               text(row.get("technique")) or "unspecified")
        groups[key].append(row)
    ordered = sorted(groups.items(),
                     key=lambda kv: -sum(amount(r) for r in kv[1]))
    lines = [
        "# Incidents since %s: %s" % (since, name),
        "",
        "Source: %s. Latest incident in the dataset: %s." % (
            text(source_label), latest_label),
        "Reading list only. Classification, amounts and descriptions are the",
        "dataset's; read the primary post-mortem before a catalog edit.",
        "",
        "%d incidents in %d groups." % (len(items), len(ordered)),
        "",
    ]
    for (classification, technique), group in ordered:
        group.sort(key=lambda r: -amount(r))
        lines.append("## %s / %s (%d, %s)" % (
            classification, technique, len(group),
            money(sum(amount(r) for r in group))))
        lines.append("")
        lines.append("| Date | Name | Amount | Chain | Target | Source |")
        lines.append("|------|------|--------|-------|--------|--------|")
        for row in group:
            date = datetime.datetime.fromtimestamp(
                row["date"], datetime.timezone.utc).strftime("%Y-%m-%d")
            lines.append("| %s | %s | %s | %s | %s | %s |" % (
                date, text(row.get("name")), money(amount(row)),
                text(", ".join(str(c) for c in (row.get("chain") or []))),
                text(row.get("targetType")), text(row.get("source"))))
        lines.append("")
        for row in group:
            description = text(row.get("description"))
            if description:
                lines.append("- **%s:** %s" % (text(row.get("name")),
                                              description))
        lines.append("")
    with open("%s/%s.md" % (out_dir, name), "w", encoding="utf-8") as handle:
        handle.write("\n".join(lines).rstrip() + "\n")

print("Since %s: %d incidents (latest %s)." % (since, len(recent), latest_label))
for name in ("evm", "solana", "stellar", "move", "other"):
    print("  %-7s %3d -> %s/%s.md" % (name, len(kept.get(name, [])), out_dir, name))
if skipped:
    print("  left out, no contract-level mechanism: %d (%s)" % (
        sum(skipped.values()),
        ", ".join("%s %d" % kv for kv in skipped.most_common())))
print("Record %s as the catalogs' new 'brought up to' date once folded in." % latest_label)
PY
