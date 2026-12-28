# TimeLockMerkleDropH23

Contracts-only implementation for Hour 23 of cee.wtf's Secret Santa (#simsanta):
“Injective Leaf Binding: Same Proof Cannot Forge Two Leaves.”

One non-upgradeable, non-pausable Solidity 0.8.24 contract records time-limited Merkle
claims. It is not a token: `symbol()` is `TLMD23`, `totalSupply()` is always zero,
and claims neither mint nor pay anything. There are no protocol fees. Optional ETH
donations can be swept by the fixed owner only after expiry.

**Launch status:** implementation and deployment inputs are prepared; no transaction
was broadcast. The launch service owns manifest creation, deployment, and explorer
verification. No recipient dataset or nonempty proof for the supplied root was
provided. No address, receipt, allocation, or proof data was fabricated.

## Fixed deployment parameters

| Parameter | Value |
| --- | --- |
| Contract | `src/TimeLockMerkleDropH23.sol:TimeLockMerkleDropH23` |
| Network | Sepolia, chain ID `11155111` |
| Constructor arguments | None (`[]`), nonpayable, deployment value zero |
| Owner | `0x293a101C65A367263141E0F354f1c6fCD190CEf3` |
| `DROP_HOUR` | `23` |
| `UNLOCK_AT` | `1798732800` — 2026-12-31 16:00:00 UTC, inclusive |
| `EXPIRES_AT` | `1798819200` — 2027-01-01 16:00:00 UTC, exclusive |
| Window | Exactly `86400` seconds |
| `MERKLE_ROOT` | `0x95a9da20f8f40f9111b36cfeb8a1b551ddd12b9e43faa813f9176dea8491bed5` |
| Compiler | `0.8.24+commit.e11b9ed9`; Shanghai EVM |
| Optimizer / metadata | Enabled, 200 runs; `bytecode_hash = "none"` |

The owner is the address explicitly supplied by the brief. It is baked into the
contract to satisfy both the zero-argument constructor and factory-safe ownership
requirements. Neither `msg.sender` nor `tx.origin` at deployment gains authority.
Ownership cannot be transferred or renounced. The constructor never reads time and
can deploy before, during, or after the claim window.

The explicit task requirement for Solidity **0.8.24** takes precedence over the
generic reference's 0.8.26 recommendation. The compiler is pinned by version, not
by a local path. Dependencies are vendored; no install step is needed.

## Build and check

With Foundry and solc 0.8.24 available:

```sh
forge build
forge test
forge fmt --check
python3 scripts/export_deployment.py
python3 scripts/check_delivery.py
```

`forge test` runs 54 unit/fuzz tests, including 1,024 cases for each of twelve fuzz
tests. `foundry.toml` pins the assignment's seed:
`0x16274e471948f9e81674c02f8f3497bbc8c7eee40699ff4b43e898a683922a85`.
Tests require no RPC, environment variables, credentials, FFI, or filesystem
cheatcodes. Once the pinned compiler is available, source builds and tests require
no network. No compiler binary is shipped. `foundry.toml` excludes `lib/` from
`forge fmt`, so the vendored files stay byte-for-byte equal to the pinned archives
and `check_delivery.py` can confirm them against `dependencies.lock.json`.

Coverage includes deployment at arbitrary timestamps; factory ownership; runtime
limits and forbidden opcodes; exact window boundaries and revert precedence;
rejection of the public root with an empty proof; valid, forged, truncated,
extended and reordered proofs over test trees of 2 to 33 leaves;
claim records and event topics; bitmap boundaries including maximum index;
unauthorized, premature, failed and repeated sweeps; contract recipients; and
reentrancy from a callback that actually has owner authority.

See [validation](docs/VALIDATION.md) for results and limits, and
[security review](docs/SECURITY_REVIEW.md) for the application assumptions.

## Claim semantics and the missing dataset

`claim(index, leaf, proof)` checks, in this exact order:

1. Before unlock: `NotYetUnlocked()`.
2. At or after expiry: `DropExpired()`.
3. Index already consumed: `AlreadyClaimed()`.
4. `proof` is empty, or OpenZeppelin `MerkleProof.verify(proof, MERKLE_ROOT, leaf)`
   is false: `InvalidProof()`.
5. Otherwise set the bitmap bit, store the caller, opaque leaf and timestamp, and
   emit `DropClaimed(23, index, msg.sender, leaf, uint64(block.timestamp))`.

The bitmap holds 256 indices per word. Records pack the address and timestamp into
one slot and the leaf into a second slot. `claimRecord(index)` returns
`(claimant, leaf, claimedAt)`; an unused index returns the zero/default tuple.
`verifyLeaf` is a pure membership check, independent of time and claim history.

**This API does not authenticate a recipient or bind the index to the leaf.**
It accepts a caller-supplied hash without checking how that hash was derived.
Any caller with an accepted leaf/proof can record it at an unused index; uniqueness
is per index, not per leaf or person. A copied claim may be recorded by another
caller. The Hour 23 title is not a mathematical proof of injectivity or an
additional identity rule. What the suite does show is the literal property: for one
proof, exactly one leaf value verifies.

