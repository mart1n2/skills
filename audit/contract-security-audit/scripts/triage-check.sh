#!/usr/bin/env bash
# Validate the contract-security-audit triage contract.
# Portable across Apple Bash 3.2 and Linux Bash; invoke explicitly with bash.
#
# Gates:
#   (default)        findings gate — evidence, independent validation, closure.
#                    Integrity digests are optional; a recorded digest must match.
#   --report         report gate — additionally require human sign-off on every
#                    recorded finding. Run before issuing any report.
#   --strict-hashes  additionally require every integrity digest (target lock,
#                    target artifacts, evidence, remediation/retest). Use for
#                    client/public delivery, moving baselines, shared workspaces.
#   --lint           record-format check while the audit is still open: field
#                    grammar, status vocabulary, cross-file consistency of each
#                    candidate/manifest/validation/finding. Skips the closure
#                    checks that only make sense at the end (terminal
#                    dispositions, identity reconciliation, coverage counts).
#                    Run it as soon as a record is written, before the final
#                    gate. --bootstrap is the same mode on an empty workspace.
#   --run-poc        additionally re-run every 'Rerun command' recorded in a
#                    verification manifest and compare the result with the
#                    claim: exit status 0 and, when recorded, the 'Rerun
#                    expected output' text. Commands run from the workspace
#                    root with AUDIT_WORKSPACE and AUDIT_SOURCE exported
#                    (--source <dir>, default <workspace>/contracts). Logs go
#                    to tmp/run-poc/<UTC run id>/. This executes commands
#                    written in the workspace: use it only on a workspace you
#                    produced or have read.
#
# Target identity is stated once, in target-lock.md. A candidate, manifest or
# validation record may repeat a locked value or refer to 'target-lock.md'.
#
# Every error names the file and field, and most carry a "hint:" with the
# accepted form, so a record can be fixed without reading this script.

set -euo pipefail

MODE="final"
REQUIRE_SIGNOFF=0
STRICT_HASHES=0
RUN_POC=0
POC_SOURCE=""
USAGE='Usage: triage-check.sh [--lint|--bootstrap] [--report] [--strict-hashes] [--run-poc [--source <dir>]] <audit-workspace/protocol>'
while [ "$#" -gt 0 ]; do
    case "$1" in
        --bootstrap|--lint) MODE="lint"; shift ;;
        --report) REQUIRE_SIGNOFF=1; shift ;;
        --strict-hashes) STRICT_HASHES=1; shift ;;
        --run-poc) RUN_POC=1; shift ;;
        --source) POC_SOURCE="${2:?--source needs a directory}"; shift 2 ;;
        --) shift; break ;;
        -*) printf 'ERROR: unknown option %s\n' "$1" >&2
            printf '%s\n' "$USAGE" >&2
            exit 2 ;;
        *) break ;;
    esac
done
WORKSPACE="${1:?$USAGE}"

failures=0
TMP_CHECK="$(mktemp -d "${TMPDIR:-/tmp}/contract-audit-triage.XXXXXX")"
trap 'rm -rf "$TMP_CHECK"' EXIT HUP INT TERM
ACCEPTED_KEYS="$TMP_CHECK/accepted-keys.tsv"
: > "$ACCEPTED_KEYS"

fail() {
    printf 'ERROR: %s\n' "$*" >&2
    failures=$((failures + 1))
}

# Identity lives in target-lock.md. A record satisfies an identity check by
# repeating the locked value or by referring to the lock.
refers_to_lock() {
    case "$1" in
        *target-lock.md*) return 0 ;;
    esac
    return 1
}

# Common fix hints, kept in one place so messages stay consistent.
HINT_LOCK_REF="hint: write 'target-lock.md' to refer to the locked identity, or repeat the locked value exactly"
HINT_ONE_LINE="hint: write the value on the same line as '- Field:'; a bare header with an indented list below parses as empty, and an angle-bracket placeholder such as <value> counts as unfilled"
HINT_PATH="hint: one workspace-relative path to a retained non-empty file, with no annotations after it"
HINT_DEDUP="hint: three non-empty segments separated by '|', for example missing-check|asset-conservation|withdrawal"
HINT_VERDICT="hint: start the value with PASS or CONFIRMED, then the evidence (a comma or dash after the word is fine)"
HINT_INDEPENDENT="hint: this field states a fact about who reviewed the claim; when no separate reviewer exists, keep the candidate REPRODUCED and this record pending rather than writing yes"
HINT_HEADING="hint: each finding is a level-2 section '## F-NN' followed by one-line '- Field: value' entries"

# Field lookups are pure bash (no awk/grep forks): the checker runs hundreds of
# them per record and the suite runs the checker a hundred times, so each
# forked process costs minutes on CI runners. get_field sets FIELD_VALUE (first
# occurrence, leading whitespace stripped) and FIELD_COUNT; field_value is the
# command-substitution wrapper kept for call sites that need a string.
get_field() {
    local gf_file="$1" gf_prefix="- $2:" gf_line
    FIELD_VALUE=""
    FIELD_COUNT=0
    [ -f "$gf_file" ] || return 0
    while IFS= read -r gf_line || [ -n "$gf_line" ]; do
        case "$gf_line" in
            "$gf_prefix"*)
                if [ "$FIELD_COUNT" -eq 0 ]; then
                    FIELD_VALUE="${gf_line#"$gf_prefix"}"
                    FIELD_VALUE="${FIELD_VALUE#"${FIELD_VALUE%%[![:space:]]*}"}"
                fi
                FIELD_COUNT=$((FIELD_COUNT + 1))
                ;;
        esac
    done < "$gf_file"
}

field_value() {
    get_field "$1" "$2"
    printf '%s\n' "$FIELD_VALUE"
}

field_count() {
    get_field "$1" "$2"
    printf '%s\n' "$FIELD_COUNT"
}

table_field_value() {
    file="$1"
    field="$2"
    awk -F '|' -v wanted="$field" '
        function trim(value) {
            sub(/^[ \t]+/, "", value)
            sub(/[ \t]+$/, "", value)
            return value
        }
        trim($2) == wanted { print trim($3); exit }
    ' "$file"
}

# A placeholder is a template token like <value>; a comparison such as "x <= y"
# or "amount < 1e18" is ordinary text and must not be rejected.
PLACEHOLDER_RE='<[A-Za-z][^<>]*>'
is_unset() {
    value="$1"
    case "$value" in
        ""|'?'|none|NONE|TBD|tbd|TBD\ *|tbd\ *|unknown|UNKNOWN|unknown\ *|UNKNOWN\ *|C-NN) return 0 ;;
    esac
    [[ "$value" =~ $PLACEHOLDER_RE ]]
}

is_non_substantive() {
    value="$1"
    case "$value" in
        N/A|n/a|NA|na|none|NONE|'?') return 0 ;;
        *) return 1 ;;
    esac
}

require_field() {
    file="$1"
    field="$2"
    get_field "$file" "$field"
    if [ "$FIELD_COUNT" -ne 1 ]; then
        fail "$file: field '$field' must appear exactly once (found $FIELD_COUNT); hint: exactly one line starting '- $field:'"
        return
    fi
    if is_unset "$FIELD_VALUE"; then
        fail "$file: missing or placeholder field '$field'; $HINT_ONE_LINE"
    fi
}

require_substantive_field() {
    file="$1"
    field="$2"
    get_field "$file" "$field"
    if [ "$FIELD_COUNT" -ne 1 ]; then
        fail "$file: substantive field '$field' must appear exactly once (found $FIELD_COUNT); hint: exactly one line starting '- $field:'"
        return
    fi
    if is_unset "$FIELD_VALUE" || is_non_substantive "$FIELD_VALUE"; then
        fail "$file: missing, placeholder, or non-substantive field '$field'; $HINT_ONE_LINE; N/A and none are not accepted here"
    fi
}

require_table_field() {
    file="$1"
    field="$2"
    field_count="$(awk -F '|' -v wanted="$field" '
        function trim(value) {
            sub(/^[ \t]+/, "", value)
            sub(/[ \t]+$/, "", value)
            return value
        }
        trim($2) == wanted { count++ }
        END { print count + 0 }
    ' "$file")"
    if [ "$field_count" -ne 1 ]; then
        fail "$file: scope field '$field' must appear exactly once (found $field_count)"
        return
    fi
    value="$(table_field_value "$file" "$field")"
    if is_unset "$value"; then
        fail "$file: missing or placeholder scope field '$field'"
    fi
}

require_table_row() {
    file="$1"
    field="$2"
    field_count="$(awk -F '|' -v wanted="$field" '
        function trim(value) {
            sub(/^[ \t]+/, "", value)
            sub(/[ \t]+$/, "", value)
            return value
        }
        trim($2) == wanted { count++ }
        END { print count + 0 }
    ' "$file")"
    if [ "$field_count" -ne 1 ]; then
        fail "$file: scope field '$field' must appear exactly once (found $field_count)"
    fi
}

require_table_substantive_field() {
    file="$1"
    field="$2"
    require_table_field "$file" "$field"
    value="$(table_field_value "$file" "$field")"
    if is_non_substantive "$value"; then
        fail "$file: scope field '$field' cannot be N/A/none/? in final mode"
    fi
}

sha256_file() {
    path="$1"
    if command -v shasum >/dev/null 2>&1; then
        shasum -a 256 "$path" | awk '{print $1}'
    elif command -v sha256sum >/dev/null 2>&1; then
        sha256sum "$path" | awk '{print $1}'
    else
        return 1
    fi
}

SHA256_RE='^[0-9a-fA-F]{64}$'
is_sha256_value() {
    [[ "$1" =~ $SHA256_RE ]]
}

# Integrity-only provenance fields are optional for internal review and required
# under --strict-hashes. Their internal shape is free-form (one record may carry
# several artifact digests), so only presence is checked here.
require_field_when_strict_hashes() {
    hash_file="$1"
    hash_field="$2"
    get_field "$hash_file" "$hash_field"
    hash_count="$FIELD_COUNT"
    if [ "$hash_count" -gt 1 ]; then
        fail "$hash_file: field '$hash_field' must appear at most once (found $hash_count)"
        return
    fi
    if [ "$STRICT_HASHES" -eq 1 ]; then
        require_substantive_field "$hash_file" "$hash_field"
    fi
}

# A recorded target-lock digest binds the claim to one lock snapshot. Absent, the
# claim still binds through target identity and its T-NN artifact set.
check_lock_binding_value() {
    lock_context="$1"
    lock_value="$2"
    if is_unset "$lock_value" || is_non_substantive "$lock_value"; then
        if [ "$STRICT_HASHES" -eq 1 ]; then
            fail "$lock_context: --strict-hashes requires the target-lock SHA-256"
        fi
        return
    fi
    if ! is_sha256_value "$lock_value"; then
        fail "$lock_context: target lock SHA-256 must be a 64-hex digest or an explicit N/A"
        return
    fi
    if [ "$(printf '%s\n' "$lock_value" | tr '[:upper:]' '[:lower:]')" != "$TARGET_LOCK_SHA256" ]; then
        fail "$lock_context: target lock SHA-256 does not match the current target-lock.md"
    fi
}

check_lock_binding() {
    lock_file="$1"
    lock_field="$2"
    get_field "$lock_file" "$lock_field"
    if [ "$FIELD_COUNT" -gt 1 ]; then
        fail "$lock_file: field '$lock_field' must appear at most once (found $FIELD_COUNT)"
        return
    fi
    check_lock_binding_value "$lock_file" "$FIELD_VALUE"
}

TARGET_ID_LIST_RE='^T-[0-9]+(,T-[0-9]+)*$'
validate_target_id_value() {
    target_list_context="$1"
    target_list_value="$2"
    if ! [[ "$target_list_value" =~ $TARGET_ID_LIST_RE ]]; then
        fail "$target_list_context: target artifact IDs must be a canonical comma-separated T-NN list with no spaces"
        return
    fi
    # Pure-bash duplicate and membership checks over the comma list.
    # KNOWN_TARGET_IDS holds the manifest IDs as ",T-01,T-03,".
    local tid_seen="," tid_rest="$target_list_value" tid
    while [ -n "$tid_rest" ]; do
        tid="${tid_rest%%,*}"
        if [ "$tid_rest" = "$tid" ]; then tid_rest=""; else tid_rest="${tid_rest#*,}"; fi
        case "$tid_seen" in
            *",$tid,"*) fail "$target_list_context: target artifact IDs repeat $tid"; continue ;;
        esac
        tid_seen="$tid_seen$tid,"
        case "${KNOWN_TARGET_IDS:-,}" in
            *",$tid,"*) ;;
            *) fail "$target_list_context: target artifact IDs reference unknown $tid" ;;
        esac
    done
}

validate_target_id_list() {
    target_list_file="$1"
    target_list_field="$2"
    validate_target_id_value "$target_list_file: '$target_list_field'" \
        "$(field_value "$target_list_file" "$target_list_field")"
}

