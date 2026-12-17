# Skills

Agent skills for on-chain work: one for **building** contracts that hold funds, one **proactive** (audit a deployment before it breaks), one **reactive** (reconstruct an exploit after it did).

Each skill is a directory of Markdown instructions plus its own scripts, chain config, PoC harnesses, and report templates. Drop one into your agent's skills directory and it works — no shared runtime. The one cross-skill link: `solidity-dev-loop`'s audit-lite pass loads parts of `contract-security-audit`, so install both.

| Skill | Question it answers | Chains |
| ----- | ------------------- | ------ |
| [`contract-security-audit`](audit/contract-security-audit/SKILL.md) | "Can this be exploited?" | EVM, Solana, Sui, Stellar |
| [`security-incident-analysis`](analysis/security-incident-analysis/SKILL.md) | "It *was* exploited — how, how much, where did the funds go, is it still bleeding?" | EVM (Ethereum + L2s) |
| [`solidity-dev-loop`](development/solidity-dev-loop/SKILL.md) | "How do we design, test and ship this contract so funds can never be stolen or locked?" | EVM (Solidity, Foundry) |

---

## contract-security-audit

Methodology-driven source audit whose defining property is that **discovery is unrestricted but claims are gated**. The skill does not prescribe how you find a bug — regex, AST queries, SAST, fuzzing, formal methods, or reading the code. It prescribes what may be written down as a finding: every candidate carries reachability, consequence, and falsification evidence and is independently validated before it reaches `findings.md`. Proof is the admission gate; a human auditor signs each finding off before any report is issued.

**Architecture** (four layers, in `references/`):

- **Spine** — `methodology.md`: chain-agnostic truth gates, optional reachability-atlas scaffold, A–J lenses, severity calibration. EVM/Solidity as the lingua franca.
- **Triage** — `triage.md`: the acceptance layer. Candidate contract, claim/evidence gates, independent validation, dedup, and the report-stage human sign-off. The source of truth for what enters `findings.md` and what may be reported.
- **Playbooks** — `playbook-solana.md`, `playbook-sui.md`, `playbook-stellar.md`: chain-native attack surfaces where the primitives diverge too far to translate in-head. EVM's playbook lives inline in the spine.
- **Metrics** — `metrics-{evm,solana,sui,stellar}.md`: known-pattern catalogs (triggers, vulnerable→fix pairs, historical pointers). A catalog match is a lead, never a validated finding.

**Flow** — 11 phases from setup through a signed-off internal report. Setup → source fetch + **target lock** (every relied-on artifact gets a `T-NN` ID and path; digests are optional for internal review, required for external delivery) → semantic model → optional reachability/coverage model → candidate registration → adversarial challenge → residual-surface sweep → verify + independent triage → severity calibration (Critical/High reserved for loss of funds or assets) → human sign-off → report. Closure is tracked continuously in `coverage.md`, where **an unresolved row is a stated limitation, never a silent pass** and a covered row states what its evidence ran against: a third-party surface exercised only on the project's own stand-ins is partial, not covered. An operation that a bot, keeper or runbook sequences across several transactions is a coverage row of its own, covered only when one reviewer followed it end to end.

**Output** — `audit-workspace/{protocol}/reports/{protocol}-{chain}-{date}.md`, plus a retained evidence trail. The workspace is the durable engagement record, not scratch space: nothing is auto-pruned just because a candidate was rejected or the report is written, except build output that is reproducible from retained inputs.

**Bundled** — `scripts/` (preflight, compat check, source fetch, on-chain collection, compiler-CVE check, atlas inventory, triage index/check with a mode that re-runs each recorded PoC, retention), `templates/simulation/` (Foundry fork PoCs: flash loan, oracle manipulation, reentrancy, share inflation, governance), `templates/solana/` (LiteSVM harness + fork replay), `templates/sui/` (Move exploits + localnet replay), `config/` (chain registry, compiler CVEs).

> Aptos appears only as comparative notes. A Sui playbook is not an Aptos audit — the skill halts rather than pretend otherwise.

## security-incident-analysis

Forensic post-mortem of a live or past incident, built on four axioms:

1. **On-chain state is the only witness.** Every claim pins to an explicit block number. Twitter figures, explorer labels, and the team's statement are hypotheses until a `balanceOf` delta, log sum, or fork replay confirms them. Never `latest` in evidence — it drifts and makes the report irreproducible.
2. **A drain is a hypothesis, not an observation.** A zero balance is equally consistent with theft, a migration, and an admin sweep. Rule out the boring cause — key compromise, governance action, benign migration — *before* theorizing about a clever bug. Identical fund-flow shape, completely different remediation.
3. **Root cause is replayed, not asserted.** A causal claim not reproduced on a fork *and* falsified by toggling the broken guard is a hypothesis.
4. **Every number is derived twice.** Loss is computed by event-log summation **and** balance-snapshot delta, and the two must reconcile. A wrong loss number is the most common way a public post-mortem gets torn apart.

**Flow** — 10 phases: intake & evidence freeze → confirm & scope the drain (baseline taken *before* the first attacker-touching tx) → actor map → reconstruct the trace including all setup/pre txs → root cause against the bundled taxonomy, read at exploit-time code → quantify loss twice, flash-loan principal excluded → fork replay + counterfactual → hop-by-hop fund tracing to mixer/bridge/CEX terminals → containment and residual risk (**a kill switch is not a fix**) → report.

Phases are artifacts, not a pipeline: a failed replay sends you back to root cause; a setup tx found while tracing funds becomes an actor-map entry.

**Output** — `reports/{incident}-{chain}-{date}.md`, separating CONFIRMED (on-chain / replay) from INFERRED evidence, with the residual-risk verdict up top.

**Bundled** — `scripts/` (preflight with archive-RPC probing, intake, drain-block finder, loss reconciliation), `references/` (incident methodology, vulnerability taxonomy), `templates/poc/ForkReplay.t.sol`, `templates/incident-report.md`, `config/chains.json`.

## solidity-dev-loop

A development loop for Solidity systems that hold user funds, distilled from two production projects and backtested against their incident history. One invariant governs every step: **user funds can never be seized or permanently locked**; bounded DoS with a recovery path is acceptable. Its guiding principle is less is more: nothing is added unless it is necessary, and the simpler logic wins.

**Flow** — four phases, each with an exit gate:

1. **Spec and architecture, two human gates.** The original requirements stay unedited. Before Gate 1 the agent works in parallel: an enriched PRD traced to the original, ranked open questions, a study of each third-party protocol (its routes, costs and native features, which often removes custom code), exit-liquidity research, design options that diverge first and then converge to two to four compared on the same dimensions (prototyped where they differ in lock risk or custom code), and an independent design review. Gate 1: the human answers and chooses. Gate 2: the human signs off TRD, architecture and delivery plan together. Small features get one light gate, amendments are deltas, existing codebases start with a reconstructed spec.
2. **Slices, test-first.** Each slice is one PR built as an inner loop: unit, fuzz, invariant (with adversarial handlers), fork tests against the real protocols that assert what the protocol recorded; arithmetic only through libraries; `src/` comments state behaviour, never development history.
3. **Deploy and operations.** Scripts, verifiers, runbooks and bots are in scope and audited.
4. **Verify.** Light checks on every change, heavy ones only at milestones (full-scope audit, high-run fuzz, deploy rehearsal; optional formal verification with Certora only in the final audit round). **audit-lite**, a light profile of `contract-security-audit`: auditor, validator and retester as separate fresh subagents (two models at milestones), a fix evaluated before it is coded (sites of the same class, who moves each new input, budgets, the simplest design), PoCs that become regression tests, a committed findings index; fixes are the agent's at any severity; the human decides at the gates, on design-layer deltas and on accepting a risk at High or above.

Design-layer findings go back as a spec delta through one human gate. The audit-fix-retest cycle ends on convergence or after three rounds, and the loop works around simple blockers instead of stopping.

**Bundled** — `references/templates.md` (PRD, questions, decision brief, decisions, protocol study, architecture, TRD tables, change plan, delivery plan, fix evaluation, findings index), `references/checklists.md` (adversary, valuation, exit liquidity, deploy, checks, formal verification), `references/audit-lite.md` (roles, modes, vocabulary, severity, feedback format).

---

## Install

Copy the skill directory (not the category directory) into your agent's skills path:

```bash
git clone git@github.com:mart1n2/skills.git
cd skills

# Claude
cp -R audit/contract-security-audit      "${CLAUDE_CONFIG_DIR:-$HOME/.claude}/skills/"
cp -R analysis/security-incident-analysis "${CLAUDE_CONFIG_DIR:-$HOME/.claude}/skills/"
cp -R development/solidity-dev-loop       "${CLAUDE_CONFIG_DIR:-$HOME/.claude}/skills/"

# Codex
cp -R audit/contract-security-audit "${CODEX_HOME:-$HOME/.codex}/skills/"
cp -R development/solidity-dev-loop    "${CODEX_HOME:-$HOME/.codex}/skills/"

# Hermes
cp -R audit/contract-security-audit "${HERMES_HOME:-$HOME/.hermes}/skills/"
```

`contract-security-audit` resolves its own install directory at runtime (`CONTRACT_AUDIT_SKILL_DIR` → Hermes → Codex → Claude), so each runtime uses its own private `.env` rather than silently borrowing another's. Override explicitly if you keep the skill somewhere else:

```bash
export CONTRACT_AUDIT_SKILL_DIR=/path/to/contract-security-audit
```

`security-incident-analysis` takes an explicit absolute `SKILL_DIR` in its Phase 0 block.

## Prerequisites

| Tool | Needed for |
| ---- | ---------- |
| `cast` ([Foundry](https://getfoundry.sh)) | all on-chain queries — **required** by the incident skill |
| `forge` | fork replay / PoC execution — required for incident Phase 6, optional for the audit skill |
| `jq` | chain resolution and evidence parsing (audit skill falls back to `python3`) |
| `curl` | explorer and RPC calls |

Both skills run their preflight first and report a mode of `full`, `degraded`, or `blocked` rather than failing halfway through.

## Configure

Each skill ships an `.env.example`. Copy it *inside the installed skill directory* and fill it in:

```bash
cp audit/contract-security-audit/.env.example      audit/contract-security-audit/.env
cp analysis/security-incident-analysis/.env.example analysis/security-incident-analysis/.env
```

- **Explorer** — one [Etherscan V2](https://etherscan.io/myapikey) key covers every supported EVM chain.
- **RPC** — the audit skill ships working public defaults. **The incident skill needs an archive-capable RPC** (Alchemy / Infura / QuickNode, or the keyless `https://eth.drpc.org` fallback): historical `--block` queries and fork replay against a pruned node return silently wrong state, which is worse than an error. Its preflight probes for archive capability and blocks if it can't find one.

`.env` is gitignored. So are the generated `audit-workspace/`, `incident-workspace/`, and `reports/` directories.

## Use

Ask your agent for the work; skill discovery handles the rest.

```
Audit the Foo vault at 0xabc… on Base.
Analyze the exploit in tx 0xdef… on Arbitrum.
Design an adapter that holds GMX GM tokens behind our Morpho vault, and the test plan.
```

## Test

Each skill carries a portable smoke suite, run in CI on macOS and Ubuntu — including invocation from zsh on macOS, and mocked Chainlist / official-RPC selection plus fail-closed evidence checks for the incident skill:

```bash
bash audit/contract-security-audit/scripts/test-skill.sh
bash analysis/security-incident-analysis/scripts/test-skill.sh
```

## Portability

Supported: **macOS** with zsh as the interactive shell and Apple Bash 3.2+, and **Linux** with Bash 3.2+. Run bundled scripts explicitly with `bash` rather than relying on the interactive shell. Contributions must avoid Bash 4-only features (`mapfile`, associative arrays, `${var,,}`, namerefs) and GNU-only tool flags without a Darwin fallback.

## License

MIT — see [LICENSE](LICENSE).

## Disclaimer

These skills are published for **research and educational purposes only**, and are provided as is under the MIT license — no warranty, no liability (see [LICENSE](LICENSE)).

They are tooling, not a security guarantee: the output is not a certification, absence of a reported finding is not evidence that no vulnerability exists, and agent-produced findings need qualified human review before anyone acts on them. Use them only on code you own or are explicitly authorized to test — the bundled PoC harnesses exist to prove a root cause on a local fork so it can be fixed and disclosed, not to attack a live deployment.
