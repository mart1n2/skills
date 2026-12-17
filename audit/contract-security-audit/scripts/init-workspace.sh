#!/usr/bin/env bash
# init-workspace.sh
#
# Initialize a contract-security-audit workspace and bootstrap the
# methodology + chain-specific metrics references.
#
# Usage:
#   init-workspace.sh [--model evm|none] <protocol> <chain> [profile]
# Example:
#   init-workspace.sh morpho-blue ethereum
#   init-workspace.sh my-vault arbitrum pre-deploy
#   init-workspace.sh --model evm my-vault unichain     # EVM chain with no config entry
#   init-workspace.sh --model none my-amm aptos         # no bundled native reference
#
# The execution model decides which native reference applies, and a reference
# is applied only to the model it was written for. A configured chain takes its
# model from chains.json. For any other chain the auditor declares it:
#   --model evm   the chain runs EVM bytecode; the EVM reference applies and its
#                 deviations from Ethereum are recorded as an open assumption
#   --model none  no bundled reference fits; none is loaded, and the workspace
#                 records that as a coverage limitation
# The script never guesses a model from a chain name and never lends one
# model's playbook or catalog to another.
#
# Profiles choose defaults and templates for the kind of engagement; they never
# relax a gate (SKILL.md "Engagement profiles"):
#   design      no code yet; spec documents are the target artifacts
#   pre-deploy  source at a commit, nothing live (CONFIRMED-LOGIC ceiling)
#   delta       re-audit of a diff range against a prior workspace
#   deployed    a live deployment is in scope (default)
#   external    deployed/pre-deploy whose report leaves the team (--strict-hashes)
#
# Output: $WORKSPACE/ with subdirs and README pointing at the references.

set -euo pipefail

DECLARED_MODEL=""
POSITIONAL=()
while [ "$#" -gt 0 ]; do
    case "$1" in
        --model)
            DECLARED_MODEL="${2:?--model needs a value: evm or none}"
            shift 2 ;;
        --model=*)
            DECLARED_MODEL="${1#--model=}"
            shift ;;
        *)
            POSITIONAL+=("$1")
            shift ;;
    esac
done
set -- ${POSITIONAL[@]+"${POSITIONAL[@]}"}
case "$DECLARED_MODEL" in
    ""|evm|none) ;;
    *)  echo "ERROR: --model must be evm or none (Solana, Sui and Stellar are selected by their chain name): $DECLARED_MODEL" >&2
        exit 2 ;;
esac

PROTOCOL="${1:?Usage: init-workspace.sh [--model evm|none] <protocol> <chain> [design|pre-deploy|delta|deployed|external]}"
CHAIN="${2:?Missing chain (ethereum|arbitrum|optimism|base|polygon|bsc|solana|sui|stellar|...)}"
PROFILE="${3:-deployed}"

if [[ ! "$PROTOCOL" =~ ^[a-z0-9][a-z0-9-]*$ ]]; then
    echo "ERROR: protocol must be lowercase kebab-case (letters, digits, hyphens): $PROTOCOL" >&2
    exit 2
fi

case "$PROFILE" in
    design|pre-deploy|delta|deployed|external) ;;
    *)  echo "ERROR: unknown profile '$PROFILE'; use design, pre-deploy, delta, deployed or external." >&2
        exit 2 ;;
esac

# Profile-dependent template values. Identity rows are written identically to
# scope.md and target-lock.md so the checker's byte-for-byte match holds.
case "$PROFILE" in
    design)
        PROFILE_NOTE="design review: no code; PRD/TRD/ADRs copied under contracts/spec/ are the target artifacts; evidence is a numeric simulation of each actor's outcome"
        DEPLOY_ID_VALUE="N/A - design review (no deployment in scope)"
        DEPLOY_HASH_VALUE="N/A - design review (no deployment in scope)"
        ;;
    pre-deploy)
        PROFILE_NOTE="pre-deployment: source at a pinned revision, nothing live; evidence ceiling is CONFIRMED-LOGIC (state whether mocks or a fork were used); findings use 'Current deployment: not deployed'"
        DEPLOY_ID_VALUE="N/A - pre-deployment (no live deployment in scope)"
        DEPLOY_HASH_VALUE="N/A - pre-deployment (no live deployment in scope)"
        ;;
    delta)
        PROFILE_NOTE="delta re-audit: the diff range plus its transitive callers, shared storage, invariants reading changed state and external assumptions; unchanged surfaces are EXCLUDED only by naming the prior report that covered them"
        DEPLOY_ID_VALUE="TBD <!-- as in the prior workspace, or N/A - pre-deployment -->"
        DEPLOY_HASH_VALUE="TBD <!-- as in the prior workspace, or N/A - pre-deployment -->"
        ;;
    external)
        PROFILE_NOTE="external delivery: record digests from the start and gate with triage-check.sh --report --strict-hashes; build the external report from templates/external-audit-report.md"
        DEPLOY_ID_VALUE="TBD <!-- use N/A - pre-deployment only when no live deployment is in scope -->"
        DEPLOY_HASH_VALUE="TBD <!-- use N/A - pre-deployment only when no live deployment is in scope -->"
        ;;
    *)
        PROFILE_NOTE="deployed target: bind every deployed claim to an address, code hash and pinned block; fill the Deployment Reconciliation table before reading source"
        DEPLOY_ID_VALUE="TBD <!-- use N/A - pre-deployment only when no live deployment is in scope -->"
        DEPLOY_HASH_VALUE="TBD <!-- use N/A - pre-deployment only when no live deployment is in scope -->"
        ;;
esac

# Profile-specific template blocks, built here (top-level quoted heredocs are
# portable) and spliced into the artifacts below.
BASELINE_BLOCK=""
if [ "$PROFILE" = "delta" ]; then
    BASELINE_BLOCK="$(cat <<'EOF'

## Baseline

