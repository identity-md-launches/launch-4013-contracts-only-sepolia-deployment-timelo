// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Test, Vm} from "forge-std/Test.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {TimeLockMerkleDropH23} from "../src/TimeLockMerkleDropH23.sol";
import {
    RejectingReceiver,
    RecordingReceiver,
    ReenteringReceiver,
    ReturningReceiver,
    DropDeploymentFactory
} from "./fixtures/SweepReceivers.sol";
import {KnownRootDrop, TestMerkleTree} from "./fixtures/KnownRootDrop.sol";

contract TimeLockMerkleDropH23Test is Test {
    // The unmodified production contract.
    TimeLockMerkleDropH23 private drop;
    // The production creation code with only its MERKLE_ROOT literal replaced by `treeRoot`.
    TimeLockMerkleDropH23 private tree;
    bytes32[] private leaves;
    bytes32 private treeRoot;
    bytes32 private leaf;
    bytes32[] private proof;

    uint256 private constant UNLOCK = 1_798_732_800;
    uint256 private constant EXPIRY = 1_798_819_200;
    bytes32 private constant ROOT = 0x95a9da20f8f40f9111b36cfeb8a1b551ddd12b9e43faa813f9176dea8491bed5;
    address private constant OWNER = 0x293a101C65A367263141E0F354f1c6fCD190CEf3;
    address private alice;
    address private bob;

    event DropClaimed(
        uint8 indexed dropHour,
        uint256 indexed index,
        address indexed claimant,
        bytes32 leaf,
        uint64 claimedAt
    );
    event NativeReceived(address indexed sender, uint256 amount);
    event NativeSwept(address indexed to, uint256 amount);

    function setUp() public {
        alice = makeAddr("test-only Alice");
        bob = makeAddr("test-only Bob");
        drop = new TimeLockMerkleDropH23();
        leaves = TestMerkleTree.makeLeaves(23, 4);
        (treeRoot, proof) = TestMerkleTree.rootAndProof(leaves, 0);
        leaf = leaves[0];
        tree = KnownRootDrop.deploy(treeRoot);
    }

    // No recipient tree/proof was supplied for the production root, and claim() refuses
    // the root with an empty proof, so no claim can succeed on `drop`. Successful claims
    // run on `tree`, a four-leaf test tree behind the production bytecode (see
    // test_knownRootFixtureDiffersFromProductionOnlyInRootLiteral). They exercise the
    // claim logic; they do not purport to validate a recipient allocation dataset.
    function _claim(uint256 index, address claimant) private {
        vm.prank(claimant);
        tree.claim(index, leaf, proof);
    }

    function _proofOf(uint256 position) private view returns (bytes32[] memory siblings) {
        (, siblings) = TestMerkleTree.rootAndProof(leaves, position);
    }

    function _assertProductionUnclaimed(uint256 index) private view {
        assertFalse(drop.isClaimed(index));
        (address claimant, bytes32 recorded, uint64 claimedAt) = drop.claimRecord(index);
        assertEq(claimant, address(0));
        assertEq(recorded, bytes32(0));
        assertEq(claimedAt, 0);
    }

    function _assertRecord(uint256 index, address claimant, bytes32 expectedLeaf, uint64 timestamp)
        private
        view
    {
        (address actualClaimant, bytes32 actualLeaf, uint64 actualTime) = tree.claimRecord(index);
        assertEq(actualClaimant, claimant);
        assertEq(actualLeaf, expectedLeaf);
        assertEq(actualTime, timestamp);
    }

    function _assertUnclaimed(uint256 index) private view {
        assertFalse(tree.isClaimed(index));
        _assertRecord(index, address(0), bytes32(0), 0);
    }

    function _deposit(uint256 amount) private {
        _depositTo(drop, amount);
    }

    function _depositTo(TimeLockMerkleDropH23 target, uint256 amount) private {
        vm.deal(alice, amount);
        vm.prank(alice);
        (bool success,) = address(target).call{value: amount}("");
        assertTrue(success);
    }

    function test_constantsAndNonTokenMetadata() public view {
        assertEq(drop.DROP_HOUR(), 23);
        assertEq(drop.UNLOCK_AT(), UNLOCK);
        assertEq(drop.EXPIRES_AT(), EXPIRY);
        assertEq(drop.EXPIRES_AT() - drop.UNLOCK_AT(), 86_400);
        assertEq(drop.MERKLE_ROOT(), ROOT);
        assertEq(drop.owner(), OWNER);
        assertEq(drop.symbol(), "TLMD23");
        assertEq(drop.totalSupply(), 0);
    }

    function test_constructorHasNoTimestampRestriction() public {
        uint256[7] memory timestamps = [
            uint256(0), UNLOCK - 1, UNLOCK, EXPIRY - 1, EXPIRY, uint256(type(uint64).max), type(uint256).max
        ];
        for (uint256 i; i < timestamps.length; ++i) {
            vm.warp(timestamps[i]);
            TimeLockMerkleDropH23 created = new TimeLockMerkleDropH23();
            assertEq(created.owner(), OWNER);
            assertEq(created.MERKLE_ROOT(), ROOT);
            assertGt(address(created).code.length, 0);
        }
    }

    function test_factoryAndTransactionOriginReceiveNoPrivileges() public {
        vm.chainId(11_155_111);
        DropDeploymentFactory factory = new DropDeploymentFactory();
        vm.prank(alice, bob);
        TimeLockMerkleDropH23 created = factory.deploy(keccak256("test-only salt"));
        assertEq(created.owner(), OWNER);
        vm.warp(EXPIRY);
        vm.expectRevert(TimeLockMerkleDropH23.Unauthorized.selector);
        vm.prank(address(factory));
        created.sweepAfterExpiry(payable(alice));
        vm.expectRevert(TimeLockMerkleDropH23.Unauthorized.selector);
        vm.prank(bob);
        created.sweepAfterExpiry(payable(alice));
        vm.prank(OWNER);
        created.sweepAfterExpiry(payable(alice));
    }

    function test_runtimeSizeAndReachableOpcodesMatchDeploymentFloor() public view {
        bytes memory code = address(drop).code;
        assertGt(code.length, 0);
        assertLe(code.length, 24_576);
        assertLe(type(TimeLockMerkleDropH23).creationCode.length, 49_152);
        bool reachable = true;
        for (uint256 i; i < code.length; ++i) {
            uint8 op = uint8(code[i]);
            if (op == 0x5b) reachable = true;
            if (op >= 0x60 && op <= 0x7f) {
                i += op - 0x5f;
                continue;
            }
            if (reachable) assertTrue(op != 0xf4 && op != 0xf2 && op != 0xff, "forbidden opcode");
            if (op == 0x00 || op == 0x56 || op == 0xf3 || op == 0xfd || op == 0xfe || op == 0xff) {
                reachable = false;
            }
        }
    }

    function test_defaultRecordIsEmpty() public view {
        _assertUnclaimed(0);
        _assertUnclaimed(255);
        _assertUnclaimed(256);
        _assertUnclaimed(type(uint256).max);
        _assertProductionUnclaimed(0);
        _assertProductionUnclaimed(255);
        _assertProductionUnclaimed(256);
        _assertProductionUnclaimed(type(uint256).max);
    }

    function test_windowBoundaries() public {
        vm.warp(UNLOCK - 1);
        assertFalse(drop.isWindowOpen());
        vm.warp(UNLOCK);
        assertTrue(drop.isWindowOpen());
        vm.warp(EXPIRY - 1);
        assertTrue(drop.isWindowOpen());
        vm.warp(EXPIRY);
        assertFalse(drop.isWindowOpen());
        vm.warp(type(uint256).max);
        assertFalse(drop.isWindowOpen());
    }

    function test_claimRevertsAtUnlockMinusOne() public {
        vm.warp(UNLOCK - 1);
        vm.expectRevert(TimeLockMerkleDropH23.NotYetUnlocked.selector);
        _claim(23, alice);
        _assertUnclaimed(23);
    }

    function test_claimAtUnlockEmitsAndStoresExactRecord() public {
        vm.warp(UNLOCK);
        vm.expectEmit(true, true, true, true, address(tree));
        emit DropClaimed(23, 23, alice, leaf, uint64(UNLOCK));
        _claim(23, alice);
        assertTrue(tree.isClaimed(23));
        _assertRecord(23, alice, leaf, uint64(UNLOCK));
    }

    function test_claimAtExpiryMinusOne() public {
        vm.warp(EXPIRY - 1);
        _claim(256, bob);
        assertTrue(tree.isClaimed(256));
        _assertRecord(256, bob, leaf, uint64(EXPIRY - 1));
    }

    function test_claimRevertsAtExpiry() public {
        vm.warp(EXPIRY);
        vm.expectRevert(TimeLockMerkleDropH23.DropExpired.selector);
        _claim(23, alice);
        _assertUnclaimed(23);
    }

    function test_duplicateClaimRevertsAndPreservesRecord() public {
        vm.warp(UNLOCK);
        _claim(23, alice);
        vm.warp(UNLOCK + 10);
        vm.expectRevert(TimeLockMerkleDropH23.AlreadyClaimed.selector);
        _claim(23, bob);
        _assertRecord(23, alice, leaf, uint64(UNLOCK));
    }

    function test_timeErrorsPrecedeProofValidation() public {
        bytes32[] memory empty = new bytes32[](0);
        vm.warp(UNLOCK - 1);
        vm.expectRevert(TimeLockMerkleDropH23.NotYetUnlocked.selector);
        drop.claim(0, bytes32(0), empty);
        vm.warp(EXPIRY);
        vm.expectRevert(TimeLockMerkleDropH23.DropExpired.selector);
        drop.claim(0, bytes32(0), empty);
    }

    function test_duplicateErrorPrecedesProofValidation() public {
        vm.warp(UNLOCK);
        _claim(23, alice);
        vm.expectRevert(TimeLockMerkleDropH23.AlreadyClaimed.selector);
        tree.claim(23, bytes32(0), new bytes32[](0));
    }

    function test_timeErrorsPrecedeDuplicateCheck() public {
        vm.warp(UNLOCK);
        _claim(23, alice);
        vm.warp(UNLOCK - 1);
        vm.expectRevert(TimeLockMerkleDropH23.NotYetUnlocked.selector);
        _claim(23, bob);
        vm.warp(EXPIRY);
        vm.expectRevert(TimeLockMerkleDropH23.DropExpired.selector);
        _claim(23, bob);
        _assertRecord(23, alice, leaf, uint64(UNLOCK));
    }

    function test_invalidProofLeavesIndexAvailableAndEmitsNothing() public {
        vm.warp(UNLOCK);
        bytes32[] memory wrong = proof;
        wrong[0] = keccak256("unrelated test sibling");
        assertFalse(tree.verifyLeaf(leaf, wrong));
        vm.recordLogs();
        vm.expectRevert(TimeLockMerkleDropH23.InvalidProof.selector);
        tree.claim(23, leaf, wrong);
        Vm.Log[] memory logs = vm.getRecordedLogs();
        assertEq(logs.length, 0);
        _assertUnclaimed(23);
        _claim(23, alice);
        _assertRecord(23, alice, leaf, uint64(UNLOCK));
    }

    function test_verifyLeafIgnoresTimeAndClaimState() public {
        vm.warp(0);
        assertTrue(tree.verifyLeaf(leaf, proof));
        assertFalse(tree.verifyLeaf(bytes32(0), proof));
        vm.warp(UNLOCK);
        _claim(23, alice);
        assertTrue(tree.verifyLeaf(leaf, proof));
        vm.warp(EXPIRY);
        assertTrue(tree.verifyLeaf(leaf, proof));
    }

    function test_bitmapPreservesNeighborsAcrossWordBoundaries() public {
        vm.warp(UNLOCK);
        uint256[8] memory indices = [uint256(0), 1, 254, 255, 256, 257, 511, type(uint256).max];
        for (uint256 i; i < indices.length; ++i) {
            _assertUnclaimed(indices[i]);
            _claim(indices[i], alice);
            for (uint256 j; j <= i; ++j) {
                assertTrue(tree.isClaimed(indices[j]));
                _assertRecord(indices[j], alice, leaf, uint64(UNLOCK));
            }
        }
        _assertUnclaimed(2);
        _assertUnclaimed(253);
        _assertUnclaimed(258);
        _assertUnclaimed(510);
        _assertUnclaimed(512);
        _assertUnclaimed(type(uint256).max - 1);
    }

    function test_bitmapPhysicallyPacks256ClaimsPerStorageWord() public {
        vm.warp(UNLOCK);
        // OZ ReentrancyGuard occupies slot 0; the bitmap mapping starts at slot 1.
        bytes32 firstWord = keccak256(abi.encode(uint256(0), uint256(1)));
        bytes32 secondWord = keccak256(abi.encode(uint256(1), uint256(1)));
        _claim(0, alice);
        _claim(255, bob);
        _claim(256, alice);
        assertEq(uint256(vm.load(address(tree), firstWord)), uint256(1) | (uint256(1) << 255));
        assertEq(uint256(vm.load(address(tree), secondWord)), 1);
    }

    function test_apiScopesReplayProtectionToIndex() public {
        vm.warp(UNLOCK);
        _claim(10, alice);
        _claim(11, bob);
        _assertRecord(10, alice, leaf, uint64(UNLOCK));
        _assertRecord(11, bob, leaf, uint64(UNLOCK));
    }

    function test_documentedLimit_copiedClaimTakesTheIndexNotTheLeaf() public {
        // The brief keys replay protection to the index and records the caller. A copied
        // (leaf, proof) can therefore take an index first; the holder is not locked out.
        vm.warp(UNLOCK);
        _claim(0, bob);
        vm.expectRevert(TimeLockMerkleDropH23.AlreadyClaimed.selector);
        _claim(0, alice);
        _assertRecord(0, bob, leaf, uint64(UNLOCK));
        _claim(77, alice);
        _assertRecord(77, alice, leaf, uint64(UNLOCK));
    }

    function test_claimNeitherPaysNorMints() public {
        _depositTo(tree, 3 ether);
        vm.deal(bob, 4 ether);
        vm.warp(UNLOCK);
        _claim(23, bob);
        assertEq(address(tree).balance, 3 ether);
        assertEq(bob.balance, 4 ether);
        assertEq(tree.totalSupply(), 0);
    }

    function test_claimIsNonpayable() public {
        vm.warp(UNLOCK);
        vm.deal(alice, 1 ether);
        vm.prank(alice);
        (bool success,) =
            address(tree).call{value: 1 wei}(abi.encodeCall(TimeLockMerkleDropH23.claim, (23, leaf, proof)));
        assertFalse(success);
        assertEq(address(tree).balance, 0);
        _assertUnclaimed(23);
    }

    function test_optionalDepositsAcceptedAtEveryPhase() public {
        vm.warp(UNLOCK - 1);
        vm.expectEmit(true, false, false, true, address(drop));
        emit NativeReceived(alice, 1 ether);
        _deposit(1 ether);
        vm.warp(UNLOCK);
        _deposit(2 ether);
        vm.warp(EXPIRY);
        _deposit(3 ether);
        assertEq(address(drop).balance, 6 ether);
    }

    function test_sweepRejectsOwnerBeforeExpiry() public {
        _deposit(1 ether);
        uint256[4] memory timestamps = [uint256(0), UNLOCK - 1, UNLOCK, EXPIRY - 1];
        for (uint256 i; i < timestamps.length; ++i) {
            vm.warp(timestamps[i]);
            vm.expectRevert(TimeLockMerkleDropH23.NotYetExpired.selector);
            vm.prank(OWNER);
            drop.sweepAfterExpiry(payable(bob));
            assertEq(address(drop).balance, 1 ether);
        }
    }

    function test_sweepAtExpiryTransfersEntireBalanceAndEmits() public {
        _deposit(7 ether);
        vm.warp(EXPIRY);
        uint256 balanceBefore = bob.balance;
        vm.expectEmit(true, false, false, true, address(drop));
        emit NativeSwept(bob, 7 ether);
        vm.prank(OWNER);
        drop.sweepAfterExpiry(payable(bob));
        assertEq(address(drop).balance, 0);
        assertEq(bob.balance, balanceBefore + 7 ether);
    }

    function test_sweepUnauthorizedBeforeAndAfterExpiry() public {
        _deposit(1 ether);
        vm.warp(UNLOCK);
        vm.expectRevert(TimeLockMerkleDropH23.Unauthorized.selector);
        vm.prank(alice);
        drop.sweepAfterExpiry(payable(alice));
        vm.warp(EXPIRY);
        vm.expectRevert(TimeLockMerkleDropH23.Unauthorized.selector);
        vm.prank(alice);
        drop.sweepAfterExpiry(payable(alice));
        assertEq(address(drop).balance, 1 ether);
    }

    function test_sweepRejectsZeroAndSelfRecipients() public {
        _deposit(1 ether);
        vm.warp(EXPIRY);
        vm.startPrank(OWNER);
        vm.expectRevert(TimeLockMerkleDropH23.InvalidSweepRecipient.selector);
        drop.sweepAfterExpiry(payable(address(0)));
        vm.expectRevert(TimeLockMerkleDropH23.InvalidSweepRecipient.selector);
        drop.sweepAfterExpiry(payable(address(drop)));
        vm.stopPrank();
        assertEq(address(drop).balance, 1 ether);
    }

    function test_sweepFailurePreservesFundsAndAllowsRetry() public {
        RejectingReceiver receiver = new RejectingReceiver();
        _deposit(5 ether);
        vm.warp(EXPIRY);
        vm.expectRevert(TimeLockMerkleDropH23.SweepFailed.selector);
        vm.prank(OWNER);
        drop.sweepAfterExpiry(payable(address(receiver)));
        assertEq(address(drop).balance, 5 ether);
        assertEq(address(receiver).balance, 0);
        vm.prank(OWNER);
        drop.sweepAfterExpiry(payable(bob));
        assertEq(address(drop).balance, 0);
        assertEq(bob.balance, 5 ether);
    }

    function test_sweepSupportsContractRecipientsWithoutStipendLimit() public {
        RecordingReceiver receiver = new RecordingReceiver();
        _deposit(2 ether);
        vm.warp(EXPIRY);
        vm.prank(OWNER);
        drop.sweepAfterExpiry(payable(address(receiver)));
        assertEq(receiver.received(), 2 ether);
        assertEq(receiver.calls(), 1);
        assertEq(address(drop).balance, 0);
    }

    function test_emptySweepSucceedsWithoutCallingRecipient() public {
        RejectingReceiver receiver = new RejectingReceiver();
        vm.warp(EXPIRY);
        vm.expectEmit(true, false, false, true, address(drop));
        emit NativeSwept(address(receiver), 0);
        vm.prank(OWNER);
        drop.sweepAfterExpiry(payable(address(receiver)));
        assertEq(address(drop).balance, 0);
    }

    function test_repeatedSweepsIncludeLaterDonationsAndPreserveClaims() public {
        vm.warp(UNLOCK);
        _claim(23, alice);
        _depositTo(tree, 1 ether);
        vm.warp(EXPIRY);
        vm.prank(OWNER);
        tree.sweepAfterExpiry(payable(bob));
        _depositTo(tree, 2 ether);
        vm.prank(OWNER);
        tree.sweepAfterExpiry(payable(bob));
        vm.prank(OWNER);
        tree.sweepAfterExpiry(payable(bob));
        assertEq(bob.balance, 3 ether);
        assertEq(address(tree).balance, 0);
        assertTrue(tree.isClaimed(23));
        _assertRecord(23, alice, leaf, uint64(UNLOCK));
    }

    function test_reentrantOwnerCannotSweepDuringCallback() public {
        ReenteringReceiver implementation = new ReenteringReceiver(drop);
        // This is a local EVM fixture, not a change to the launch owner: it makes
        // the callback originate from OWNER so authorization cannot mask the guard.
        vm.etch(OWNER, address(implementation).code);
        ReenteringReceiver receiver = ReenteringReceiver(payable(OWNER));
        vm.deal(OWNER, 0);
        _deposit(2 ether);
        vm.warp(EXPIRY);
        vm.prank(OWNER);
        drop.sweepAfterExpiry(payable(OWNER));
        assertTrue(receiver.attempted());
        assertFalse(receiver.nestedSucceeded());
        assertEq(
            receiver.nestedResult(),
            abi.encodeWithSelector(ReentrancyGuard.ReentrancyGuardReentrantCall.selector)
        );
        assertEq(address(drop).balance, 0);
        assertEq(OWNER.balance, 2 ether);
        _deposit(1 ether);
        vm.prank(OWNER);
        drop.sweepAfterExpiry(payable(bob));
        assertEq(bob.balance, 1 ether);
    }

    function test_ethReturnedDuringSweepRemainsAvailable() public {
        ReturningReceiver receiver = new ReturningReceiver(drop);
        _deposit(2 ether);
        vm.warp(EXPIRY);
        vm.prank(OWNER);
        drop.sweepAfterExpiry(payable(address(receiver)));
        assertEq(address(receiver).balance, 1 ether);
        assertEq(address(drop).balance, 1 ether);
        vm.prank(OWNER);
        drop.sweepAfterExpiry(payable(bob));
        assertEq(address(drop).balance, 0);
        assertEq(bob.balance, 1 ether);
    }

    function test_noPauseUpgradeMintOrOwnershipMutationEntryPoints() public {
        bytes[6] memory calls = [
            abi.encodeWithSignature("pause()"),
            abi.encodeWithSignature("unpause()"),
            abi.encodeWithSignature("upgradeTo(address)", alice),
            abi.encodeWithSignature("mint(address,uint256)", alice, 1),
            abi.encodeWithSignature("transferOwnership(address)", alice),
            abi.encodeWithSignature("renounceOwnership()")
        ];
        for (uint256 i; i < calls.length; ++i) {
            vm.prank(OWNER);
            (bool success,) = address(drop).call(calls[i]);
            assertFalse(success);
        }
        assertEq(drop.owner(), OWNER);
        assertEq(drop.totalSupply(), 0);
    }

    function test_knownRootFixtureDiffersFromProductionOnlyInRootLiteral() public view {
        assertEq(tree.MERKLE_ROOT(), treeRoot);
        assertTrue(treeRoot != ROOT);
        assertEq(tree.owner(), OWNER);
        assertEq(tree.DROP_HOUR(), 23);
        assertEq(tree.UNLOCK_AT(), UNLOCK);
        assertEq(tree.EXPIRES_AT(), EXPIRY);
        bytes memory copyCode = address(tree).code;
        bytes memory productionCode = address(drop).code;
        assertEq(copyCode.length, productionCode.length);
        assertTrue(keccak256(copyCode) != keccak256(productionCode));
        // The root literal appears in the MERKLE_ROOT getter, verifyLeaf and claim.
        uint256 literals = KnownRootDrop.swapPush32(copyCode, treeRoot, ROOT);
        assertGt(literals, 0);
        assertEq(keccak256(copyCode), keccak256(productionCode));
        assertEq(KnownRootDrop.swapPush32(productionCode, ROOT, treeRoot), literals);
    }

    function test_publicRootWithEmptyProofIsNotAClaim() public {
        bytes32[] memory empty = new bytes32[](0);
        uint256[2] memory timestamps = [UNLOCK, EXPIRY - 1];
        for (uint256 i; i < timestamps.length; ++i) {
            vm.warp(timestamps[i]);
            vm.recordLogs();
            vm.expectRevert(TimeLockMerkleDropH23.InvalidProof.selector);
            vm.prank(alice);
            drop.claim(i, ROOT, empty);
            vm.expectRevert(TimeLockMerkleDropH23.InvalidProof.selector);
            vm.prank(OWNER);
            drop.claim(i, ROOT, empty);
            vm.expectRevert(TimeLockMerkleDropH23.InvalidProof.selector);
            vm.prank(alice);
            tree.claim(i, treeRoot, empty);
            assertEq(vm.getRecordedLogs().length, 0);
            _assertProductionUnclaimed(i);
            _assertUnclaimed(i);
        }
        // verifyLeaf is the plain OpenZeppelin check the brief specifies; claim() is stricter.
        assertTrue(drop.verifyLeaf(ROOT, empty));
        assertTrue(tree.verifyLeaf(treeRoot, empty));
    }

    function test_emptyProofErrorFollowsTimeAndDuplicateChecks() public {
        bytes32[] memory empty = new bytes32[](0);
        vm.warp(UNLOCK - 1);
        vm.expectRevert(TimeLockMerkleDropH23.NotYetUnlocked.selector);
        drop.claim(0, ROOT, empty);
        vm.warp(EXPIRY);
        vm.expectRevert(TimeLockMerkleDropH23.DropExpired.selector);
        drop.claim(0, ROOT, empty);
        vm.warp(UNLOCK);
        _claim(0, alice);
        vm.expectRevert(TimeLockMerkleDropH23.AlreadyClaimed.selector);
        tree.claim(0, treeRoot, empty);
    }

    function test_everyLeafOfTheTreeClaimsWithItsOwnProof() public {
        vm.warp(UNLOCK);
        for (uint256 i; i < leaves.length; ++i) {
            bytes32[] memory siblings = _proofOf(i);
            assertEq(siblings.length, 2);
            address claimant = address(uint160(0xA11CE0 + i));
            assertTrue(tree.verifyLeaf(leaves[i], siblings));
            vm.expectEmit(true, true, true, true, address(tree));
            emit DropClaimed(23, 100 + i, claimant, leaves[i], uint64(UNLOCK));
            vm.prank(claimant);
            tree.claim(100 + i, leaves[i], siblings);
            _assertRecord(100 + i, claimant, leaves[i], uint64(UNLOCK));
        }
    }

    function test_sameProofCannotVerifyTwoLeaves() public {
        vm.warp(UNLOCK);
        for (uint256 i; i < leaves.length; ++i) {
            bytes32[] memory siblings = _proofOf(i);
            for (uint256 j; j < leaves.length; ++j) {
                assertEq(tree.verifyLeaf(leaves[j], siblings), i == j);
                if (i == j) continue;
                vm.expectRevert(TimeLockMerkleDropH23.InvalidProof.selector);
                tree.claim(j, leaves[j], siblings);
                _assertUnclaimed(j);
            }
            assertFalse(tree.verifyLeaf(treeRoot, siblings));
        }
    }

    function test_truncatedExtendedAndReorderedProofsAreRejected() public {
        vm.warp(UNLOCK);
        bytes32[] memory truncated = new bytes32[](1);
        truncated[0] = proof[0];
        bytes32[] memory extended = new bytes32[](3);
        (extended[0], extended[1], extended[2]) = (proof[0], proof[1], keccak256("test-only extra"));
        bytes32[] memory reordered = new bytes32[](2);
        (reordered[0], reordered[1]) = (proof[1], proof[0]);
        bytes32[][3] memory bad = [truncated, extended, reordered];
        for (uint256 i; i < bad.length; ++i) {
            assertFalse(tree.verifyLeaf(leaf, bad[i]));
            vm.expectRevert(TimeLockMerkleDropH23.InvalidProof.selector);
            tree.claim(23, leaf, bad[i]);
        }
        _assertUnclaimed(23);
    }

    function test_singleLeafTreeIsUnclaimable() public {
        // Operational consequence of refusing empty proofs: a tree whose only leaf is its
        // root has no nonempty proof, so nothing can be claimed from it.
        bytes32[] memory single = TestMerkleTree.makeLeaves(1, 1);
        (bytes32 root, bytes32[] memory siblings) = TestMerkleTree.rootAndProof(single, 0);
        assertEq(root, single[0]);
        assertEq(siblings.length, 0);
        TimeLockMerkleDropH23 created = KnownRootDrop.deploy(root);
        vm.warp(UNLOCK);
        assertTrue(created.verifyLeaf(single[0], siblings));
        vm.expectRevert(TimeLockMerkleDropH23.InvalidProof.selector);
        created.claim(0, single[0], siblings);
        assertFalse(created.isClaimed(0));
    }

    function test_documentedLimit_internalNodeVerifiesWithShortenedProof() public {
        // Leaves are opaque: the contract is given no leaf encoding, so it cannot tell an
        // internal node from a leaf. Once a genuine proof is public, its prefix hashes verify
        // with the remaining siblings. README "Claim semantics" documents this residual limit.
        vm.warp(UNLOCK);
        bytes32 node = TestMerkleTree.hashPair(leaves[0], leaves[1]);
        bytes32[] memory rest = new bytes32[](1);
        rest[0] = proof[1];
        assertTrue(tree.verifyLeaf(node, rest));
        vm.prank(bob);
        tree.claim(2, node, rest);
        _assertRecord(2, bob, node, uint64(UNLOCK));
    }

    function testFuzz_constructorAcceptsAnyTimestamp(uint256 timestamp) public {
        vm.warp(timestamp);
        TimeLockMerkleDropH23 created = new TimeLockMerkleDropH23();
        assertEq(created.owner(), OWNER);
        assertEq(created.MERKLE_ROOT(), ROOT);
        assertEq(created.UNLOCK_AT(), UNLOCK);
        assertEq(created.EXPIRES_AT(), EXPIRY);
    }

    function testFuzz_windowMatchesHalfOpenInterval(uint256 timestamp) public {
        vm.warp(timestamp);
        assertEq(drop.isWindowOpen(), timestamp >= UNLOCK && timestamp < EXPIRY);
    }

    function testFuzz_claimPersistsAcrossEntireWindow(uint256 index, address claimant, uint256 timestamp)
        public
    {
        vm.assume(claimant != address(0));
        timestamp = bound(timestamp, UNLOCK, EXPIRY - 1);
        vm.warp(timestamp);
        _claim(index, claimant);
        assertTrue(tree.isClaimed(index));
        _assertRecord(index, claimant, leaf, uint64(timestamp));
        vm.expectRevert(TimeLockMerkleDropH23.AlreadyClaimed.selector);
        _claim(index, alice);
        _assertRecord(index, claimant, leaf, uint64(timestamp));
    }

    function testFuzz_claimBeforeUnlock(uint256 index, uint256 timestamp) public {
        timestamp = bound(timestamp, 0, UNLOCK - 1);
        vm.warp(timestamp);
        vm.expectRevert(TimeLockMerkleDropH23.NotYetUnlocked.selector);
        _claim(index, alice);
        _assertUnclaimed(index);
    }

    function testFuzz_claimAtOrAfterExpiry(uint256 index, uint256 timestamp) public {
        timestamp = bound(timestamp, EXPIRY, type(uint256).max);
        vm.warp(timestamp);
        vm.expectRevert(TimeLockMerkleDropH23.DropExpired.selector);
        _claim(index, alice);
        _assertUnclaimed(index);
    }

    function testFuzz_emptyProofNeverClaims(uint256 index, bytes32 anyLeaf, uint256 timestamp) public {
        timestamp = bound(timestamp, UNLOCK, EXPIRY - 1);
        vm.warp(timestamp);
        bytes32[] memory empty = new bytes32[](0);
        assertEq(drop.verifyLeaf(anyLeaf, empty), anyLeaf == ROOT);
        assertEq(tree.verifyLeaf(anyLeaf, empty), anyLeaf == treeRoot);
        vm.expectRevert(TimeLockMerkleDropH23.InvalidProof.selector);
        drop.claim(index, anyLeaf, empty);
        vm.expectRevert(TimeLockMerkleDropH23.InvalidProof.selector);
        tree.claim(index, anyLeaf, empty);
        _assertProductionUnclaimed(index);
        _assertUnclaimed(index);
    }

    function testFuzz_productionRejectsUnknownLeafAndProof(
        uint256 index,
        bytes32 anyLeaf,
        bytes32[] memory anyProof,
        uint256 timestamp
    ) public {
        // No preimage of the production root is known, so no fuzzed pair verifies.
        timestamp = bound(timestamp, UNLOCK, EXPIRY - 1);
        vm.warp(timestamp);
        vm.assume(anyProof.length != 0);
        assertFalse(drop.verifyLeaf(anyLeaf, anyProof));
        vm.expectRevert(TimeLockMerkleDropH23.InvalidProof.selector);
        drop.claim(index, anyLeaf, anyProof);
        _assertProductionUnclaimed(index);
    }

    function testFuzz_anyTreeLeafClaimsOnlyWithItsOwnProof(
        uint256 salt,
        uint256 size,
        uint256 position,
        uint256 index,
        bytes32 forged
    ) public {
        size = bound(size, 2, 33);
        position = bound(position, 0, size - 1);
        bytes32[] memory fuzzLeaves = TestMerkleTree.makeLeaves(salt, size);
        (bytes32 root, bytes32[] memory siblings) = TestMerkleTree.rootAndProof(fuzzLeaves, position);
        TimeLockMerkleDropH23 created = KnownRootDrop.deploy(root);
        bytes32 member = fuzzLeaves[position];
        vm.assume(forged != member);
        vm.warp(UNLOCK);

        // Hour 23: for one proof, exactly one leaf value verifies.
        assertGt(siblings.length, 0);
        assertTrue(created.verifyLeaf(member, siblings));
        assertFalse(created.verifyLeaf(forged, siblings));
        bytes32 otherMember = fuzzLeaves[(position + 1) % size];
        assertFalse(created.verifyLeaf(otherMember, siblings));
        vm.expectRevert(TimeLockMerkleDropH23.InvalidProof.selector);
        created.claim(index, forged, siblings);
        vm.expectRevert(TimeLockMerkleDropH23.InvalidProof.selector);
        created.claim(index, otherMember, siblings);
        assertFalse(created.isClaimed(index));

        vm.prank(alice);
        created.claim(index, member, siblings);
        assertTrue(created.isClaimed(index));
        (address claimant, bytes32 recorded, uint64 claimedAt) = created.claimRecord(index);
        assertEq(claimant, alice);
        assertEq(recorded, member);
        assertEq(claimedAt, uint64(UNLOCK));
    }

    function testFuzz_distinctIndicesHaveIndependentBitsAndRecords(uint256 first, uint256 second) public {
        vm.assume(first != second);
        vm.warp(UNLOCK);
        _claim(first, alice);
        _assertUnclaimed(second);
        vm.warp(UNLOCK + 1);
        _claim(second, bob);
        _assertRecord(first, alice, leaf, uint64(UNLOCK));
        _assertRecord(second, bob, leaf, uint64(UNLOCK + 1));
        assertTrue(tree.isClaimed(first));
        assertTrue(tree.isClaimed(second));
    }

    function testFuzz_sweepBeforeExpiry(uint256 timestamp, uint96 amount) public {
        timestamp = bound(timestamp, 0, EXPIRY - 1);
        _deposit(amount);
        vm.warp(timestamp);
        vm.expectRevert(TimeLockMerkleDropH23.NotYetExpired.selector);
        vm.prank(OWNER);
        drop.sweepAfterExpiry(payable(bob));
        assertEq(address(drop).balance, amount);
    }

    function testFuzz_sweepAtOrAfterExpiry(uint256 timestamp, uint96 amount) public {
        timestamp = bound(timestamp, EXPIRY, type(uint256).max);
        _deposit(amount);
        vm.warp(timestamp);
        uint256 beforeBalance = bob.balance;
        vm.prank(OWNER);
        drop.sweepAfterExpiry(payable(bob));
        assertEq(address(drop).balance, 0);
        assertEq(bob.balance - beforeBalance, amount);
    }

    function testFuzz_sweepRejectsAnyNonOwner(address caller, uint96 amount) public {
        vm.assume(caller != OWNER);
        _deposit(amount);
        vm.warp(EXPIRY);
        vm.expectRevert(TimeLockMerkleDropH23.Unauthorized.selector);
        vm.prank(caller);
        drop.sweepAfterExpiry(payable(bob));
        assertEq(address(drop).balance, amount);
    }
}
