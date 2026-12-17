# Hunter brief: {{PROTOCOL}} — surface: {{SURFACE}}

Target: {{REPO_OR_SOURCE_PATH}} at revision `{{REVISION}}` (chain: {{CHAIN}};
execution model: {{EXECUTION_MODEL}}). {{DIFF_RANGE_OR_FULL}}  <!-- delta: "Changed since <base>: <diff range>; unchanged code is in scope only where the change reaches it." Otherwise: "Full scope." -->
Deployed target: {{TARGET_LOCK_OR_NONE}}  <!-- "W/target-lock.md: test against these addresses and live parameters at block/ledger N", or "none: pre-deployment; configuration from <file>" -->
Workspace: `{{WORKSPACE}}` (W below). Work in your own checkout/worktree
detached at that revision: {{WORKTREE_INSTRUCTIONS}}. Never print `.env` values.
RPC for forks: {{RPC_AVAILABILITY}}.

## What the system is
{{ONE_PARAGRAPH_SYSTEM_SUMMARY}}

Spec and intent sources, in order of authority: {{SPEC_FILES_WITH_REQUIREMENT_IDS}}.
Operations/runbooks: {{RUNBOOK_FILES}}. Project rules: {{PROJECT_RULE_FILES}}.
Other project documents you may read as intent evidence (README, NatSpec,
design notes that are part of the spec): {{OTHER_INTENT_DOCS_OR_NONE}}.
External dependencies and what this code assumes of each: {{DEPENDENCY_TABLE}}.
Chain semantics and known patterns: {{CHAIN_REFERENCES}}  <!-- the playbook and catalog for this execution model from SKILL.md, or "none bundled: use the chain's own documentation" -->
Do NOT read: `audits/`, `audit-workspace/*/reports`, prior review notes, commit
messages, PR descriptions, or any chat or notes from the people who wrote the
code. Form your own view.

## Already known (do not re-report; check the fix instead)
{{KNOWN_ISSUES_LIST}}  <!-- F-NN: one line each, with the fix commit or the spec clause that accepts the risk; write "none" for a first audit, and then dedup is against your own candidates only -->
An accepted risk recorded in the spec is not a finding unless the recorded
acceptance is wrong about the mechanism or its bound.

Left open by earlier reviews of this target, on your surface (settle each:
closed with evidence, a candidate, or still open with the reason):
{{CARRIED_ITEMS_OR_NONE}}

## Your surface
Files: {{FILES_IN_SCOPE}}. Seams shared with other surfaces (check both sides of
each): {{SEAMS}}.
Operational flows through this surface: {{FLOWS_WITH_STEPS_OR_NONE}}  <!-- per flow, every step in order, including steps outside this surface: actor -> contract.function -> state it leaves behind. When the surface is a flow, Files lists every contract its steps touch -->
Between consecutive steps of a flow: who else can act on the state the earlier
step leaves, and what the later step assumes about it.

Invariants and requirement IDs to attack (non-exhaustive): {{INVARIANTS_AND_IDS}}.
Search backward from each violated property to what must be true for it to
fail, and forward from every real actor (anyone, depositor, keeper, privileged
roles within their powers, third-party admins, a donor of dust, a failing or
paused dependency) to its consequences. Treat runbook, bot and deployment
steps as code: what each reads, what it assumes, and what a griefer can make
it revert on. A spec/code mismatch with a security effect counts; style, gas
and NatSpec do not.

## Proving a candidate
For every candidate you believe is real, prove the violated property from the
real entry point, with the effect it claims: funds moved, assets locked,
authority exercised without its holder, accounting broken. A revert is the
effect when the claim is that something must not fail.
- Prefer an executable test: {{TEST_FILE_AND_NAMING}}  <!-- e.g. EVM: "{{TEST_DIR}}/{{AREA}}Audit.t.sol, tests named test_Audit_*"; Soroban: "tests/audit_{{AREA}}.rs, tests named test_audit_*"; per playbook § 3 -->
  Reuse existing fixtures; otherwise write the smallest stand-in that models only
  the external behaviour the claim depends on. Include a negative control: the
  same flow without the attack, which passes.
- Where a test cannot express the claim (deployed configuration, economic
  design, a script's effect), give the derivation with file:line references, or
  the pinned on-chain reads, so that someone else can check it.
- Build and run with your own output directories so parallel agents do not
  collide: `{{BUILD_COMMAND_WITH_OWN_OUTPUT_DIRS}}`
- Save the run log to `W/evidence/{{AREA}}-poc.log` and copy the test file to `W/poc/`.
- Try to falsify each candidate: realistic configuration, real third-party
  behaviour, spec intent. A failed reproduction is a lead, not a finding.
- A test that passes on the project's own stand-in of a third-party protocol
  is evidence about the stand-in, not about the protocol: a claim about the
  integration needs the protocol's own source or a fork behind it. A script
  is evidence once it has run, not once it has been read.
- Check the siblings: the other entry points that read or write the same
  state, the other adapters or markets built the same way, the mirror
  operation. Report the result for each.
- Do NOT modify `src/`, `script/`, docs or existing tests. Do not commit, push or
  change git state.

## Report back (your final message, nothing else)
The main auditor saves it verbatim to `W/agents/`. Per candidate:
```
title · file:line
actor and privileges needed · preconditions
mechanism (steps)
impact, measured by the proof (funds, lock, authority, accounting) · reaches loss of funds/assets: yes|no
proposed severity (Critical/High only with a path to loss or permanent lock of assets)
proof: test name · log path · pass/fail · the one shell line that re-runs it
       (or the derivation with file:line, or the pinned reads)
falsification result
siblings checked: each, with its result
dedup: vs known issues, spec-recorded accepted risks, your other candidates
```
Then, in this order:
1. **Leads**: per lead, the observation and its locator, the suspected
   implication, the strongest benign explanation, and the check that would
   settle it or the exact blocker. A feeling without an observation and a
   locator is not a lead.
2. **Checked and found sound**: one line each with what you checked, the
   evidence (existing test and log, evidence path, or `file:line` derivation),
   and what it ran against: `mock`, `fork` or deployed state. Do not spend
   search budget writing filler tests on clean logic just to produce a new test
   name — cite the existing suite log or `file:line` derivation, or leave
   unrun items for `PARTIAL`. Where a sound line rests on a refusal (a revert,
   a failed attempt), name the caller, role and state you used. A third-party
   surface you could check only against the project's stand-in, and a script
   you read but did not run, go under leads with the missing run.
3. **Not examined**: the state-changing external entries of your surface you
   did not examine, and the invariants and actors above you did not attack, by
   name, or "none".
4. **Properties the model lacks**: security properties you believe matter that
   this brief did not list, or "none".
5. **Carried items**: the result for each item left open by earlier reviews.

Be precise; no padding.