| Field | Value |
|-------|-------|
| Prior workspace | TBD <!-- path of the workspace this re-audit builds on --> |
| Prior report | TBD <!-- reports/<protocol>-<chain>-<date>.md in the prior workspace --> |
| Baseline revision | TBD <!-- the revision the prior report audited --> |
| Diff range | TBD <!-- baseline..target, or the list of changed files --> |
| Transitive scope | TBD <!-- callers, shared storage, invariants and external assumptions the diff touches --> |
EOF
)"
fi
RECON_BLOCK=""
case "$PROFILE" in
    deployed|external|delta)
        RECON_BLOCK="$(cat <<'EOF'

## Deployment Reconciliation

> One row per in-scope address, filled before source is read (SKILL.md Phase 1,
> evm-tools.md "Deployment reconciliation"). Group addresses by code hash and
> audit one source per hash. "Repository match" is byte-identical / differs
> (name the files) / absent. Getters are read live at the pinned block; deploy
> constants are stale until matched. A deployed claim inherits the limits of its row.

| Address | Code hash | Verification bundle (own, never a sibling bundle) | Repository match | Live getters read (block) | Proxy / beacon / factory implementation | Notes |
|---------|-----------|---------------------------------------------|------------------|---------------------------|------------------------------------------|-------|
| TBD | TBD | TBD | TBD | TBD | TBD | TBD |
EOF
)"
        ;;
esac

CHAIN="$(printf '%s' "$CHAIN" | tr '[:upper:]' '[:lower:]')"

SKILL_DIR="$(cd "$(dirname "$0")/.." && pwd)"
WORKSPACE="audit-workspace/${PROTOCOL}"

# Resolve aliases from the single chain-config source of truth. Both jq and
# python3 are supported so this stays portable across macOS and Linux.
if command -v jq >/dev/null 2>&1; then
    RESOLVED_CHAIN="$(jq -r --arg requested "$CHAIN" '
        to_entries
        | map(select(.key | startswith("_") | not))
        | map(select(
            (.key == $requested)
            or (((.value.aliases // []) | index($requested)) != null)
        ))
        | if length == 1 then .[0].key else "" end
    ' "$SKILL_DIR/config/chains.json")"
elif command -v python3 >/dev/null 2>&1; then
    RESOLVED_CHAIN="$(python3 - "$SKILL_DIR/config/chains.json" "$CHAIN" <<'PY'
import json
import sys

with open(sys.argv[1], "r", encoding="utf-8") as handle:
    config = json.load(handle)
requested = sys.argv[2]
matches = [
    name for name, value in config.items()
    if not name.startswith("_")
    and (name == requested or requested in value.get("aliases", []))
]
print(matches[0] if len(matches) == 1 else "")
PY
)"
else
    echo "ERROR: jq or python3 is required to resolve chain configuration." >&2
    exit 2
fi

MODEL_SOURCE="chains.json"
if [ -z "$RESOLVED_CHAIN" ]; then
    if [[ ! "$CHAIN" =~ ^[a-z0-9][a-z0-9-]*$ ]]; then
        echo "ERROR: chain must be lowercase kebab-case (letters, digits, hyphens): $CHAIN" >&2
        exit 2
    fi
    if [ -z "$DECLARED_MODEL" ]; then
        echo "ERROR: chain '$CHAIN' has no entry in config/chains.json, so its execution model is not known and is not guessed." >&2
        echo "       Declare it: --model evm if the chain runs EVM bytecode, --model none if no bundled reference (EVM, Solana, Sui, Stellar) fits." >&2
        exit 2
    fi
    MODEL_SOURCE="declared by the auditor (--model $DECLARED_MODEL); no chains.json entry"
else
    CHAIN="$RESOLVED_CHAIN"
fi

# Determine native audit resources from the chain entry itself. EVM chains are
# the entries with a numeric chain_id and an explorer API; non-EVM entries name
# their own metrics/playbook files. Fail closed rather than silently applying
# the wrong chain model: a Sui object-model playbook is not an Aptos playbook.
if [ -z "$RESOLVED_CHAIN" ]; then
    CHAIN_CLASS_INFO="$DECLARED_MODEL"
elif command -v jq >/dev/null 2>&1; then
    CHAIN_CLASS_INFO="$(jq -r --arg chain "$CHAIN" '
        .[$chain]
        | if (.production_supported // true) == false then "unsupported"
          elif (.chain_id | type) == "number" and (.explorer_api | type) == "string" then "evm"
          elif (.metrics_file | type) == "string" and (.playbook_file | type) == "string" then "native\t" + .metrics_file + "\t" + .playbook_file
          else "unsupported" end
    ' "$SKILL_DIR/config/chains.json")"
else
    CHAIN_CLASS_INFO="$(python3 - "$SKILL_DIR/config/chains.json" "$CHAIN" <<'PY'
import json
import sys

with open(sys.argv[1], "r", encoding="utf-8") as handle:
    entry = json.load(handle)[sys.argv[2]]
if entry.get("production_supported", True) is False:
    print("unsupported")
elif isinstance(entry.get("chain_id"), int) and isinstance(entry.get("explorer_api"), str):
    print("evm")
elif isinstance(entry.get("metrics_file"), str) and isinstance(entry.get("playbook_file"), str):
    print("native\t%s\t%s" % (entry["metrics_file"], entry["playbook_file"]))
else:
    print("unsupported")
PY
)"
fi

# A configured chain's model is a fact of its entry. A declaration that
# contradicts it is the mismatch this gate exists to stop, so it is refused
# rather than obeyed; a configured chain with no native reference still needs
# the auditor to say so (--model none) before a workspace exists.
CONFIG_CLASS="${CHAIN_CLASS_INFO%%$'\t'*}"
if [ -n "$RESOLVED_CHAIN" ]; then
    case "$CONFIG_CLASS" in
        evm)
            if [ -n "$DECLARED_MODEL" ] && [ "$DECLARED_MODEL" != "evm" ]; then
                echo "ERROR: chain '$CHAIN' is configured as EVM; --model $DECLARED_MODEL contradicts config/chains.json." >&2
                exit 2
            fi ;;
        native)
            if [ -n "$DECLARED_MODEL" ]; then
                echo "ERROR: chain '$CHAIN' has its own native reference; --model $DECLARED_MODEL contradicts config/chains.json." >&2
                exit 2
            fi ;;
        *)
            if [ "$DECLARED_MODEL" != "none" ]; then
                echo "ERROR: chain '$CHAIN' has no bundled native reference, and another model's playbook is not a substitute." >&2
                echo "       To audit it without one, pass --model none; the workspace records the missing reference as a limitation." >&2
                exit 2
            fi
            CHAIN_CLASS_INFO="none"
            MODEL_SOURCE="chains.json lists no native reference; acknowledged with --model none" ;;
    esac
