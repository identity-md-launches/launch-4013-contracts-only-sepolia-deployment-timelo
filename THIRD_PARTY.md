# Vendored dependencies

All dependencies needed for compilation and testing are ordinary files under `lib/`.
There are no submodules, package-install hooks, or network-dependent Solidity imports.

| Package | Version | Included files | License |
| --- | --- | --- | --- |
| OpenZeppelin Contracts | v5.0.2 | Unmodified `MerkleProof.sol`, `ReentrancyGuard.sol`, license | MIT |
| forge-std | v1.9.7 | Unmodified `src/` and both licenses; test dependency only | MIT OR Apache-2.0 |

Sources were obtained from the tagged upstream archives:

- [OpenZeppelin v5.0.2](https://codeload.github.com/OpenZeppelin/openzeppelin-contracts/tar.gz/refs/tags/v5.0.2)
- [forge-std v1.9.7](https://codeload.github.com/foundry-rs/forge-std/tar.gz/refs/tags/v1.9.7)

`dependencies.lock.json` records SHA-256 digests of the downloaded archives and every
vendored file. `python3 scripts/check_delivery.py` checks the delivered copies against
those recorded file hashes. `foundry.toml` lists `lib/` under `[fmt] ignore`: do not
format the vendored files, or they stop matching the lock. Archives are not needed or shipped. The production
contract uses only OpenZeppelin's internal proof verification and inherited guard;
its creation bytecode has no library-link placeholders.

The task's pinned eth-security adapter and supporting reference informed the local
review. They remain task inputs, not dependencies or substituted launch instructions.
