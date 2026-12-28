// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Vm} from "forge-std/Test.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {TimeLockMerkleDropH23} from "../src/TimeLockMerkleDropH23.sol";
import {WalletGas} from "./helpers/WalletGas.sol";
import {MerkleTrees, KnownRootDrop} from "./helpers/MerkleTrees.sol";
import {ForceFeeder, ClaimForwarder, ProbingReceiver} from "./fixtures/DropActors.sol";
import {RejectingReceiver, ReturningReceiver} from "./fixtures/SweepReceivers.sol";

/// @notice Wallet-gas behaviour, callers and inputs the implementation may not have considered.
contract TimeLockMerkleDropH23EdgesTest is WalletGas {
    uint256 private constant UNLOCK = 1_798_732_800;
    uint256 private constant EXPIRY = 1_798_819_200;
    address private constant OWNER = 0x293a101C65A367263141E0F354f1c6fCD190CEf3;

    /// @dev The production bytecode with only the root swapped for one whose leaves are known: an empty
    ///      proof is refused, so nothing a test can build is claimable on the launch root itself.
    TimeLockMerkleDropH23 private drop;
    bytes32 private treeRoot;
    bytes32 private member;
    bytes32[] private proof;
    address private alice = makeAddr("test-only Alice");
    address private bob = makeAddr("test-only Bob");

    function setUp() public {
        bytes32[] memory leaves = new bytes32[](8);
        for (uint256 i; i < leaves.length; ++i) {
            leaves[i] = keccak256(bytes.concat(keccak256(abi.encode("test-only edge leaf", i))));
        }
        treeRoot = MerkleTrees.root(leaves);
        drop = KnownRootDrop.deploy(treeRoot);
        member = leaves[5];
        proof = MerkleTrees.proof(leaves, 5);
    }

    function _claimData(uint256 index) private view returns (bytes memory) {
        return abi.encodeCall(drop.claim, (index, member, proof));
    }

    function _sweepData(address to) private view returns (bytes memory) {
        return abi.encodeCall(drop.sweepAfterExpiry, (payable(to)));
    }

    // ---- A wallet's gas ----

    function test_walletGas_claim() public {
        vm.warp(UNLOCK);
        assertSameAtWalletGas(alice, address(drop), _claimData(23));
        // Again in a bitmap word that is already in use, which costs less.
        drop.claim(24, member, proof);
        assertSameAtWalletGas(alice, address(drop), _claimData(23));
    }

    function test_walletGas_claimWithARealProof() public {
        bytes32[] memory leaves = new bytes32[](32);
        for (uint256 i; i < leaves.length; ++i) {
            leaves[i] = keccak256(abi.encode("test-only", i));
        }
        TimeLockMerkleDropH23 known = KnownRootDrop.deploy(MerkleTrees.root(leaves));
        vm.warp(EXPIRY - 1);
        bytes memory data = abi.encodeCall(known.claim, (9, leaves[9], MerkleTrees.proof(leaves, 9)));
        assertSameAtWalletGas(alice, address(known), data);
    }

    function test_walletGas_donation() public {
        vm.deal(alice, 1 ether);
        assertSameAtWalletGas(alice, address(drop), 1 ether, "");
    }

    function test_walletGas_sweepToWallet() public {
        vm.warp(EXPIRY);
        assertSameAtWalletGas(OWNER, address(drop), _sweepData(bob)); // empty
        vm.deal(address(drop), 3 ether);
        assertSameAtWalletGas(OWNER, address(drop), _sweepData(bob)); // creates the account
        vm.deal(bob, 1);
        assertSameAtWalletGas(OWNER, address(drop), _sweepData(bob));
    }

    function test_walletGas_sweepToContracts() public {
        ReturningReceiver returning = new ReturningReceiver(drop);
        vm.warp(EXPIRY);
        vm.deal(address(drop), 3 ether);
        assertSameAtWalletGas(OWNER, address(drop), _sweepData(address(returning)));
    }

    /// @dev At every gas limit a sweep either moves the whole balance or reverts and moves nothing.
    function testFuzz_sweepIsAllOrNothingAtAnyGas(uint256 gasLimit) public {
        ReturningReceiver receiver = new ReturningReceiver(drop);
        vm.warp(EXPIRY);
        vm.deal(address(drop), 2 ether);
        gasLimit = bound(gasLimit, 0, 120_000);
        vm.prank(OWNER);
        (bool ok,) = address(drop).call{gas: gasLimit}(_sweepData(address(receiver)));
        assertEq(address(receiver).balance, ok ? 1 ether : 0);
        assertEq(address(drop).balance, ok ? 1 ether : 2 ether);
    }

    /// @dev At every gas limit a claim either leaves bit and record together or neither.
    function testFuzz_claimIsAllOrNothingAtAnyGas(uint256 gasLimit) public {
        vm.warp(UNLOCK);
        gasLimit = bound(gasLimit, 0, 150_000);
        vm.prank(alice);
        (bool ok,) = address(drop).call{gas: gasLimit}(_claimData(23));
        (address claimant, bytes32 leaf, uint64 at) = drop.claimRecord(23);
        assertEq(drop.isClaimed(23), ok);
        assertEq(claimant, ok ? alice : address(0));
        assertEq(leaf, ok ? member : bytes32(0));
        assertEq(at, ok ? UNLOCK : 0);
    }

    // ---- Claiming ----

    function test_claimIsRecordedForTheCallingContractNotTheOrigin() public {
        ClaimForwarder forwarder = new ClaimForwarder();
        vm.warp(UNLOCK);
        vm.prank(alice, alice);
        forwarder.claim(drop, 5, member, proof);
        (address claimant,,) = drop.claimRecord(5);
        assertEq(claimant, address(forwarder));
    }

    function test_ownerHasNoClaimPrivileges() public {
        vm.startPrank(OWNER);
        vm.warp(UNLOCK - 1);
        vm.expectRevert(TimeLockMerkleDropH23.NotYetUnlocked.selector);
        drop.claim(1, member, proof);
        vm.warp(UNLOCK);
        vm.expectRevert(TimeLockMerkleDropH23.InvalidProof.selector);
        drop.claim(1, bytes32(uint256(1)), proof);
        vm.expectRevert(TimeLockMerkleDropH23.InvalidProof.selector);
        drop.claim(1, treeRoot, new bytes32[](0));
        vm.warp(EXPIRY);
        vm.expectRevert(TimeLockMerkleDropH23.DropExpired.selector);
        drop.claim(1, member, proof);
        vm.stopPrank();
    }

    function test_claimEmitsExactlyOneEventWithTheSpecifiedLayout() public {
        vm.warp(EXPIRY - 1);
        vm.recordLogs();
        vm.prank(alice);
        drop.claim(type(uint256).max, member, proof);
        Vm.Log[] memory logs = vm.getRecordedLogs();
        assertEq(logs.length, 1);
        assertEq(logs[0].emitter, address(drop));
        assertEq(logs[0].topics.length, 4);
        assertEq(logs[0].topics[0], keccak256("DropClaimed(uint8,uint256,address,bytes32,uint64)"));
        assertEq(uint256(logs[0].topics[1]), 23);
        assertEq(uint256(logs[0].topics[2]), type(uint256).max);
        assertEq(logs[0].topics[3], bytes32(uint256(uint160(alice))));
        assertEq(logs[0].data, abi.encode(member, uint64(EXPIRY - 1)));
    }

    function test_failedClaimsWriteNothing() public {
        vm.warp(UNLOCK);
        drop.claim(23, member, proof);
        uint256[5] memory times = [UNLOCK - 1, UNLOCK, UNLOCK, UNLOCK, EXPIRY];
        bytes32[5] memory leaves = [member, member, bytes32(uint256(7)), treeRoot, member];
        bytes32[][5] memory proofs = [proof, proof, proof, new bytes32[](0), proof];
        uint256[5] memory indices = [uint256(1), 23, 1, 1, 1];
        bytes4[5] memory errors = [
            TimeLockMerkleDropH23.NotYetUnlocked.selector,
            TimeLockMerkleDropH23.AlreadyClaimed.selector,
            TimeLockMerkleDropH23.InvalidProof.selector,
            TimeLockMerkleDropH23.InvalidProof.selector,
            TimeLockMerkleDropH23.DropExpired.selector
        ];
        for (uint256 i; i < times.length; ++i) {
            vm.warp(times[i]);
            vm.record();
            (bool ok, bytes memory result) =
                address(drop).call(abi.encodeCall(drop.claim, (indices[i], leaves[i], proofs[i])));
            (, bytes32[] memory writes) = vm.accesses(address(drop));
            assertFalse(ok);
            assertEq(result, abi.encodeWithSelector(errors[i]));
            assertEq(writes.length, 0);
        }
    }

    function test_malformedCalldataNeverClaims() public {
        vm.warp(UNLOCK);
        bytes4 selector = drop.claim.selector;
        bytes[5] memory calls = [
            abi.encodePacked(selector),
            abi.encodeWithSelector(selector, uint256(23), member), // no proof offset
            abi.encodeWithSelector(selector, uint256(23), member, uint256(0x60)), // no proof length
            abi.encodeWithSelector(selector, uint256(23), member, uint256(0x60), uint256(1)), // missing element
            abi.encodeWithSelector(selector, uint256(23), member, uint256(0x60), type(uint256).max)
        ];
        for (uint256 i; i < calls.length; ++i) {
            (bool ok,) = address(drop).call(calls[i]);
            assertFalse(ok);
            assertFalse(drop.isClaimed(23));
        }
    }

    // ---- ETH in ----

    function test_constructorRefusesEth() public {
        bytes memory code = type(TimeLockMerkleDropH23).creationCode;
        vm.deal(address(this), 1);
        address created;
        assembly ("memory-safe") {
            created := create(1, add(code, 32), mload(code))
        }
        assertEq(created, address(0));
    }

    function test_ethWithUnknownCalldataIsRefused() public {
        vm.deal(alice, 1 ether);
        vm.startPrank(alice);
        (bool ok,) = address(drop).call{value: 1 ether}(hex"deadbeef");
        assertFalse(ok);
        (ok,) = address(drop).call{value: 1 ether}(hex"00");
        assertFalse(ok);
        (ok,) = address(drop).call(hex"deadbeef");
        assertFalse(ok);
        vm.stopPrank();
        assertEq(address(drop).balance, 0);
        assertEq(alice.balance, 1 ether);
    }

    function test_forcedEthIsLockedUntilExpiryThenSwept() public {
        vm.deal(address(this), 1 ether);
        new ForceFeeder{value: 1 ether}(payable(address(drop)));
        assertEq(address(drop).balance, 1 ether);
        vm.warp(EXPIRY - 1);
        vm.startPrank(OWNER);
        vm.expectRevert(TimeLockMerkleDropH23.NotYetExpired.selector);
        drop.sweepAfterExpiry(payable(bob));
        vm.warp(EXPIRY);
        drop.sweepAfterExpiry(payable(bob));
        vm.stopPrank();
        assertEq(bob.balance, 1 ether);
    }

    // ---- Sweep ----

    function test_sweepErrorPrecedence() public {
        address[3] memory recipients = [address(0), address(drop), bob];
        for (uint256 i; i < recipients.length; ++i) {
            vm.warp(EXPIRY - 1);
            vm.expectRevert(TimeLockMerkleDropH23.Unauthorized.selector);
            vm.prank(alice);
            drop.sweepAfterExpiry(payable(recipients[i]));
            vm.expectRevert(TimeLockMerkleDropH23.NotYetExpired.selector);
            vm.prank(OWNER);
            drop.sweepAfterExpiry(payable(recipients[i]));
            vm.warp(EXPIRY);
            vm.expectRevert(TimeLockMerkleDropH23.Unauthorized.selector);
            vm.prank(alice);
            drop.sweepAfterExpiry(payable(recipients[i]));
        }
    }

    function test_ownerAsOriginOnlyCannotSweep() public {
        vm.deal(address(drop), 1 ether);
        vm.warp(EXPIRY);
        vm.expectRevert(TimeLockMerkleDropH23.Unauthorized.selector);
        vm.prank(alice, OWNER);
        drop.sweepAfterExpiry(payable(alice));
        assertEq(address(drop).balance, 1 ether);
    }

    function test_sweepIsNonpayable() public {
        vm.warp(EXPIRY);
        vm.deal(OWNER, 1);
        vm.prank(OWNER);
        (bool ok,) = address(drop).call{value: 1}(_sweepData(bob));
        assertFalse(ok);
        assertEq(address(drop).balance, 0);
    }

    function test_recipientCannotReenterAnything() public {
        ProbingReceiver receiver = new ProbingReceiver(drop, member);
        vm.deal(address(drop), 2 ether);
        vm.warp(EXPIRY);
        vm.prank(OWNER);
        drop.sweepAfterExpiry(payable(address(receiver)));
        assertEq(receiver.calls(), 1);
        assertEq(receiver.dropBalanceDuringCall(), 0);
        assertFalse(receiver.sweepSucceeded());
        assertEq(
            receiver.sweepResult(),
            abi.encodeWithSelector(ReentrancyGuard.ReentrancyGuardReentrantCall.selector)
        );
        assertFalse(receiver.claimSucceeded());
        assertEq(receiver.claimResult(), abi.encodeWithSelector(TimeLockMerkleDropH23.DropExpired.selector));
        assertFalse(drop.isClaimed(777));
        assertEq(address(receiver).balance, 2 ether);
    }

    function test_guardIsReleasedAfterEveryFailedSweep() public {
        RejectingReceiver rejecting = new RejectingReceiver();
        vm.deal(address(drop), 1 ether);
        vm.warp(EXPIRY);
        for (uint256 i; i < 3; ++i) {
            vm.prank(OWNER);
            (bool ok, bytes memory result) = address(drop).call(_sweepData(address(rejecting)));
            assertFalse(ok);
            // The receiver's own reason is not passed off as the contract's.
            assertEq(result, abi.encodeWithSelector(TimeLockMerkleDropH23.SweepFailed.selector));
            vm.expectRevert(TimeLockMerkleDropH23.Unauthorized.selector);
            vm.prank(alice);
            drop.sweepAfterExpiry(payable(alice));
        }
        vm.prank(OWNER);
        drop.sweepAfterExpiry(payable(OWNER));
        assertEq(OWNER.balance, 1 ether);
    }

    function testFuzz_sweepNeverTouchesClaims(uint256 index, uint256 at, uint96 amount) public {
        at = bound(at, UNLOCK, EXPIRY - 1);
        vm.warp(at);
        vm.prank(alice);
        drop.claim(index, member, proof);
        vm.deal(address(drop), amount);
        vm.warp(EXPIRY);
        vm.prank(OWNER);
        drop.sweepAfterExpiry(payable(bob));
        assertTrue(drop.isClaimed(index));
        (address claimant, bytes32 leaf, uint64 claimedAt) = drop.claimRecord(index);
        assertEq(claimant, alice);
        assertEq(leaf, member);
        assertEq(claimedAt, at);
        assertEq(bob.balance, amount);
        vm.expectRevert(TimeLockMerkleDropH23.DropExpired.selector);
        drop.claim(index, member, proof);
    }
}