fi

case "$CHAIN_CLASS_INFO" in
    evm)
        EXEC_MODEL="evm"
        METRICS="metrics-evm.md"; PLAYBOOK="inline in methodology.md"
        METRICS_LINE="$SKILL_DIR/references/$METRICS" ;;
    native*)
        EXEC_MODEL="$CHAIN"
        METRICS="$(printf '%s' "$CHAIN_CLASS_INFO" | cut -f2)"
        PLAYBOOK="$(printf '%s' "$CHAIN_CLASS_INFO" | cut -f3)"
        if [ ! -f "$SKILL_DIR/references/$METRICS" ] || [ ! -f "$SKILL_DIR/references/$PLAYBOOK" ]; then
            echo "ERROR: chain '$CHAIN' names references that are not bundled ($METRICS, $PLAYBOOK)." >&2
            exit 2
        fi
        METRICS_LINE="$SKILL_DIR/references/$METRICS" ;;
    none)
        EXEC_MODEL="none"
        METRICS="none"
        PLAYBOOK="none bundled for this chain; do not substitute another chain's playbook. Chain semantics come from the chain's own primary documentation and source"
        METRICS_LINE="none bundled for this chain; do not substitute another chain's catalog" ;;
    *)
        echo "ERROR: could not determine the execution model of chain '$CHAIN'." >&2
        exit 2 ;;
esac

# What the declaration leaves unverified goes into coverage.md as an open
# assumption, so it reaches the report as a limitation unless it is resolved.
MODEL_ASSUMPTION=""
if [ -z "$RESOLVED_CHAIN" ] && [ "$EXEC_MODEL" = "evm" ]; then
    MODEL_ASSUMPTION="| OA-MODEL | Chain '$CHAIN' was declared EVM by the auditor and has no chains.json entry. Its deviations from Ethereum (opcodes and EVM version, precompiles and system contracts, gas and fee rules, account or transaction types, sequencer or bridge trust) are not established | every claim that relies on Ethereum-equivalent execution | establish each deviation from the chain's own documentation or state, or bound the claim to what was run on this chain | TBD |"
elif [ "$EXEC_MODEL" = "none" ]; then
    MODEL_ASSUMPTION="| OA-MODEL | No bundled native reference for chain '$CHAIN': no playbook and no known-pattern catalog were available, and none from another execution model was applied | recall over the whole scope (confirmed findings rest on their own evidence) | state in the report that discovery had no chain-native catalog to cross-check against; cite the primary chain documentation each semantic claim relies on | yes |"
fi

# An existing workspace is bound to one canonical chain. Refuse to rewrite only
# the README while leaving chain-specific scope and artifacts behind.
if [ -f "$WORKSPACE/README.md" ]; then
    EXISTING_README_CHAIN="$(sed -n 's/^# Audit Workspace: .* (\([^)]*\))$/\1/p' "$WORKSPACE/README.md" | head -1)"
    if [ -z "$EXISTING_README_CHAIN" ]; then
        echo "ERROR: $WORKSPACE/README.md has no parseable chain binding; refusing partial reinitialization." >&2
        exit 2
    fi
    if [ "$EXISTING_README_CHAIN" != "$CHAIN" ]; then
        echo "ERROR: $WORKSPACE/README.md targets '$EXISTING_README_CHAIN'; refusing to reinitialize it as '$CHAIN'." >&2
        exit 2
    fi
fi
if [ -f "$WORKSPACE/scope.md" ]; then
    EXISTING_CHAIN_COUNT="$(awk -F '|' '
        function trim(value) {
            sub(/^[ \t]+/, "", value)
            sub(/[ \t]+$/, "", value)
            return value
        }
        trim($2) == "Chain" { count++ }
        END { print count + 0 }
    ' "$WORKSPACE/scope.md")"
    EXISTING_CHAIN="$(awk -F '|' '
        function trim(value) {
            sub(/^[ \t]+/, "", value)
            sub(/[ \t]+$/, "", value)
            return value
        }
        trim($2) == "Chain" { print trim($3); exit }
    ' "$WORKSPACE/scope.md")"
    if [ "$EXISTING_CHAIN_COUNT" -ne 1 ] || [ -z "$EXISTING_CHAIN" ]; then
        echo "ERROR: $WORKSPACE/scope.md must contain exactly one parseable Chain binding; refusing partial reinitialization." >&2
        exit 2
    fi
    if [ "$EXISTING_CHAIN" != "$CHAIN" ]; then
        echo "ERROR: $WORKSPACE already targets '$EXISTING_CHAIN'; refusing to reinitialize it as '$CHAIN'." >&2
        exit 2
    fi
fi

# Mutate the filesystem only after protocol, alias, support, and split-brain
# checks have passed. Unsupported input must not leave a partial workspace.
mkdir -p "$WORKSPACE"/{contracts,poc,evidence,tmp,reports,atlas,triage,agents}
mkdir -p "$WORKSPACE/triage"/{candidates,reproducers,validation}
mkdir -p audits

# Write a workspace README that points at the right references
[ -f "$WORKSPACE/README.md" ] || cat > "$WORKSPACE/README.md" <<EOF
# Audit Workspace: $PROTOCOL ($CHAIN)