validate_deployed_identity_format() {
    deployed_chain="$1"
    deployed_ids="$2"
    deployed_hash="$3"

    # The deployment identifier is identity and always required for a deployed
    # claim. Its code/package digest is integrity bookkeeping: shape-checked when
    # recorded, required only under --strict-hashes.
    if is_unset "$deployed_hash" || is_non_substantive "$deployed_hash"; then
        deployed_hash=""
    fi

    case "$deployed_chain" in
        no-native-format)
            if is_unset "$deployed_ids" || is_non_substantive "$deployed_ids"; then
                fail "$WORKSPACE/target-lock.md: CONFIRMED-DEPLOYED identity requires the chain's own deployment identifier"
            fi
            ;;
        solana)
            if ! printf '%s\n' "$deployed_ids" | grep -Eq '(^|[^1-9A-HJ-NP-Za-km-z])[1-9A-HJ-NP-Za-km-z]{32,44}([^1-9A-HJ-NP-Za-km-z]|$)'; then
                fail "$WORKSPACE/target-lock.md: CONFIRMED-DEPLOYED Solana identity requires a base58 program ID"
            fi
            if [ -n "$deployed_hash" ] && \
               ! printf '%s\n' "$deployed_hash" | grep -Eq '(^|[^[:alnum:]])((0x)?[0-9a-fA-F]{64}|[1-9A-HJ-NP-Za-km-z]{32,64})([^[:alnum:]]|$)'; then
                fail "$WORKSPACE/target-lock.md: recorded Solana deployed binary/package digest is not structured"
            fi
            ;;
        stellar)
            if ! printf '%s\n' "$deployed_ids" | grep -Eq '(^|[^A-Z2-7])C[A-Z2-7]{55}([^A-Z2-7]|$)'; then
                fail "$WORKSPACE/target-lock.md: CONFIRMED-DEPLOYED Stellar identity requires a contract ID (56-character strkey starting with C)"
            fi
            if [ -n "$deployed_hash" ] && \
               ! printf '%s\n' "$deployed_hash" | grep -Eq '(^|[^[:xdigit:]])(0x)?[0-9a-fA-F]{64}([^[:xdigit:]]|$)'; then
                fail "$WORKSPACE/target-lock.md: recorded Stellar WASM hash is not a 32-byte hash"
            fi
            ;;
        sui)
            if ! printf '%s\n' "$deployed_ids" | grep -Eq '(^|[^[:xdigit:]])0x[0-9a-fA-F]{1,64}([^[:xdigit:]]|$)'; then
                fail "$WORKSPACE/target-lock.md: CONFIRMED-DEPLOYED Sui identity requires a hexadecimal package ID"
            fi
            if [ -n "$deployed_hash" ] && \
               ! printf '%s\n' "$deployed_hash" | grep -Eq '(^|[^[:alnum:]])((0x)?[0-9a-fA-F]{64}|[1-9A-HJ-NP-Za-km-z]{32,64})([^[:alnum:]]|$)'; then
                fail "$WORKSPACE/target-lock.md: recorded Sui package/object digest is not structured"
            fi
            ;;
        *)
            if ! printf '%s\n' "$deployed_ids" | grep -Eq '(^|[^[:xdigit:]])0x[0-9a-fA-F]{40}([^[:xdigit:]]|$)'; then
                fail "$WORKSPACE/target-lock.md: CONFIRMED-DEPLOYED EVM identity requires a 20-byte deployment address"
            fi
            if [ -n "$deployed_hash" ] && \
               ! printf '%s\n' "$deployed_hash" | grep -Eq '(^|[^[:xdigit:]])0x[0-9a-fA-F]{64}([^[:xdigit:]]|$)'; then
                fail "$WORKSPACE/target-lock.md: recorded EVM deployed code hash is not a 32-byte hash"
            fi
            ;;
    esac
}

normalize_actor() {
    printf '%s\n' "$1" | awk '{ sub(/^[ \t]+/, ""); sub(/[ \t]+$/, ""); print tolower($0) }'
}

ledger_contains_key() {
    key="$1"
    escaped_key="$(printf '%s\n' "$key" | sed 's/|/\\|/g')"
    grep -Fq "| $escaped_key |" "$WORKSPACE/triage/known-issues.md"
}

ledger_contains_key_and_canonical() {
    ledger_key="$1"
    ledger_canonical="$2"
    escaped_ledger_key="$(printf '%s\n' "$ledger_key" | sed 's/|/\\|/g')"
    grep -F "| $escaped_ledger_key |" "$WORKSPACE/triage/known-issues.md" | \
        grep -Eq "(^|[^[:alnum:]-])$ledger_canonical([^[:alnum:]-]|$)"
}

workspace_path_has_symlink() {
    local relative_path="$1" path_cursor="$WORKSPACE" rest path_component
    if [ -L "$path_cursor" ]; then
        return 0
    fi
    rest="$relative_path"
    while [ -n "$rest" ]; do
        path_component="${rest%%/*}"
        if [ "$rest" = "$path_component" ]; then rest=""; else rest="${rest#*/}"; fi
        [ -n "$path_component" ] || continue
        [ "$path_component" = "." ] && continue
        path_cursor="$path_cursor/$path_component"
        if [ -L "$path_cursor" ]; then
            return 0
        fi
    done
    return 1
}

verify_workspace_artifact() {
    manifest="$1"
    path_field="$2"
    hash_field="$3"
    relative_path="$(field_value "$manifest" "$path_field")"
    expected_hash="$(field_value "$manifest" "$hash_field" | tr '[:upper:]' '[:lower:]')"

    if is_unset "$relative_path" || is_non_substantive "$relative_path"; then
        return
    fi
    verify_workspace_artifact_values \
        "$manifest" "$path_field" "$hash_field" "$relative_path" "$expected_hash"
}

