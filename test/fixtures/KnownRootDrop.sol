// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {TimeLockMerkleDropH23} from "../../src/TimeLockMerkleDropH23.sol";

/// @notice Test-only sorted-pair Merkle trees in OpenZeppelin's layout. Not a recipient dataset.
library TestMerkleTree {
    function hashPair(bytes32 a, bytes32 b) internal pure returns (bytes32) {
        return a < b ? keccak256(abi.encode(a, b)) : keccak256(abi.encode(b, a));
    }

    /// @dev Double-hashed, as OpenZeppelin recommends, so a leaf is never a 64-byte preimage.
    function leafAt(uint256 salt, uint256 position) internal pure returns (bytes32) {
        return keccak256(bytes.concat(keccak256(abi.encode("test-only leaf", salt, position))));
    }

    function makeLeaves(uint256 salt, uint256 count) internal pure returns (bytes32[] memory leaves) {
        leaves = new bytes32[](count);
        for (uint256 i; i < count; ++i) {
            leaves[i] = leafAt(salt, i);
        }
    }

    /// @notice Root of `leaves` and the proof for the leaf at `position`.
    /// @dev A node without a sibling is promoted unchanged, so proofs may differ in length.
    ///      A single-leaf tree has root == leaf and an empty proof.
    function rootAndProof(bytes32[] memory leaves, uint256 position)
        internal
        pure
        returns (bytes32 root, bytes32[] memory proof)
    {
        uint256 width = leaves.length;
        require(width != 0 && position < width, "test tree: bad position");
        bytes32[] memory layer = new bytes32[](width);
        for (uint256 i; i < width; ++i) {
            layer[i] = leaves[i];
        }
        bytes32[] memory siblings = new bytes32[](256);
        uint256 depth;
        while (width > 1) {
            uint256 sibling = position ^ 1;
            if (sibling < width) siblings[depth++] = layer[sibling];
            uint256 next = (width + 1) / 2;
            for (uint256 i; i < next; ++i) {
                layer[i] = 2 * i + 1 < width ? hashPair(layer[2 * i], layer[2 * i + 1]) : layer[2 * i];
            }
            width = next;
            position /= 2;
        }
        root = layer[0];
        proof = new bytes32[](depth);
        for (uint256 i; i < depth; ++i) {
            proof[i] = siblings[i];
        }
    }
}

/// @notice Deploys the production creation code with only its MERKLE_ROOT literal replaced.
/// @dev No preimage of the production root is known, and `claim` rejects an empty proof, so a
///      successful claim cannot be made on the unmodified contract. Every other byte, and so every
///      check, storage write and event of the production contract, is what these copies run.
library KnownRootDrop {
    bytes32 internal constant PRODUCTION_ROOT =
        0x95a9da20f8f40f9111b36cfeb8a1b551ddd12b9e43faa813f9176dea8491bed5;

    /// @notice Replace each `PUSH32 from` operand in `code` with `to`, in place.
    function swapPush32(bytes memory code, bytes32 from, bytes32 to)
        internal
        pure
        returns (uint256 replaced)
    {
        for (uint256 i = 1; i + 32 <= code.length; ++i) {
            bytes32 word;
            assembly ("memory-safe") {
                word := mload(add(add(code, 32), i))
            }
            if (word == from && code[i - 1] == 0x7f) {
                assembly ("memory-safe") {
                    mstore(add(add(code, 32), i), to)
                }
                ++replaced;
                i += 31;
            }
        }
    }

    function deploy(bytes32 root) internal returns (TimeLockMerkleDropH23 created) {
        bytes memory code = type(TimeLockMerkleDropH23).creationCode;
        require(swapPush32(code, PRODUCTION_ROOT, root) != 0, "known-root fixture: literal not found");
        assembly ("memory-safe") {
            created := create(0, add(code, 32), mload(code))
        }
        require(address(created) != address(0), "known-root fixture: deployment failed");
        require(created.MERKLE_ROOT() == root, "known-root fixture: root not replaced");
    }
}
