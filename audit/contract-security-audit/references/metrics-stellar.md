# Stellar / Soroban Smart Contract Audit Metrics

> **Scope:** Soroban contracts on Stellar (Rust compiled to WebAssembly). Source-code-verifiable patterns.
>
> **Role in the skill (three-layer model):**
> - `methodology.md`: chain-agnostic truth-gate rationale and optional techniques; target-faithful evidence, not the catalog, establishes a claim.
> - `playbook-stellar.md`: Soroban-native semantics plus optional prompts, recipes and verification examples.
> - **this file**: the Soroban *known-pattern catalog*: gates `[STL-Gn]`, the patterns behind them, and where each was seen.
>
> **Not a checklist.** Absence of a matching pattern is not safety. A match is a candidate signal until reachability, consequence and target fidelity are established.
>
> **Provenance.** Unlike the other catalogs, this one is built mainly from audit findings rather than from exploits, because the public incident record for Soroban is short. The source is the [Soroban Audit Bank's list of audited projects](https://stellar.org/audit-bank/projects) (77 entries when read on 2026-12-17). 54 of those reports were obtained as text, 12 of them OtterSec reports downloaded from OtterSec's public report database (which lists Stellar audits the Audit Bank page does not) and their findings extracted by subagents working from the report text; every entry below paraphrases a finding and names its report and finding ID so it can be checked. An audit finding is a defect a reviewer reported, usually fixed before launch: it shows where this kind of code goes wrong, not that an attack happened. The incident section (§ 4) is separate.
>
> **What was not read:** reports behind a login (Halborn's portal: Rivool, Normal, Stellar Attestation Service), Hacken's Rozo report (refused), the Cantina Aquarius competition, and the entries with no report link. These were left out on purpose: the last 25 reports read mostly repeated patterns already here, so further reports had little to add. For two more only a public summary exists (§ 3).

---

## 1. Gate index

| Gate | One line | Section |
|------|----------|---------|
| [STL-G1] | A state-changing entry with no `require_auth`, or auth on a caller-supplied address | 2.1 |
| [STL-G2] | Authority that survives revocation, or a role checked by key presence | 2.1 |
| [STL-G3] | Auth demanded from the wrong party in a delegated path | 2.1 |
| [STL-G4] | An authorization tree that a callee the user did not choose can extend | 2.2 |
| [STL-G5] | `initialize` callable by anyone first, or again | 2.3 |
| [STL-G6] | Upgrade without the delay its parameters have | 2.4 |
| [STL-G7] | Deterministic deployment that a first caller can occupy | 2.4 |
| [STL-G8] | Entries whose expiry breaks the protocol | 2.5 |
| [STL-G9] | TTL extension that does not do what it says | 2.5 |
| [STL-G10] | Growing data in the instance entry or one ledger entry | 2.6 |
| [STL-G11] | A safety-critical operation that can exceed resource limits | 2.6 |
| [STL-G12] | A negative or unbounded `i128` | 2.7 |
| [STL-G13] | Overflow turned into a lock, a wrap, or a silent zero | 2.7 |
| [STL-G14] | Rounding or decimals that favour the user | 2.8 |
| [STL-G15] | A callee or address supplied by the caller and trusted | 2.9 |
| [STL-G16] | A token or classic-asset behaviour the contract did not model | 2.10 |
| [STL-G17] | Oracle output used without order, freshness or bounds | 2.11 |
| [STL-G18] | Accounting that does not reconcile | 2.12 |
| [STL-G19] | A bridge message that means two things, or one chain's rule missing on the other | 2.13 |
| [STL-G20] | Admin power wider than stated, or state changes nobody can observe | 2.14 |

---

## 2. Pattern catalog

Report pointers read `Project (firm year) ID`. Severities are the reports' own and their scales differ.

### 2.1 Authorization  ·  [STL-G1] [STL-G2] [STL-G3]

- **No auth on a privileged setter.** Enumerate every `pub fn` and name whose `require_auth` it calls. Tests that run under `mock_all_auths()` pass whether the call is there or not.
  Reflector (Code4rena 2025) H-01, a fee-configuration setter with the admin check missing; Phoenix (Veridise 2024) VUL-007, an unprotected function whose entries every staker's loop then walks; Alula (Halborn 2026) HAL-04, market state changeable without a privileged step.
- **Comparing an argument is not authentication.** A function that takes `sender` and compares it with the stored admin, without `require_auth`, authenticates nobody. The mirror image calls `require_auth` on an address from the arguments and never ties it to the stored role, or computes the role check and ignores its result.
  Phoenix (Veridise 2024) VUL-001; Tricorn (Coinspect 2024) TRI-001; Wombat (Veridise 2024) VUL-004, VUL-001, an upgrade anyone could perform; BondHive (CoinFabrik 2024) CR-03.
- **`require_auth_for_args` that signs too little.** An authorization covering only the token and amount can be lifted into another call with a different recipient.
  Tricorn TRI-003.
- **A nested `require_auth` the signed tree does not cover.**
  Peridot (Halborn 2026) HAL-43.
- **Custom-account policy keyed on one function name.** A `__check_auth` health check on borrow that withdraw and transfer skip; signature verification that accepts duplicates.
  Peridot HAL-34, HAL-57.
- **Arguments that move between signing and execution.** Where the signed sub-invocation arguments come from an on-chain estimate, a state change in between makes the authorization mismatch and the call fail: a liveness defect of the auth model, not a theft.
  Aquarius (CoinFabrik 2024) EN-04, EN-05; Peridot (Halborn 2026) HAL-16, interest accrued between simulation and execution invalidating repay and liquidation.
- **Auth on the caller, not on the object.** `require_auth` shows who called, not that the record being changed is theirs: a role check on a list the caller owns, applied to a registration that belongs to another list; a restriction flag never read on one path; a right that outlives the role that granted it.
  GrantPicks (Veridise 2025) VUL-001, VUL-004, VUL-036.
- **Roles checked by presence, not value.** A role map whose entry is set to `false` on revocation still answers `is_some()`.
  TokenOps (Runtime Verification 2025) A3; A2 shows the companion bug, a role counter that drifts from the map.
- **The wrong signer in a delegated path.** `transfer_from` and `burn_from` that call a public function requiring the owner's auth need two signatures and defeat delegation; the reverse mistake needs none.
  EquitX (Runtime Verification 2025) A5.
- **Acting on someone who did not consent.** A flash loan that can be triggered for an arbitrary receiver charges that receiver.
  Alula (Halborn 2026) HAL-07.
- **A privilege wider than its role.** An overwrite-without-checks path open to every relayer rather than the admin.
  Band (Runtime Verification 2024) A3.
- **Handover.** A new admin that never signs; a one-step owner change; renouncing with no successor.
  Blend (Certora 2024) BLRC-010; HOT Bridge (Veridise 2025) L-002; OrbitCDP (Veridise 2024) VUL-005; Spiko (Halborn 2025) HAL-02.

### 2.2 The authorization tree as an attack surface  ·  [STL-G4]

- A signature covers the sub-invocations under it. A contract that calls a caller-supplied "token" before validating it lets that contract request nested authorizations from the user who is signing for the legitimate one.
  Aquarius (Certora 2024) M-02, treated as a framework-level issue and mitigated only in the front end; Allbridge Core (Quarkslab 2024) INFO-2, the token called before the pool check.
- A contract acting as invoker authorizes only its own sub-call tree. A wallet that passes invoker auth entries cannot run a proposal that needs another party's authorization.
  Volta (Zellic 2026) 4.3.
- A permissionless dispatcher that does not itself call `require_auth` cannot bind the authorizations its targets need; they become separate top-level entries an observer can copy and use first, or use outside the flow.
  Pyth Pro (Zellic 2026) 3.2.
- **Malicious tokens or pairs adding entries to the tree the user signs.**
  Soroswap (OtterSec 2023) SUG-02, the earliest report of the class; mitigated only by front-end warnings.
- **`authorize_as_current_contract` with flattened entries.** Passing nested authorizations as a flat list lets the host match them in an order or context the contract did not intend: broader authorization than designed.
  Rango (OtterSec 2026) SUG-02.
- **Signed messages and proofs without domain separation.** A proof or signature carrying only an expiry, with no nonce, network or contract address, can be replayed to roll state back or used on another network or instance; a signed action with no deadline stays valid until its nonce moves.
  Mercury Labs Sollpay (OtterSec 2026) ADV-01, ADV-02.

### 2.3 Initialization  ·  [STL-G5]

- **Deploy, then initialize, is a race.** Setup spread over several transactions can be claimed in between.
  EquitX (Runtime Verification 2025) A2; HOT Bridge (Veridise 2025) B-011 on the NEAR side, the same class; Soroswap Aggregator (Runtime Verification 2024) A1; ClickPesa (Runtime Verification 2024) A1, permanent because the contract is immutable; Huma (Certora 2024) L-01.
- **`init` without a guard is a re-init.** The admin, or anyone, overwrites what was meant to be fixed.
  EquitX A3, B4; the accepted fix in both was the Soroban constructor. BondHive (CoinFabrik 2024) CR-01, CR-02; Wombat (Veridise 2024) VUL-005, a token whose decimals anyone could rewrite; Aquarius (CoinFabrik 2024) MI-01, a second init that silently keeps the old admin.
- **A guard inferred from one key.** "Initialized" read from whether the admin or one configuration key exists; a partial setup locks the rest out.
  Blend (Certora 2024) BLRC-004; OctoLend (Runtime Verification 2026) B5.
- **State that should start empty arriving set, and validation that only one path runs.** Milestones created already approved; an update path that skips the init path's checks; validation in the factory but not in the pool's own `initialize`; a factory that forwards raw init arguments.
  Trustless Work (Runtime Verification 2025) A03, A04, B07; Aquarius (Certora 2024) L-05; TokenOps (Runtime Verification 2025) A4.
- **What is callable before init.**
  Band (Runtime Verification 2024), properties not held.
- **A constructor that trusts its arguments.** Constructors removed the init race but not the need to authenticate: an admin stored without its `require_auth`, a factory address accepted from whoever deploys, so a vault can claim to belong to a factory it does not.
  Mercury Labs Sollpay (OtterSec 2026) SUG-08; DeFindex (OtterSec 2025) SUG-00.3.
- **One-time setup that stores an admin who never signed.** `require_auth` on the caller-supplied admin, then a different value stored.
  Reflector (OtterSec 2024) ADV-02.
- **A constructor that leaves slots unwritten.** A value read with `unwrap_or(0)` takes its default until someone sets it; where that value is a timelock delay, every timelocked action is instant from deployment, and the first set is unprotected.
  Matrixdock XAUm (Runtime Verification 2026) A1, B3.

### 2.4 Upgrade and deployment  ·  [STL-G6] [STL-G7]

- **An instant upgrade cancels every other delay.** Where fee and ownership changes go through commit and apply but `upgrade` only checks the admin, the timelock protects nothing.
  Aquarius (Certora 2024) H-01. Upgrade with no delay is common and worth stating each time: FxDAO (Runtime Verification 2024) B1; Reflector (Code4rena 2025) L-04; Band (Runtime Verification 2024) A6; Estrela (Quarkslab 2024) LOW-1, LOW-2.
- **Upgrade power is mint power.** One key that can replace the code can do anything the code can.
  OrbitCDP (Veridise 2024) VUL-001; Aquarius M-03, where the same hot key also ran daily operations.
- **A weaker gate on upgrade than on lesser actions.** A check present on one governance action and absent on the one that can replace the code; a queued upgrade only its proposer can cancel.
  Pyth Pro (Zellic 2026) 3.1, a retired guardian set able to upgrade during its grace window; Matrixdock XAUm (Runtime Verification 2026) B4.
- **Upgrade and migration as separate invocations.** An upgrade path with no caller authorization lets a front-runner lift the upgrade authorization and upgrade without running the migration.
  Axelar ITS (OtterSec 2025) ADV-00.
- **Upgrade held by a lesser role.**
  Wombat (Veridise 2024) VUL-022.
- **An immutable contract that depends on a mutable one.** No upgrade path and no pause, calling an oracle whose owner can change its configuration or code.
  ClickPesa (Runtime Verification 2024) A2.
- **The upgrade path itself.** An authorization that does not match the admin path, so the upgrade cannot be executed; a WASM hash that cannot be checked on chain before the upgrade; WASM hashes taken from the caller.
  Alula (Halborn 2026) HAL-21; Volta (Zellic 2026) 4.4; Phoenix (Veridise 2024) VUL-004.
- **Deterministic addresses.** A permissionless factory with a caller-supplied salt can be front-run to block a deployment; a pair's only possible pool can be created first by a squatter who becomes its upgrade admin; a constant salt allows one child; an address derived from token addresses cannot follow a token that migrates.
  Spectra (Certora 2026) L-04; Phoenix (Veridise 2024) VUL-005; Aquarius (Certora 2024) L-03, L-01; Blend Capital (OtterSec 2024) ADV-03, a pool address that depended on the salt alone; Mercury Labs Sollpay (OtterSec 2026) SUG-07.
- **Idempotent host calls.** Uploading a WASM that already exists returns its hash rather than failing, so uniqueness and provenance are the contract's job.
  Scaffold Registry (Veridise 2025) VUL-004, VUL-005.
- **The size limit shapes the design.** Role separation that could not ship because it pushed the WASM over the limit.
  Slender (Certora 2024) M-4.

### 2.5 Storage lifetime  ·  [STL-G8] [STL-G9]

- **Nothing extends the entries.** A contract that never bumps its TTLs stops working when they are archived, and so do the contracts that depend on it.
  Scaffold Registry (Veridise 2025) VUL-003; Trustless Work (Runtime Verification 2025) B09, a dormant escrow with no restore path in the backend; TokenOps (Runtime Verification 2025) B2.
- **Extended on first write only.** Configuration and fee accumulators written once and read rarely are the ones missed.
  Spectra (Certora 2026) L-05.
- **A business deadline left to a TTL.** Proposals in temporary storage with a one-week TTL bumped only on activity vanish after a quiet week, whatever their deadline.
  Volta (Oak Security 2025) 3.
- **Replay protection that expires.** A used nonce in temporary storage, or one an admin purges, becomes replayable once it is gone unless the signed message bounds its own freshness. A guard in persistent storage behaves differently: once archived it is not read as absent, the transaction fails until the entry is restored (§ 3.1).
  HOT Bridge (Veridise 2025) B-003, with different windows on the two chains (APP-003); Allbridge Core (Quarkslab 2024) § 3.3.4 raised it for a persistent guard.
- **Temporary entries that outlive their TTL in the protocol's own timeline.** Supply checkpoints in temporary storage lasting about eight days, read by a governance cycle of a seven-day vote plus a three-day grace period.
  Soroban Governor (OtterSec 2024) ADV-02.
- **Paired entries with separate lifetimes.** A flag that outlives the snapshot it refers to; a total zeroed when its key is absent.
  Peridot (Halborn 2026) HAL-18.
- **An allowance expiry beyond the network's maximum.** `approve` with `live_until` set to `u32::MAX` traps every time.
  Peridot HAL-13.
- **TTL configuration nobody validates.** A threshold above the extend-to value makes every later extension fail.
  Mercury Labs Sollpay (OtterSec 2026) ADV-03.
- **Multi-step state in temporary storage.** A withdraw or swap split across calls that keeps its intermediate state in temporary entries loses the user's funds if the entry expires before the next step.
  Wombat (Veridise 2024) VUL-012.
- **Written to one store, read or extended in another.**
  Airswift SCF (Quarkslab 2024) LOW-2, LOW-3.
- **Deleting the record deletes the protection.** A request keyed by its hash and removed on execution can be registered and executed again unless spent identifiers are kept.
  Matrixdock XAUm (Runtime Verification 2026) A2.
- **Paired entries with separate lifetimes, and absence read as zero.** A payload and its effective time in two temporary keys extended separately; readers that fold a missing entry into a meaningful `0`.
  Matrixdock XAUm B2, B1.
- **A key missing its scope.** A storage key that should carry a round, user or asset and does not mixes tenants: one tenant's owner clears or bloats another's data.
  GrantPicks (Veridise 2025) VUL-006, VUL-015.
- **An admin delete beside the TTL.** A manual clear with no freshness check removes a record that is still live.
  HOT Bridge L-003.
- **Extension that misfires.** Arguments to `extend_ttl(threshold, extend_to)` swapped; a threshold computed from a hard-coded year when the network maximum is about half that, so the subtraction underflows and nothing is ever extended; a comparison that allows the maximum when the host rejects it for temporary entries; a threshold equal to the maximum, so every call pays; a strict comparison that skips the minimum.
  HOT Bridge L-004; Volta (Oak Security 2025) 4; Band (Runtime Verification 2024) A4, A7; Reflector (Code4rena 2025) L-02.
- **Who pays.** Anyone can trigger a fixed instance extension and push rent onto other users.
  StellarBroker (Runtime Verification 2025) B1.

### 2.6 Resource limits  ·  [STL-G10] [STL-G11]

- **Per-user or per-event data in instance storage.** The instance is one entry loaded on every call; balances, receipts and per-asset configuration there reach the size cap and then writes fail, liquidations included.
  OctoLend (Runtime Verification 2026) A10; OrbitCDP (Veridise 2024) VUL-010; Phoenix (Veridise 2024) VUL-003; Soroswap (OtterSec 2023) ADV-00, every pair appended to one instance vector anyone can grow; Mercury Labs Sollpay (OtterSec 2026) ADV-00, per-wallet nonces in the instance entry; Comet (OtterSec 2024) ADV-03, zeroed records never removed; Tricorn (Coinspect 2024) TRI-002, used nonces in one map; BondHive (CoinFabrik 2024) ME-01; Excellar (CoinFabrik 2024) MI-01, MI-03; Wombat (Veridise 2024) VUL-007; Soroswap Aggregator (Runtime Verification 2024) B5; Airswift SCF (Quarkslab 2024) CRIT-1.
- **One entry that only grows.** A vector of pools, of a user's stakes or of open orders rewritten on each call.
  Phoenix VUL-011, VUL-017; Cables (Certora 2024) Info-1, Info-2; Estrela (Quarkslab 2024) INFO-1; GrantPicks (Veridise 2025) VUL-007, VUL-011, VUL-013, VUL-020, where spam registrations, zero-value deposits and open upvotes each fill one entry to the cap.
- **Liquidation that cannot fit.** A health check or liquidation whose reads grow with the user's reserves or the oracle's records exceeds the limits exactly for the positions that need it.
  Blend (Certora 2024) BL-001; Slender (Certora 2024) C-3. Both were fixed with caps; Blend's auditors advise profiling against most of the limit.
- **Loops a user can lengthen.** Unbounded batches, zero-value queue entries a victim must clear one at a time, a head-of-list design that one large position stalls.
  TokenOps (Runtime Verification 2025) B5; HOT Bridge (Veridise 2025) B-007; FxDAO (Runtime Verification 2024) A7; GrantPicks (Veridise 2025) VUL-010, challenges anyone can open without end.
- **Cross-contract calls in a loop over a user's markets.** Several calls per entered market exhaust the instruction budget exactly when liquidation needs them.
  Peridot (Halborn 2026) HAL-12, HAL-59.
- **Event size.** An event that carries a raw user payload fails the transaction when it exceeds the event size limit, leaving the transfer stuck.
  Axelar ITS (OtterSec 2025) ADV-02.
- **Sized for today's configuration.** Per-item host cryptography in a loop fits the instruction limit at the current signer count and not at the maximum the contract allows.
  Pyth Pro (Zellic 2026) 3.3.

### 2.7 Signed amounts and overflow  ·  [STL-G12] [STL-G13]

- **Negative `i128`.** The most repeated Soroban-specific defect in this set. An upper bound without a sign check; a sum-equals-balance check that one negative share satisfies; a decrement with no `amount <= balance`.
  Phoenix (Veridise 2024) VUL-002, a negative fee that inflates the output; TokenOps (Runtime Verification 2025) A5; OctoLend (Runtime Verification 2026) A1, A6; EquitX (Runtime Verification 2025) A1, A7; Trustless Work (Runtime Verification 2025) A06; Cables (Certora 2024) L-2, a `!= 0` check.
- **Unbounded parameters.** A fee above 100% makes the net negative and locks funds; percentage setters with no ceiling.
  Trustless Work A02; FxDAO (Runtime Verification 2024) A10; Allbridge Core (Quarkslab 2024) LOW-1.
- **Overflow as a permanent lock.** With `overflow-checks` on, an overflow in arithmetic every exit path shares traps every exit.
  TokenOps A1, multiply before divide on a time-scaled amount; FxDAO A2, a share price that only grows.
- **Overflow the flag does not cover.** `as` casts wrap; third-party big-integer types wrap; a narrowing type caps a price.
  Reflector (OtterSec 2024) ADV-00, an asset index stored as `u32` and read back as `u8`, so asset 256 returns asset 0's price; Rango (OtterSec 2026) SUG-01; Allbridge Core INFO-6; Estrela (Quarkslab 2024) HIGH-1, `U256` wrapping in the invariant; Untangled Vault (Veridise 2025) VUL-007, a `u32` price; Wombat (Veridise 2024) VUL-011, VUL-017, VUL-021, negative `i128` values cast to `u128` throughout a port from Solidity; Tricorn (Coinspect 2024) TRI-010, a 256-bit amount on the other chain against `i128` here.
- **A drain stopped only by the build flag.**
  Blend (Certora 2024) BLRC-018.
- **Checked arithmetic that hides its failure.** `unwrap_or(0)` after `checked_*` turns overflow or divide-by-zero into a valid-looking zero: interest freezes, totals reset, a check passes by accident.
  OctoLend A4, B3; DeFindex (OtterSec 2025) ADV-11, a `let _ =` that drops a rate update's error and leaves a stale rate.

### 2.8 Rounding and decimals  ·  [STL-G14]

- **Rounding toward the user.** Debt shares that round to zero on a small borrow; a burn amount rounded down on withdraw; per-ledger interest truncated to zero while the accrual timestamp still advances.
  OctoLend (Runtime Verification 2026) A9; Slender (Certora 2024) C-5, M-2; Comet (OtterSec 2024) ADV-00, an exact-output swap whose input rounds to zero; DeFindex (OtterSec 2025) ADV-00, ADV-01, ADV-04, ADV-08.
- **Rounding toward the protocol can also be exploited.** A fee rounded up on each of many tiny deposits drains the yield.
  xycLoans (OtterSec 2024) ADV-00.
- **First-depositor share inflation.** Still found, in each new vault or reserve that mints shares.
  Blend Capital (OtterSec 2024) ADV-01, ADV-02; DeFindex (OtterSec 2025) ADV-03.
- **Assuming 7 decimals.** A stableswap with no per-token scaling; a slippage check that ignores differing decimals; an off-chain supply that adds a 7-decimal and a 6-decimal amount.
  Aquarius (Certora 2024) H-03; Phoenix (Veridise 2024) VUL-006; Untangled Vault (Veridise 2025) VUL-002.
- **Decimals read from the token at the wrong time, or from the caller.** A token that changes its `decimals()` after deposit; decimals stored from an argument; LP decimals as an input.
  Cables (Certora 2024) M-2; Trustless Work (Runtime Verification 2025) B03; Phoenix VUL-026.
- **The 7-decimal convention as the maths precision.** A fixed-point library at 1e7 rather than 1e18, rounding down everywhere, makes pools of very differently priced tokens unusable.
  Comet (OtterSec 2024) ADV-02.
- **Fixed-point types with a ceiling.**
  Slender M-3; Phoenix VUL-029.
- **Ported maths that lost the original's failure behaviour.** A Newton iteration that returns the last value when it has not converged.
  Aquarius H-02, H-04.

### 2.9 Trusting what the caller points at  ·  [STL-G15]

- **A contract address as an argument.** A typed client checks an interface's shape, not who implements it. Values read from such a contract (a pending amount, a pool identity, an output amount) are the attacker's.
  OctoLend (Runtime Verification 2026) A1, a fake market reporting an arbitrary pending seize; OrbitCDP (Veridise 2024) VUL-003, stablecoins minted to an unregistered pool; StellarBroker (Runtime Verification 2025) A1, a fake pool's reported output spent from the router's own fees; Blend (Certora 2024) BL-003, a pool not checked against the factory; Airswift SCF (Quarkslab 2024) HIGH-3, MED-2.
- **An upgradeable callee inside the user's authorization.** A router or adapter the user's signature reaches can be replaced by its owner with code that spends within the signed bounds.
  Soroswap Aggregator (Runtime Verification 2024) A3, documented and not fixed.
- **A function name or argument vector as an argument.**
  OrbitCDP VUL-008.
- **A recipient as an argument.** A fee recipient passed in by the party who benefits.
  Trustless Work (Runtime Verification 2025) A01.
- **A hint not checked against state.**
  FxDAO (Runtime Verification 2024) A8.
- **Results and existence.** `try_invoke_contract` returns a nested result; an address that exists is not a callable contract; `invoke_contract` typed to return `()` panics when the target returns a value, and a dynamic call that substitutes one call's result into the next can mistype it.
  Volta (Oak Security 2025) 5; Volta (Zellic 2026) 3.1; Axelar ITS (OtterSec 2025) ADV-01; Rango (OtterSec 2026) ADV-00.
- **One failing callee bricks every caller, or a failure is swallowed.** A health sum that calls each entered market with `invoke_contract` stops borrow, repay, withdraw and liquidation when one market fails; a call whose failure is ignored lets state drift.
  Peridot (Halborn 2026) HAL-05, HAL-27.
- **A client trait whose argument order differs from the callee's.** Arguments serialize by position, so every call reverts.
  Peridot HAL-15.
- **A callee that silently does less.** A lending pool that caps an over-withdrawal while the caller books the requested amount.
  DeFindex (OtterSec 2025) ADV-07.

### 2.10 Tokens and classic assets  ·  [STL-G16]

- **Transfers that do not deliver the stated amount.** Internal reserves never reconciled with balances while the code claims to support such tokens; a function that resynchronizes reserves to the live balance reopens donation attacks.
  Aquarius (Certora 2024) M-01, M-04; Tricorn (Coinspect 2024) TRI-005, a bridge event carrying the nominal amount.
- **Allowances where authorization would do.** Pulling funds with `transfer_from` leaves standing approvals; on Soroban the user can authorize the nested `transfer` in the same signature. Where approvals are kept: are they cleared on ownership change, and can they be revoked?
  Aquarius (CoinFabrik 2024) MI-05; Airswift SCF (Quarkslab 2024) CRIT-2, MED-1.
- **Issuer and distributor accounts.** Thresholds of zero with several weight-one signers mean any one key can mint or distribute.
  Untangled Vault (Veridise 2025) VUL-006.
- **Standard functions left open.** A wrapped token whose `burn` and `burn_from` anyone can call while the other chain restricts burning.
  Spectra (Certora 2026) I-01.
- **LP tokens whose `burn` does not reduce the pool's supply.**
  Comet (OtterSec 2024) ADV-06; Soroswap (OtterSec 2023) ADV-01.
- **SEP-41 semantics dropped.** An `allowance` that ignores the allowance's expiration ledger.
  Soroban Governor (OtterSec 2024) ADV-04.
- **Hand-written token logic.** Balances read before either is written, so a self-transfer doubles the balance; a strict-positive assert that makes the full allowance unusable.
  EquitX (Runtime Verification 2025) A4, A10; the same self-transfer mint in Soroban Governor (OtterSec 2024) ADV-00, and its lending form, a self-liquidation where one copy of the user is loaded from storage and the other changed in memory, in Blend Capital (OtterSec 2024) ADV-00.
- **Error handling on SAC calls.** Mapping every failure of a `try_` transfer to one business error hides the real cause; building token calls by hand instead of through the client.
  EquitX B2; TokenOps (Runtime Verification 2025) B4.
- **A chain-specific minimum that does not apply here.**
  zkCrossDEX (Halborn 2025) HAL-05.

### 2.11 Oracles  ·  [STL-G17]

- **What SEP-40 does not promise.** Record order, freshness and bounds are properties of a particular oracle, not of the interface.
  Slender (Certora 2024) H-3, a TWAP assuming newest-first; M-5, M-6, M-7.
- **Unvalidated relayer timestamps.** Future or unaligned timestamps accepted into price history.
  Reflector (OtterSec 2024) ADV-01.
- **Checks present in the source and absent in effect.** A staleness comparison commented out; a zero price accepted.
  OctoLend (Runtime Verification 2026) A3; Alula (Halborn 2026) HAL-08; Band (Runtime Verification 2024) A5.
- **Spot reserves as a price.**
  Alula HAL-09; OrbitCDP (Veridise 2024) recommends a TWAP and warns that an absent AMM pair can be created at any price.
- **Relayer input.** A caller-supplied resolve time far in the future blocks every later update.
  Band A1.
- **"Latest" after a partial update.**
  Reflector (Code4rena 2025) M-05.
- **Declared decimals nobody enforces.**
  Spectra (Certora 2026) I-02.

### 2.12 Accounting and lifecycle  ·  [STL-G18]

The largest group in every report set, and the least chain-specific. The recurring shapes:

- **Counters that drift from what they count.** A deallocation that increases a total; a liquidation that does not update pool liquidity; fees distributed without reducing available liquidity; reserved fees treated as lendable.
  OctoLend (Runtime Verification 2026) A5, A11; Alula (Halborn 2026) HAL-02, HAL-06, HAL-14; DeFindex (OtterSec 2025) ADV-05, ADV-12, fees locked without the latest gains.
- **Sorted structures that are not kept sorted.** Vote checkpoints appended unsorted and searched by bisection.
  Soroban Governor (OtterSec 2024) ADV-01.
- **Shares.** A share formula that multiplies where it should divide; donation into a pool that mints no shares; shares parked for redemption counted out of supply and then returned by a cancel.
  Untangled Vault (Veridise 2025) VUL-001, VUL-004; Alula HAL-01, HAL-10; Airswift SCF (Quarkslab 2024) CRIT-5, a split that creates more than the parent holds.
- **Reward accounting.** Pending rewards added without subtracting the debt already paid; unpaid rewards zeroed on a re-deposit; the currently held balance earning nothing because no checkpoint precedes the claim; a receipt token whose transfer strands both parties.
  Wombat (Veridise 2024) VUL-003, VUL-013; Excellar (CoinFabrik 2024) CR-01; BondHive (CoinFabrik 2024) HI-01.
- **Health checks on one path only.** Withdraw and transfer checking less than borrow does.
  Slender (Certora 2024) C-1; H-1, a liquidation bonus that can reach the whole debt.
- **Terminal states that are not exclusive.** A milestone both released and dispute-resolved; a request cancelled after its epoch settled.
  Trustless Work (Runtime Verification 2025) A09; Untangled Vault VUL-005.
- **Charged for what was asked, not what was delivered.**
  Reflector (Code4rena 2025) M-01, M-03, M-04; GrantPicks (Veridise 2025) VUL-014, a referrer fee deducted when there is no referrer.
- **Phase guards against the wrong boundary.** A "voting has not started" check that compares with the end time; payouts processed before the compliance period ends; the candidate set changed during voting so cast votes point elsewhere.
  GrantPicks VUL-003, VUL-005, VUL-012, VUL-025.
- **A setter that never writes.** State loaded, changed in memory and not stored; a validator used inverted so the action always panics.
  GrantPicks VUL-008, VUL-009; Wombat (Veridise 2024) VUL-009; Aquarius (CoinFabrik 2024) ME-01, `set_admin` writing the old value.
- **Value with no way out, or booked and not moved.** Revenue with no withdrawal path; interest marked paid without a transfer; excess balance no function can release; a refund address with no withdraw.
  EquitX (Runtime Verification 2025) A11, A12; Trustless Work A08; Spectra (Certora 2026) M-01.
- **Positions too small to liquidate.**
  Slender C-4.
- **Lock and reward interplay.** A deposit into a locked position that rewrites the unlock time and earns against an old snapshot.
  FxDAO (Runtime Verification 2024) A1.
- **Ordering in host collections.** "Latest version" taken from a map's first or last key, which is lexicographic.
  Scaffold Registry (Veridise 2025) VUL-001, VUL-002.
- **Vote counting.** A proposal rejected when rejections reach the approval threshold, though the remaining voters could still pass it.
  Volta (Oak Security 2025) 1.
- **Regressions from fixes.** A fix for one counter that double-counts another.
  OctoLend A11; EquitX A10.

### 2.13 Bridges and cross-chain parity  ·  [STL-G19]

- **A message that can be read two ways.** No deposit-or-withdraw marker; variable-length fields concatenated without a delimiter; a user-chosen nonce in the namespace of protocol nonces.
  HOT Bridge (Veridise 2025) L-001, B-002.
- **A rule on one chain and not the other.** Unset or zero rate limits meaning different things; source-address formats that differ by messenger, so a messenger change strands in-flight messages; a zero recipient accepted on the side that burns; per-chain branches left as stubs.
  Spectra (Certora 2026) M-04, M-02, L-06; HOT Bridge B-005, S-001, S-005.
- **Attestation quorum.** A threshold below a majority; duplicate servers counted.
  HOT Bridge S-002, S-003.
- **Parameters read at execution.** A fee the admin can change ahead of the user's transaction, with no user maximum.
  Spectra M-03; Tricorn (Coinspect 2024) TRI-009.
- **The off-chain half.** An event poller that resumes from the last ledger read and processes an event twice; a backend expecting a field the contract does not emit.
  Tricorn TRI-008, TRI-013.
- **An admin who can repoint a trusted address.**
  Allbridge Core (Quarkslab 2024) MED-1.

### 2.14 Admin scope and observability  ·  [STL-G20]

- An admin-only mint on a collateral-backed token; an admin action that erases global state; a setter that writes the neighbouring field.
  EquitX (Runtime Verification 2025) A8, A9; Alula (Halborn 2026) HAL-11.
- A function that lets one role take any amount from the vault.
  Untangled Vault (Veridise 2025) VUL-008.
- Mutable configuration before a deposit, which the configuring party can change ahead of the depositor.
  Trustless Work (Runtime Verification 2025) A05.
- No events on custody or admin changes, or an event that reports the wrong value.
  HOT Bridge (Veridise 2025), locker emits none; Aquarius (Certora 2024) L-06; OctoLend (Runtime Verification 2026) B1; Slender (Certora 2024) I-4; Phoenix (Veridise 2024) VUL-021; Volta (Oak Security 2025) 9.
- No grace period after an unpause.
  Slender H-2.

---

## 3. What the extraction counted

Subagents tagged every finding rated Medium or higher, plus lower findings specific to Soroban, in 54 reports. The tags are the extractors' classification, the reports' severity scales differ, and two reports (Alula and GrantPicks) supply a large part of the accounting and resource groups, so read this as an ordering and not as rates:

| Rough share | Groups |
|-------------|--------|
| Most frequent | accounting and lifecycle; input validation, mostly sign and bound checks on `i128` |
| Frequent | resource limits; overflow; storage lifetime; admin scope; decimals |
| Regular | trusted caller-supplied contracts; initialization; missing auth; upgrade; bridge messages; oracle |
| Occasional | front-running of deployment or configuration; rounding; events; token-interface assumptions; ordering |

Two things the count shows that a list of patterns does not. Missing authorization is rare next to missing bounds: the host's auth model removes most signature bugs and leaves the question of whether `require_auth` was called at all. And the defects without an analogue elsewhere cluster in three places: storage lifetime, the single instance entry, and signed amounts.

Formal verification in this set proved narrower properties than their titles suggest. Blend (Certora 2025, Sunbeam) verified that a position change either calls the health check or cannot reduce health, with loops unrolled twice, partly unverified summaries, a mock token and refactored code. Band (Runtime Verification 2024) lists 13 properties held and 4 not held by manual reasoning. Record such results with their bounds.

Summaries only, findings not public in the pages read: Aquarius competition (Cantina 2025: 1 High, 7 Medium, 48 Low); Airswift SCF (Quarkslab 2024: 33 issues, table of titles only, so its entries above are inferred from titles).

Three reports had nothing rated Medium or above: Huma (Certora 2024), Reflector's DAO and subscription contracts (Certora 2024) and the Soroban Timelock (Veridise 2024).

### 3.1 Findings against the platform as it is now

The reports span protocol 20 (early 2024) to protocol 30, and the platform changed under them. A finding is a statement about a contract on the Soroban of its date; before reusing one, check which kind it is. Dates are mainnet activations from the Stellar software-versions page.

| What changed | When | Findings it touches | What is left |
|--------------|------|---------------------|--------------|
| **Constructors** (CAP-58) | Protocol 22, 2024-12-05 | Every "deploy then initialize can be front-run" finding written before it, several of which say they are waiting for constructors: Soroswap Aggregator A1, ClickPesa A1, Huma L-01, BondHive CR-01/02, Wombat VUL-005, Blend BLRC-004, Reflector (OtterSec) ADV-02, Blend Capital (OtterSec) SUG-04, and the same-transaction-init assumption in Aquarius (CoinFabrik) | The remedy exists; the defect does not go away by itself. Contracts deployed with `initialize` are still deployed, and reports after the change still find the pattern in new code: EquitX A2/A3 (2025), Trustless Work B07 (2025), and a constructor that leaves slots unwritten in Matrixdock A1 (2026). Reports after the change also find constructors that do not authenticate their arguments (Mercury Labs SUG-08, DeFindex SUG-00.3) and recommend replacing `initialize` (Paxos SUG-00.2). Ask which pattern the target uses |
| **Automatic restoration of archived entries** (CAP-62, CAP-66) | Protocol 23, 2025-09-03 | Findings whose impact was "state is unreachable until someone submits a manual restore, and the backend does not": Tricorn TRI-006, TokenOps B2, Trustless Work B09, ClickPesa B1.5, Scaffold Registry VUL-003 | An archived persistent or instance entry is now restored when the transaction lists it, which simulation normally does. The impact shrinks from stranded funds to a failed hand-built transaction, a restore fee and a TTL reset to the minimum. Unchanged: temporary entries are still deleted for good (Wombat VUL-012, Volta 3, Matrixdock B2), a TTL is still not a deadline, and nothing extends an entry unless something asks |
| **A defect in that change** | Protocol 24, 2025-10-22 | None directly | Protocol 23's archival change restored some entries incorrectly: 478 entries were affected and protocol 24 repaired them. For a contract live across September and October 2025, state read then is worth a second look |
| **Network limits** | by validator vote, repeatedly | Every finding that quotes a number: a 64 KB entry or instance cap (Soroswap (OtterSec) ADV-00, Tricorn TRI-002, BondHive ME-01, Excellar MI-01), an event size limit near 10 KB (Axelar ADV-02), a 64 KB WASM limit (Slender M-4), a 130 KB read limit (Phoenix VUL-011), a 128 KiB entry cap (OctoLend A10, GrantPicks VUL-007), a 400M instruction cap (Pyth Pro 3.3) | The class holds: one entry is bounded and the instance is loaded on every call. The numbers do not: later reports quote larger ones than earlier reports. A cap chosen as a fix (three reserves per user in Slender, the asset cap in Blend) was sized for its day, a risk dismissed as unreachable was dismissed against the old limit, and a design cut to fit a size limit (Slender's role separation) may fit now. Read the live values with `stellar network settings` |
| **Token and asset events** (CAP-67; sparse events, CAP-86) | Protocol 23; SDK 28, 2026-09 | Findings about event contents, and every off-chain consumer of token events: Tricorn TRI-013/014, the event findings in § 2.14 | The Stellar Asset Contract's events changed shape: mint and burn instead of transfer when the issuer is involved, admin topics removed, fee events added. A bridge or indexer written against the old shapes is the thing to recheck |
| **Checked 256-bit arithmetic in the host** (CAP-82) | Protocol 26, 2026-05-06 | Estrela HIGH-1, a wrapping `U256` | Host 256-bit types now have checked operations. A third-party big-integer crate still wraps, and so does an `as` cast |
| **`update_current_contract` replaces `update_current_contract_wasm`** | SDK 28 | Upgrade findings and any tool or grep that looks for the old name | Both work; search for both |
| **Trustline creation through the asset contract** (CAP-73) | Protocol 26 | Findings where a missing trustline blocked a payout | A trustline can be created through the contract with the recipient's authorization; a recipient who does not authorize is still unpayable |
| **Entries can be frozen by network configuration** (CAP-77) | Protocol 26 | None in this set | A liveness dependency that did not exist when the earlier reports were written |
| **Delegated and address-bound credentials** (CAP-71) | Protocol 27, 2026-07-08 | Custom-account findings | New credential types; a custom account that supports delegation receives signer lists from the caller |
| **Close-time resolution and ledger pace** (CAP-88) | Protocol 30, 2026-11-23 | Anything that converts ledgers to time with a constant: FxDAO B1 assumes five seconds, Soroban Governor (OtterSec) ADV-02 sized a TTL in ledgers from an assumed ledger time, Excellar's reward tick assumes a fixed count per day | Derive time from the ledger timestamp |
| **SDK versions named in reports** | | Tricorn TRI-012 (20.0), ClickPesa B1.1 (20.5) | Dated on arrival. An old SDK in a live target is still a finding; the version to compare with is today's |

**Recent reports can be wrong about the platform too.** Peridot (Halborn 2026) HAL-01, HAL-50 and HAL-54 assume an archived persistent or instance entry reads as absent, so caps read as zero, risk checks are skipped and a guard can be re-initialized, and they assume a minimum persistent TTL of hours. Under the archival rules of protocol 23 onward an archived entry is restored with its value or the transaction fails, and the minimum persistent TTL on mainnet is about 120 days. The missing TTL extensions are real; the stated impact is not. Check a platform premise against the current documentation whatever the report's date.

Not changed by anything found: authorization is still opt-in per address, `mock_all_auths` still approves what is missing, amounts are still signed, a caller-supplied contract is still untrusted, and a user's signature still covers the sub-invocations beneath it (Aquarius M-02, Soroswap Aggregator A3). Not confirmed either way from the pages read: whether a constructor is atomic with deployment in every deployment path, the current numeric limits and TTL bounds, and whether the off-by-one on temporary-entry extension in Band A4 still holds.

---

## 4. Incidents (DefiLlama record, post-mortems not read)

Search leads; verify each against its primary post-mortem.

- **Blend V2 pool, $10.97M (2026-02-22).** A thin classic asset listed as collateral was pumped about a hundredfold on the Stellar DEX and borrowed against; the oracle had no liquidity or anomaly check ([STL-G17]). The defect was a pool's listing and oracle choice on top of audited contracts.
- **CometDEX, $717K (2026-08-25).** A swap with the same asset on both sides loaded two copies of one reserve record, updated each, and wrote both back to the same key; the second write erased the first, the recorded reserve fell below the real balance, and deposits against it received excess shares ([STL-G18]; the aliased read-compute-write of EquitX A4).
- **Aquarius pools, $120K (2026-12-06).** An oversized maximum payment in an exact-output swap became a negative amount, which the pool's token accepted without moving assets ([STL-G12], [STL-G16]).

---

## 5. Toolchain

Optional techniques and commands live in `playbook-stellar.md` §§ 3–5.

**Status:** production pattern catalog for Soroban. **Brought up to:** 2026-12-17 (audit reports) and 2026-12-16 (incidents). To bring it further up to date there is no schedule: reread the [audited-projects list](https://stellar.org/audit-bank/projects) for new reports, and run `scripts/refresh-hacks.sh 2026-12-16` for incidents (Stellar ones land in `stellar.md`).