# The proof artifact itself is never optional: it must resolve to a retained,
# non-empty, symlink-free file inside the workspace. Its digest is optional for
# internal review; a recorded digest is always verified.
verify_workspace_artifact_values() {
    artifact_context="$1"
    path_label="$2"
    hash_label="$3"
    relative_path="$4"
    expected_hash="$(printf '%s' "$5" | tr '[:upper:]' '[:lower:]')"

    case "$relative_path" in
        /*|../*|*/../*)
            fail "$artifact_context: '$path_label' must stay inside the audit workspace"
            return
            ;;
    esac
    artifact="$WORKSPACE/$relative_path"

    # Ban symlinks in evidence paths. Lexical ../ checks are insufficient when
    # a workspace-local link resolves to an external mutable artifact.
    if workspace_path_has_symlink "$relative_path"; then
        fail "$artifact_context: '$path_label' traverses a symlink"
        return
    fi

    if [ ! -s "$artifact" ]; then
        fail "$artifact_context: '$path_label' does not resolve to a non-empty file: $artifact; $HINT_PATH"
        return
    fi

    if is_unset "$expected_hash" || is_non_substantive "$expected_hash"; then
        if [ "$STRICT_HASHES" -eq 1 ]; then
            fail "$artifact_context: --strict-hashes requires '$hash_label'"
        fi
        return
    fi
    if ! is_sha256_value "$expected_hash"; then
        fail "$artifact_context: '$hash_label' must be a 64-hex SHA-256 or an explicit N/A"
        return
    fi
    actual_hash="$(sha256_file "$artifact" || true)"
    if [ -z "$actual_hash" ]; then
        fail "$artifact_context: no SHA-256 implementation available"
    elif [ "$actual_hash" != "$expected_hash" ]; then
        fail "$artifact_context: '$hash_label' does not match $relative_path"
    fi
}

structured_field_value() {
    structured_record="$1"
    structured_key="$2"
    printf '%s\n' "$structured_record" | awk -F ';' -v wanted="$structured_key" '
        function trim(value) {
            sub(/^[ \t]+/, "", value)
            sub(/[ \t]+$/, "", value)
            return value
        }
        {
            for (i = 1; i <= NF; i++) {
                part = trim($i)
                prefix = wanted "="
                if (index(part, prefix) == 1) {
                    print trim(substr(part, length(prefix) + 1))
                    exit
                }
            }
        }
    '
}

is_valid_iso_date() {
    iso_date="$1"
    if ! printf '%s\n' "$iso_date" | grep -Eq '^[0-9]{4}-[0-9]{2}-[0-9]{2}$'; then
        return 1
    fi
    iso_year="${iso_date%%-*}"
    iso_rest="${iso_date#*-}"
    iso_month="${iso_rest%%-*}"
    iso_day="${iso_rest##*-}"
    awk -v year="$iso_year" -v month="$iso_month" -v day="$iso_day" '
        BEGIN {
            year += 0; month += 0; day += 0
            days[1]=31; days[2]=28; days[3]=31; days[4]=30; days[5]=31; days[6]=30
            days[7]=31; days[8]=31; days[9]=30; days[10]=31; days[11]=30; days[12]=31
            if ((year % 400 == 0) || (year % 4 == 0 && year % 100 != 0)) days[2]=29
            exit !(month >= 1 && month <= 12 && day >= 1 && day <= days[month])
        }
    '
}

is_valid_revision_descriptor() {
    revision_descriptor="$1"
    revision_kind="${revision_descriptor%%:*}"
    revision_id="${revision_descriptor#*:}"
    [ "$revision_kind" != "$revision_descriptor" ] || return 1
    case "$revision_kind" in
        git|artifact-sha256|evm-bytecode|solana-programdata|sui-package|package|program|bytecode|deployment) ;;
        *) return 1 ;;
    esac
    case "$revision_id" in
        ""|*[!A-Za-z0-9._:@+-]*) return 1 ;;
    esac
    [ "${#revision_id}" -ge 16 ] || return 1
    if [ "$revision_kind" = "git" ]; then
        printf '%s\n' "$revision_id" | grep -Eq '^([0-9a-fA-F]{40}|[0-9a-fA-F]{64})$'
    fi
}

for required in \
    "$WORKSPACE/README.md" \
    "$WORKSPACE/scope.md" \
    "$WORKSPACE/target-lock.md" \
    "$WORKSPACE/findings.md" \
    "$WORKSPACE/coverage.md" \
    "$WORKSPACE/contracts" \
    "$WORKSPACE/evidence" \
    "$WORKSPACE/tmp" \
    "$WORKSPACE/reports" \
    "$WORKSPACE/triage" \
    "$WORKSPACE/triage/candidates.md" \
    "$WORKSPACE/triage/known-issues.md" \
    "$WORKSPACE/triage/candidates" \
    "$WORKSPACE/triage/reproducers" \
    "$WORKSPACE/triage/validation"; do
    if [ ! -e "$required" ]; then
        fail "required triage artifact missing: $required"
    fi
done

# Canonical audit and triage artifacts must not traverse mutable external
# symlinks. Abort before any parser follows an unsafe parent directory.
unsafe_structure=0
for relative in \
    README.md \
    scope.md \
    target-lock.md \
    findings.md \
    coverage.md \
    contracts \
    evidence \
    tmp \
    reports \
    triage \
    triage/candidates.md \
    triage/known-issues.md \
    triage/candidates \
    triage/reproducers \
    triage/validation; do
    if workspace_path_has_symlink "$relative"; then
        fail "$WORKSPACE/$relative: canonical workspace path must not traverse a symlink"
        unsafe_structure=1
    fi
done
for relative in orientation.md model.md poc atlas agents; do
    if [ -e "$WORKSPACE/$relative" ] && workspace_path_has_symlink "$relative"; then
        fail "$WORKSPACE/$relative: optional workspace path must not traverse a symlink"
        unsafe_structure=1
    fi
done
if [ "$unsafe_structure" -ne 0 ]; then
    printf 'Triage check aborted because canonical workspace structure is unsafe.\n' >&2
    exit 1
fi

if [ ! -f "$WORKSPACE/findings.md" ]; then
    exit 1
fi

SKILL_DIR="$(cd "$(dirname "$0")/.." && pwd)"
TARGET_LOCK_SHA256="$(sha256_file "$WORKSPACE/target-lock.md" || true)"
if [ -z "$TARGET_LOCK_SHA256" ]; then
    fail "$WORKSPACE/target-lock.md: cannot compute canonical target-lock SHA-256"
fi
if ! bash "$SKILL_DIR/scripts/triage-index.sh" --check "$WORKSPACE" >/dev/null; then
    fail "$WORKSPACE/triage/candidates.md: generated candidate index is stale"
fi

if [ "$MODE" = "final" ]; then
    for field in \
        "Protocol" \
        "Chain" \
        "Source repository / package" \
        "Source revision" \
        "Production build/profile or target-identity procedure" \
        "Compiler / toolchain" \
        "Configuration / state anchor"; do
        require_table_substantive_field "$WORKSPACE/scope.md" "$field"
        require_table_substantive_field "$WORKSPACE/target-lock.md" "$field"
    done
    for field in \
        "Deployment / program / package IDs" \
        "Deployed bytecode / package hash"; do
        # Logic/reconstruction audits may have no deployment. The rows must be
        # present and explicitly say N/A; deployed claims are tightened below.
        require_table_row "$WORKSPACE/scope.md" "$field"
        require_table_row "$WORKSPACE/target-lock.md" "$field"
    done

    for field in \
        "Protocol" \
        "Chain" \
        "Source repository / package" \
        "Source revision" \
        "Deployment / program / package IDs" \
        "Deployed bytecode / package hash" \
        "Production build/profile or target-identity procedure" \
        "Compiler / toolchain" \
        "Configuration / state anchor"; do
        scope_identity_value="$(table_field_value "$WORKSPACE/scope.md" "$field")"
        lock_identity_value="$(table_field_value "$WORKSPACE/target-lock.md" "$field")"
        if [ "$scope_identity_value" != "$lock_identity_value" ]; then
            fail "$WORKSPACE/target-lock.md: target identity field '$field' must exactly match scope.md (scope: '$scope_identity_value' / lock: '$lock_identity_value'); hint: byte-for-byte, including comments and spacing"
        fi
    done

    TARGET_PROTOCOL="$(table_field_value "$WORKSPACE/target-lock.md" "Protocol")"
    TARGET_CHAIN="$(table_field_value "$WORKSPACE/target-lock.md" "Chain")"
    # Identifier shapes belong to an execution model. A workspace created with
    # no native reference (README "Execution model: none") is not judged by
    # another model's address or hash format; workspaces without that line
    # keep the checks they always had.
    FORMAT_CHAIN="$TARGET_CHAIN"
    if [ -f "$WORKSPACE/README.md" ] && grep -Eq '^- Execution model: none( |$)' "$WORKSPACE/README.md"; then
        FORMAT_CHAIN="no-native-format"
    fi
    TARGET_SOURCE_REPOSITORY="$(table_field_value "$WORKSPACE/target-lock.md" "Source repository / package")"
    TARGET_SOURCE_REVISION="$(table_field_value "$WORKSPACE/target-lock.md" "Source revision")"
    TARGET_DEPLOYMENT="$(table_field_value "$WORKSPACE/target-lock.md" "Deployment / program / package IDs")"
    TARGET_DEPLOYED_HASH="$(table_field_value "$WORKSPACE/target-lock.md" "Deployed bytecode / package hash")"
    TARGET_BUILD="$(table_field_value "$WORKSPACE/target-lock.md" "Production build/profile or target-identity procedure")"
    TARGET_COMPILER="$(table_field_value "$WORKSPACE/target-lock.md" "Compiler / toolchain")"
    TARGET_CONFIGURATION="$(table_field_value "$WORKSPACE/target-lock.md" "Configuration / state anchor")"

    TARGET_ROWS="$TMP_CHECK/target-artifacts.tsv"
    if ! awk -F '|' '
        function trim(value) {
            sub(/^[ \t]+/, "", value)
            sub(/[ \t]+$/, "", value)
            return value
        }
        function nz(value) {
            return (value == "") ? "NONE" : value
        }
        /^##[[:space:]]+Target Artifact Manifest[[:space:]]*$/ { in_targets = 1; next }
        in_targets && /^##[[:space:]]/ { in_targets = 0 }
        in_targets && /^\|/ {
            if (NF != 6) {
                printf "target artifact manifest row has %d columns instead of 4: %s\n", NF - 2, $0 > "/dev/stderr"
                errors++
                next
            }
            id = trim($2)
            path = trim($3)
            digest = trim($4)
            role = trim($5)
            if (id == "" || id == "Target ID" || id ~ /^-+$/) next
            print id "\t" nz(path) "\t" nz(digest) "\t" nz(role)
            rows++
        }
        END {
            if (rows == 0) {
                print "target artifact manifest is missing or empty" > "/dev/stderr"
                errors++
            }
            if (errors) exit 1
        }
    ' "$WORKSPACE/target-lock.md" > "$TARGET_ROWS"; then
        fail "$WORKSPACE/target-lock.md: target artifact manifest validation failed"
    fi

    # Membership sets kept in shell variables (",T-01,T-02," and a
    # newline-delimited path list) so later lookups need no process.
    KNOWN_TARGET_IDS=","
    KNOWN_TARGET_PATHS="
"
    actual_scope_files=0
    while IFS="$(printf '\t')" read -r target_id target_path target_hash target_role; do
        [ -n "$target_id" ] || continue
        actual_scope_files=$((actual_scope_files + 1))
        if ! [[ "$target_id" =~ ^T-[0-9]+$ ]]; then
            fail "$WORKSPACE/target-lock.md: target artifact ID must use exact T-NN grammar: $target_id"
        else
            case "$KNOWN_TARGET_IDS" in
                *",$target_id,"*) fail "$WORKSPACE/target-lock.md: duplicate target artifact ID: $target_id" ;;
            esac
        fi
        KNOWN_TARGET_IDS="$KNOWN_TARGET_IDS$target_id,"

        if is_unset "$target_path" || is_non_substantive "$target_path"; then
            fail "$WORKSPACE/target-lock.md: $target_id has a missing or non-substantive workspace path"
            continue
        fi
        case "$target_path" in
            contracts/*) ;;
            *)
                fail "$WORKSPACE/target-lock.md: $target_id path must be workspace-relative under contracts/: $target_path"
                continue
                ;;
        esac
        case "$target_path" in
            /*|../*|*/../*)
                fail "$WORKSPACE/target-lock.md: $target_id path must stay inside contracts/: $target_path"
                continue
                ;;
        esac
        case "$KNOWN_TARGET_PATHS" in
            *"
$target_path
"*) fail "$WORKSPACE/target-lock.md: duplicate target artifact path: $target_path" ;;
        esac
        KNOWN_TARGET_PATHS="$KNOWN_TARGET_PATHS$target_path
"
        if workspace_path_has_symlink "$target_path"; then
            fail "$WORKSPACE/$target_path: target artifact path must not traverse a symlink"
            continue
        fi
        if [ ! -f "$WORKSPACE/$target_path" ] || [ -L "$WORKSPACE/$target_path" ]; then
            fail "$WORKSPACE/target-lock.md: $target_id does not resolve to a regular target artifact: $target_path"
            continue
        fi
        normalized_target_hash="$(printf '%s\n' "$target_hash" | tr '[:upper:]' '[:lower:]')"
        if is_unset "$target_hash" || is_non_substantive "$target_hash" || [ "$target_hash" = "-" ]; then
            # Digests are optional integrity bookkeeping for internal review; the
            # binding is the T-NN identity plus the resolved workspace path above.
            if [ "$STRICT_HASHES" -eq 1 ]; then
                fail "$WORKSPACE/target-lock.md: --strict-hashes requires a SHA-256 digest for $target_id"
            fi
        elif ! is_sha256_value "$normalized_target_hash"; then
            fail "$WORKSPACE/target-lock.md: $target_id digest must be a 64-hex SHA-256 or an explicit N/A"
        else
            actual_target_hash="$(sha256_file "$WORKSPACE/$target_path" || true)"
            if [ "$actual_target_hash" != "$normalized_target_hash" ]; then
                fail "$WORKSPACE/target-lock.md: $target_id SHA-256 does not match $target_path"
            fi
        fi
        if is_unset "$target_role" || is_non_substantive "$target_role"; then
            fail "$WORKSPACE/target-lock.md: $target_id requires a substantive role / scope significance"
        fi
    done < "$TARGET_ROWS"

    actual_candidates="$(find "$WORKSPACE/triage/candidates" \( -type f -o -type l \) -name 'C-*.md' 2>/dev/null | wc -l | tr -d '[:space:]')"
    actual_verification="$(find "$WORKSPACE/triage/reproducers" \( -type f -o -type l \) -name 'C-*.md' 2>/dev/null | wc -l | tr -d '[:space:]')"
    actual_validations="$(find "$WORKSPACE/triage/validation" \( -type f -o -type l \) -name 'C-*.md' 2>/dev/null | wc -l | tr -d '[:space:]')"
    actual_material_candidates="$(find "$WORKSPACE/triage/candidates" -type f -name 'C-*.md' -exec grep -El '^- Potential severity / materiality:[[:space:]].*[[:space:]]/[[:space:]]*MATERIAL[[:space:]]*$' {} + 2>/dev/null | wc -l | tr -d '[:space:]' || true)"
    actual_findings="$(grep -Ec '^##[[:space:]]+F-[0-9]+([[:space:]]+.*)?$' "$WORKSPACE/findings.md" || true)"

    if [ "$actual_scope_files" -eq 0 ]; then
        fail "$WORKSPACE/contracts: final audit requires at least one pinned source or target artifact"
    fi
    while IFS= read -r linked_target; do
        [ -n "$linked_target" ] || continue
        fail "$linked_target: in-scope target artifacts must be regular workspace files, not symlinks"
    done < <(find "$WORKSPACE/contracts" -type l -print 2>/dev/null | LC_ALL=C sort)

    if ! awk -F '|' \
        -v actual_scope_files="$actual_scope_files" \
        -v actual_candidates="$actual_candidates" \
        -v actual_verification="$actual_verification" \
        -v actual_validations="$actual_validations" \
        -v actual_material_candidates="$actual_material_candidates" \
        -v actual_findings="$actual_findings" '
        function trim(value) {
            sub(/^[ \t]+/, "", value)
            sub(/[ \t]+$/, "", value)
            return value
        }
        function invalid_evidence(value, lower) {
            lower = tolower(trim(value))
            return lower == "" || lower == "?" ||
                   lower ~ /^(tbd|unknown)([[:space:]:-]|$)/ ||
                   lower ~ /^(n\/a|none)([[:space:]:-]|$)/ ||
                   lower ~ /<[a-z][^<>]*>/
        }
        function require_surface(name) { required[name] = 1 }
        function reconcile(surface, actual) {
            if (expected != actual || reviewed != actual || open != 0) {
                printf "coverage row %s must reconcile to actual artifact count %d as Expected=%d Reviewed=%d Open=0\n", surface, actual, actual, actual > "/dev/stderr"
                errors++
            }
        }
        BEGIN {
            require_surface("In-scope target artifacts")
            require_surface("Candidates dispositioned")
            require_surface("Candidates with verification evidence")
            require_surface("Independent validations")
            require_surface("Material candidate verdicts")
            # Findings are admitted on evidence, so the canonical row is
            # "Findings recorded". The pre-sign-off-gate name stays valid.
            findings_surfaces["Findings recorded"] = 1
            findings_surfaces["Human-accepted findings"] = 1
        }
        /^##[[:space:]]+Objective Artifact Reconciliation[[:space:]]*$/ { in_coverage = 1; next }
        in_coverage && /^##[[:space:]]/ { in_coverage = 0 }
        in_coverage && /^\|/ {
            surface = trim($2)
            expected = trim($3)
            reviewed = trim($4)
            open = trim($5)
            evidence = trim($6)
            if (surface == "" || surface == "Artifact class" || surface ~ /^-+$/) next
            rows++
            seen[surface]++
            if (seen[surface] > 1) {
                printf "coverage surface %s appears more than once\n", surface > "/dev/stderr"
                errors++
            }
            if (expected !~ /^[0-9]+$/ || reviewed !~ /^[0-9]+$/ || open !~ /^[0-9]+$/) {
                printf "coverage row %s requires numeric Expected/Reviewed/Open counts\n", surface > "/dev/stderr"
                errors++
                next
            }
            if ((reviewed + open) != expected) {
                printf "coverage row %s must satisfy Reviewed + Open = Expected\n", surface > "/dev/stderr"
                errors++
            }
            if (invalid_evidence(evidence)) {
                printf "coverage row %s requires substantive evidence; hint: name the artifact or method that supports the counts (none, N/A and TBD are not accepted)\n", surface > "/dev/stderr"
                errors++
            }
            if (surface == "In-scope target artifacts") reconcile(surface, actual_scope_files)
            if (surface == "Candidates dispositioned") reconcile(surface, actual_candidates)
            if (surface == "Candidates with verification evidence") reconcile(surface, actual_verification)
            if (surface == "Independent validations") reconcile(surface, actual_validations)
            if (surface == "Material candidate verdicts") reconcile(surface, actual_material_candidates)
            if (surface in findings_surfaces) {
                findings_rows++
                reconcile(surface, actual_findings)
            }
        }
        END {
            if (rows == 0) {
                print "objective artifact reconciliation table is missing or empty" > "/dev/stderr"
                errors++
            }
            for (surface in required) {
                if (seen[surface] != 1) {
                    printf "required coverage surface missing: %s\n", surface > "/dev/stderr"
                    errors++
                }
            }
            if (findings_rows != 1) {
                printf "coverage requires exactly one findings row named \"Findings recorded\" (found %d)\n", findings_rows > "/dev/stderr"
                errors++
            }
            if (errors) exit 1
        }
    ' "$WORKSPACE/coverage.md"; then
        fail "$WORKSPACE/coverage.md: objective artifact reconciliation failed"
    fi
    if ! awk -F '|' '
        function trim(value) {
            sub(/^[ \t]+/, "", value)
            sub(/[ \t]+$/, "", value)
            return value
        }
        function invalid(value, lower) {
            lower = tolower(trim(value))
            return lower == "" || lower == "?" ||
                   lower ~ /^(tbd|unknown)([[:space:]:-]|$)/ ||
                   lower ~ /^(n\/a|none)([[:space:]:-]|$)/ ||
                   lower ~ /<[a-z][^<>]*>/
        }
        /^##[[:space:]]+Method-Defined Security Coverage[[:space:]]*$/ { in_methods = 1; next }
        in_methods && /^##[[:space:]]/ { in_methods = 0 }
        in_methods && /^\|/ {
            surface = trim($2)
            status = trim($3)
            evidence = trim($4)
            residual = trim($5)
            if (surface == "" || surface == "Coverage obligation / surface" || surface ~ /^-+$/) next
            rows++
            seen[surface]++
            if (seen[surface] > 1) {
                printf "method-defined coverage surface %s appears more than once\n", surface > "/dev/stderr"
                errors++
            }
            if (status !~ /^(COVERED|PARTIAL|OPEN|EXCLUDED|NOT-APPLICABLE)$/) {
                printf "method-defined coverage surface %s has invalid status %s\n", surface, status > "/dev/stderr"
                errors++
            }
            if (invalid(surface) || invalid(evidence) || invalid(residual)) {
                printf "method-defined coverage surface %s requires substantive evidence and residual-blind-spot text; hint: state what was checked and what remains unverified; write no-residual-blind-spot-identified in words rather than none or N/A\n", surface > "/dev/stderr"
                errors++
            }
        }
        END {
            if (rows == 0) {
                print "method-defined coverage table requires at least one substantive row" > "/dev/stderr"
                errors++
            }
            if (errors) exit 1
        }
    ' "$WORKSPACE/coverage.md"; then
        fail "$WORKSPACE/coverage.md: method-defined coverage validation failed"
    fi
    # Operational flows: operations sequenced off chain across several
    # transactions. The table is validated when the workspace has it (every
    # workspace created since the section was added does); the checker cannot
    # know whether the list is complete, only that it was filled in.
    if grep -Eq '^##[[:space:]]+Operational Flows[[:space:]]*$' "$WORKSPACE/coverage.md"; then
        if ! awk -F '|' '
            function trim(value) {
                sub(/^[ \t]+/, "", value)
                sub(/[ \t]+$/, "", value)
                return value
            }
            function invalid(value, lower) {
                lower = tolower(trim(value))
                return lower == "" || lower == "?" ||
                       lower ~ /^(tbd|unknown)([[:space:]:-]|$)/ ||
                       lower ~ /^(n\/a|none)([[:space:]:-]|$)/ ||
                       lower ~ /<[a-z][^<>]*>/
            }
            /^##[[:space:]]+Operational Flows[[:space:]]*$/ { in_flows = 1; next }
            in_flows && /^##[[:space:]]/ { in_flows = 0 }
            in_flows && /^\|/ {
                flow = trim($2)
                steps = trim($3)
                status = trim($4)
                owner = trim($5)
                residual = trim($6)
                if (flow ~ /^Flow([[:space:]]|$)/ || flow ~ /^-+$/) next
                rows++
                if (status !~ /^(COVERED|PARTIAL|OPEN|EXCLUDED|NOT-APPLICABLE)$/) {
                    printf "operational flow %s has invalid status %s\n", flow, status > "/dev/stderr"
                    errors++
                }
                if (invalid(flow) || invalid(steps) || invalid(owner) || invalid(residual)) {
                    printf "operational flow %s requires its steps, an owner with evidence and residual-blind-spot text; hint: list each step as actor -> contract.function -> state left behind; for a target with no multi-step operation keep one NOT-APPLICABLE row and give the reason in every cell (none, N/A and TBD are not accepted)\n", flow > "/dev/stderr"
                    errors++
                }
            }
            END {
                if (rows == 0) {
                    print "operational flows table requires at least one row; hint: one row per operation a bot, keeper, runbook or user completes in several transactions, or one NOT-APPLICABLE row with the reason" > "/dev/stderr"
                    errors++
                }
                if (errors) exit 1
            }
        ' "$WORKSPACE/coverage.md"; then
            fail "$WORKSPACE/coverage.md: operational flows validation failed"
        fi
    fi
    # Entry reconciliation: coverage measured against a list the audit did
    # not choose. Validated when the workspace has the table or a generated
    # entries.txt. The checker cannot judge whether an entry was examined well,
    # only that every listed entry is accounted for and that unexamined ones
    # are not hidden behind an all-COVERED table.
    has_entry_table=0
    if grep -Eq '^##[[:space:]]+Entry Reconciliation[[:space:]]*$' "$WORKSPACE/coverage.md"; then
        has_entry_table=1
    fi
    if [ "$has_entry_table" -eq 0 ] && [ -f "$WORKSPACE/entries.txt" ]; then
        fail "$WORKSPACE/coverage.md: entries.txt exists but coverage.md has no '## Entry Reconciliation' table; hint: paste the rows entry-inventory.sh printed and set each status"
    fi
    if [ "$has_entry_table" -eq 1 ]; then
        entry_list="$WORKSPACE/entries.txt"
        [ -f "$entry_list" ] || entry_list=/dev/null
        if ! awk -F '|' -v list_file="$entry_list" '
            function trim(value) {
                sub(/^[ \t]+/, "", value)
                sub(/[ \t]+$/, "", value)
                return value
            }
            function invalid(value, lower) {
                lower = tolower(trim(value))
                return lower == "" || lower == "?" ||
                       lower ~ /^(tbd|unknown)([[:space:]:-]|$)/ ||
                       lower ~ /^(n\/a|none)([[:space:]:-]|$)/ ||
                       lower ~ /<[a-z][^<>]*>/
            }
            FILENAME == list_file {
                line = trim($0)
                if (line != "" && line !~ /^#/) listed[line] = 1
                next
            }
            /^##[[:space:]]+Method-Defined Security Coverage[[:space:]]*$/ { in_method = 1; in_entries = 0; next }
            /^##[[:space:]]+Entry Reconciliation[[:space:]]*$/ { in_entries = 1; in_method = 0; next }
            /^##[[:space:]]/ { in_method = 0; in_entries = 0 }
            in_method && /^\|/ {
                status = trim($3)
                if (status == "PARTIAL" || status == "OPEN") limited++
            }
            in_entries && /^\|/ {
                entry = trim($2)
                status = trim($3)
                note = trim($4)
                if (entry ~ /^Entry([[:space:]]|$)/ || entry ~ /^-+$/) next
                rows++
                if (status !~ /^(EXAMINED|UNEXAMINED|EXCLUDED|NOT-APPLICABLE)$/) {
                    printf "entry %s has invalid status %s; use EXAMINED, UNEXAMINED, EXCLUDED or NOT-APPLICABLE\n", entry, status > "/dev/stderr"
                    errors++
                }
                if (invalid(entry) || invalid(note)) {
                    printf "entry %s requires its coverage row or the reason it was not examined (none, N/A and TBD are not accepted)\n", entry > "/dev/stderr"
                    errors++
                }
                if (status == "UNEXAMINED") unexamined++
                if (entry ~ /(\.|::)\*$/) {
                    prefixes[substr(entry, 1, length(entry) - 1)] = 1
                } else {
                    seen[entry] = 1
                }
            }
            END {
                if (rows == 0) {
                    print "entry reconciliation table requires at least one row; hint: run entry-inventory.sh, or keep one NOT-APPLICABLE row with the reason" > "/dev/stderr"
                    errors++
                }
                for (entry in listed) {
                    if (entry in seen) continue
                    matched = 0
                    for (prefix in prefixes) {
                        if (index(entry, prefix) == 1) { matched = 1; break }
                    }
                    if (!matched) {
                        missing++
                        if (missing <= 10) printf "entries.txt lists %s but no row accounts for it\n", entry > "/dev/stderr"
                    }
                }
                if (missing > 10) printf "... and %d more entries without a row\n", missing - 10 > "/dev/stderr"
                if (missing) {
                    print "hint: one row per entry, or a Contract.* / module::* row for a group examined or left out together" > "/dev/stderr"
                    errors++
                }
                if (unexamined && !limited) {
                    printf "%d entries are UNEXAMINED while no method-defined coverage row is PARTIAL or OPEN; a surface with unexamined entries is PARTIAL\n", unexamined > "/dev/stderr"
                    errors++
                }
                if (errors) exit 1
            }
        ' "$entry_list" "$WORKSPACE/coverage.md"; then
            fail "$WORKSPACE/coverage.md: entry reconciliation validation failed"
        fi
    fi
    # Coverage rules of 2026-12, for workspaces whose coverage.md carries the
    # "Coverage rules: 2026-12" line (written by init-workspace from then on;
    # older workspaces keep the checks they had):
    #  - a COVERED row points at something a reviewer can open or re-run: a
    #    test, a log or evidence path, or a file:line derivation. Candidate or
    #    finding IDs evidence the defect found, not the rest of the surface.
    #  - every recorded lead has a final disposition (Leads table).
    #  - every limitation, blind spot and open lead of a prior review of the
    #    target is taken up (Carried From Prior Reviews table).
    if grep -Eq '^>?[[:space:]]*Coverage rules:[[:space:]]*2026-12' "$WORKSPACE/coverage.md"; then
        for required_heading in "Operational Flows" "Entry Reconciliation" "Leads" "Carried From Prior Reviews"; do
            if ! grep -Eq "^##[[:space:]]+$required_heading[[:space:]]*\$" "$WORKSPACE/coverage.md"; then
                fail "$WORKSPACE/coverage.md: the '## $required_heading' table is required by the 2026-12 coverage rules; hint: restore it from init-workspace.sh, or keep one NOT-APPLICABLE row with the reason"
            fi
        done
        known_candidates=","
        for cf in "$WORKSPACE/triage/candidates"/C-*.md; do
            [ -f "$cf" ] || continue
            known_candidates="$known_candidates$(basename "$cf" .md),"
        done
        known_findings=","
        while IFS= read -r fid; do
            [ -n "$fid" ] || continue
            known_findings="$known_findings$fid,"
        done < <(awk '/^##[[:space:]]+F-[0-9]+([[:space:]]|$)/ { print $2 }' "$WORKSPACE/findings.md")
        if ! awk -F '|' \
            -v known_candidates="$known_candidates" \
            -v known_findings="$known_findings" '
            function trim(value) {
                sub(/^[ \t]+/, "", value)
                sub(/[ \t]+$/, "", value)
                return value
            }
            function invalid(value, lower) {
                lower = tolower(trim(value))
                return lower == "" || lower == "?" ||
                       lower ~ /^(tbd|unknown)([[:space:]:-]|$)/ ||
                       lower ~ /^(n\/a|none)([[:space:]:-]|$)/ ||
                       lower ~ /<[a-z][^<>]*>/
            }
            function has_placeholder(value, lower) {
                lower = tolower(trim(value))
                return lower ~ /(^|[[:space:]])(tbd|unknown|\?)([[:space:]:-]|$)/ ||
                       lower ~ /<[a-z][^<>]*>/
            }
            function pointer(value) {
                return value ~ /(^|[^A-Za-z0-9_])(evidence|poc|triage|tmp|agents|reports)\/[A-Za-z0-9_.\/-]+/ ||
                       value ~ /(^|[^A-Za-z0-9_])tests?\/[A-Za-z0-9_.\/-]*\.[A-Za-z][A-Za-z0-9]*([^A-Za-z0-9]|$)/ ||
                       value ~ /(^|[^A-Za-z0-9_])[A-Za-z0-9_.-]+\.(t\.sol|log)([^A-Za-z0-9]|$)/ ||
                       value ~ /(^|[^A-Za-z0-9_])test[A-Za-z0-9_]*[A-Z_][A-Za-z0-9_]+/ ||
                       value ~ /[A-Za-z0-9_-]+\.[A-Za-z][A-Za-z0-9]*:[0-9]+/
            }
            /^##[[:space:]]/ {
                section = $0
                sub(/^##[[:space:]]+/, "", section)
                sub(/[[:space:]]+$/, "", section)
                next
            }
            !/^\|/ { next }
            section == "Method-Defined Security Coverage" {
                surface = trim($2); status = trim($3); evidence = trim($4)
                if (surface == "" || surface == "Coverage obligation / surface" || surface ~ /^:?-+:?$/) next
                if (status == "COVERED" && !pointer(evidence)) {
                    printf "COVERED surface %s cites nothing a reviewer can open or re-run; hint: name the test and log, an evidence or agents/ path, or a file:line derivation for the no-issue part of the surface, or make the row PARTIAL (reading alone, a bare source filename, or only defect IDs do not cover the rest)\n", surface > "/dev/stderr"
                    errors++
                }
            }
            section == "Leads" {
                lead = trim($2); observation = trim($3); raised = trim($4); disposition = trim($5); reason = trim($6)
                if (lead ~ /^ID([[:space:]]|$)/ || lead ~ /^:?-+:?$/) next
                lead_rows++
                if (NF != 7) {
                    printf "lead %s row must have 5 columns (found %d)\n", (lead == "" ? "<blank>" : lead), NF - 2 > "/dev/stderr"
                    errors++
                    next
                }
                if (invalid(lead)) {
                    printf "lead row has missing or placeholder ID: %s\n", (lead == "" ? "<blank>" : lead) > "/dev/stderr"
                    errors++
                } else {
                    lead_seen[lead]++
                    if (lead_seen[lead] > 1) {
                        printf "lead %s appears more than once\n", lead > "/dev/stderr"
                        errors++
                    }
                }
                if (disposition !~ /^(PROMOTED|CLOSED|JOINED|DUPLICATE|LIMITATION|NOT-APPLICABLE)([[:space:]]|$)/ ||
                    has_placeholder(disposition)) {
                    printf "lead %s has disposition %s; hint: a final report needs PROMOTED C-NN, CLOSED (with the evidence), JOINED (with the task), DUPLICATE, LIMITATION (reported), or one NOT-APPLICABLE row when no lead was recorded\n", lead, disposition > "/dev/stderr"
                    errors++
                } else if (disposition ~ /^PROMOTED([[:space:]]|$)/) {
                    if (!match(disposition, /^PROMOTED[[:space:]]+C-[0-9]+([^0-9]|$)/)) {
                        printf "lead %s is PROMOTED without a concrete C-NN candidate ID: %s\n", lead, disposition > "/dev/stderr"
                        errors++
                    } else {
                        match(disposition, /C-[0-9]+/)
                        cid = substr(disposition, RSTART, RLENGTH)
                        if (index(known_candidates, "," cid ",") == 0) {
                            printf "lead %s references unknown candidate %s\n", lead, cid > "/dev/stderr"
                            errors++
                        }
                    }
                }
                if (invalid(observation) || invalid(raised) || invalid(reason)) {
                    printf "lead %s requires its observation with a locator, who raised it, and the evidence or reason for its disposition\n", lead > "/dev/stderr"
                    errors++
                }
            }
            section == "Carried From Prior Reviews" {
                item = trim($2); kind = trim($3); disposition = trim($4); evidence = trim($5)
                if (item ~ /^Item([[:space:]]|$)/ || item ~ /^:?-+:?$/) next
                carried_rows++
                if (NF != 6) {
                    printf "carried item %s row must have 4 columns (found %d)\n", (item == "" ? "<blank>" : item), NF - 2 > "/dev/stderr"
                    errors++
                    next
                }
                if (disposition !~ /^(CLOSED|FINDING|STILL-OPEN|NOT-APPLICABLE)([[:space:]]|$)/ ||
                    has_placeholder(disposition)) {
                    printf "carried item %s has disposition %s; use CLOSED (with evidence), FINDING F-NN, STILL-OPEN (reported as a limitation) or NOT-APPLICABLE\n", item, disposition > "/dev/stderr"
                    errors++
                } else if (disposition ~ /^FINDING([[:space:]]|$)/) {
                    if (!match(disposition, /^FINDING[[:space:]]+F-[0-9]+([^0-9]|$)/)) {
                        printf "carried item %s is FINDING without a concrete F-NN finding ID: %s\n", item, disposition > "/dev/stderr"
                        errors++
                    } else {
                        match(disposition, /F-[0-9]+/)
                        fid = substr(disposition, RSTART, RLENGTH)
                        if (index(known_findings, "," fid ",") == 0) {
                            printf "carried item %s references unknown finding %s\n", item, fid > "/dev/stderr"
                            errors++
                        }
                    }
                }
                if (invalid(item) || invalid(kind) || invalid(evidence)) {
                    printf "carried item %s requires its source, its kind and the evidence or reason for its disposition\n", item > "/dev/stderr"
                    errors++
                }
            }
            END {
                if (lead_rows == 0) {
                    print "leads table requires at least one row; hint: one row per lead any agent reported, or one NOT-APPLICABLE row saying none was recorded" > "/dev/stderr"
                    errors++
                }
                if (carried_rows == 0) {
                    print "carried-from-prior-reviews table requires at least one row; hint: one row per PARTIAL/OPEN row, blind spot, assumption and open lead of the prior review, or one NOT-APPLICABLE row for a first review of this target" > "/dev/stderr"
                    errors++
                }
                if (errors) exit 1
            }
        ' "$WORKSPACE/coverage.md"; then
            fail "$WORKSPACE/coverage.md: 2026-12 coverage rules validation failed"
        fi
    fi
    # The bundled atlas is one discovery/coverage method, not a mandatory way to
    # find vulnerabilities. If delta.md is used, validate its closure; otherwise
    # coverage.md must identify the alternative method and residual blind spots.
    if [ -f "$WORKSPACE/atlas/delta.md" ] && grep -Fq '?' "$WORKSPACE/atlas/delta.md"; then
        fail "$WORKSPACE/atlas/delta.md: final triage cannot contain unresolved placeholder rows"
    elif [ -f "$WORKSPACE/atlas/delta.md" ]; then
        while IFS= read -r delta_candidate; do
            [ -n "$delta_candidate" ] || continue
            if [ ! -f "$WORKSPACE/triage/candidates/$delta_candidate.md" ]; then
                fail "$WORKSPACE/atlas/delta.md: $delta_candidate has no per-candidate source file"
            fi
        done < <(awk '
            {
                line = $0
                while (match(line, /C-[0-9]+/)) {
                    print substr(line, RSTART, RLENGTH)
                    line = substr(line, RSTART + RLENGTH)
                }
            }
        ' "$WORKSPACE/atlas/delta.md" | LC_ALL=C sort -u)
    fi
fi

if grep -Eq 'Analysis status:[[:space:]]*(hypothesis|proposed|hunting)|Status:[[:space:]]*(PROPOSED|HUNTING|REPRODUCED|INDEPENDENTLY-VALIDATED|HUMAN-ACCEPTED|REJECTED|DUPLICATE|OUT-OF-SCOPE|INCONCLUSIVE)' "$WORKSPACE/findings.md"; then
    fail "$WORKSPACE/findings.md contains candidate lifecycle state; candidates must remain under triage/"
fi

finding_count="$(grep -Ec '^##[[:space:]]+F-[0-9]+([[:space:]]+.*)?$' "$WORKSPACE/findings.md" || true)"
finding_candidate_count="$(grep -Ec '^- Candidate ID / dedup key:[[:space:]]*C-[0-9]+[[:space:]]+/[[:space:]]+[^[:space:]].*$' "$WORKSPACE/findings.md" || true)"
if [ "$finding_count" -ne "$finding_candidate_count" ]; then
    fail "$WORKSPACE/findings.md: every accepted F-NN section must link exactly one concrete C-NN candidate/dedup key"
fi

if grep -Eq '^- Severity:[[:space:]]*' "$WORKSPACE/findings.md"; then
    fail "$WORKSPACE/findings.md uses the legacy '- Severity:' field; migrate each accepted finding to '- Original severity:' and add the retained reporting fields documented in SKILL.md"
fi
if grep -Eq '^###+[[:space:]]+F-[0-9]+' "$WORKSPACE/findings.md"; then
    fail "$WORKSPACE/findings.md: finding headings must be level-2 '## F-NN'; deeper headings are not parsed as findings; $HINT_HEADING"
fi

if ! awk -v require_signoff="$REQUIRE_SIGNOFF" -v strict_hashes="$STRICT_HASHES" '
    function trim(value) {
        sub(/^[ \t]+/, "", value)
        sub(/[ \t]+$/, "", value)
        return value
    }
    function invalid(value, lower) {
        lower = tolower(trim(value))
        return lower == "" || lower == "?" ||
               lower ~ /^(tbd|unknown)([[:space:]:-]|$)/ ||
               lower ~ /^(n\/a|none)([[:space:]:-]|$)/ ||
               lower ~ /<[^>]*>/
    }
    function has_iso_date(value) {
        return value ~ /(^|[^0-9])[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]([^0-9]|$)/
    }
    function states_positive_closure(value, lower) {
        lower = tolower(value)
        return lower ~ /(original mechanism closed|violated property holds|security property holds|proof obligation satisfied|exploit preconditions closed|vulnerable state transition unreachable)/
    }
    function reset_fields(   key) {
        for (key in seen) delete seen[key]
    }
    function finish_section(   required, count, i, field) {
        if (!in_finding) return
        required = "Candidate ID / dedup key;Target artifact IDs;Target locator;Reachability chain / evidence;Mechanism;Invariant violated;Original severity;Current remediation status;Current deployment;Deployment/state anchor;Evidence verdict;Verification evidence;Independent validation;Cost versus impact;Client response;Remediation baseline;Retest;Residual risk;Disclosure handling"
        # Integrity digest: bookkeeping, required only under --strict-hashes.
        if (strict_hashes) required = required ";Target lock SHA-256"
        # Human sign-off: report gate, required only under --report.
        if (require_signoff) required = required ";Human decision"
        count = split(required, required_fields, ";")
        for (i = 1; i <= count; i++) {
            field = required_fields[i]
            if (seen[field] != 1) {
                printf "finding section %s requires exactly one non-placeholder field: %s\n", heading, field > "/dev/stderr"
                errors++
            }
        }
        if (verdict !~ /^CONFIRMED-(DEPLOYED|RECONSTRUCTION|LOGIC)$/) {
            printf "finding section %s has non-accepted Evidence verdict: %s\n", heading, verdict > "/dev/stderr"
            errors++
        }
        deployment_lower = tolower(trim(current_deployment))
        if (deployment_lower !~ /^(confirmed exploitable|conditionally exposed|plausibly exposed|not exposed at pinned state|not deployed|unknown)$/) {
            printf "finding section %s has invalid Current deployment enum: %s\n", heading, current_deployment > "/dev/stderr"
            errors++
        }
        if (deployment_lower ~ /^(confirmed exploitable|conditionally exposed|plausibly exposed|not exposed at pinned state)$/ && verdict != "CONFIRMED-DEPLOYED") {
            printf "finding section %s makes a deployment-state claim without CONFIRMED-DEPLOYED evidence\n", heading > "/dev/stderr"
            errors++
        }
        state_anchor_lower = tolower(trim(state_anchor))
        if (deployment_lower ~ /^(confirmed exploitable|conditionally exposed|plausibly exposed|not exposed at pinned state)$/ &&
            state_anchor_lower ~ /^(not assessed|unknown|not applicable|not provided)([[:space:]:-]|$)/) {
            printf "finding section %s makes a deployment-state claim without an immutable Deployment/state anchor\n", heading > "/dev/stderr"
            errors++
        }
        remediation_lower = tolower(trim(remediation_status))
        if (remediation_lower !~ /^(open|fixed - verified|partially fixed|acknowledged|risk accepted|not yet retested)$/) {
            printf "finding section %s has invalid Current remediation status: %s\n", heading, remediation_status > "/dev/stderr"
            errors++
        }
        if (remediation_lower == "fixed - verified") {
            remediation_baseline_lower = tolower(trim(remediation_baseline))
            retest_lower = tolower(trim(retest))
            if (remediation_baseline_lower ~ /^(not provided|not assessed|unknown|not applicable)([[:space:]:-]|$)/) {
                printf "finding section %s is Fixed - Verified without an exact Remediation baseline\n", heading > "/dev/stderr"
                errors++
            }
            # The revision descriptor and retained manifest are validated
            # structurally below; the manifest digest is optional bookkeeping.
            if (retest_lower ~ /^(not yet retested|not assessed|unknown|not applicable)([[:space:]:-]|$)/) {
                printf "finding section %s is Fixed - Verified without substantive Retest evidence/result\n", heading > "/dev/stderr"
                errors++
            } else {
                if (!has_iso_date(retest)) {
                    printf "finding section %s is Fixed - Verified without a YYYY-MM-DD retest date\n", heading > "/dev/stderr"
                    errors++
                }
                if (!states_positive_closure(retest)) {
                    printf "finding section %s is Fixed - Verified without a positive original-mechanism/property closure result\n", heading > "/dev/stderr"
                    errors++
                }
            }
        }
        # CONFIRMED-DEPLOYED describes the fidelity of the evidence, not a promise
        # that the target remains exploitable now. Historical deployed evidence
        # may support a finding whose pinned current state is remediated, paused,
        # or otherwise not exposed. The converse gate above remains strict.
        if (candidate_link !~ /^C-[0-9]+[[:space:]]+\/[[:space:]]+[^[:space:]].*$/) {
            printf "finding section %s has invalid Candidate ID / dedup key grammar: %s\n", heading, candidate_link > "/dev/stderr"
            errors++
        }
    }
    function capture(field, prefix,   value) {
        if (index($0, prefix) != 1) return
        value = substr($0, length(prefix) + 1)
        sub(/^[ \t]*/, "", value)
        if (field != "Current deployment" && invalid(value)) return
        if (field == "Current deployment" && trim(value) == "") return
        seen[field]++
        if (field == "Candidate ID / dedup key") candidate_link = value
        if (field == "Original severity") severity = value
        if (field == "Current remediation status") remediation_status = value
        if (field == "Evidence verdict") verdict = value
        if (field == "Current deployment") current_deployment = value
        if (field == "Deployment/state anchor") state_anchor = value
        if (field == "Remediation baseline") remediation_baseline = value
        if (field == "Retest") retest = value
    }
    /^##[[:space:]]+F-/ {
        if ($0 !~ /^##[[:space:]]+F-[0-9]+([[:space:]]+.*)?$/) {
            printf "malformed finding heading: %s\n", $0 > "/dev/stderr"
            errors++
            finish_section()
            reset_fields()
            in_finding = 0
            next
        }
        finish_section()
        reset_fields()
        in_finding = 1
        heading = $0
        severity = ""
        remediation_status = ""
        verdict = ""
        current_deployment = ""
        state_anchor = ""
        remediation_baseline = ""
        retest = ""
        candidate_link = ""
        next
    }
    /^##[[:space:]]/ {
        finish_section()
        reset_fields()
        in_finding = 0
        next
    }
    in_finding {
        capture("Candidate ID / dedup key", "- Candidate ID / dedup key:")
        capture("Target lock SHA-256", "- Target lock SHA-256:")
        capture("Target artifact IDs", "- Target artifact IDs:")
        capture("Target locator", "- Target locator:")
        capture("Reachability chain / evidence", "- Reachability chain / evidence:")
        capture("Mechanism", "- Mechanism:")
        capture("Invariant violated", "- Invariant violated:")
        capture("Original severity", "- Original severity:")
        capture("Current remediation status", "- Current remediation status:")
        capture("Current deployment", "- Current deployment:")
        capture("Deployment/state anchor", "- Deployment/state anchor:")
        capture("Evidence verdict", "- Evidence verdict:")
        capture("Verification evidence", "- Verification evidence:")
        capture("Independent validation", "- Independent validation:")
        capture("Cost versus impact", "- Cost versus impact:")
        capture("Human decision", "- Human decision:")
        capture("Client response", "- Client response:")
        capture("Remediation baseline", "- Remediation baseline:")
        capture("Retest", "- Retest:")
        capture("Residual risk", "- Residual risk:")
        capture("Disclosure handling", "- Disclosure handling:")
    }
    END {
        finish_section()
        if (errors) exit 1
    }
