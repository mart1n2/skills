# Stellar / Soroban Audit Playbook (Native Semantics + Optional Techniques)

> **What this is.** Soroban-native semantics, attack surfaces, and optional discovery/verification techniques for contracts on Stellar. The ladder, recipes, and harnesses are accelerators, not required methods.
>
> **Companion:** `metrics-stellar.md` is the known-pattern catalog, drawn from public audit reports of Soroban contracts and the incident record. This file can generate and test hypotheses; that file can cross-reference precedent. Neither is a checklist or required route.
>
> **Status:** production for Soroban contracts (Rust compiled to WebAssembly). Classic Stellar operations are covered only where a contract depends on them (assets, trustlines, account signers). Soroban is its own execution model: do not carry over EVM, Solana or Move assumptions.
>
> **Sources.** Stellar developer documentation; Stellar's own agent skill for development, [`stellar/stellar-dev-skill`](https://github.com/stellar/stellar-dev-skill) (`skills/smart-contracts/{development,security,testing}.md`, Apache-2.0), whose README says it was AI-generated and is under manual review, so it is used here as a lead to the primary docs, not as an authority; and the reports of the [Soroban Audit Bank](https://stellar.org/audit-bank/projects). Brought up to 2026-12-17, protocol 30.

---

## 0. The Soroban model that rewrites the threat model

Use these semantics when evaluating a claim, whether or not the optional atlas is used. Each is a place where an assumption from another chain is wrong.

- **Authorization is opt-in, per address, and enforced by the host.** A function is permissionless unless it calls `address.require_auth()` (or `require_auth_for_args`). The host then checks that this address authorized *this contract, this function, these arguments*, verifies signatures, and consumes a nonce; contracts do not manage nonces themselves. There is no `msg.sender`: the address whose authority is exercised is whatever the code names, so the failure to hunt is a missing call, or a call on an address the caller supplied instead of one loaded from storage.
- **The authorization is a tree.** A signature covers a root invocation and the sub-invocations listed under it. A contract that calls another contract is implicitly authorized as the direct invoker only, not deeper in the stack; `authorize_as_current_contract` extends its own authority to deeper calls. A user signing for a legitimate contract can be asked, through a token or callee the contract accepts, to authorize nested calls they did not expect.
- **Accounts can be contracts.** A custom account implements `__check_auth(signature_payload, signatures, auth_contexts)` and decides what counts as authorization, including policy over which calls are allowed.
- **Re-entrant calls are refused by the host on the ordinary cross-contract path**, and there is no `delegatecall`. Read-compute-write ordering still matters inside one invocation: two storage keys that can alias (`from == to`), or a value read before a sub-call and written after it.
- **State has a lifetime.** Three stores, separate key spaces:
  - `instance()`: one ledger entry shared with the contract instance, loaded on every call, size-capped; archived when its TTL runs out, restorable.
  - `persistent()`: one entry per key; archived at TTL zero, restorable; each entry needs its own extension.
  - `temporary()`: cheapest; **deleted for good** at TTL zero.
  An archived entry cannot be read by a contract: the transaction fails before execution unless it restores the entry. Anyone may extend any entry's TTL (`ExtendFootprintTTLOp`), so a TTL is not a deadline and not a secret. Maximum and minimum TTLs are network settings that change by validator vote.