Created: $(date -u +%Y-%m-%dT%H:%M:%SZ)
Profile: $PROFILE — $PROFILE_NOTE

## References (read these first)
- Methodology (chain-agnostic): $SKILL_DIR/references/methodology.md
- Candidate triage and validation: $SKILL_DIR/references/triage.md
- Execution model: $EXEC_MODEL — $MODEL_SOURCE
- Native playbook: $PLAYBOOK
- Chain metrics: $METRICS_LINE

## Layout
- contracts/       — fetched source
- evidence/        — proofs, traces, analyses, tool output, on-chain data, and other verification artifacts
- poc/             — optional executable PoCs/tests and logs
- tmp/             — retained audit-relevant raw/intermediate data; never auto-clean solely because it is temporary
- reports/         — default internal reference report plus explicitly requested external reports/revisions
- target-lock.md   — target identity + T-NN artifact manifest used by evidence records (digests optional internally)
- scope.md         — Phase 0: pinned scope, revision, deployment, build profile, exclusions
- orientation.md   — optional target-model scaffold or links to equivalent semantic evidence
- atlas/           — optional reachability-scaffold output
- model.md         — optional invariant/state/trust scaffold or links to equivalent evidence
- triage/          — candidate registry, known-issue ledger, verification manifests, independent validation
- agents/          — every sub-agent's final report, verbatim, saved before it is reconciled
- findings.md      — evidence-closed, independently validated findings; human sign-off is added before reporting
- coverage.md      — closure ledger; every open row is a reported limitation

Default internal reference report → reports/$PROTOCOL-$CHAIN-{REPORT-DATE}.md
Optional external report source → reports/$PROTOCOL-$CHAIN-{REPORT-DATE}-external.md
Optional external delivery copy → ../../audits/$PROTOCOL-$CHAIN-{REPORT-DATE}.md

## Data Retention
- Keep all audit-related inputs, intermediate results, and final artifacts in this workspace.
- Preserve relevant tmp/ data that informed discovery, falsification, verification, coverage, remediation, or reporting.
- Do not automatically clean or prune workspace data. Delete it only on explicit user instruction after checking dependencies.
- Generate one internal reference report by default after closure.
- Generate the professional external-format report only on an explicit external/client/public report request; public release still requires explicit authorization.
- Keep every editable report source under reports/; files outside this workspace are delivery copies.
- Before changing an approved, delivered, or published external report, preserve its versioned source and digest under reports/; routine internal drafts need no duplicate copy.
EOF

# Initialize stable phase artifacts so later phases update rather than improvise formats.
[ -f "$WORKSPACE/scope.md" ] || cat > "$WORKSPACE/scope.md" <<EOF
# Scope — Phase 0

## Target Identity

| Field | Value |
|-------|-------|
| Protocol | $PROTOCOL |
| Chain | $CHAIN |
| Source repository / package | TBD |
| Source revision | TBD |
| Deployment / program / package IDs | $DEPLOY_ID_VALUE |
| Deployed bytecode / package hash | $DEPLOY_HASH_VALUE |
| Production build/profile or target-identity procedure | TBD |
| Compiler / toolchain | TBD |
| Configuration / state anchor | TBD |
$BASELINE_BLOCK

## In Scope

<!-- List exact files, contracts/programs/packages, deployments, integrations, and economic flows. -->

## Out of Scope

<!-- List explicit exclusions and why. -->

## Narrow Work Units

| ID | Attack surface / invariant | Owner | Status | Evidence / candidate links |
|----|----------------------------|-------|--------|----------------------------|
EOF

[ -f "$WORKSPACE/target-lock.md" ] || cat > "$WORKSPACE/target-lock.md" <<EOF
# Target Lock

> Canonical immutable identity used by candidates, verification manifests,
> validations, and findings. Complete this after target acquisition. If any
> identity field or target artifact changes, re-check every linked claim.
> SHA-256 digests below are optional for internal review and required under
> triage-check.sh --strict-hashes; a recorded digest is always verified, so
> refresh it deliberately rather than bulk-replacing it.

## Target Identity

| Field | Value |
|-------|-------|
| Protocol | $PROTOCOL |
| Chain | $CHAIN |
| Source repository / package | TBD |
| Source revision | TBD |
| Deployment / program / package IDs | $DEPLOY_ID_VALUE |
| Deployed bytecode / package hash | $DEPLOY_HASH_VALUE |
| Production build/profile or target-identity procedure | TBD |
| Compiler / toolchain | TBD |
| Configuration / state anchor | TBD |

## Target Artifact Manifest

> List every workspace artifact relied on to identify or analyze the scoped
> target. Paths are workspace-relative regular files under contracts/ and are
> resolved mechanically. Roles explain source/build/bytecode/config significance
> and prevent arbitrary files from being mistaken for target units. For deployed
> claims, use chain-native deployment IDs and retain primary chain/build evidence
> that proves their semantic association. Put a 64-hex SHA-256 in the digest
> column when the engagement needs integrity binding, or leave it N/A; a
> recorded digest is verified against the file.

| Target ID | Workspace path | SHA-256 | Role / scope significance |
|-----------|----------------|---------|---------------------------|
| T-01 | TBD | N/A | TBD |
$RECON_BLOCK
EOF

[ -f "$WORKSPACE/orientation.md" ] || cat > "$WORKSPACE/orientation.md" <<'EOF'
# Orientation — Phase 2

## O.1 Protocol Summary

## O.2 Value-Flow Diagram

## O.3 Storage Glossary
| Variable | Type | Meaning | Writers | Readers / sink implications |
|----------|------|---------|---------|-----------------------------|

## O.4 Pre-Read Red Flags
| Signal | Location | Follow-up lens | Status |
|--------|----------|----------------|--------|
EOF

[ -f "$WORKSPACE/model.md" ] || cat > "$WORKSPACE/model.md" <<'EOF'
# Model — Phase 4 Outputs