' "$WORKSPACE/findings.md"; then
    fail "$WORKSPACE/findings.md: accepted finding schema validation failed"
fi

FIXED_FINDING_METADATA="$TMP_CHECK/fixed-finding-metadata.tsv"
awk '
    function trim(value) {
        sub(/^[ \t]+/, "", value)
        sub(/[ \t]+$/, "", value)
        return value
    }
    function after(prefix, value) {
        value = substr($0, length(prefix) + 1)
        sub(/^[ \t]*/, "", value)
        return value
    }
    function nz(value) {
        return (trim(value) == "") ? "NONE" : value
    }
    function finish() {
        if (in_finding && status == "Fixed - Verified") {
            print nz(finding_id) "\t" nz(baseline) "\t" nz(retest)
        }
    }
    /^##[[:space:]]+F-[0-9]+([[:space:]]+.*)?$/ {
        finish()
        in_finding = 1
        finding_id = baseline = retest = status = ""
        if (match($0, /F-[0-9]+/)) finding_id = substr($0, RSTART, RLENGTH)
        next
    }
    /^##[[:space:]]/ {
        finish()
        in_finding = 0
        next
    }
    in_finding && index($0, "- Current remediation status:") == 1 {
        status = trim(after("- Current remediation status:"))
    }
    in_finding && index($0, "- Remediation baseline:") == 1 {
        baseline = trim(after("- Remediation baseline:"))
    }
    in_finding && index($0, "- Retest:") == 1 {
        retest = trim(after("- Retest:"))
    }
    END { finish() }
