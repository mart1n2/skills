# Optional Stellar / Soroban PoC Templates

Optional executable examples for Soroban verification. Use, adapt, or ignore them; any sound validation method may support a candidate.

## Choosing a harness (see `playbook-stellar.md` § 3.1)

| File | Harness | Use for |
|------|---------|---------|
| `exploit_auth_and_amount.rs` | `soroban-sdk` test, `Env::default()` | Logic PoCs and pre-deployment audits: a missing or misplaced `require_auth` ([STL-G1]), a negative `i128` ([STL-G12]), an expired entry ([STL-G8]). Ordinarily supports `CONFIRMED-LOGIC`. |
| `snapshot_replay.sh` | ledger snapshot of the deployed contract + `Env::from_ledger_snapshot_file` | Fail-closed scaffold for running a PoC against captured deployed state. It does not establish deployed exposure merely because it runs: the snapshot holds only the entries it was asked for. |

## Setup

```bash
# Put the PoC under the contract crate's tests/ (or in src/test.rs) with
#   soroban-sdk = { version = "<the target's version>", features = ["testutils"] }
# in [dev-dependencies]. Build the contract first so WASM-registered tests see it.
stellar contract build
cargo test --test audit_poc -- --nocapture 2>&1 | tee "C-${CANDIDATE_NN}.log"
```

Use the SDK version the target builds with. Host behaviour, limits and the test API change between versions; a PoC on another version is evidence about that version.

## Authorization in tests

`env.mock_all_auths()` approves every `require_auth`, including the ones that are missing. It is fine for setup and useless as evidence about authorization. For an authorization claim, authorize exactly the call under test with `mock_auths`, or sign for real, and add the negative control: the same call from an address that must be refused, which fails.

## Assertion discipline (`playbook-stellar.md` § 3.4)

Assert the claimed consequence: a balance or supply that moved, an authority exercised without its holder, an entry that can no longer be read, a call that can no longer complete. A panic is evidence only when the claim is that something must not fail.

## Candidate verdict (record under triage/)

- **CONFIRMED-DEPLOYED**: evidence, by any sound method, binds the mechanism and effect to the deployed contract ID, its WASM hash, the relevant storage and any classic-account configuration at a named ledger.
- **CONFIRMED-RECONSTRUCTION**: a snapshot or local network with documented reconstruction establishes the effect; current deployment exposure remains unconfirmed.
- **CONFIRMED-LOGIC**: a `soroban-sdk` test establishes the code-level mechanism on controlled state; deployment exposure remains separate. Say whether collaborators were the real contracts (registered from their WASM) or the project's own stand-ins.
- **INCONCLUSIVE**: state or tooling is incomplete, or the blocker does not disprove the hypothesis.
