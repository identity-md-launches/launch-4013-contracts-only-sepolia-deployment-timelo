// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {TimeLockMerkleDropH23} from "../../src/TimeLockMerkleDropH23.sol";

/// @dev Builds sorted-pair Merkle trees independently of OpenZeppelin's verifier. An unpaired node is
///      promoted to the next level, so every size is allowed.
library MerkleTrees {
    function root(bytes32[] memory leaves) internal pure returns (bytes32) {
        bytes32[] memory level = leaves;
        while (level.length > 1) level = _next(level);
        return level[0];
    }

    function proof(bytes32[] memory leaves, uint256 position) internal pure returns (bytes32[] memory path) {
        bytes32[] memory level = leaves;
        bytes32[] memory buffer = new bytes32[](256);
        uint256 length;
        while (level.length > 1) {
            uint256 sibling = position ^ 1;
            if (sibling < level.length) buffer[length++] = level[sibling];
            level = _next(level);
            position /= 2;
        }
        path = new bytes32[](length);
        for (uint256 i; i < length; ++i) {
            path[i] = buffer[i];
        }
    }

    function _next(bytes32[] memory level) private pure returns (bytes32[] memory next) {
        next = new bytes32[]((level.length + 1) / 2);
        for (uint256 i; i < next.length; ++i) {
            uint256 left = 2 * i;
            if (left + 1 == level.length) {
                next[i] = level[left];
            } else {
                (bytes32 a, bytes32 b) = (level[left], level[left + 1]);
                next[i] = a < b ? keccak256(abi.encodePacked(a, b)) : keccak256(abi.encodePacked(b, a));
            }
        }
    }
}

/// @dev No leaves are known for the launch's fixed root and `claim` refuses an empty proof, so no claim
///      a test can build succeeds against it.
///      To run the claim path with real proofs, this deploys the production creation code with only the
///      32 bytes of the MERKLE_ROOT constant replaced by a root the test knows the leaves of.
library KnownRootDrop {
    bytes32 internal constant LAUNCH_ROOT =
        0x95a9da20f8f40f9111b36cfeb8a1b551ddd12b9e43faa813f9176dea8491bed5;

    function deploy(bytes32 knownRoot) internal returns (TimeLockMerkleDropH23 drop) {
        bytes memory code = type(TimeLockMerkleDropH23).creationCode;
        bytes32 launchRoot = LAUNCH_ROOT;
        uint256 replaced;
        for (uint256 i; i + 32 <= code.length; ++i) {
            bytes32 word;
            assembly ("memory-safe") {
                word := mload(add(add(code, 32), i))
            }
            if (word != launchRoot) continue;
            assembly ("memory-safe") {
                mstore(add(add(code, 32), i), knownRoot)
            }
            ++replaced;
        }
        require(replaced != 0, "root constant not found in creation code");
        address created;
        assembly ("memory-safe") {
            created := create(0, add(code, 32), mload(code))
        }
        require(created != address(0), "deployment failed");
        drop = TimeLockMerkleDropH23(payable(created));
        require(drop.MERKLE_ROOT() == knownRoot, "root not replaced");
    }
}
