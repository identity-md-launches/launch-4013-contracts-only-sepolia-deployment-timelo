// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Test} from "forge-std/Test.sol";
import {TimeLockMerkleDropH23} from "../src/TimeLockMerkleDropH23.sol";
import {MerkleTrees, KnownRootDrop} from "./helpers/MerkleTrees.sol";

/// @notice "Same Proof Cannot Forge Two Leaves", with real multi-level proofs.
/// @dev `drop` is the production bytecode with only the root constant swapped (see KnownRootDrop);
///      `launch` is the unmodified contract.
contract TimeLockMerkleDropH23ProofsTest is Test {
    uint256 private constant UNLOCK = 1_798_732_800;
    uint256 private constant EXPIRY = 1_798_819_200;
    bytes32 private constant LAUNCH_ROOT = KnownRootDrop.LAUNCH_ROOT;

    TimeLockMerkleDropH23 private launch;
    address private alice = makeAddr("test-only Alice");
    address private bob = makeAddr("test-only Bob");

    function setUp() public {
        launch = new TimeLockMerkleDropH23();
        vm.warp(UNLOCK);
    }

    function _leaves(uint256 size, uint256 salt) private pure returns (bytes32[] memory leaves) {
        leaves = new bytes32[](size);
        for (uint256 i; i < size; ++i) {
            leaves[i] = keccak256(bytes.concat(keccak256(abi.encode("test-only leaf", salt, i))));
        }
    }

    function _expectInvalid(TimeLockMerkleDropH23 drop, uint256 index, bytes32 leaf, bytes32[] memory proof)
        private
    {
        assertFalse(drop.verifyLeaf(leaf, proof), "verifyLeaf accepted a forgery");
        vm.expectRevert(TimeLockMerkleDropH23.InvalidProof.selector);
        vm.prank(bob);
        drop.claim(index, leaf, proof);
        assertFalse(drop.isClaimed(index));
        (address claimant, bytes32 stored, uint64 at) = drop.claimRecord(index);
        assertEq(claimant, address(0));
        assertEq(stored, bytes32(0));
        assertEq(at, 0);
    }

    function test_everyLeafOfEverySmallTreeClaimsWithItsOwnProof() public {
        for (uint256 size = 2; size <= 9; ++size) {
            bytes32[] memory leaves = _leaves(size, size);
            TimeLockMerkleDropH23 drop = KnownRootDrop.deploy(MerkleTrees.root(leaves));
            for (uint256 i; i < size; ++i) {
                bytes32[] memory proof = MerkleTrees.proof(leaves, i);
                assertTrue(drop.verifyLeaf(leaves[i], proof));
                vm.prank(alice);
                drop.claim(i, leaves[i], proof);
                (address claimant, bytes32 leaf, uint64 at) = drop.claimRecord(i);
                assertEq(claimant, alice);
                assertEq(leaf, leaves[i]);
                assertEq(at, UNLOCK);
            }
            assertFalse(drop.isClaimed(size));
        }
    }

    /// @dev The headline property, over every (proof, leaf) pair of one tree.
    function test_aProofOpensExactlyOneLeafOfItsTree() public {
        bytes32[] memory leaves = _leaves(8, 23);
        TimeLockMerkleDropH23 drop = KnownRootDrop.deploy(MerkleTrees.root(leaves));
        for (uint256 i; i < leaves.length; ++i) {
            bytes32[] memory proof = MerkleTrees.proof(leaves, i);
            assertEq(proof.length, 3);
            for (uint256 j; j < leaves.length; ++j) {
                if (i == j) assertTrue(drop.verifyLeaf(leaves[j], proof));
                else _expectInvalid(drop, j, leaves[j], proof);
            }
        }
    }

    function test_realProofsKeepTheWindowBoundariesAndReplayProtection() public {
        bytes32[] memory leaves = _leaves(5, 1);
        TimeLockMerkleDropH23 drop = KnownRootDrop.deploy(MerkleTrees.root(leaves));
        bytes32[] memory first = MerkleTrees.proof(leaves, 0);
        bytes32[] memory second = MerkleTrees.proof(leaves, 4);

        vm.warp(UNLOCK - 1);
        vm.expectRevert(TimeLockMerkleDropH23.NotYetUnlocked.selector);
        drop.claim(0, leaves[0], first);

        vm.warp(UNLOCK);
        vm.prank(alice);
        drop.claim(0, leaves[0], first);

        vm.warp(EXPIRY - 1);
        vm.expectRevert(TimeLockMerkleDropH23.AlreadyClaimed.selector);
        drop.claim(0, leaves[0], first);
        // A different, equally valid leaf cannot take or rewrite a used index.
        vm.expectRevert(TimeLockMerkleDropH23.AlreadyClaimed.selector);
        vm.prank(bob);
        drop.claim(0, leaves[4], second);
        vm.prank(bob);
        drop.claim(4, leaves[4], second);

        vm.warp(EXPIRY);
        vm.expectRevert(TimeLockMerkleDropH23.DropExpired.selector);
        drop.claim(1, leaves[1], MerkleTrees.proof(leaves, 1));

        (address claimant, bytes32 leaf, uint64 at) = drop.claimRecord(0);
        assertEq(claimant, alice);
        assertEq(leaf, leaves[0]);
        assertEq(at, UNLOCK);
        (claimant, leaf, at) = drop.claimRecord(4);
        assertEq(claimant, bob);
        assertEq(leaf, leaves[4]);
        assertEq(at, EXPIRY - 1);
    }

    function test_reorderedTruncatedAndExtendedProofsFail() public {
        bytes32[] memory leaves = _leaves(8, 2);
        TimeLockMerkleDropH23 drop = KnownRootDrop.deploy(MerkleTrees.root(leaves));
        bytes32[] memory proof = MerkleTrees.proof(leaves, 3);

        bytes32[] memory swapped = MerkleTrees.proof(leaves, 3);
        (swapped[0], swapped[1]) = (swapped[1], swapped[0]);
        _expectInvalid(drop, 3, leaves[3], swapped);

        bytes32[] memory truncated = new bytes32[](2);
        (truncated[0], truncated[1]) = (proof[0], proof[1]);
        _expectInvalid(drop, 3, leaves[3], truncated);
        _expectInvalid(drop, 3, leaves[3], new bytes32[](0));

        bytes32[] memory extended = new bytes32[](4);
        (extended[0], extended[1], extended[2]) = (proof[0], proof[1], proof[2]);
        _expectInvalid(drop, 3, leaves[3], extended);

        // The untouched proof still works after every failed attempt.
        drop.claim(3, leaves[3], proof);
        assertTrue(drop.isClaimed(3));
    }

    function test_proofsOfAnotherTreeFailOnTheLaunchRoot() public {
        for (uint256 size = 2; size <= 9; ++size) {
            bytes32[] memory leaves = _leaves(size, 99);
            for (uint256 i; i < size; ++i) {
                _expectInvalid(launch, i, leaves[i], MerkleTrees.proof(leaves, i));
            }
        }
    }

    /// @dev The root is public, and OpenZeppelin alone accepts it with an empty proof. Knowing only the
    ///      root must not be enough to record a claim, for anyone, at any index or moment of the window.
    function testFuzz_thePublicRootIsNotAClaim(address caller, uint256 index, uint256 at) public {
        vm.warp(bound(at, UNLOCK, EXPIRY - 1));
        bytes32[] memory leaves = _leaves(8, 5);
        TimeLockMerkleDropH23[2] memory drops = [launch, KnownRootDrop.deploy(MerkleTrees.root(leaves))];
        for (uint256 i; i < drops.length; ++i) {
            bytes32 root = drops[i].MERKLE_ROOT();
            vm.expectRevert(TimeLockMerkleDropH23.InvalidProof.selector);
            vm.prank(caller);
            drops[i].claim(index, root, new bytes32[](0));
            assertFalse(drops[i].isClaimed(index));
            (address claimant,,) = drops[i].claimRecord(index);
            assertEq(claimant, address(0));
        }
        // The refused attempts used nothing up.
        vm.prank(caller);
        drops[1].claim(index, leaves[2], MerkleTrees.proof(leaves, 2));
        assertTrue(drops[1].isClaimed(index));
    }

    function test_zeroLeafAndVeryLongProofFailCleanly() public {
        _expectInvalid(launch, 0, bytes32(0), new bytes32[](0));
        _expectInvalid(launch, 0, bytes32(0), new bytes32[](1));
        _expectInvalid(launch, type(uint256).max, LAUNCH_ROOT, new bytes32[](1024));
    }

    function testFuzz_validProofsFromAnyTreeClaim(uint256 salt, uint256 size, uint256 position, uint256 index)
        public
    {
        size = bound(size, 2, 40); // a single leaf is its own root and has no proof
        position = bound(position, 0, size - 1);
        bytes32[] memory leaves = _leaves(size, salt);
        TimeLockMerkleDropH23 drop = KnownRootDrop.deploy(MerkleTrees.root(leaves));
        vm.prank(alice);
        drop.claim(index, leaves[position], MerkleTrees.proof(leaves, position));
        (address claimant, bytes32 leaf,) = drop.claimRecord(index);
        assertEq(claimant, alice);
        assertEq(leaf, leaves[position]);
    }

    function testFuzz_oneProofCannotOpenASecondLeaf(uint256 size, uint256 position, uint256 flip) public {
        size = bound(size, 1, 40);
        position = bound(position, 0, size - 1);
        bytes32[] memory leaves = _leaves(size, 7);
        TimeLockMerkleDropH23 drop = KnownRootDrop.deploy(MerkleTrees.root(leaves));
        bytes32 forged = leaves[position] ^ bytes32(bound(flip, 1, type(uint256).max));
        _expectInvalid(drop, position, forged, MerkleTrees.proof(leaves, position));
    }

    function testFuzz_changingAnyBitOfAProofBreaksIt(uint256 position, uint256 element, uint8 bit) public {
        bytes32[] memory leaves = _leaves(16, 8);
        TimeLockMerkleDropH23 drop = KnownRootDrop.deploy(MerkleTrees.root(leaves));
        position = bound(position, 0, 15);
        bytes32[] memory proof = MerkleTrees.proof(leaves, position);
        element = bound(element, 0, proof.length - 1);
        proof[element] ^= bytes32(uint256(1) << bit);
        _expectInvalid(drop, position, leaves[position], proof);
    }

    function testFuzz_arbitraryNonemptyProofsFailOnTheLaunchRoot(
        uint256 index,
        bytes32 leaf,
        bytes32[8] memory nodes,
        uint256 length
    ) public {
        bytes32[] memory proof = new bytes32[](bound(length, 1, 8));
        for (uint256 i; i < proof.length; ++i) {
            proof[i] = nodes[i];
        }
        _expectInvalid(launch, index, leaf, proof);
        _expectInvalid(launch, index, LAUNCH_ROOT, proof);
    }
}