- **Amounts are signed.** Token amounts are `i128`. Nothing in the type rejects a negative argument or a negative result, and `checked_sub` on `i128` fails only at the type's bounds.
- **A panic traps.** `panic!`, a failed `unwrap`, an out-of-range index or a failed conversion aborts the whole invocation and reverts state. Arithmetic overflow traps only when the build has `overflow-checks = true`; without it, release builds wrap.
- **Tokens are an interface (SEP-41), and classic assets sit behind it.** The Stellar Asset Contract (SAC) exposes a classic asset as a token. Behind it are classic rules: the receiver needs a trustline, the issuer can require authorization, freeze, or claw back when its flags allow, a transfer to the issuer burns and from the issuer mints, and the issuer and distributor are classic accounts whose signers and thresholds are part of the security model. Classic assets have 7 decimals; a SEP-41 contract token can declare any number.
- **Every transaction declares its footprint and resources.** A Soroban transaction carries one host-function invocation, the ledger entries it will read and write, and limits for CPU, memory, I/O and size, all bounded by network settings. Exhausting a limit fails the transaction and cannot be caught. A loop over a user-growable collection, or a growing instance entry, is a liveness question.
- **Host collections are ordered by key.** A Soroban `Map` iterates in key order, and strings sort lexicographically; first and last are not oldest and newest.
- **Time and randomness.** `env.ledger().timestamp()` and `sequence()` come from consensus; ledgers close every few seconds, and the close-time resolution changed in protocol 30. `env.prng()` is seeded from the ledger and can be biased by a validator: not for keys, auth or high-stakes draws.
- **Code is replaceable in place.** `update_current_contract_wasm` (and its successor) swaps the contract's code, keeping its address and storage. `__constructor` runs once, atomically at deployment, and never again on upgrade; a separate `initialize` function has neither property.
- **Nothing on chain ties the deployed WASM to source.** See § 5.

---

## 1. Atlas adaptation for Soroban (Pass P)

Optional scaffold; the recipes are a lower bound.

### P.1 Sinks: what moves value or alters accounting

```bash
# Token movement through the SEP-41 client or the SAC
grep -rnE '\.(transfer|transfer_from|mint|burn|burn_from|clawback|approve)\(' --include='*.rs' src/
# Raw cross-contract calls (target and function may be caller-chosen)
grep -rnE 'invoke_contract|try_invoke_contract|authorize_as_current_contract' --include='*.rs' src/
# Code and deployment
grep -rnE 'update_current_contract|deployer\(\)|upload_contract_wasm|with_current_contract' --include='*.rs' src/
```

### P.2 Gates: where authority is established

```bash
grep -rnE 'require_auth(_for_args)?\(' --include='*.rs' src/
grep -rnE '__check_auth|CustomAccountInterface' --include='*.rs' src/
# Entry points: every pub fn of a #[contractimpl] block is callable by anyone
grep -rnE '#\[contractimpl\]|#\[contract\]|pub fn ' --include='*.rs' src/
```

For each entry, name the address whose authority it exercises and where that address comes from: storage, an argument, or nowhere.

### P.3 Writes: every write to a gating or accounting key

```bash
grep -rnE 'storage\(\)\.(instance|persistent|temporary)\(\)\.(set|remove|update|extend_ttl)' --include='*.rs' src/
grep -rnE 'enum +DataKey|#\[contracttype\]' --include='*.rs' src/
```

Record for each key its store, who can write it, whether it grows per user or per event, and where its TTL is extended.

### P.4/P.5 Paths, intent, delta

As in `methodology.md`. Soroban additions: a path includes the authorization tree a signer must approve, and the storage entries that must be live for it to run.

---

## 2. The Soroban Hypothesis Ladder

Optional prompts. A "yes" is a hypothesis to test, not a finding.

### Identity and authorization

- Is there a state-changing `pub fn` with no `require_auth` on anyone? Is that intended?
- Does a privileged path call `require_auth` on an address taken from the arguments instead of the admin or owner read from storage?
- Does a function that spends an address's authority through a sub-call require that address's auth itself, so the inner authorization cannot be reused outside this contract?
- In a hand-written token, do `transfer_from` and `burn_from` require the spender only, or does an internal call to a public function demand a second signature (or none)?
- Where `require_auth_for_args` narrows what is signed, are all the arguments that matter in the signed set?
- Can the contract be asked to authorize deeper calls (`authorize_as_current_contract`) with caller-chosen content? Are nested entries passed with their structure, or flattened so the host can match them elsewhere?
- Does every signed message or proof the contract verifies itself bind a nonce, a deadline, the network and this contract's address?
- Does the contract accept an arbitrary token or callee that could request nested authorizations from the user who signs for this contract?

