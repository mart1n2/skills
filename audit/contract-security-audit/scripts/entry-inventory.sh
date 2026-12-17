#!/usr/bin/env bash
# entry-inventory.sh — list a scope's externally reachable entries, so that
# coverage is reconciled against a list the audit did not choose.
#
# Usage:
#   entry-inventory.sh <source-or-project-dir> <workspace>
#
# Writes <workspace>/entries.txt (one entry per line) and prints ready-made
# rows for the "Entry Reconciliation" table of coverage.md, each UNEXAMINED
# until a reviewer changes it. triage-check.sh fails a workspace whose table
# does not account for every line of entries.txt (triage.md, "Metrics and
# Closure").
#
# Two methods, named in the output because they are not equally strong:
#   forge-abi   compiled Foundry artifacts under <dir>/out: every payable or
#               non-payable function, receive and fallback of each deployable
#               contract, inherited ones included. Exact for what was built.
#   regex       no artifacts found: a pattern match over .sol, .rs (Anchor
#               instructions and Soroban #[contractimpl] functions, reads
#               included) and .move sources. A lower bound: inherited functions, macros, generated
#               code and unusual formatting are missed. Build the project and
#               rerun where a verdict depends on the list.
# Either way the list is a floor. It does not contain flows, economic
# assumptions or dependency failures, and it does not say which entries matter.
#
# Paths under test, script, mock, lib, node_modules and forge-std are left out;
# ENTRY_INCLUDE_ALL=1 keeps them.

set -euo pipefail

SOURCE_INPUT="${1:?Usage: entry-inventory.sh <source-or-project-dir> <workspace>}"
WORKSPACE_INPUT="${2:?Usage: entry-inventory.sh <source-or-project-dir> <workspace>}"

if ! SOURCE_DIR="$(cd "$SOURCE_INPUT" 2>/dev/null && pwd)"; then
    echo "ERROR: directory not found: $SOURCE_INPUT" >&2
    exit 1
fi
if ! WORKSPACE="$(cd "$WORKSPACE_INPUT" 2>/dev/null && pwd)"; then
    echo "ERROR: workspace not found: $WORKSPACE_INPUT" >&2
    exit 1
fi
if ! command -v python3 >/dev/null 2>&1; then
    echo "ERROR: python3 is required." >&2
    exit 2
fi

SKILL_DIR="$(cd "$(dirname "$0")/.." && pwd)"
source "$SKILL_DIR/scripts/retention.sh"
OUTPUT="$WORKSPACE/entries.txt"
audit_archive_existing "$WORKSPACE" "entry-inventory" "$OUTPUT" || {
    echo "ERROR: refusing to replace entries.txt without retaining the prior version" >&2
    exit 1
}

# -I: the tree being read is the audit target; run isolated from it.
python3 -I - "$SOURCE_DIR" "$OUTPUT" "${ENTRY_INCLUDE_ALL:-0}" <<'PY'
import datetime
import json
import os
import re
import sys

source_dir, output, include_all = sys.argv[1], sys.argv[2], sys.argv[3] == "1"

SKIP = re.compile(
    r"(^|/)(test|tests|script|scripts|mock|mocks|lib|node_modules|forge-std|ds-test)(/|$)"
    r"|\.t\.sol$|\.s\.sol$", re.IGNORECASE)


def skipped(path):
    return (not include_all) and bool(SKIP.search(path.replace(os.sep, "/")))


def safe(text):
    return re.sub(r"[^A-Za-z0-9_.:,()\[\]<>&\-/ ]", "", str(text)).strip()


def canonical(param):
    kind = param.get("type", "")
    if kind.startswith("tuple"):
        inner = ",".join(canonical(c) for c in param.get("components", []))
        return "(%s)%s" % (inner, kind[len("tuple"):])
    return kind


entries = set()
method = ""

# --- forge-abi -------------------------------------------------------------
out_dir = os.path.join(source_dir, "out")
if os.path.isdir(out_dir):
    for root, _dirs, files in os.walk(out_dir):
        for name in files:
            if not name.endswith(".json") or name.endswith(".dbg.json"):
                continue
            path = os.path.join(root, name)
            try:
                with open(path, "r", encoding="utf-8") as handle:
                    artifact = json.load(handle)
            except (OSError, ValueError):
                continue
            if not isinstance(artifact, dict) or not isinstance(artifact.get("abi"), list):
                continue
            bytecode = artifact.get("bytecode")
            code = bytecode.get("object", "") if isinstance(bytecode, dict) else ""
            if not isinstance(code, str) or code in ("", "0x"):
                continue  # interface or abstract contract: not deployable
            target = ""
            metadata = artifact.get("metadata")
            if isinstance(metadata, dict):
                compilation = metadata.get("settings", {}).get("compilationTarget", {})
                if isinstance(compilation, dict) and compilation:
                    target = next(iter(compilation))
            if not target:
                ast = artifact.get("ast")
                if isinstance(ast, dict):
                    target = ast.get("absolutePath", "") or ""
            if not target:
                target = os.path.relpath(root, out_dir)
            if skipped(target):
                continue
            contract = safe(name[:-len(".json")])
            for item in artifact["abi"]:
                if not isinstance(item, dict):
                    continue
                kind = item.get("type")
                if kind in ("receive", "fallback"):
                    entries.add("%s.%s()" % (contract, kind))
                elif kind == "function" and item.get("stateMutability") in ("nonpayable", "payable"):
                    signature = ",".join(canonical(p) for p in item.get("inputs", []))
                    entries.add("%s.%s(%s)" % (contract, safe(item.get("name", "")), safe(signature)))
    if entries:
        method = "forge-abi"

