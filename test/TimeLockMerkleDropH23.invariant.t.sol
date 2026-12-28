// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Test} from "forge-std/Test.sol";
import {TimeLockMerkleDropH23} from "../src/TimeLockMerkleDropH23.sol";
import {DropHandler} from "./helpers/DropHandler.sol";
import {MerkleTrees, KnownRootDrop} from "./helpers/MerkleTrees.sol";

/// @notice Properties that hold after any sequence of claims, donations, sweeps and time.
abstract contract DropInvariants is Test {
    uint256 internal constant UNLOCK = 1_798_732_800;
    uint256 internal constant EXPIRY = 1_798_819_200;

    TimeLockMerkleDropH23 internal drop;
    DropHandler internal handler;
    bytes32 internal root;

    /// @dev Whether the handler was given proofs that `claim` must accept.
    function _claimable() internal pure virtual returns (bool);

    function _start(TimeLockMerkleDropH23 drop_, bytes32[] memory leaves, bytes32[][] memory proofs)
        internal
    {
        drop = drop_;
        root = drop_.MERKLE_ROOT();
        handler = new DropHandler(drop_, leaves, proofs);
        bytes4[] memory selectors = new bytes4[](7);
        selectors[0] = handler.passTime.selector;
        selectors[1] = handler.claimValid.selector;
        selectors[2] = handler.claimForged.selector;
        selectors[3] = handler.donate.selector;
        selectors[4] = handler.forceIn.selector;
        selectors[5] = handler.sweep.selector;
        selectors[6] = handler.claimValid.selector;
        targetSelector(FuzzSelector({addr: address(handler), selectors: selectors}));
        targetContract(address(handler));
    }

    function invariant_everyCallEndsAsTheBriefSays() public view {
        assertEq(handler.mismatch(), "");
    }

    /// @dev The ETH held is what came in less what was swept, and none appears or vanishes anywhere.
    function invariant_ethIsConserved() public view {
        assertEq(address(drop).balance, handler.paidIn() - handler.sweptOut());
        uint256 total = address(drop).balance;
        for (uint256 i; i < handler.holderCount(); ++i) {
            total += handler.holders(i).balance;
        }
        assertEq(total, handler.minted());
    }

    function invariant_nothingLeavesBeforeExpiry() public view {
        if (handler.time() >= EXPIRY) return;
        assertEq(handler.sweeps(), 0);
        assertEq(address(drop).balance, handler.paidIn());
    }

    /// @dev The first claim of an index is final, sits inside the window, and touches no other index.
    function invariant_recordsMatchFirstClaimsExactly() public view {
        uint256 found;
        for (uint256 i; i < 16; ++i) {
            uint256 index = handler.indices(i);
            (address expectedClaimant, bytes32 expectedLeaf, uint256 expectedAt) = handler.claimed(index);
            (address claimant, bytes32 leaf, uint64 at) = drop.claimRecord(index);
            assertEq(claimant, expectedClaimant);
            assertEq(leaf, expectedLeaf);
            assertEq(at, expectedAt);
            assertEq(drop.isClaimed(index), expectedAt != 0);
            if (at == 0) continue;
            ++found;
            assertGe(at, UNLOCK);
            assertLt(at, EXPIRY);
        }
        assertEq(found, handler.claims());
        // Never claimed by the handler, next to indices that are.
        assertFalse(drop.isClaimed(2));
        assertFalse(drop.isClaimed(253));
        assertFalse(drop.isClaimed(258));
        assertFalse(drop.isClaimed(type(uint256).max - 1));
    }

    function invariant_configurationNeverChanges() public {
        uint256 time = handler.time();
        vm.warp(time);
        assertEq(drop.isWindowOpen(), time >= UNLOCK && time < EXPIRY);
        assertEq(drop.totalSupply(), 0);
        assertEq(drop.symbol(), "TLMD23");
        assertEq(drop.DROP_HOUR(), 23);
        assertEq(drop.UNLOCK_AT(), UNLOCK);
        assertEq(drop.EXPIRES_AT(), EXPIRY);
        assertEq(drop.MERKLE_ROOT(), root);
        assertEq(drop.owner(), handler.OWNER());
    }

    /// @dev Shows the handler reaches both outcomes of both functions, so the properties are not vacuous.
    function test_handlerReachesEveryPhase() public {
        handler.donate(0, 5 ether);
        handler.forceIn(1 ether);
        handler.claimValid(0, 0, 0);
        handler.sweep(0, 0);
        assertEq(handler.rejectedClaims(), 1);
        assertEq(handler.rejectedSweeps(), 1);
        handler.passTime(0, 0);
        assertEq(handler.time(), UNLOCK - 1);
        handler.claimValid(0, 0, 0);
        assertEq(handler.claims(), 0);
        handler.passTime(0, 0);
        assertEq(handler.time(), UNLOCK);
        for (uint256 i; i < 15; ++i) {
            handler.claimForged(i, i, i, i);
            handler.claimValid(i, i, i);
        }
        assertEq(handler.claims(), _claimable() ? 15 : 0);
        handler.claimValid(1, 0, 1);
        handler.passTime(0, 0);
        assertEq(handler.time(), EXPIRY - 1);
        handler.claimValid(2, 15, 3);
        assertEq(handler.claims(), _claimable() ? 16 : 0);
        handler.sweep(0, 0);
        assertEq(handler.sweeps(), 0);
        handler.passTime(0, 0);
        assertEq(handler.time(), EXPIRY);
        handler.claimValid(2, 15, 3);
        handler.sweep(1, 0);
        assertEq(handler.sweeps(), 0);
        for (uint256 i; i < 10; ++i) {
            handler.donate(i, 1 ether);
            handler.sweep(0, i);
        }
        assertEq(handler.sweeps(), 7); // all but the rejecting contract, zero and the drop itself
        invariant_everyCallEndsAsTheBriefSays();
        invariant_ethIsConserved();
        invariant_recordsMatchFirstClaimsExactly();
        invariant_configurationNeverChanges();
    }
}

/// @notice The unmodified launch contract. No leaves of its root are known, so no sequence of calls may
///         record a claim, least of all one that offers the public root with an empty proof.
/// forge-config: default.invariant.runs = 256
/// forge-config: default.invariant.depth = 256
contract LaunchDropInvariantTest is DropInvariants {
    function setUp() public {
        bytes32[] memory leaves = new bytes32[](1);
        leaves[0] = KnownRootDrop.LAUNCH_ROOT;
        _start(new TimeLockMerkleDropH23(), leaves, new bytes32[][](1));
    }

    function _claimable() internal pure override returns (bool) {
        return false;
    }

    function invariant_nothingIsClaimedWithoutAProof() public view {
        assertEq(handler.claims(), 0);
    }
}

/// @notice The same bytecode with a root whose eleven leaves are known, claimed with real proofs.
/// forge-config: default.invariant.runs = 256
/// forge-config: default.invariant.depth = 256
contract KnownRootDropInvariantTest is DropInvariants {
    function setUp() public {
        bytes32[] memory leaves = new bytes32[](11);
        for (uint256 i; i < leaves.length; ++i) {
            leaves[i] = keccak256(bytes.concat(keccak256(abi.encode("test-only invariant leaf", i))));
        }
        bytes32[][] memory proofs = new bytes32[][](leaves.length);
        for (uint256 i; i < leaves.length; ++i) {
            proofs[i] = MerkleTrees.proof(leaves, i);
        }
        _start(KnownRootDrop.deploy(MerkleTrees.root(leaves)), leaves, proofs);
    }

    function _claimable() internal pure override returns (bool) {
        return true;
    }
}