### Custom accounts

- Does `__check_auth` verify signatures over the given payload, bound the number of signatures, and reject duplicates?
- Does its policy inspect `auth_contexts` (which contract, which function, which arguments), and what does it allow by default?
- For a multisig or smart wallet: which proposals can actually be executed given that the wallet can only authorize its own sub-call tree? What happens to pending proposals when signers or thresholds change?

### Initialization and upgrade

- Is setup a `__constructor`, or a callable `initialize`? If the latter: can it be called before the deployer does, and can it be called twice? If a constructor: does it authenticate the admin or factory it is handed?
- Is "already initialized" inferred from one storage key that a partial setup can set?
- Who can replace the code, with what delay, and does that delay match the delays on the parameters an upgrade can override? Is the upgrade path tested, including a failing upgrade?
- Does a factory deploy children at deterministic addresses from a caller-supplied or constant salt? Who can deploy first?

### Storage and lifetime

- For every key: which store, and what happens when it expires? Temporary entries that hold a nonce, a proposal, a lock or a deposit record disappear; is the business deadline stored in the value or left to the TTL?
- Is each persistent entry extended on the paths that read it, not only where it is first written? Is the instance extended?
- Are `extend_ttl(threshold, extend_to)` arguments in the right order, and do the constants fit under the network's current maximum TTL?
- Does anything per user, per asset or per event live in instance storage? Are fulfilled records ever deleted?
- Can two key constructors produce the same key (two enums with the same variant shape, a setter writing the neighbouring field)?
- What breaks, and for whom, while an entry is archived and nobody has restored it?

### Numeric and boundary

- Is every external amount checked to be positive, and every decrement bounded by the balance it comes from?
- Is `overflow-checks = true` in the release profile? Where `checked_*` is used, is the failure propagated, or swallowed with `unwrap_or(0)` or a default?
- Do integer widths fit the fixed-point scale (a `u32` price with six decimals)?
- Which way does each division round, and who gains? Can a small amount round a debt, a fee or an interest accrual to zero, and does the accrual clock advance anyway?
- Is a decimals value assumed (7) where the token declares another, on chain or in an off-chain aggregator?

### Token and asset

- Does the contract measure what it received, or trust the amount argument? Does it claim to support tokens whose transfers do not deliver the stated amount?
- For a classic asset through the SAC: missing trustline, `AUTH_REQUIRED`, a frozen holder, clawback, and transfers to or from the issuer: what does each do to the protocol's paths, including exits and liquidations?
- How are the issuer and distributor accounts configured (signers, weights, thresholds)?
- Does a wrapped or bridged token leave standard functions (`burn`, `burn_from`) open that the other side of the bridge restricts?
- Does any function resynchronize internal reserves to the live balance?
- Does a share token's `burn` reduce the pool's supply? Does `allowance` honour the expiration ledger?

### Cross-contract

- Is each callee an address from storage or a registry, or one the caller supplied? A typed client checks the shape of an interface, not who is behind it.
- Are values returned by another contract (a price, a pending amount, a pool identity) bounded and fresh?
- Is a function name or argument vector passed into `invoke_contract` chosen by the caller?
- `try_invoke_contract` returns a nested result: are both the invocation error and the conversion error handled as failures? Does a typed `invoke_contract` panic when the callee returns something else?
- Does a callee do less than asked without failing (a capped withdrawal), while the caller books the full amount?
- Does a target check prove a contract is callable (`executable`) or only that an address exists?

### Oracle and economic

- Spot reserves as a price; zero or negative prices accepted; staleness compared with the ledger timestamp; a stored rate used while the live one moves.
- Fees charged on what was requested against what was delivered.
- Listing a thin asset as collateral; the price of a governance majority against what a proposal controls.