## Invariants
| ID | Statement | Class | Test method | Status / evidence |
|----|-----------|-------|-------------|-------------------|

## State Machines
<!-- For each lifecycle object: full from/to matrix, W-NN reference, guard, terminal markers. -->

## Trust Boundaries
| Entity | Compromise | Liveness | Lie | Slow | Mitigation / residual risk |
|--------|------------|----------|-----|------|----------------------------|
EOF
if [ "$PROFILE" = "design" ] && ! grep -Fq '## Actor Outcomes' "$WORKSPACE/model.md"; then
    cat >> "$WORKSPACE/model.md" <<'EOF'

## Actor Outcomes (design review)

> The evidence of a design review is a numeric simulation of each actor's
> outcome under the intended flow, not a code PoC. One row per actor and case;
> a row where an actor gains at another's expense without any defect in the
> mechanics is a J-lens candidate. Keep the simulation (script or spreadsheet)
> under evidence/ and cite it per row.

| Actor | Case (normal / stressed / default) | Intended flow | Outcome (numeric) | Gains at whose expense | Evidence |
|-------|------------------------------------|---------------|-------------------|------------------------|----------|
| early entrant | normal | TBD | TBD | TBD | TBD |
| late entrant | normal | TBD | TBD | TBD | TBD |
| first mover out | stressed | TBD | TBD | TBD | TBD |
| exiting LP | default | TBD | TBD | TBD | TBD |
| keeper | normal | TBD | TBD | TBD | TBD |
| liquidator | stressed | TBD | TBD | TBD | TBD |
EOF
fi

[ -f "$WORKSPACE/triage/candidates.md" ] || cat > "$WORKSPACE/triage/candidates.md" <<'EOF'
# Candidate Registry — Generated Index

> Generated from `triage/candidates/C-NN.md` by `triage-index.sh`. Do not edit this table manually; claim work by creating/updating the per-candidate file, then regenerate.

| ID | Target / threat actor and entry | Invariant / mechanism | Impact criterion / falsification | Verification manifest | Dedup key | Owner | Status |
|----|-------------------------|-----------------------|----------------------------------|-----------------------|-----------|-------|--------|
EOF

[ -f "$WORKSPACE/triage/candidates/_template.md" ] || cat > "$WORKSPACE/triage/candidates/_template.md" <<'EOF'
# C-NN — Candidate Title

<!-- Format rules the checker enforces (run triage-check.sh --lint early):
     every field is ONE line "- Field: value"; a bare "- Field:" with a list
     below parses as empty. TBD, N/A, none and <placeholders> count as unfilled
     where a value is required. Target identity is stated once, in
     target-lock.md: Target revision, Deployment / package / program and
     Production build / configuration either say target-lock.md or repeat the
     locked value exactly. Status is one of PROPOSED, HUNTING, REPRODUCED,
     INDEPENDENTLY-VALIDATED, HUMAN-ACCEPTED, REJECTED, DUPLICATE, OUT-OF-SCOPE,
     INCONCLUSIVE. -->

- Candidate ID: C-NN
- Target artifact IDs: T-NN <!-- comma-separated with no spaces, e.g. T-01,T-02; each must exist in target-lock.md -->
- Target lock SHA-256: N/A <!-- optional integrity binding; a recorded digest must match target-lock.md -->
- Target component: TBD
- Target revision: target-lock.md
- Deployment / package / program: target-lock.md
- Production build / configuration: target-lock.md
- Threat actor / entry: TBD
- Required actor capabilities: TBD
- Invariant: TBD
- Mechanism and reachability evidence: TBD
- Claimed impact / success criterion: TBD
- Falsification / control: TBD
- Siblings checked: N/A <!-- other entry points, adapters, markets or mirror operations checked for the same pattern and the result for each -->
- Verification manifest: triage/reproducers/C-NN.md
- Dedup key: TBD <!-- root-cause|invariant|sink, three non-empty segments, e.g. missing-check|asset-conservation|withdrawal -->
- Known-issue search: TBD <!-- which sources were searched and what they returned: this engagement's ledger and candidates; spec-recorded accepted risks; prior audits (scope sections, docs-site /audits); GitHub Security Advisories, vendor blog, security.txt, Immunefi; web search for post-mortem/exploit/advisory (24 months); lockfile vs patch date; deployed vs fixed version -->
- Producer: TBD
- Producer context / timestamp: TBD
- Source and verification artifact hashes: N/A <!-- optional; required under --strict-hashes -->
- Cost versus impact: TBD <!-- end with an explicit "reaches loss of funds/assets: yes|no" -->
- Potential severity / materiality: TBD / MATERIAL <!-- engagement taxonomy label / MATERIAL or NON-MATERIAL -->
- Coverage limitation: TBD <!-- N/A unless INCONCLUSIVE; then cite coverage.md row -->
- Canonical candidate / finding: TBD <!-- N/A unless DUPLICATE; then cite C-NN/F-NN -->
- Status: PROPOSED
- Disposition reason / evidence: TBD
EOF

[ -f "$WORKSPACE/triage/known-issues.md" ] || cat > "$WORKSPACE/triage/known-issues.md" <<'EOF'
# Known Issues and Deduplication Ledger

| Dedup key (root-cause\|invariant\|sink) | Status | Canonical candidate/finding/advisory | Affected variants | Evidence / notes |
|------------------------------------------|--------|--------------------------------------|-------------------|------------------|
EOF

[ -f "$WORKSPACE/triage/reproducers/_template.md" ] || cat > "$WORKSPACE/triage/reproducers/_template.md" <<'EOF'
# Verification Manifest — C-NN

