# Validation record

The implementation was built and tested locally with Solidity
`0.8.24+commit.e11b9ed9`, optimizer enabled with 200 runs, Shanghai EVM, and metadata
bytecode hash disabled. Dependencies are the vendored versions in
`dependencies.lock.json`.

The first sandboxed `forge build` returned `Error: Read-only file system (os error
30)`. The approved retry with normal compiler-cache access compiled successfully.
No machine inspection or configuration disclosure was used to resolve it.

| Check | Result |
| --- | --- |
| `forge build` | Passed |
| `forge test` | 54 passed, 0 failed, 0 skipped |
| `forge fmt --check` | Passed |
| `python3 scripts/export_deployment.py` | Passed; source hashes checked against compiler metadata |
| `python3 scripts/check_delivery.py` | Passed; 54 nonempty deliverable files, under 1 MiB |
| Fuzz seed | `0x16274e471948f9e81674c02f8f3497bbc8c7eee40699ff4b43e898a683922a85` |
| Fuzz cases | 1,024 runs per fuzz test; twelve fuzz tests |

These are the results of the revision that rejects empty proofs. The independent
reviewer's proof test for that defect failed on the previous revision and passes on
this one. In the previous delivery 20 vendored files (`MerkleProof.sol` and 19
forge-std files) had been re-wrapped by a formatter, so `check_delivery.py` failed
although this record said it passed. They were restored byte-for-byte from the
tagged archives, whose SHA-256 match `dependencies.lock.json`; every difference was
whitespace only, and `foundry.toml` now excludes `lib/` from formatting.

Exported creation code is 2,431 bytes and runtime is 2,398 bytes, both below the
deployment limits. The ABI describes zero constructor arguments, and the compiled
bytecode has no unresolved library links. The export includes all three Solidity compilation units in standard JSON
input, and the delivered libraries include their licenses and source checksums.

The suite covers exact unlock and expiry boundaries, duplicate and invalid claims,
revert precedence, storage and event contents, arbitrary indices/timestamps,
fixed-owner factory deployment, code-size/opcode constraints, optional deposits,
sweep access and time gates, failed/reentrant callbacks and repeat sweeps.

No RPC, fork, live deployment, environment-setting test, private key or signing
operation was used. The pinned protected deployment harnesses were read as task
inputs. They were not run locally: they require launch-provisioned deployment
inputs, and the imported `OwnerChecks.sol` was not among the supplied files. Local
tests exercise the relevant deployment and ownership conditions independently.

No recipient dataset or valid nonempty proof for the supplied root was provided.
Successful claims are tested on the production creation code with only its root
literal replaced by a test tree's root; rejections also run on the unmodified
contract. This limitation is detailed in the README and security review. No deployment
address, receipt, recipient allocation or proof data was fabricated.