### Liveness and resources

- Loops, vectors or maps whose size a user controls; per-iteration storage reads or events; signature counts in `__check_auth`.
- Zero-amount operations that create queue entries or storage.
- Events that carry a user-sized payload and can exceed the event size limit.
- An operation the protocol needs for safety (liquidation, settlement, exit) that can exceed a resource limit or meet an archived entry.

### Bridges and off-chain components

- Does the signed message separate deposit from withdrawal, name the chain, and delimit its variable-length fields?
- Does replay protection that lives in expiring storage carry a freshness bound in the signed message, and do the windows on the two chains match?
- Compare the Soroban and the other-chain implementation rule by rule: unset or zero limits, address formats, recipient validation, refunds. A message one side accepts and the other rejects strands funds.
- Where a backend computes a price or a supply from chain state, which balances does it count, and can a user move them between its reads?

---

## 3. Optional verification techniques

### 3.1 Technique and claim fit

| Technique | Establishes | Does not establish |
|-----------|-------------|--------------------|
| `soroban-sdk` test with `Env::default()` and the contract registered natively or from WASM | the mechanism on controlled state (`CONFIRMED-LOGIC`) | anything about deployed storage, the deployed build, or classic-account configuration |
| Test against a ledger snapshot of the deployed contract (`Env::from_ledger_snapshot_file`) | the mechanism against captured deployed state at a named ledger | state not captured in the snapshot; later ledgers |
| Simulation or submission on a local network or testnet | behaviour under real resource limits and footprints | mainnet state |
| Fuzzing or property tests (`cargo-fuzz`, `proptest`), symbolic or formal tools (Komet, Certora Sunbeam) | a property over the explored or modelled domain | more than that domain: record loop bounds, summaries and mocks |

A test that uses `mock_all_auths()` proves nothing about authorization: it approves every `require_auth`, including ones that are missing. An authorization claim needs `mock_auths` with the exact invocation, or real signatures, and a negative control from an address that should be refused.

### 3.2 Harness: `soroban-sdk` test (example)

See `templates/stellar/`. Shape:

```rust
let env = Env::default();                      // mainnet per-transaction limits apply
let id = env.register(Contract, (admin.clone(),));
let client = ContractClient::new(&env, &id);
// Authorize exactly one call by one address; nothing else is approved.
client.mock_auths(&[MockAuth {
    address: &attacker,
    invoke: &MockAuthInvoke { contract: &id, fn_name: "withdraw",
                              args: (&attacker, &amount).into_val(&env), sub_invokes: &[] },
}]).withdraw(&attacker, &amount);
assert_eq!(token.balance(&attacker), before + amount);   // the effect, not the absence of a revert
```

Useful controls: `env.ledger().set_timestamp(..)` and `set_sequence_number(..)` for time and TTL expiry; `env.as_contract(&id, || ..)` to read storage and TTLs; `env.auths()` right after a call to see what was actually required.

### 3.3 Harness: deployed state

```bash
# Capture the deployed contract and its storage at a ledger
stellar snapshot create --address "$CONTRACT_ID" --output json --out snapshot.json --network mainnet
# In the test: let env = Env::from_ledger_snapshot_file("snapshot.json");
```

Record the ledger sequence the snapshot was taken at as the state anchor. A snapshot holds the entries it was asked for; name what was left out.

### 3.4 Assertion discipline

Assert the consequence: a balance or supply that moved, an authority that was exercised without its holder, an entry that can no longer be read, a call that can no longer complete. A panic is evidence only when the claim is that something must not fail.

---

## 4. Toolchain

Use any useful manual or automated technique. Common ones:

