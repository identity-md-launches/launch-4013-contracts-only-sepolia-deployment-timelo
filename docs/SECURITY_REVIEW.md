# Local application review

Scope: `src/TimeLockMerkleDropH23.sol` and the vendored OpenZeppelin v5.0.2
`MerkleProof` / `ReentrancyGuard` implementations. This is the implementer's local
review, not an independent audit or a proof of cryptographic hardness.

## Authorization and lifecycle

Only `sweepAfterExpiry` is privileged; its owner is a constant supplied by the brief.
No deployment caller, factory or transaction origin receives a role. There are no
initializers, ownership transfers, pause/upgrade functions, dynamic targets or
configuration setters. Deployment makes no external calls and imposes no time gate.
The factory test executes with Sepolia's chain ID and distinct deployment caller
and transaction origin, then checks that neither the factory nor origin can sweep.

The claim interval is exactly `[1798732800, 1798819200)`. Time checks precede the
bitmap and proof check, including at a previously consumed index. The checked
interval makes the `uint64` timestamp conversion safe. Bitmap indexing uses
`index >> 8` and `index & 255`; maximum uint256 indices are supported without an
overflowing increment. Tests cover adjacent bits, adjacent storage words and
physical word packing. Claim state is written only after verification, and the
claim path makes no external calls.

## ETH custody and callbacks

The post-expiry sweep is guarded before authorization and before its only external
call. A zero/self recipient is rejected; failed calls revert. The emitted sweep
event is rolled back with the transaction on failure. All funds are optional
donations: no claim payments, shares, rounding rules or creditor accounting exist.
The balance being swept is captured before calling the recipient; ETH voluntarily
returned during the callback remains in the vault for a later sweep.

A local test puts a callback receiver at the actual fixed owner address in the
test EVM. The nested sweep therefore reaches the reentrancy guard rather than
being rejected merely for lack of ownership. It fails with
`ReentrancyGuardReentrantCall()`, the outer sweep succeeds, and a later independent
sweep still works. Other tests cover reverting receivers, zero balances, repeated
donations and storage-writing recipients that need more than a transfer stipend.

## Specification limitation requiring product review

The exact requested API checks an opaque leaf. It does not derive that leaf from
`index`, `msg.sender`, contract address or chain ID, and maintains no per-leaf
consumption state. This is an open claim-record registry, not enforced recipient
allocation. Index-only uniqueness and the absence of recipient authentication are
explicitly covered by the tests and README. No additional encoding, signature or
leaf-binding rule was invented.

An independent review found that the first revision accepted
`claim(index, MERKLE_ROOT, [])` from any caller, because OpenZeppelin returns the
leaf unchanged for a zero-length proof and the root is public. That reproduced and
is fixed: `claim` reverts `InvalidProof()` for every empty proof, after the time
and index checks, so the four specified errors and their order are unchanged.
`verifyLeaf` is deliberately left as the plain OpenZeppelin call the brief
specifies and still returns true for `(MERKLE_ROOT, [])`.

Residual limits of an opaque leaf, which this contract cannot close without the
organizer's leaf encoding: an internal node of the tree verifies with the remaining
siblings of a published proof and can be recorded like a leaf; an accepted
`(leaf, proof)` can be recorded by any caller at any number of unused indices, so
a copied pending claim can take the index its holder asked for (the holder can
still record at another index). Both are pinned by tests named
`test_documentedLimit_*`. Consuming a leaf on first use was considered and
rejected: without binding the leaf to `msg.sender` it would let a front-runner
burn the holder's leaf for good. A tree whose only leaf equals the root is
unclaimable under the empty-proof rule; the organizer must confirm the real tree
has at least two leaves.

No intended recipient tree or valid nonempty proof was supplied. The positive
tests run the production creation code with only its root literal replaced by a
test tree's root, and a test checks that nothing else in the runtime differs.
They provide no assurance that any organizer's recipient
dataset hashes to the supplied root. The organizer must resolve this dataset gap
and the intended eligibility semantics before treating records as authenticated
allocations. No claim data was fabricated.

## Tool observations and limits

Forge's lint output flags the intentional timestamp comparisons and the timestamp
cast. The time bound establishes the cast's safety. Its external-call/reentrancy
heuristics also flag proof/event and ETH-transfer paths; `MerkleProof.verify` is
internal/inlined, and the ETH interaction is protected by the inherited guard.
No lint suppression was used to change the deployment checks.

The local suite checks bytecode size and the same reachable forbidden-opcode
condition described by the supplied deployment probe. It does not claim to replace
the launch's independent checks. Slither, Mythril and an independent reviewer were
not run in this assignment. The deployer must arrange the separate release review,
including the recipient semantics above, before launch or funding.