' "$WORKSPACE/findings.md" > "$FIXED_FINDING_METADATA"

while IFS="$(printf '\t')" read -r fixed_id fixed_baseline fixed_retest; do
    [ -n "$fixed_id" ] || continue

    baseline_revision="$(structured_field_value "$fixed_baseline" "revision")"
    baseline_manifest="$(structured_field_value "$fixed_baseline" "manifest")"
    baseline_manifest_hash="$(structured_field_value "$fixed_baseline" "sha256")"
    if is_unset "$baseline_revision" || is_unset "$baseline_manifest"; then
        fail "$WORKSPACE/findings.md: $fixed_id Fixed - Verified remediation baseline must use revision=...; manifest=... (sha256=... optional unless --strict-hashes)"
    else
        if ! is_valid_revision_descriptor "$baseline_revision"; then
            fail "$WORKSPACE/findings.md: $fixed_id remediation revision must use a supported type:immutable-id descriptor"
        fi
        # The retained manifest must resolve; its digest is optional bookkeeping
        # and verified whenever recorded.
        verify_workspace_artifact_values "$WORKSPACE/findings.md: $fixed_id" \
            "remediation manifest" "remediation manifest SHA-256" \
            "$baseline_manifest" "$baseline_manifest_hash"
        case "$baseline_manifest" in
            /*|../*|*/../*) ;;
            *)
                if ! workspace_path_has_symlink "$baseline_manifest" && \
                   [ -f "$WORKSPACE/$baseline_manifest" ] && \
                   ! grep -Fq "$baseline_revision" "$WORKSPACE/$baseline_manifest"; then
                    fail "$WORKSPACE/findings.md: $fixed_id remediation manifest does not name revision $baseline_revision"
                fi
                ;;
        esac
    fi

    retest_reviewer="$(structured_field_value "$fixed_retest" "reviewer")"
    retest_date="$(structured_field_value "$fixed_retest" "date")"
    retest_method="$(structured_field_value "$fixed_retest" "method")"
    retest_evidence="$(structured_field_value "$fixed_retest" "evidence")"
    retest_hash="$(structured_field_value "$fixed_retest" "sha256")"
    retest_result="$(structured_field_value "$fixed_retest" "result")"
    if is_unset "$retest_reviewer" || is_unset "$retest_date" || \
       is_unset "$retest_method" || is_unset "$retest_evidence" || \
       is_unset "$retest_result"; then
        fail "$WORKSPACE/findings.md: $fixed_id Fixed - Verified retest must use reviewer=...; date=...; method=...; evidence=...; result=... (sha256=... optional unless --strict-hashes)"
    else
        if ! is_valid_iso_date "$retest_date"; then
            fail "$WORKSPACE/findings.md: $fixed_id retest date is not a real YYYY-MM-DD calendar date"
        fi
        verify_workspace_artifact_values "$WORKSPACE/findings.md: $fixed_id" \
            "retest evidence" "retest evidence SHA-256" \
            "$retest_evidence" "$retest_hash"
        if ! printf '%s\n' "$retest_result" | grep -Eqi \
            '(original mechanism closed|violated property holds|security property holds|proof obligation satisfied|exploit preconditions closed|vulnerable state transition unreachable)'; then
            fail "$WORKSPACE/findings.md: $fixed_id retest result does not state positive mechanism/property closure"
        fi
    fi
done < "$FIXED_FINDING_METADATA"

FINDING_LINKS="$TMP_CHECK/finding-links.tsv"
awk '
    function trim(value) {
        sub(/^[ \t]+/, "", value)
        sub(/[ \t]+$/, "", value)
        return value
    }
    function value_after(prefix, value) {
        value = substr($0, length(prefix) + 1)
        sub(/^[ \t]*/, "", value)
        return value
    }
    # Tab is IFS whitespace, so an empty column would collapse and silently
    # shift every later field. Optional fields emit an explicit absent marker.
    function nz(value) {
        return (trim(value) == "") ? "NONE" : value
    }
    function finish_section() {
        if (!in_finding) return
        print nz(finding_id) "\t" nz(candidate) "\t" nz(dedup) "\t" nz(reproducer) "\t" nz(validation) "\t" nz(human) "\t" nz(current) "\t" nz(verdict) "\t" nz(target_lock) "\t" nz(target_ids)
    }
    /^##[[:space:]]+F-[0-9]+([[:space:]]+.*)?$/ {
        finish_section()
        in_finding = 1
        if (match($0, /F-[0-9]+/)) finding_id = substr($0, RSTART, RLENGTH)
        candidate = dedup = reproducer = validation = human = current = verdict = target_lock = target_ids = ""
        next
    }
    in_finding && index($0, "- Target lock SHA-256:") == 1 { target_lock = value_after("- Target lock SHA-256:") }
    in_finding && index($0, "- Target artifact IDs:") == 1 { target_ids = value_after("- Target artifact IDs:") }
    in_finding && index($0, "- Candidate ID / dedup key:") == 1 {
        raw = value_after("- Candidate ID / dedup key:")
        slash = index(raw, " / ")
        if (slash > 0) {
            candidate = trim(substr(raw, 1, slash - 1))
            dedup = trim(substr(raw, slash + 3))
        }
    }
    in_finding && index($0, "- Verification evidence:") == 1 { reproducer = value_after("- Verification evidence:") }
    in_finding && index($0, "- Independent validation:") == 1 { validation = value_after("- Independent validation:") }
    in_finding && index($0, "- Human decision:") == 1 { human = value_after("- Human decision:") }
    in_finding && index($0, "- Current deployment:") == 1 { current = value_after("- Current deployment:") }
    in_finding && index($0, "- Evidence verdict:") == 1 { verdict = value_after("- Evidence verdict:") }
    /^##[[:space:]]/ && $0 !~ /^##[[:space:]]+F-[0-9]+([[:space:]]+.*)?$/ {
        finish_section()
        in_finding = 0
    }
    END { finish_section() }
