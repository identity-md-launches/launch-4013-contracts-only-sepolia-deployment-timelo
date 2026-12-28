#!/usr/bin/env python3
"""Export offline launch inputs from this project's Forge artifact; never signs or sends."""

import copy
import hashlib
import json
import subprocess
from pathlib import Path


ROOT = Path(__file__).resolve().parent.parent
CONTRACT = "TimeLockMerkleDropH23"
SOURCE = f"src/{CONTRACT}.sol"


def write_json(path, value):
    path.write_text(json.dumps(value, indent=2) + "\n")


def main():
    artifact_path = ROOT / "out" / f"{CONTRACT}.sol" / f"{CONTRACT}.json"
    if not artifact_path.is_file():
        raise SystemExit("Run forge build before exporting deployment files.")
    artifact = json.loads(artifact_path.read_text())
    metadata = json.loads(artifact["rawMetadata"])
    assert metadata["compiler"]["version"] == "0.8.24+commit.e11b9ed9"
    settings = copy.deepcopy(metadata["settings"])
    assert settings.pop("compilationTarget") == {SOURCE: CONTRACT}
    assert settings["metadata"]["bytecodeHash"] == "none"
    assert settings["optimizer"] == {"enabled": True, "runs": 200}
    assert settings["evmVersion"] == "shanghai"
    assert not settings["libraries"]
    constructors = [entry for entry in artifact["abi"] if entry["type"] == "constructor"]
    assert len(constructors) == 1
    assert constructors[0]["inputs"] == []
    assert constructors[0]["stateMutability"] == "nonpayable"

    destination = ROOT / "deployment"
    destination.mkdir(exist_ok=True)
    outputs = {}
    for kind, field, limit in (
        ("creation", "bytecode", 49_152),
        ("runtime", "deployedBytecode", 24_576),
    ):
        entry = artifact[field]
        assert not entry.get("linkReferences", {})
        assert not entry.get("immutableReferences", {})
        encoded = entry["object"]
        assert encoded.startswith("0x")
        raw = bytes.fromhex(encoded[2:])
        assert 0 < len(raw) <= limit
        filename = f"{CONTRACT}.{kind}.hex"
        (destination / filename).write_text(encoded + "\n")
        outputs[kind] = {
            "file": filename,
            "bytes": len(raw),
            "sha256": hashlib.sha256(raw).hexdigest(),
        }

    sources = {}
    source_hashes = {}
    for source in metadata["sources"]:
        relative = Path(source)
        assert not relative.is_absolute() and ".." not in relative.parts
        assert relative.parts[0] in ("src", "lib")
        content = (ROOT / relative).read_bytes()
        keccak = subprocess.run(
            ["cast", "keccak", "0x" + content.hex()],
            check=True,
            capture_output=True,
            text=True,
        ).stdout.strip()
        assert keccak == metadata["sources"][source]["keccak256"], "Source changed: run forge build."
        sources[source] = {"content": content.decode()}
        source_hashes[source] = hashlib.sha256(content).hexdigest()
    settings["outputSelection"] = {
        "*": {"*": ["abi", "metadata", "evm.bytecode", "evm.deployedBytecode"]}
    }
    write_json(destination / f"{CONTRACT}.abi.json", artifact["abi"])
    write_json(
        destination / f"{CONTRACT}.standard-input.json",
        {"language": "Solidity", "sources": sources, "settings": settings},
    )
    write_json(destination / f"{CONTRACT}.metadata.json", metadata)
    write_json(
        destination / "parameters.json",
        {
            "status": "prepared_for_launch_service_not_broadcast",
            "chain": "Sepolia",
            "chainId": 11_155_111,
            "contract": CONTRACT,
            "source": SOURCE,
            "constructorArgs": [],
            "deploymentValueWei": "0",
            "owner": "0x293a101C65A367263141E0F354f1c6fCD190CEf3",
            "compiler": metadata["compiler"]["version"],
            "evmVersion": settings["evmVersion"],
            "optimizer": settings["optimizer"],
            "bytecodeHash": "none",
            "constants": {
                "DROP_HOUR": 23,
                "UNLOCK_AT": 1_798_732_800,
                "EXPIRES_AT": 1_798_819_200,
                "MERKLE_ROOT": "0x95a9da20f8f40f9111b36cfeb8a1b551ddd12b9e43faa813f9176dea8491bed5",
            },
            "symbol": "TLMD23",
            "totalSupply": "0",
            "contractAddress": None,
            "transactionHash": None,
            "recipientDataset": None,
            "recipientProofsVerified": False,
            "bytecode": outputs,
            "sourceSha256": source_hashes,
            "notes": [
                "The launch service supplies the manifest and performs deployment after review.",
                "No broadcast, deployed address, transaction receipt, or recipient dataset is claimed.",
                "The fixed owner comes from the brief; the factory and transaction origin receive no authority.",
                "No recipient tree or nonempty proof for the fixed root was supplied.",
                "claim() rejects an empty proof: the root itself is not claimable, and a tree whose "
                "only leaf equals the root cannot be claimed.",
                "No deployment information or recipient proof data was fabricated.",
            ],
        },
    )
    print("Exported ABI, creation/runtime bytecode, compiler metadata, standard input and parameters.")


if __name__ == "__main__":
    main()