> `triage/reproducers/` is the stable directory name for independently reviewable
> evidence packages. The method may be a PoC, trace, fork/snapshot replay, formal
> proof, source-level proof, differential test, historical transaction, or any
> other method that supports the exact claim.
>
> When the evidence is executable, `Rerun command` is one shell line that
> reproduces it from the workspace root on a clean checkout (include the build
> step it needs); `$AUDIT_WORKSPACE` is the workspace and
> `$AUDIT_SOURCE` a checkout of the source at the locked revision. `Rerun
> expected output` is a text the run must print (for example the passing test
> line). `triage-check.sh --run-poc` runs it and fails when it does not
> reproduce. Leave both `N/A` when the evidence is a review or proof procedure.

- Candidate: C-NN
- Target artifact IDs:
- Target lock SHA-256: N/A <!-- optional integrity binding; verified when recorded -->
- Target/source revision and artifact hash: target-lock.md
- Production build/profile or target-identity procedure: target-lock.md
- Chain, deployment/configuration, dependencies: target-lock.md <!-- add after it only what this evidence changes or adds, e.g. a mocked dependency -->
- Evidence verdict: <!-- CONFIRMED-DEPLOYED / CONFIRMED-RECONSTRUCTION / CONFIRMED-LOGIC -->
- Target fidelity: <!-- DEPLOYED / RECONSTRUCTION / LOGIC -->
- Target fidelity basis:
- State anchor kind: <!-- BLOCK / SLOT / TRANSACTION / OBJECT-VERSIONS / STATE-ROOT / SNAPSHOT / DEPLOYMENT-VERSION / SOURCE-REVISION / PRE-DEPLOYMENT / OTHER-PINNED -->
- State anchor value: <!-- BLOCK/SLOT: a bare positive integer; TRANSACTION: the hash; SOURCE-REVISION/PRE-DEPLOYMENT: the commit; never latest/head -->
- Producer context and evidence revision:
- Toolchain/OS versions:
- Actor initial conditions and capital/capability acquisition:
- Preconditions checked:
- Action sequence or proof derivation:
- Evidence method:
- Primary verification artifact path: <!-- one workspace-relative path to a retained non-empty file (e.g. poc/C-NN.t.sol); no annotations after it -->
- Primary verification artifact SHA-256: N/A <!-- optional; the artifact itself must resolve -->
- Exact command or review procedure:
- Rerun command: N/A
- Rerun expected output: N/A
- Claimed impact / success criterion:
- Primary evidence path: <!-- one workspace-relative path (e.g. evidence/C-NN-poc.log) -->
- Primary evidence SHA-256: N/A <!-- optional; the artifact itself must resolve -->
- Falsification / control procedure and expected discriminator:
- Falsification / control evidence path: <!-- one workspace-relative path; may equal the primary evidence path when that file holds the control run -->
- Falsification / control evidence SHA-256: N/A <!-- optional; the artifact itself must resolve -->
- Production-state deviations:
- Repeatability / proof-review result:
EOF

[ -f "$WORKSPACE/triage/validation/_template.md" ] || cat > "$WORKSPACE/triage/validation/_template.md" <<'EOF'
# Independent Validation — C-NN

> The validator must differ from the producer and independently challenge the
> claim against pinned artifacts. They may reproduce the producer's procedure,
> use a different sound method, or do both; record the method selected.
> An additional agent may write a PoC, query pinned on-chain state, or use another
> sound check. Different model/session identity alone is not independent review.
> Keep reviewer evidence separate from producer artifacts. Human decisions are
> added after review, for the final findings, not for routine verification steps.

- Candidate: C-NN
- Target artifact IDs: T-NN
- Target lock SHA-256: N/A <!-- optional integrity binding; verified when recorded -->
- Validator: TBD <!-- must differ from the candidate's Producer -->
- Validator context / timestamp: TBD
- Independent from producer: TBD <!-- yes only when a separate reviewer did this work; if none exists, leave the candidate REPRODUCED and this record pending -->
- Independent verification procedure: TBD
- Target identity / production configuration: TBD <!-- target-lock.md once you have checked the lock yourself, plus anything your check ran differently -->
- Independent verification result: TBD <!-- start with PASS or CONFIRMED, then the evidence; a comma or dash after the word is fine -->
- Evidence verdict: TBD <!-- must match the verification manifest -->
- Target fidelity verdict: TBD <!-- start with PASS or CONFIRMED; deployed/reconstruction/logic basis -->
- Actor/reachability verdict: TBD <!-- start with PASS or CONFIRMED — threat-model-valid actor/entry and capabilities -->
- Impossible-state review: TBD <!-- start with PASS or CONFIRMED — no unreachable state or hidden privilege -->
- Impact criterion and falsification result: TBD <!-- start with PASS or CONFIRMED — consequence established; method-appropriate falsification addressed -->
- Dedup disposition: TBD <!-- start with NOVEL, UNIQUE, or VARIANT-OF C-NN/F-NN -->
- Actor cost versus impact: TBD
- Recommendation: TBD <!-- start with INDEPENDENTLY-VALIDATED or ACCEPT; otherwise REJECTED / DUPLICATE / OUT-OF-SCOPE / INCONCLUSIVE -->
- Decision reason: TBD
- Validation evidence path: TBD <!-- one workspace-relative path to a retained non-empty file -->
- Validation evidence SHA-256: N/A <!-- optional; the artifact itself must resolve -->
- Human decision / acceptor / date: TBD <!-- report gate, not the findings gate: ACCEPTED / human name or role / YYYY-MM-DD -->
EOF

[ -f "$WORKSPACE/findings.md" ] || cat > "$WORKSPACE/findings.md" <<'EOF'
# Findings — Phases 8-10

> Evidence-closed, independently validated findings only. Proof admits a finding
> here; human sign-off is added before any report is issued. All hypotheses and
> non-validated dispositions stay in `triage/candidates.md`.
>
> Format the checker enforces: each finding is a level-2 section `## F-NN`
> (deeper headings are not parsed) with one-line `- Field: value` entries; the
> candidate, dedup key, target artifact IDs and verdicts must match the linked
> `triage/` records exactly. Run `triage-check.sh --lint` after adding one.
> Pre-deployment and design profiles: `Current deployment: not deployed`,
> `Deployment/state anchor: NOT APPLICABLE - pre-deployment at <revision>`,
> `Evidence verdict: CONFIRMED-LOGIC` (say whether mocks or a fork were used).