' "$WORKSPACE/findings.md" > "$FINDING_LINKS"

duplicate_finding_candidate="$(awk -F '\t' '++seen[$2] == 2 { print $2; exit }' "$FINDING_LINKS")"
if [ -n "$duplicate_finding_candidate" ]; then
    fail "$WORKSPACE/findings.md: candidate $duplicate_finding_candidate is linked by more than one accepted finding"
fi

duplicate_finding_id="$(awk -F '\t' '++seen[$1] == 2 { print $1; exit }' "$FINDING_LINKS")"
if [ -n "$duplicate_finding_id" ]; then
    fail "$WORKSPACE/findings.md: finding ID $duplicate_finding_id appears more than once"
fi

HAS_CONFIRMED_DEPLOYED=0
while IFS="$(printf '\t')" read -r finding_id finding_candidate finding_dedup finding_reproducer finding_validation_link finding_human finding_current finding_verdict finding_target_lock_hash finding_target_ids; do
    [ -n "$finding_candidate" ] || continue
    finding_candidate_file="$WORKSPACE/triage/candidates/$finding_candidate.md"
    if [ ! -f "$finding_candidate_file" ]; then
        fail "$WORKSPACE/findings.md: linked candidate $finding_candidate does not exist"
        continue
    fi
    finding_candidate_status="$(field_value "$finding_candidate_file" "Status")"
    # Proof admits a finding: INDEPENDENTLY-VALIDATED is enough to be recorded.
    # HUMAN-ACCEPTED is the report gate and is required under --report.
    if [ "$REQUIRE_SIGNOFF" -eq 1 ]; then
        if [ "$finding_candidate_status" != "HUMAN-ACCEPTED" ]; then
            fail "$WORKSPACE/findings.md: --report requires linked candidate $finding_candidate to be HUMAN-ACCEPTED, not '$finding_candidate_status'"
        fi
    else
        case "$finding_candidate_status" in
            INDEPENDENTLY-VALIDATED|HUMAN-ACCEPTED) ;;
            *) fail "$WORKSPACE/findings.md: linked candidate $finding_candidate has status '$finding_candidate_status', not INDEPENDENTLY-VALIDATED or HUMAN-ACCEPTED" ;;
        esac
    fi
    candidate_dedup="$(field_value "$finding_candidate_file" "Dedup key")"
    if [ "$finding_dedup" != "$candidate_dedup" ]; then
        fail "$WORKSPACE/findings.md: $finding_candidate dedup key '$finding_dedup' does not match candidate key '$candidate_dedup'"
    fi
    if [ "$MODE" = "final" ]; then
        check_lock_binding_value "$WORKSPACE/findings.md: $finding_id" "$finding_target_lock_hash"
        validate_target_id_value "$WORKSPACE/findings.md: $finding_id" "$finding_target_ids"
        candidate_target_ids="$(field_value "$finding_candidate_file" "Target artifact IDs")"
        if [ "$finding_target_ids" != "$candidate_target_ids" ]; then
            fail "$WORKSPACE/findings.md: $finding_id/$finding_candidate target artifact IDs do not match its candidate"
        fi
    fi
    if [ "$finding_reproducer" != "triage/reproducers/$finding_candidate.md" ]; then
        fail "$WORKSPACE/findings.md: $finding_id/$finding_candidate must link its canonical reproducer manifest in the same finding section"
    fi
    if [ "$finding_validation_link" != "triage/validation/$finding_candidate.md" ]; then
        fail "$WORKSPACE/findings.md: $finding_id/$finding_candidate must link its independent validation record in the same finding section"
    fi
    finding_manifest="$WORKSPACE/triage/reproducers/$finding_candidate.md"
    if [ -L "$finding_manifest" ]; then
        fail "$finding_manifest: verification manifest must be a regular workspace file, not a symlink"
    elif [ -f "$finding_manifest" ]; then
        manifest_verdict="$(field_value "$finding_manifest" "Evidence verdict")"
        if [ "$finding_verdict" != "$manifest_verdict" ]; then
            fail "$WORKSPACE/findings.md: $finding_id/$finding_candidate verdict '$finding_verdict' does not match manifest verdict '$manifest_verdict'"
        fi
    fi
    finding_validation="$WORKSPACE/triage/validation/$finding_candidate.md"
    if [ -L "$finding_validation" ]; then
        fail "$finding_validation: validation record must be a regular workspace file, not a symlink"
    elif [ -f "$finding_validation" ]; then
        accepted_decision="$(field_value "$finding_validation" "Human decision / acceptor / date")"
        if [ "$REQUIRE_SIGNOFF" -eq 1 ] || \
           { ! is_unset "$finding_human" && ! is_unset "$accepted_decision"; }; then
            if [ "$finding_human" != "$accepted_decision" ]; then
                fail "$WORKSPACE/findings.md: $finding_id/$finding_candidate human decision does not match its validation record"
            fi
        fi
        validation_verdict="$(field_value "$finding_validation" "Evidence verdict")"
        if [ "$finding_verdict" != "$validation_verdict" ]; then
            fail "$WORKSPACE/findings.md: $finding_id/$finding_candidate verdict '$finding_verdict' does not match validation verdict '$validation_verdict'"
        fi
    fi
    if [ "$finding_verdict" = "CONFIRMED-DEPLOYED" ]; then
        HAS_CONFIRMED_DEPLOYED=1
    fi
done < "$FINDING_LINKS"

if [ "$HAS_CONFIRMED_DEPLOYED" -eq 1 ]; then
    require_table_substantive_field "$WORKSPACE/scope.md" "Deployment / program / package IDs"
    require_table_substantive_field "$WORKSPACE/target-lock.md" "Deployment / program / package IDs"
    if [ "$STRICT_HASHES" -eq 1 ]; then
        require_table_substantive_field "$WORKSPACE/scope.md" "Deployed bytecode / package hash"
        require_table_substantive_field "$WORKSPACE/target-lock.md" "Deployed bytecode / package hash"
    fi
    if [ "$MODE" = "final" ]; then
        validate_deployed_identity_format "${FORMAT_CHAIN:-$TARGET_CHAIN}" "$TARGET_DEPLOYMENT" "$TARGET_DEPLOYED_HASH"
    fi
fi