# --- regex fallback ----------------------------------------------------------
if not entries:
    method = "regex"
    sol_contract = re.compile(r"^\s*(?:abstract\s+)?contract\s+([A-Za-z_]\w*)", re.M)
    sol_function = re.compile(
        r"function\s+([A-Za-z_]\w*)\s*\(([^)]*)\)([^{;]*)[{;]", re.S)
    sol_special = re.compile(r"\b(receive|fallback)\s*\(\s*\)\s+external\b")
    rs_function = re.compile(r"pub\s+fn\s+([a-z_]\w*)\s*(?:<[^>]*>)?\s*\(\s*\w+\s*:\s*Context\s*<")
    # Soroban: every pub fn of a #[contractimpl] block is an entry. Whether one
    # only reads cannot be told from the signature, so all are listed.
    soroban_impl = re.compile(r"#\[contractimpl[^\]]*\]\s*(?:#\[[^\]]*\]\s*)*impl\s+(?:[\w:<>]+\s+for\s+)?([A-Za-z_]\w*)[^{]*\{")
    soroban_function = re.compile(r"\bpub\s+fn\s+([a-z_]\w*)\s*\(")
    move_module = re.compile(r"^\s*module\s+([\w:]+)", re.M)
    move_function = re.compile(
        r"^\s*(?:public\s+entry|entry|public)\s+fun\s+([a-z_]\w*)", re.M)
    for root, dirs, files in os.walk(source_dir):
        dirs[:] = [d for d in dirs if d not in (".git", "out", "cache", "target", "build", "artifacts")]
        for name in files:
            path = os.path.join(root, name)
            rel = os.path.relpath(path, source_dir)
            if skipped(rel):
                continue
            try:
                with open(path, "r", encoding="utf-8", errors="replace") as handle:
                    text = handle.read()
            except OSError:
                continue
            base = safe(os.path.splitext(name)[0])
            if name.endswith(".sol"):
                text = re.sub(r"//[^\n]*|/\*.*?\*/", "", text, flags=re.S)
                marks = [(m.start(), m.group(1)) for m in sol_contract.finditer(text)]

                def owner(position):
                    current = base
                    for start, contract in marks:
                        if start <= position:
                            current = contract
                    return current

                for match in sol_function.finditer(text):
                    tail = match.group(3)
                    if not re.search(r"\b(external|public)\b", tail):
                        continue
                    if re.search(r"\b(view|pure)\b", tail):
                        continue
                    entries.add("%s.%s" % (safe(owner(match.start())), match.group(1)))
                for match in sol_special.finditer(text):
                    entries.add("%s.%s()" % (safe(owner(match.start())), match.group(1)))
            elif name.endswith(".rs"):
                for match in rs_function.finditer(text):
                    entries.add("%s::%s" % (base, match.group(1)))
                stripped = re.sub(r"//[^\n]*|/\*.*?\*/", "", text, flags=re.S)
                for block in soroban_impl.finditer(stripped):
                    depth, position = 1, block.end()
                    while position < len(stripped) and depth:
                        char = stripped[position]
                        depth += (char == "{") - (char == "}")
                        position += 1
                    body = stripped[block.end():position]
                    for match in soroban_function.finditer(body):
                        entries.add("%s::%s" % (safe(block.group(1)), match.group(1)))
            elif name.endswith(".move"):
                module = move_module.search(text)
                module_name = safe(module.group(1)) if module else base
                for match in move_function.finditer(text):
                    entries.add("%s::%s" % (module_name, match.group(1)))

ordered = sorted(entries)
limits = {
    "forge-abi": "exact for the contracts that were built; contracts not compiled are absent",
    "regex": "LOWER BOUND: inherited functions, macros, generated code and unusual formatting are missed",
}[method]
with open(output, "w", encoding="utf-8") as handle:
    handle.write("# Entry inventory. Method: %s (%s).\n" % (method, limits))
    handle.write("# Generated %s from %s\n" % (
        datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        os.path.basename(source_dir.rstrip("/")) or source_dir))
    handle.write("# A floor, not the whole obligation: no flows, economic assumptions or dependency failures.\n")
    for entry in ordered:
        handle.write(entry + "\n")

print("Method: %s (%s)" % (method, limits), file=sys.stderr)
print("Entries: %d -> %s" % (len(ordered), output), file=sys.stderr)
if not ordered:
    print("No entries found: check the directory, or build the project first.", file=sys.stderr)
for entry in ordered:
    print("| %s | UNEXAMINED | not yet examined |" % entry)
PY