## Format

Each finding:
- ID: F-NN
- Candidate ID / dedup key: C-NN / <root-cause|invariant|sink>
- Target lock SHA-256: <exact target-lock.md digest, or N/A — optional unless --strict-hashes>
- Target artifact IDs: T-NN
- Discovery context / classification: <optional A-J lens, tool/query, manual/formal analysis, incident trace, or other useful label>
- Target locator: <source line, bytecode range, instruction, transaction, object version, model obligation, or other exact locator>
- Reachability chain / evidence: <entry sequence → effect, with code/model/evidence refs>
- Mechanism: <evidence-backed mechanism, state transition, or violated proof obligation>
- Siblings checked: <sibling functions/adapters/markets checked for the same pattern and their results, or none — retester checks the fix reached each>
- Invariant violated: <explicit safety/economic property; model.md ID when used>
- Original severity: <engagement or bug-bounty taxonomy label; Critical/High require an asset-loss consequence; never rewrite because of remediation>
- Current remediation status: Open / Fixed - Verified / Partially Fixed / Acknowledged / Risk Accepted / Not Yet Retested
- Current deployment: confirmed exploitable / conditionally exposed / plausibly exposed / not exposed at pinned state / not deployed / unknown <!-- confirmed/conditional/plausible/not-exposed state claims require CONFIRMED-DEPLOYED evidence -->
- Deployment/state anchor: <network + deployment ID + immutable block/slot/checkpoint/object version, or NOT ASSESSED with reason>
- Evidence verdict: CONFIRMED-DEPLOYED / CONFIRMED-RECONSTRUCTION / CONFIRMED-LOGIC
- Verification evidence: triage/reproducers/C-NN.md
- Independent validation: triage/validation/C-NN.md
- Cost versus impact: <attacker prerequisites/cost versus user/protocol impact; state explicitly whether the claim reaches loss of funds/assets>
- Human decision: ACCEPTED / <human acceptor> / YYYY-MM-DD <!-- report gate; required before any report is issued (triage-check.sh --report) -->
- Client response: <exact response or concise faithful summary + retained source reference/date, or NOT PROVIDED with date>
- Remediation baseline: <for Fixed - Verified: revision=TYPE:IMMUTABLE_ID; manifest=WORKSPACE_RELATIVE_PATH[; sha256=64HEX], otherwise NOT PROVIDED with reason>
- Retest: <for Fixed - Verified: reviewer=IDENTITY; date=YYYY-MM-DD; method=UNRESTRICTED_DESCRIPTION; evidence=WORKSPACE_RELATIVE_PATH[; sha256=64HEX]; result=POSITIVE_MECHANISM_OR_PROPERTY_CLOSURE, otherwise NOT YET RETESTED with reason>
- Residual risk: <bounded remaining risk, or NO RESIDUAL RISK IDENTIFIED within stated retest scope>
- Disclosure handling: <classification/embargo/redaction decision + owner/date, or NOT DECIDED>

## Findings

EOF

COVERAGE_IS_NEW=1
[ -f "$WORKSPACE/coverage.md" ] && COVERAGE_IS_NEW=0
[ -f "$WORKSPACE/coverage.md" ] || cat > "$WORKSPACE/coverage.md" <<'EOF'
# Coverage & Closure

> Update continuously. Objective artifact counts are reconciled mechanically.
> Security coverage is method-defined: record the obligations/surfaces actually
> selected, the method/evidence, and residual blind spots. `PARTIAL` or `OPEN` is
> a limitation, never a pass. Do not invent Atlas/lens rows for methods not used.
> A COVERED row names what its evidence ran against (mock, fork or deployed
> state); a third-party surface exercised only on the project's own stand-ins
> is PARTIAL, with the missing source comparison or fork check as limitation.
> Before a verdict, reconcile the rows against the scope's state-changing
> external entries: an entry no row examined is named as unexamined and its
> surface is PARTIAL.
> A COVERED row points at what a reviewer can open or re-run for the no-issue
> part of the surface: a test and its log, an evidence or agents/ path, or a
> file:line derivation. IDs of defects found are not that evidence, and neither
> is "code reading" or a bare source filename on its own. Do not write filler
> tests on clean logic solely to avoid PARTIAL: reuse existing suite logs or
> file:line derivations, and reserve PARTIAL for honestly unrun surfaces. A
> deployment or operations script counts as covered only once it has been run
> (fork, local network or dry run against the target configuration); a
> third-party integration, only once exercised against the protocol itself.
> Read but not run: PARTIAL.
> Coverage rules: 2026-12 (the checker enforces the lines above and the
> Operational Flows, Entry Reconciliation, Leads and Carried From Prior Reviews
> tables; keep this line)
> Keep the two `##` headings below verbatim; the final gate requires numeric
> counts that reconcile to the workspace (Reviewed + Open = Expected) and does
> not accept none, N/A or TBD in any cell.

## Objective Artifact Reconciliation

| Artifact class | Expected | Reviewed / resolved | Open | Evidence |
|----------------|----------|---------------------|------|----------|
| In-scope target artifacts | ? | 0 | ? | scope manifest / pinned target identity |
| Candidates dispositioned | ? | 0 | ? | triage/candidates.md |
| Candidates with verification evidence | ? | 0 | ? | triage/reproducers/ + evidence/proof artifacts |
| Independent validations | ? | 0 | ? | triage/validation/ |
| Material candidate verdicts | ? | 0 | ? | candidate closure class + triage evidence |
| Findings recorded | ? | 0 | ? | findings.md |

## Method-Defined Security Coverage