if [ -d "$WORKSPACE/triage/candidates" ]; then
    while IFS= read -r candidate_file; do
        [ -n "$candidate_file" ] || continue
        if [ -L "$candidate_file" ]; then
            fail "$candidate_file: candidate manifests must be regular workspace files, not symlinks"
            continue
        fi
        if [ ! -f "$candidate_file" ]; then
            fail "$candidate_file: candidate manifest is not a regular file"
            continue
        fi

        for field in \
            "Candidate ID" \
            "Target artifact IDs" \
            "Target component" \
            "Target revision" \
            "Deployment / package / program" \
            "Production build / configuration" \
            "Threat actor / entry" \
            "Required actor capabilities" \
            "Invariant" \
            "Mechanism and reachability evidence" \
            "Claimed impact / success criterion" \
            "Falsification / control" \
            "Verification manifest" \
            "Dedup key" \
            "Known-issue search" \
            "Producer" \
            "Producer context / timestamp" \
            "Cost versus impact" \
            "Potential severity / materiality" \
            "Coverage limitation" \
            "Canonical candidate / finding" \
            "Status" \
            "Disposition reason / evidence"; do
            require_field "$candidate_file" "$field"
        done

        for field in \
            "Target artifact IDs" \
            "Target component" \
            "Target revision" \
            "Production build / configuration" \
            "Threat actor / entry" \
            "Required actor capabilities" \
            "Invariant" \
            "Mechanism and reachability evidence" \
            "Claimed impact / success criterion" \
            "Falsification / control" \
            "Dedup key" \
            "Known-issue search" \
            "Producer" \
            "Producer context / timestamp" \
            "Cost versus impact" \
            "Potential severity / materiality" \
            "Disposition reason / evidence"; do
            require_substantive_field "$candidate_file" "$field"
        done
        check_lock_binding "$candidate_file" "Target lock SHA-256"
        require_field_when_strict_hashes "$candidate_file" "Source and verification artifact hashes"

        candidate_id="$(field_value "$candidate_file" "Candidate ID")"
        status="$(field_value "$candidate_file" "Status")"
        base="$(basename "$candidate_file" .md)"
        candidate_materiality_value="$(field_value "$candidate_file" "Potential severity / materiality")"
        if ! printf '%s\n' "$candidate_materiality_value" | grep -Eq '^.*[^[:space:]][[:space:]]+/[[:space:]]+(MATERIAL|NON-MATERIAL)$'; then
            fail "$candidate_file: Potential severity / materiality must use <engagement severity label> / MATERIAL or NON-MATERIAL"
        fi

        if [ "$MODE" = "final" ]; then
            validate_target_id_list "$candidate_file" "Target artifact IDs"
            candidate_target_ids="$(field_value "$candidate_file" "Target artifact IDs")"
            candidate_revision="$(field_value "$candidate_file" "Target revision")"
            candidate_deployment="$(field_value "$candidate_file" "Deployment / package / program")"
            candidate_build="$(field_value "$candidate_file" "Production build / configuration")"
            if [ "$candidate_revision" != "$TARGET_SOURCE_REVISION" ] && ! refers_to_lock "$candidate_revision"; then
                fail "$candidate_file: Target revision must exactly match target-lock.md; $HINT_LOCK_REF"
            fi
            if [ "$candidate_deployment" != "$TARGET_DEPLOYMENT" ] && ! refers_to_lock "$candidate_deployment"; then
                fail "$candidate_file: Deployment / package / program must exactly match target-lock.md; $HINT_LOCK_REF"
            fi
            if [ "$candidate_build" != "$TARGET_BUILD" ] && ! refers_to_lock "$candidate_build"; then
                fail "$candidate_file: Production build / configuration must exactly match target-lock.md; $HINT_LOCK_REF"
            fi
        fi

        if ! printf '%s\n' "$candidate_id" | grep -Eq '^C-[0-9]+$' || \
           ! printf '%s\n' "$base" | grep -Eq '^C-[0-9]+$'; then
            fail "$candidate_file: candidate ID and filename must use exact C-NN grammar"
        fi
        if [ "$candidate_id" != "$base" ]; then
            fail "$candidate_file: Candidate ID '$candidate_id' must match filename '$base'"
        fi

        case "$status" in
            PROPOSED|HUNTING|REPRODUCED|INDEPENDENTLY-VALIDATED|HUMAN-ACCEPTED|REJECTED|DUPLICATE|OUT-OF-SCOPE|INCONCLUSIVE) ;;
            *) fail "$candidate_file: invalid lifecycle status '$status'" ;;
        esac

        if [ "$MODE" = "final" ]; then
            case "$status" in
                INDEPENDENTLY-VALIDATED|HUMAN-ACCEPTED|REJECTED|DUPLICATE|OUT-OF-SCOPE|INCONCLUSIVE) ;;
                *) fail "$candidate_file: final triage requires a terminal disposition, not '$status'" ;;
            esac
        fi

        dedup_key="$(field_value "$candidate_file" "Dedup key")"
        if ! printf '%s\n' "$dedup_key" | awk -F '|' '
            function trim(value) {
                sub(/^[ \t]+/, "", value)
                sub(/[ \t]+$/, "", value)
                return value
            }
            NF != 3 { exit 1 }
            {
                for (i = 1; i <= 3; i++) {
                    value = tolower(trim($i))
                    if (value == "" || value == "n/a" || value == "none" ||
                        value == "?" || value == "tbd" || value == "unknown") exit 1
                }
            }
        '; then
            fail "$candidate_file: Dedup key must use non-empty root-cause|invariant|sink segments; $HINT_DEDUP"
        fi
        manifest_ref="$(field_value "$candidate_file" "Verification manifest")"
        if [ "$manifest_ref" != "triage/reproducers/$candidate_id.md" ]; then
            fail "$candidate_file: Verification manifest must be triage/reproducers/$candidate_id.md"
        fi

        if [ "$status" = "INCONCLUSIVE" ]; then
            coverage_limitation="$(field_value "$candidate_file" "Coverage limitation")"
            if [ "$coverage_limitation" = "N/A" ] || ! grep -Fq "$candidate_id" "$WORKSPACE/coverage.md"; then
                fail "$candidate_file: INCONCLUSIVE requires a C-ID-linked coverage.md limitation"
            fi
            candidate_materiality="$(field_value "$candidate_file" "Potential severity / materiality")"
            if ! awk -F '|' -v candidate="$candidate_id" -v candidate_materiality="$candidate_materiality" '
                function trim(value) {
                    sub(/^[ \t]+/, "", value)
                    sub(/[ \t]+$/, "", value)
                    return value
                }
                function invalid(value, lower) {
                    lower = tolower(trim(value))
                    return lower == "" || lower == "?" ||
                           lower ~ /^(tbd|unknown|n\/a|none)([[:space:]:-]|$)/ ||
                           lower ~ /<[a-z][^<>]*>/
                }
                /^##[[:space:]]+Candidate Limitations[[:space:]]*$/ { in_limitations = 1; next }
                in_limitations && /^##[[:space:]]/ { in_limitations = 0 }
                in_limitations && trim($2) == candidate {
                    rows++
                    if (NF != 8) {
                        printf "candidate limitation %s row must have exactly six columns\n", candidate > "/dev/stderr"
                        errors++
                    }
                    materiality = trim($3)
                    status = trim($4)
                    blocker = trim($5)
                    next_step = trim($6)
                    report_verdict = trim($7)
                }
                END {
                    if (rows != 1) {
                        printf "candidate limitation table requires exactly one row for %s (found %d)\n", candidate, rows > "/dev/stderr"
                        errors++
                    }
                    if (materiality != candidate_materiality) {
                        printf "candidate limitation %s severity/materiality must match its candidate\n", candidate > "/dev/stderr"
                        errors++
                    }
                    if (status !~ /^(PARTIAL|OPEN)$/) {
                        printf "candidate limitation %s status must be PARTIAL or OPEN\n", candidate > "/dev/stderr"
                        errors++
                    }
                    if (invalid(blocker) || invalid(next_step) || invalid(report_verdict)) {
                        printf "candidate limitation %s requires a substantive blocker, next step, and report verdict\n", candidate > "/dev/stderr"
                        errors++
                    }
                    if (candidate_materiality ~ /\/[[:space:]]*MATERIAL$/ && report_verdict != "INCOMPLETE") {
                        printf "MATERIAL INCONCLUSIVE candidate %s requires report verdict INCOMPLETE\n", candidate > "/dev/stderr"
                        errors++
                    }
                    if (errors) exit 1
                }
            ' "$WORKSPACE/coverage.md"; then
                fail "$candidate_file: structured INCONCLUSIVE closure validation failed"
            fi
        fi

        if [ "$status" = "DUPLICATE" ]; then
            canonical="$(field_value "$candidate_file" "Canonical candidate / finding")"
            if ! printf '%s\n' "$canonical" | grep -Eq '^(C|F)-[0-9]+$'; then
                fail "$candidate_file: DUPLICATE requires a canonical C-NN or F-NN reference"
            elif [ "$canonical" = "$candidate_id" ]; then
                fail "$candidate_file: DUPLICATE canonical reference cannot point to itself"
            else
                case "$canonical" in
                    C-*)
                        if [ ! -f "$WORKSPACE/triage/candidates/$canonical.md" ] || [ -L "$WORKSPACE/triage/candidates/$canonical.md" ]; then
                            fail "$candidate_file: canonical candidate $canonical does not exist as a regular candidate record"
                        fi
                        ;;
                    F-*)
                        if ! grep -Eq "^##[[:space:]]+$canonical([[:space:]]+.*)?$" "$WORKSPACE/findings.md"; then
                            fail "$candidate_file: canonical finding $canonical does not exist in findings.md"
                        fi
                        ;;
                esac
            fi
            if ! ledger_contains_key "$dedup_key"; then
                fail "$candidate_file: duplicate dedup key is missing from known-issues.md"
            elif printf '%s\n' "$canonical" | grep -Eq '^(C|F)-[0-9]+$' && \
                 ! ledger_contains_key_and_canonical "$dedup_key" "$canonical"; then
                fail "$candidate_file: known-issues.md does not bind dedup key '$dedup_key' to canonical $canonical"
            fi
        fi

        if [ "$status" = "REJECTED" ] && ! ledger_contains_key "$dedup_key"; then
            fail "$candidate_file: rejected dedup key and rationale must be recorded in known-issues.md"
        fi

        case "$status" in
            REPRODUCED|INDEPENDENTLY-VALIDATED|HUMAN-ACCEPTED)
                reproducer="$WORKSPACE/triage/reproducers/$candidate_id.md"
                if [ -L "$reproducer" ]; then
                    fail "$reproducer: verification manifest must be a regular workspace file, not a symlink"
                elif [ ! -f "$reproducer" ]; then
                    fail "$candidate_file: status $status requires $reproducer"
                else
                    for field in \
                        "Candidate" \
                        "Target artifact IDs" \
                        "Target/source revision and artifact hash" \
                        "Production build/profile or target-identity procedure" \
                        "Chain, deployment/configuration, dependencies" \
                        "Evidence verdict" \
                        "Target fidelity" \
                        "Target fidelity basis" \
                        "State anchor kind" \
                        "State anchor value" \
                        "Producer context and evidence revision" \
                        "Toolchain/OS versions" \
                        "Actor initial conditions and capital/capability acquisition" \
                        "Preconditions checked" \
                        "Action sequence or proof derivation" \
                        "Evidence method" \
                        "Primary verification artifact path" \
                        "Exact command or review procedure" \
                        "Claimed impact / success criterion" \
                        "Primary evidence path" \
                        "Falsification / control procedure and expected discriminator" \
                        "Falsification / control evidence path" \
                        "Production-state deviations" \
                        "Repeatability / proof-review result"; do
                        require_substantive_field "$reproducer" "$field"
                    done
                    check_lock_binding "$reproducer" "Target lock SHA-256"
                    reproducer_candidate="$(field_value "$reproducer" "Candidate")"
                    if [ "$reproducer_candidate" != "$candidate_id" ]; then
                        fail "$reproducer: Candidate '$reproducer_candidate' must match '$candidate_id'"
                    fi
                    if [ "$MODE" = "final" ]; then
                        validate_target_id_list "$reproducer" "Target artifact IDs"
                        reproducer_target_ids="$(field_value "$reproducer" "Target artifact IDs")"
                        if [ "$reproducer_target_ids" != "$candidate_target_ids" ]; then
                            fail "$reproducer: Target artifact IDs do not match $candidate_id"
                        fi

                        manifest_target_source="$(field_value "$reproducer" "Target/source revision and artifact hash")"
                        manifest_build="$(field_value "$reproducer" "Production build/profile or target-identity procedure")"
                        manifest_chain_config="$(field_value "$reproducer" "Chain, deployment/configuration, dependencies")"
                        case "$manifest_target_source" in
                            *"$TARGET_SOURCE_REVISION"*|*target-lock.md*) ;;
                            *) fail "$reproducer: target/source identity does not contain the locked source revision; $HINT_LOCK_REF" ;;
                        esac
                        case "$manifest_build" in
                            *"$TARGET_BUILD"*|*target-lock.md*) ;;
                            *) fail "$reproducer: production build identity does not contain the locked build/profile; $HINT_LOCK_REF" ;;
                        esac
                        if ! refers_to_lock "$manifest_chain_config"; then
                            for locked_value in "$TARGET_CHAIN" "$TARGET_DEPLOYMENT" "$TARGET_CONFIGURATION"; do
                                case "$manifest_chain_config" in
                                    *"$locked_value"*) ;;
                                    *) fail "$reproducer: chain/deployment/configuration does not contain locked value '$locked_value'; $HINT_LOCK_REF" ;;
                                esac
                            done
                        fi
                    fi
                    manifest_verdict="$(field_value "$reproducer" "Evidence verdict")"
                    target_fidelity="$(field_value "$reproducer" "Target fidelity")"
                    state_anchor_kind="$(field_value "$reproducer" "State anchor kind")"
                    state_anchor_value="$(field_value "$reproducer" "State anchor value")"
                    case "$manifest_verdict/$target_fidelity" in
                        CONFIRMED-DEPLOYED/DEPLOYED|CONFIRMED-RECONSTRUCTION/RECONSTRUCTION|CONFIRMED-LOGIC/LOGIC) ;;
                        *) fail "$reproducer: Evidence verdict '$manifest_verdict' contradicts Target fidelity '$target_fidelity'" ;;
                    esac
                    if [ "$MODE" = "final" ] && [ "$manifest_verdict" = "CONFIRMED-DEPLOYED" ] && \
                       ! is_unset "$TARGET_DEPLOYED_HASH" && ! is_non_substantive "$TARGET_DEPLOYED_HASH"; then
                        case "$manifest_target_source" in
                            *"$TARGET_DEPLOYED_HASH"*|*target-lock.md*) ;;
                            *) fail "$reproducer: deployed target/source identity does not contain the locked deployed hash; $HINT_LOCK_REF" ;;
                        esac
                    fi
                    case "$state_anchor_kind" in
                        BLOCK|SLOT|LEDGER|TRANSACTION|OBJECT-VERSIONS|STATE-ROOT|SNAPSHOT|DEPLOYMENT-VERSION|SOURCE-REVISION|PRE-DEPLOYMENT|OTHER-PINNED) ;;
                        *) fail "$reproducer: invalid State anchor kind '$state_anchor_kind'" ;;
                    esac
                    if printf '%s\n' "$state_anchor_value" | grep -Eiq '(^|[^[:alnum:]_])(latest|head)([^[:alnum:]_]|$)'; then
                        fail "$reproducer: State anchor value must be pinned, not latest/head"
                    fi
                    case "$state_anchor_kind" in
                        BLOCK|SLOT|LEDGER)
                            if ! printf '%s\n' "$state_anchor_value" | grep -Eq '^[1-9][0-9]*$'; then
                                fail "$reproducer: $state_anchor_kind State anchor value must be a positive integer"
                            fi
                            ;;
                        TRANSACTION)
                            case "${FORMAT_CHAIN:-${TARGET_CHAIN:-}}" in
                                no-native-format)
                                    if [ -z "$state_anchor_value" ]; then
                                        fail "$reproducer: TRANSACTION anchor must name the transaction in the chain's own format"
                                    fi
                                    ;;
                                solana)
                                    if ! printf '%s\n' "$state_anchor_value" | grep -Eq '^[1-9A-HJ-NP-Za-km-z]{64,100}$'; then
                                        fail "$reproducer: Solana TRANSACTION anchor must be a base58 transaction signature"
                                    fi
                                    ;;
                                stellar)
                                    if ! printf '%s\n' "$state_anchor_value" | grep -Eq '^[0-9a-fA-F]{64}$'; then
                                        fail "$reproducer: Stellar TRANSACTION anchor must be a 64-character hexadecimal transaction hash"
                                    fi
                                    ;;
                                sui)
                                    if ! printf '%s\n' "$state_anchor_value" | grep -Eq '^[1-9A-HJ-NP-Za-km-z]{32,64}$'; then
                                        fail "$reproducer: Sui TRANSACTION anchor must be a base58 transaction digest"
                                    fi
                                    ;;
                                *)
                                    if ! printf '%s\n' "$state_anchor_value" | grep -Eq '^0x[0-9a-fA-F]{64}$'; then
                                        fail "$reproducer: EVM TRANSACTION anchor must be a 32-byte transaction hash"
                                    fi
                                    ;;
                            esac
                            ;;
                        OBJECT-VERSIONS)
                            if ! printf '%s\n' "$state_anchor_value" | grep -Eq '^0x[0-9a-fA-F]{1,64}@[1-9][0-9]*(,0x[0-9a-fA-F]{1,64}@[1-9][0-9]*)*$'; then
                                fail "$reproducer: OBJECT-VERSIONS anchor must use object-id@positive-version entries"
                            fi
                            ;;
                        STATE-ROOT)
                            if ! printf '%s\n' "$state_anchor_value" | grep -Eq '^(0x[0-9a-fA-F]{64}|[1-9A-HJ-NP-Za-km-z]{32,64})$'; then
                                fail "$reproducer: STATE-ROOT anchor must be a structured 32-byte hex/base58 digest"
                            fi
                            ;;
                        SNAPSHOT)
                            if ! printf '%s\n' "$state_anchor_value" | grep -Eq '^(sha256[:=])?[0-9a-fA-F]{64}$'; then
                                fail "$reproducer: SNAPSHOT anchor must be content-addressed by SHA-256"
                            fi
                            ;;
                        DEPLOYMENT-VERSION|SOURCE-REVISION|PRE-DEPLOYMENT)
                            if ! printf '%s\n' "$state_anchor_value" | grep -Eq '^([0-9a-fA-F]{7,64}|[[:alnum:]_.:-]*[0-9][[:alnum:]_.:-]*)$'; then
                                fail "$reproducer: $state_anchor_kind anchor must be an immutable revision/version identifier"
                            fi
                            ;;
                        OTHER-PINNED)
                            if ! printf '%s\n' "$state_anchor_value" | grep -Eq '^[[:alnum:]_.-]+[=:][^[:space:]]*[0-9][^[:space:]]*$'; then
                                fail "$reproducer: OTHER-PINNED State anchor value must use a named immutable/versioned anchor such as epoch=123"
                            fi
                            ;;
                    esac
                    if [ "$target_fidelity" = "DEPLOYED" ]; then
                        case "$state_anchor_kind" in
                            SOURCE-REVISION|PRE-DEPLOYMENT)
                                fail "$reproducer: DEPLOYED fidelity requires a deployed-state anchor kind"
                                ;;
                        esac
                    fi
                    verify_workspace_artifact "$reproducer" "Primary verification artifact path" "Primary verification artifact SHA-256"
                    verify_workspace_artifact "$reproducer" "Primary evidence path" "Primary evidence SHA-256"
                    verify_workspace_artifact "$reproducer" "Falsification / control evidence path" "Falsification / control evidence SHA-256"
                fi
                ;;
        esac

        case "$status" in
            INDEPENDENTLY-VALIDATED|HUMAN-ACCEPTED)
                validation="$WORKSPACE/triage/validation/$candidate_id.md"
                if [ -L "$validation" ]; then
                    fail "$validation: validation record must be a regular workspace file, not a symlink"
                elif [ ! -f "$validation" ]; then
                    fail "$candidate_file: status $status requires $validation"
                else
                    for field in \
                        "Candidate" \
                        "Target artifact IDs" \
                        "Validator" \
                        "Validator context / timestamp" \
                        "Independent from producer" \
                        "Independent verification procedure" \
                        "Target identity / production configuration" \
                        "Independent verification result" \
                        "Evidence verdict" \
                        "Target fidelity verdict" \
                        "Actor/reachability verdict" \
                        "Impossible-state review" \
                        "Impact criterion and falsification result" \
                        "Dedup disposition" \
                        "Actor cost versus impact" \
                        "Recommendation" \
                        "Decision reason" \
                        "Validation evidence path"; do
                        require_substantive_field "$validation" "$field"
                    done
                    check_lock_binding "$validation" "Target lock SHA-256"

                    validation_candidate="$(field_value "$validation" "Candidate")"
                    if [ "$validation_candidate" != "$candidate_id" ]; then
                        fail "$validation: Candidate '$validation_candidate' must match '$candidate_id'"
                    fi
                    if [ "$MODE" = "final" ]; then
                        validate_target_id_list "$validation" "Target artifact IDs"
                        validation_target_ids="$(field_value "$validation" "Target artifact IDs")"
                        if [ "$validation_target_ids" != "$candidate_target_ids" ]; then
                            fail "$validation: Target artifact IDs do not match $candidate_id"
                        fi
                        validation_target_identity="$(field_value "$validation" "Target identity / production configuration")"
                        if ! refers_to_lock "$validation_target_identity"; then
                            for locked_value in "$TARGET_SOURCE_REVISION" "$TARGET_BUILD" "$TARGET_CHAIN" "$TARGET_DEPLOYMENT" "$TARGET_CONFIGURATION"; do
                                case "$validation_target_identity" in
                                    *"$locked_value"*) ;;
                                    *) fail "$validation: target identity/configuration does not contain locked value '$locked_value'; $HINT_LOCK_REF" ;;
                                esac
                            done
                        fi
                    fi
                    verify_workspace_artifact "$validation" "Validation evidence path" "Validation evidence SHA-256"

                    validation_evidence_verdict="$(field_value "$validation" "Evidence verdict")"
                    if [ "$MODE" = "final" ] && [ "$validation_evidence_verdict" = "CONFIRMED-DEPLOYED" ] && \
                       ! is_unset "$TARGET_DEPLOYED_HASH" && ! is_non_substantive "$TARGET_DEPLOYED_HASH"; then
                        case "$validation_target_identity" in
                            *"$TARGET_DEPLOYED_HASH"*|*target-lock.md*) ;;
                            *) fail "$validation: deployed target identity/configuration does not contain the locked deployed hash; $HINT_LOCK_REF" ;;
                        esac
                    fi
                    manifest_path="$WORKSPACE/triage/reproducers/$candidate_id.md"
                    if [ -f "$manifest_path" ] && [ ! -L "$manifest_path" ]; then
                        manifest_evidence_verdict="$(field_value "$manifest_path" "Evidence verdict")"
                        if [ "$validation_evidence_verdict" != "$manifest_evidence_verdict" ]; then
                            fail "$validation: Evidence verdict '$validation_evidence_verdict' does not match manifest verdict '$manifest_evidence_verdict'"
                        fi
                    else
                        fail "$validation: cannot compare Evidence verdict because canonical manifest is missing or unsafe"
                    fi

                    producer="$(normalize_actor "$(field_value "$candidate_file" "Producer")")"
                    validator="$(normalize_actor "$(field_value "$validation" "Validator")")"
                    independent="$(field_value "$validation" "Independent from producer" | tr '[:upper:]' '[:lower:]')"
                    if [ "$producer" = "$validator" ]; then
                        fail "$validation: validator must differ from producer '$producer'"
                    fi
                    case "$independent" in
                        yes|true|confirmed) ;;
                        *) fail "$validation: 'Independent from producer' must be yes/true/confirmed; $HINT_INDEPENDENT" ;;
                    esac

                    reachability="$(field_value "$validation" "Actor/reachability verdict" | tr '[:lower:]' '[:upper:]')"
                    impossible_state="$(field_value "$validation" "Impossible-state review" | tr '[:lower:]' '[:upper:]')"
                    oracle_result="$(field_value "$validation" "Impact criterion and falsification result" | tr '[:lower:]' '[:upper:]')"
                    fidelity_result="$(field_value "$validation" "Target fidelity verdict" | tr '[:lower:]' '[:upper:]')"
                    dedup_result="$(field_value "$validation" "Dedup disposition" | tr '[:lower:]' '[:upper:]')"
                    recommendation="$(field_value "$validation" "Recommendation" | tr '[:lower:]' '[:upper:]')"

                    # A verdict word may be followed by a space or punctuation
                    # ("CONFIRMED, realAssets fell 29%"), never run into a word.
                    if ! printf '%s\n' "$reachability" | grep -Eq '^(PASS|CONFIRMED)([^[:alnum:]]|$)'; then
                        fail "$validation: 'Actor/reachability verdict' must start PASS or CONFIRMED; $HINT_VERDICT"
                    fi
                    if ! printf '%s\n' "$impossible_state" | grep -Eq '^(PASS|CONFIRMED)([^[:alnum:]]|$)'; then
                        fail "$validation: 'Impossible-state review' must start PASS or CONFIRMED; $HINT_VERDICT"
                    fi
                    if ! printf '%s\n' "$oracle_result" | grep -Eq '^(PASS|CONFIRMED)([^[:alnum:]]|$)'; then
                        fail "$validation: 'Impact criterion and falsification result' must start PASS or CONFIRMED; $HINT_VERDICT"
                    fi
                    if ! printf '%s\n' "$fidelity_result" | grep -Eq '^(PASS|CONFIRMED)([^[:alnum:]]|$)'; then
                        fail "$validation: 'Target fidelity verdict' must start PASS or CONFIRMED; $HINT_VERDICT"
                    fi
                    if ! printf '%s\n' "$dedup_result" | grep -Eq '^(NOVEL|UNIQUE|VARIANT-OF)([^[:alnum:]]|$)'; then
                        fail "$validation: 'Dedup disposition' must start NOVEL, UNIQUE, or VARIANT-OF (VARIANT-OF C-NN or F-NN)"
                    fi
                    if ! printf '%s\n' "$recommendation" | grep -Eq '^(INDEPENDENTLY-VALIDATED|ACCEPT)([^[:alnum:]]|$)'; then
                        fail "$validation: status $status requires 'Recommendation' to start INDEPENDENTLY-VALIDATED or ACCEPT"
                    fi
                fi
                ;;
        esac

    case "$status" in
        INDEPENDENTLY-VALIDATED|HUMAN-ACCEPTED)
            validation="$WORKSPACE/triage/validation/$candidate_id.md"
            # The signed decision is the report gate: enforced for a candidate
            # that claims HUMAN-ACCEPTED, and for every finding under --report.
            if [ "$status" = "HUMAN-ACCEPTED" ] || [ "$REQUIRE_SIGNOFF" -eq 1 ]; then
                if [ -f "$validation" ] && [ ! -L "$validation" ]; then
                    require_field "$validation" "Human decision / acceptor / date"
                    human_decision="$(field_value "$validation" "Human decision / acceptor / date")"
                    if ! printf '%s\n' "$human_decision" | grep -Eq '^ACCEPTED[[:space:]]*/[[:space:]]*[^/[:space:]][^/]*/[[:space:]]*[0-9]{4}-[0-9]{2}-[0-9]{2}[[:space:]]*$'; then
                        fail "$validation: human sign-off requires 'ACCEPTED / <human acceptor> / YYYY-MM-DD'"
                    fi
                fi
            fi
            if ! awk -F '\t' -v candidate="$candidate_id" '$2 == candidate { found = 1 } END { exit(found ? 0 : 1) }' "$FINDING_LINKS"; then
                fail "$candidate_file: $status candidate is not linked from findings.md"
            fi
            if ! ledger_contains_key "$dedup_key"; then
                fail "$candidate_file: recorded finding's dedup key is missing from known-issues.md"
            fi
            printf '%s\t%s\n' "$dedup_key" "$candidate_id" >> "$ACCEPTED_KEYS"
            ;;
    esac
    done < <(find "$WORKSPACE/triage/candidates" \( -type f -o -type l \) -name 'C-*.md' -print | LC_ALL=C sort)