**An empty proof is never a claim.** OpenZeppelin returns the leaf itself for a
zero-length proof, so `MerkleProof.verify([], MERKLE_ROOT, MERKLE_ROOT)` is true and
the root is a public constant. `claim` therefore reverts `InvalidProof()` for every
empty proof, whatever the leaf; nobody can record a claim knowing only the root.
`verifyLeaf` remains the plain OpenZeppelin call the brief specifies and still
returns `true` for `(MERKLE_ROOT, [])`: integrators must not read that one answer
as "claimable".

Two consequences the organizer must check against the real tree:

- **The tree needs at least two leaves.** A tree whose only leaf equals the root has
  no nonempty proof, and nothing can be claimed from it. No on-chain rule could
  tell that tree apart from the root being replayed.
- **Internal nodes still verify.** Leaves are opaque, so the contract cannot tell a
  leaf from an internal node. Once a genuine `(leaf, [p0, p1, ...])` is public,
  `(hashPair(leaf, p0), [p1, ...])` verifies too and can be recorded at an unused
  index by anyone. Closing this needs the leaf derived on chain from the
  organizer's leaf fields (for example OpenZeppelin's double hash), which requires
  the leaf encoding; none was supplied and none was guessed. Records are evidence
  that the caller presented a node of the tree with a nonempty proof, not that the
  caller is an intended recipient.

No preimage of the production root is known, so no claim can succeed on the
unmodified contract in tests. Successful claims run on the production creation code
with only its 32-byte `MERKLE_ROOT` literal replaced by the root of a test tree
(`test/fixtures/KnownRootDrop.sol`); a test proves the two runtimes are identical
apart from that literal. Time gates, empty-proof and unknown-proof rejection, and
every sweep test also run on the unmodified contract. These prove the claim logic,
**not recipient eligibility**: the intended recipient tree was not supplied.

The organizer must supply the actual tree, leaf-encoding specification and recipient
proofs, and decide whether the specified open registry semantics meet the product
intent. No encoding was guessed. If authenticated recipients or index binding are
required, the interface/specification must be revised and independently reviewed
before launch; this immutable deployment cannot add those checks later.

## ETH and administrative powers

Anyone can send optional native ETH through `receive()` at any time. A donation
emits `NativeReceived(sender, amount)`, creates no claim entitlement, and has no
refund path. Claiming is nonpayable and never changes the ETH balance.

The only owner operation is `sweepAfterExpiry(to)`. It uses OpenZeppelin
`ReentrancyGuard`, checks the fixed owner and `timestamp >= EXPIRES_AT`, and sends
the full current balance using a checked low-level call. It rejects zero and
self recipients. A receiver failure reverts the entire sweep, preserving the
balance and allowing a retry to another recipient. An empty sweep succeeds without
calling the recipient and emits a zero-amount `NativeSwept` event. Later deposits,
including ETH returned during a callback, can be swept again.

The owner can choose any valid sweep recipient and retains all optional ETH; there
is no protocol cut. The owner cannot change the root, window, claims or code. There
are no token-transfer, approval, pause, upgrade, mint or ownership-transfer APIs.
Accidentally sent ERC-20/ERC-721 assets have no recovery interface.

## Deployment handoff and operations

`deployment/` contains ABI, creation/runtime bytecode, compiler metadata, a
self-contained standard JSON compiler input, and `parameters.json`. Rebuild and
run the export script after any source/configuration change. The export validates
compiler settings, constructor shape, code sizes and absence of unresolved links.
The subsequent check validates source hashes and bundle size. These files are a
handoff, not `launch.json`; the separate launch step creates that manifest.

The launch service should deploy the one named contract with no constructor
arguments and zero ETH on Sepolia. It must compare the runtime with the supplied
runtime bytecode, verify the source using the supplied standard input/compiler,
and publish the confirmed address and transaction receipt. There is no initializer
or post-deployment configuration call. An after-expiry deployment is technically
valid but cannot accept claims.

After launch, the organizer must distribute and validate the real dataset/proofs,
confirm before the window opens that the tree behind the root has at least two
leaves (every recipient proof is nonempty and passes `verifyLeaf`),
confirm the on-chain owner/root/timestamps, and communicate the UTC deadline and
open registry semantics. Integrators should use the deployed address from the
launch handoff, the supplied ABI, and `isWindowOpen()`; the block timestamp is
authoritative. The owner must retain access to its wallet to sweep donations after
expiry, and choose a recipient able to receive ETH. Losing that wallet permanently
removes the voluntary sweep path.

`parameters.json` deliberately leaves the deployed address, transaction hash and
recipient dataset as `null`. The deployment service publishes the first two after
launch; the organizer supplies the dataset separately. An independent adversarial
review remains the launch's release responsibility. No key or signer is needed
for this implementation step.
