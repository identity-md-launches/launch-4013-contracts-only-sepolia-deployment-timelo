#!/usr/bin/env python3
"""Check only this project's deliverables, without reading host configuration."""

import hashlib
import json
from pathlib import Path


ROOT = Path(__file__).resolve().parent.parent
CONTRACT = "TimeLockMerkleDropH23"


def main():
    packages = json.loads((ROOT / "dependencies.lock.json").read_text())
    for package in packages:
        for filename, expected in package["files"].items():
            path = Path(filename)
            assert not path.is_absolute() and ".." not in path.parts
            assert path.parts[0] == "lib"
            assert hashlib.sha256((ROOT / path).read_bytes()).hexdigest() == expected, filename

    deployment = ROOT / "deployment"
    parameters = json.loads((deployment / "parameters.json").read_text())
    assert parameters["constructorArgs"] == []
    assert parameters["chainId"] == 11_155_111
    assert parameters["contractAddress"] is None
    assert parameters["transactionHash"] is None
    for kind in ("creation", "runtime"):
        item = parameters["bytecode"][kind]
        encoded = (deployment / item["file"]).read_text().strip()
        raw = bytes.fromhex(encoded.removeprefix("0x"))
        assert len(raw) == item["bytes"]
        assert hashlib.sha256(raw).hexdigest() == item["sha256"]
    for filename, expected in parameters["sourceSha256"].items():
        assert hashlib.sha256((ROOT / filename).read_bytes()).hexdigest() == expected, filename

    standard_input = json.loads((deployment / f"{CONTRACT}.standard-input.json").read_text())
    for filename, entry in standard_input["sources"].items():
        assert entry["content"] == (ROOT / filename).read_text()
    metadata = json.loads((deployment / f"{CONTRACT}.metadata.json").read_text())
    abi = json.loads((deployment / f"{CONTRACT}.abi.json").read_text())
    # Forge groups ABI entries differently from solc's metadata. Entry order has
    # no ABI meaning; retain argument order and compare the complete entry objects.
    canonical_abi = lambda entries: sorted(json.dumps(item, sort_keys=True) for item in entries)
    assert canonical_abi(abi) == canonical_abi(metadata["output"]["abi"])
    functions = {item["name"] for item in abi if item["type"] == "function"}
    assert functions == {
        "DROP_HOUR", "UNLOCK_AT", "EXPIRES_AT", "MERKLE_ROOT", "owner", "symbol",
        "totalSupply", "isWindowOpen", "isClaimed", "claimRecord", "verifyLeaf",
        "claim", "sweepAfterExpiry",
    }

    # Traverse only explicitly delivered project trees, excluding disposable test scratch.
    files = [ROOT / name for name in (
        "foundry.toml", "remappings.txt", ".gitignore", "README.md", "LICENSE",
        "THIRD_PARTY.md", "dependencies.lock.json",
    )]
    for directory in ("src", "test", "lib", "docs", "deployment", "scripts"):
        pending = [ROOT / directory]
        while pending:
            current = pending.pop()
            assert not current.is_symlink(), "Deliverables must be ordinary files."
            if current == ROOT / "test" / "scratch":
                continue
            if current.is_dir():
                pending.extend(current.iterdir())
            else:
                assert current.is_file() and current.stat().st_size > 0, current.name
                files.append(current)
    total = sum(path.stat().st_size for path in files)
    assert total < 8 * 1024 * 1024, "Bundle exceeds 8 MiB."
    print(f"Validated {len(files)} deliverable files ({total:,} bytes), vendored hashes and deployment exports.")


if __name__ == "__main__":
    main()