fi

# ---------------------------------------------------------------------------
# --run-poc: the proof itself, not its paperwork. Re-run each manifest's
# 'Rerun command' and compare the result with what the record claims.
# ---------------------------------------------------------------------------
# A shell command may legitimately contain '<', '>' or '?', so the rerun
# fields use their own emptiness test rather than is_unset.
poc_field_unset() {
    case "$1" in
        ""|N/A*|n/a*|TBD*|tbd*|none*|NONE*) return 0 ;;
    esac
    return 1
}
poc_ran=0
poc_passed=0
poc_skipped=0
if [ "$RUN_POC" -eq 1 ] && [ -d "$WORKSPACE/triage/reproducers" ]; then
    WORKSPACE_ABS="$(cd "$WORKSPACE" && pwd -P)"
    if [ -z "$POC_SOURCE" ]; then
        POC_SOURCE="$WORKSPACE_ABS/contracts"
    fi
    if [ ! -d "$POC_SOURCE" ]; then
        fail "--run-poc: source directory '$POC_SOURCE' does not exist; pass --source <checkout at the locked revision>"
    else
        POC_SOURCE="$(cd "$POC_SOURCE" && pwd -P)"
        POC_TIMEOUT="${AUDIT_POC_TIMEOUT:-1800}"
        poc_timeout_bin=""
        if command -v timeout >/dev/null 2>&1; then
            poc_timeout_bin="timeout"
        elif command -v gtimeout >/dev/null 2>&1; then
            poc_timeout_bin="gtimeout"
        fi
        poc_run_dir="$WORKSPACE_ABS/tmp/run-poc/$(date -u +%Y%m%dT%H%M%SZ)-$$"
        mkdir -p "$poc_run_dir"
        while IFS= read -r poc_manifest; do
            poc_id="$(basename "$poc_manifest" .md)"
            poc_candidate="$WORKSPACE/triage/candidates/$poc_id.md"
            [ -f "$poc_candidate" ] || continue
            case "$(field_value "$poc_candidate" "Status")" in
                REPRODUCED|INDEPENDENTLY-VALIDATED|HUMAN-ACCEPTED) ;;
                *) continue ;;
            esac
            poc_command="$(field_value "$poc_manifest" "Rerun command")"
            poc_expected="$(field_value "$poc_manifest" "Rerun expected output")"
            if poc_field_unset "$poc_command"; then
                printf 'NOTE: %s has no Rerun command; its evidence is a review procedure and was not re-run.\n' "$poc_id" >&2
                poc_skipped=$((poc_skipped + 1))
                continue
            fi
            poc_log="$poc_run_dir/$poc_id.log"
            printf 'RUN:  %s: %s\n' "$poc_id" "$poc_command" >&2
            poc_ran=$((poc_ran + 1))
            poc_status=0
            if [ -n "$poc_timeout_bin" ]; then
                (cd "$WORKSPACE_ABS" && AUDIT_WORKSPACE="$WORKSPACE_ABS" AUDIT_SOURCE="$POC_SOURCE" \
                    "$poc_timeout_bin" "$POC_TIMEOUT" bash -c "$poc_command") >"$poc_log" 2>&1 </dev/null || poc_status=$?
            else
                (cd "$WORKSPACE_ABS" && AUDIT_WORKSPACE="$WORKSPACE_ABS" AUDIT_SOURCE="$POC_SOURCE" \
                    bash -c "$poc_command") >"$poc_log" 2>&1 </dev/null || poc_status=$?
            fi
            if [ "$poc_status" -ne 0 ]; then
                fail "$poc_manifest: Rerun command exited $poc_status; the recorded proof does not reproduce (log: tmp/run-poc/$(basename "$poc_run_dir")/$poc_id.log)"
                continue
            fi
            if ! poc_field_unset "$poc_expected" && ! grep -Fq -e "$poc_expected" "$poc_log"; then
                fail "$poc_manifest: Rerun command succeeded but its output lacks the recorded 'Rerun expected output' (log: tmp/run-poc/$(basename "$poc_run_dir")/$poc_id.log)"
                continue
            fi
            poc_passed=$((poc_passed + 1))
        done < <(find "$WORKSPACE/triage/reproducers" -type f -name 'C-*.md' -print | LC_ALL=C sort)
        printf 'PoC re-run: %s run, %s reproduced, %s without a Rerun command (logs: %s).\n' \
            "$poc_ran" "$poc_passed" "$poc_skipped" "tmp/run-poc/$(basename "$poc_run_dir")" >&2
    fi
fi

duplicate_accepted_key="$(awk -F '\t' '++seen[$1] == 2 { print $1; exit }' "$ACCEPTED_KEYS")"
if [ -n "$duplicate_accepted_key" ]; then
    fail "more than one recorded finding uses dedup key '$duplicate_accepted_key'"
fi

if [ "$failures" -ne 0 ]; then
    printf 'Triage check failed with %s error(s) [mode: %s%s%s].\n' "$failures" "$MODE" \
        "$([ "$REQUIRE_SIGNOFF" -eq 1 ] && printf ' --report')" \
        "$([ "$STRICT_HASHES" -eq 1 ] && printf ' --strict-hashes')" >&2
    printf 'Accepted field forms are documented in the workspace _template.md files and references/triage.md.\n' >&2
    exit 1
fi

printf 'Triage contract checks passed [mode: %s].\n' "$MODE"