- **`stellar contract build`**: the supported build; plain `cargo build --target wasm32v1-none` is refused by recent SDKs.
- **`cargo test`** with `soroban-sdk` `testutils`; test snapshots under `test_snapshots/`.
- **Scout** (CoinFabrik, `cargo scout-audit`): static detectors such as unprotected `update_current_contract_wasm`, user-supplied `from` in `transfer_from`, unbounded operations, unsafe `unwrap`, divide before multiply.
- **OpenZeppelin Soroban security detectors SDK**: detectors such as missing auth and unchecked token transfer, and a framework for custom ones.
- **Certora Sunbeam**: formal verification at the WASM level. **Komet** (Runtime Verification): property testing and verification over WASM semantics.
- **`cargo-fuzz`**, **`proptest`**, **`cargo-mutants`**.

Scanner output is a lead. A formal result is as wide as its property, its loop bound and its summaries: record them.

### 4.1 Protocol changes to check against the pinned target

Brought up to 2026-12-17 from the Stellar software-versions page. Network settings (resource limits, TTL bounds) change by validator vote between protocols: read the live values with `stellar network settings` at the time of the audit and do not rely on a number written here or in a report.

- **Protocol 30** (mainnet 2026-11-23): muxed contract addresses (CAP-84), ML-DSA verification host functions (CAP-87), millisecond-resolution close times (CAP-88). Check any arithmetic that assumed whole-second close times.
- **Protocol 29** (2026-10-01): a security release for Stellar Core, no new CAPs.
- **Protocol 28** (2026-09-16): externally managed contract executables (CAP-85), with CAP-83 and CAP-86.
- **Protocol 27** (2026-07-08): authentication delegation and address-bound credentials (CAP-71). New credential types change what a signature payload covers; a custom account that handles delegated signers receives caller-supplied signer lists.
- **Protocol 26** (2026-05-06): ledger entries can be frozen by network configuration (CAP-77); TTL extension with limits (CAP-78); checked 256-bit arithmetic host functions (CAP-82).
- **Protocol 25** (2026-01-22): BN254 and Poseidon host functions (CAP-74, CAP-75).
- **Protocol 23** (2025): archived persistent entries are restored automatically when the transaction lists them for restoration.

Sources: [software versions](https://developers.stellar.org/docs/networks/software-versions), [authorization](https://developers.stellar.org/docs/learn/fundamentals/contract-development/authorization), [state archival](https://developers.stellar.org/docs/learn/fundamentals/contract-development/storage/state-archival).

---

## 5. Source acquisition and target identity (Phase 1, Stellar)

```bash
# The deployed code, by contract ID (a 56-character strkey starting with C)
stellar contract fetch --id "$CONTRACT_ID" --out-file deployed.wasm --network mainnet
shasum -a 256 deployed.wasm                      # the WASM hash the instance points at
# Metadata stamped into the binary (source repository, if the builder recorded it)
stellar contract info meta --wasm deployed.wasm
# Rebuild the claimed source at the claimed commit and compare hashes
stellar contract build && shasum -a 256 target/wasm32v1-none/release/*.wasm
```

- No explorer verifies source the way EVM explorers do. Identity rests on the WASM hash: a rebuild that reproduces it, or a build attestation (SEP-55: the binary names its repository in its metadata and a public attestation covers the hash). An attestation shows that a workflow built this binary from that commit, nothing about the code's safety.
- A rebuild that does not reproduce the hash is a target-identity gap, not a formatting problem: the toolchain and SDK versions are part of the build.
- The instance can be pointed at new code at any time by whoever holds the upgrade authority. Pin the ledger sequence at which the hash was read.
- Record, for a deployed target: contract ID, WASM hash, ledger sequence, the upgrade authority and its custody, and for each classic asset the contract depends on, the issuer's flags and the signer configuration of the issuer and distributor accounts.
- Identifier shapes: contract ID `C` + 55 base-32 characters; account ID `G` + 55; WASM hash and transaction hash 64 hexadecimal characters; state anchors are ledger sequence numbers.