> Status is `COVERED`, `PARTIAL`, `OPEN`, `EXCLUDED`, or `NOT-APPLICABLE`.
> Add any number of rows. A row may represent properties, entries/effects,
> transitions, query sets, proof obligations, state regions, transactions,
> economic assumptions, or another unit appropriate to the selected method.

| Coverage obligation / surface | Status | Evidence / method | Residual blind spots / limitation |
|-------------------------------|--------|-------------------|------------------------------------|
| TBD | OPEN | TBD | TBD |

## Operational Flows

> One row per operation that completes in several transactions which no call
> links, because a bot, a keeper, an operator following a runbook or a user
> issues each step (rebalance, deleverage, settlement, migration, write-off,
> emergency exit). Sources: the spec, the runbooks, the bot code. COVERED means
> one reviewer followed the flow end to end and examined, between each pair of
> consecutive steps, who else can act on the state left there and what the next
> step assumes. Steps each checked only inside their own surface: PARTIAL. A
> target with no such operation keeps one NOT-APPLICABLE row with the reason.

| Flow (spec or runbook ID) | Steps (actor -> contract.function -> state left behind) | Status | Owner and evidence | Residual blind spots / limitation |
|---------------------------|----------------------------------------------------------|--------|--------------------|------------------------------------|
| TBD | TBD | OPEN | TBD | TBD |

## Entry Reconciliation

> Coverage against a list the audit did not choose: the scope's state-changing
> external entries. `entry-inventory.sh <source> <workspace>` writes
> entries.txt and prints these rows; the checker then requires every listed
> entry to have a row here. Status is `EXAMINED` (name the coverage row or
> candidate whose evidence examined it), `UNEXAMINED` (say why), `EXCLUDED`
> (out of scope, with the scope reason) or `NOT-APPLICABLE`. A `Contract.*` or
> `module::*` row accounts for a whole group treated alike. While any entry is
> UNEXAMINED, some coverage row above is PARTIAL or OPEN. A design review with
> no code keeps one NOT-APPLICABLE row with the reason.

| Entry (contract.function / instruction) | Status | Coverage row, or why not examined |
|------------------------------------------|--------|------------------------------------|
| TBD | UNEXAMINED | TBD |

## Leads

> One row per lead any agent reported (hunters, validators, retesters, the
> main auditor): an observed discrepancy with a locator that is not yet a
> candidate. Copy them from the retained agent reports in agents/. A final
> report needs a disposition on every row: PROMOTED C-NN, CLOSED (with the
> evidence that resolves it), JOINED (with the task it went to), DUPLICATE,
> or LIMITATION (carried into the report). OPEN is allowed while the audit
> runs. No lead at all: one NOT-APPLICABLE row saying so.

| ID | Observation and locator | Raised by | Disposition | Evidence or reason |
|----|-------------------------|-----------|-------------|--------------------|
| TBD | TBD | TBD | OPEN | TBD |

## Carried From Prior Reviews

> Every PARTIAL or OPEN row, residual blind spot, open assumption and lead not
> closed by an earlier review of this target is work for this one, whatever
> its profile: one row each, with CLOSED (and the evidence), FINDING F-NN,
> STILL-OPEN (reported again as a limitation) or NOT-APPLICABLE (the code is
> gone). A first review of the target keeps one NOT-APPLICABLE row saying so.

| Item (prior workspace and row) | Kind | Disposition | Evidence or reason |
|--------------------------------|------|-------------|--------------------|
| TBD | TBD | STILL-OPEN | TBD |

## Candidate Limitations

> Every INCONCLUSIVE candidate has exactly one row. Candidates classified
> `MATERIAL` require report verdict `INCOMPLETE`; `NON-MATERIAL` limitations still
> need an explicit report verdict. Severity label vocabulary is engagement-defined.

| Candidate | Severity / materiality | Status | Blocker / open proof obligation | Required next step | Report verdict |
|-----------|------------------------|--------|---------------------------------|--------------------|----------------|

## Open Assumptions and Blocked Checks

| ID | Question / blocker | Affected scope or funds | Required next step | Reported as limitation? |
|----|--------------------|-------------------------|--------------------|-------------------------|
EOF
if [ "$COVERAGE_IS_NEW" -eq 1 ] && [ -n "$MODEL_ASSUMPTION" ]; then
    printf '%s\n' "$MODEL_ASSUMPTION" >> "$WORKSPACE/coverage.md"
fi
if [ "$PROFILE" = "delta" ] && ! grep -Fq '## Reconciled Changes From the Prior Review Baseline' "$WORKSPACE/coverage.md"; then
    cat >> "$WORKSPACE/coverage.md" <<'EOF'

## Reconciled Changes From the Prior Review Baseline

> One row per changed surface in the diff range (scope.md Baseline), plus one
> row for "unchanged code" with status EXCLUDED naming the prior report. A
> changed surface is COVERED only when its transitive callers, shared storage,
> invariants reading changed state and external assumptions were re-examined.

| Surface | Change kind (parameter / new feature / logic) | Re-audit status | Evidence | Remaining limitation |
|---------|-----------------------------------------------|-----------------|----------|----------------------|
| TBD | TBD | OPEN | TBD | TBD |
| Unchanged code | none | EXCLUDED - covered by <prior report> | prior workspace report | only re-entered transitively from the delta |

## Missed by the Prior Review

> One row per defect found since the prior review in a surface it marked
> COVERED, whoever found it. Delete the placeholder row when there is none.

| Defect | Surface | Prior status and evidence grade | Why it was missed (stand-in fidelity / scope / lens / evidence grade) | Fed back to (brief line, catalog row, or this workspace only) |
|--------|---------|---------------------------------|------------------------------------------------------------------------|----------------------------------------------------------------|
| TBD | TBD | TBD | TBD | TBD |
EOF
fi

echo "[ok] Workspace initialized at $WORKSPACE (profile: $PROFILE)"
echo "[ok] Chain: $CHAIN → playbook: $PLAYBOOK → metrics: $METRICS"
echo "[next] Phase 1: fetch source into $WORKSPACE/contracts/"
