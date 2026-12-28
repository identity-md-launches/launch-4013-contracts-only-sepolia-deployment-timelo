// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Test} from "forge-std/Test.sol";
import {TimeLockMerkleDropH23} from "../../src/TimeLockMerkleDropH23.sol";
import {ForceFeeder, ProbingReceiver} from "../fixtures/DropActors.sol";
import {RecordingReceiver, RejectingReceiver, ReturningReceiver} from "../fixtures/SweepReceivers.sol";

/// @dev Drives the drop with random calls and remembers what the brief says must have happened.
///      Every call's outcome is compared with the one the brief gives; a difference is kept in
///      `mismatch` for the invariants, because a reverting handler call would be ignored.
contract DropHandler is Test {
    uint256 public constant UNLOCK = 1_798_732_800;
    uint256 public constant EXPIRY = 1_798_819_200;
    address public constant OWNER = 0x293a101C65A367263141E0F354f1c6fCD190CEf3;

    struct Claimed {
        address claimant;
        bytes32 leaf;
        uint256 at;
    }

    TimeLockMerkleDropH23 public immutable drop;
    bytes32[] private _leaves;
    bytes32[][] private _proofs;

    /// @dev Chosen for the bitmap: both ends of words, equal bit positions in different words,
    ///      pairs half a word apart, extremes.
    uint256[16] public indices = [
        uint256(0),
        1,
        23,
        151,
        254,
        255,
        256,
        257,
        279,
        383,
        511,
        512,
        1 << 128,
        (1 << 128) + 23,
        type(uint256).max - 255,
        type(uint256).max
    ];
    /// @dev Everyone who can hold ETH besides the drop. The first four also call.
    address[] public holders;
    address private immutable _rejecting;
    address private immutable _returning;
    address private immutable _probing;

    uint256 public time;
    mapping(uint256 index => Claimed) public claimed;
    uint256 public claims;
    uint256 public minted; // ETH the handler created
    uint256 public paidIn;
    uint256 public sweptOut;
    uint256 public sweeps;
    uint256 public rejectedClaims;
    uint256 public rejectedSweeps;
    string public mismatch;

    constructor(TimeLockMerkleDropH23 drop_, bytes32[] memory leaves_, bytes32[][] memory proofs_) {
        drop = drop_;
        for (uint256 i; i < leaves_.length; ++i) {
            _leaves.push(leaves_[i]);
            _proofs.push(proofs_[i]);
        }
        holders.push(makeAddr("invariant actor 1"));
        holders.push(makeAddr("invariant actor 2"));
        holders.push(makeAddr("invariant actor 3"));
        holders.push(OWNER);
        holders.push(address(new RecordingReceiver()));
        holders.push(_rejecting = address(new RejectingReceiver()));
        holders.push(_returning = address(new ReturningReceiver(drop_)));
        holders.push(_probing = address(new ProbingReceiver(drop_, leaves_[0])));
        time = UNLOCK - 2 hours;
    }

    function holderCount() external view returns (uint256) {
        return holders.length;
    }

    // ---- Actions ----

    /// @dev Time only moves forward, and one move in eight lands exactly on or beside a boundary.
    function passTime(uint256 seed, uint256 amount) external {
        uint256 next = time + bound(amount, 0, 4 hours);
        if (seed % 8 == 0) {
            if (time < UNLOCK - 1) next = UNLOCK - 1;
            else if (time < UNLOCK) next = UNLOCK;
            else if (time < EXPIRY - 1) next = EXPIRY - 1;
            else if (time < EXPIRY) next = EXPIRY;
        }
        time = next;
    }

    /// @dev A leaf handed over without a proof (the launch root itself) must be refused like a forgery.
    function claimValid(uint256 actorSeed, uint256 indexSeed, uint256 leafSeed) public {
        uint256 i = leafSeed % _leaves.length;
        _claim(
            _actor(actorSeed),
            indices[indexSeed % indices.length],
            _leaves[i],
            _proofs[i],
            _proofs[i].length != 0
        );
    }

    function claimForged(uint256 actorSeed, uint256 indexSeed, uint256 leafSeed, uint256 junk) external {
        uint256 i = leafSeed % _leaves.length;
        bytes32 leaf = _leaves[i];
        bytes32[] memory proof = _proofs[i];
        if (junk % 3 == 0) {
            leaf = drop.MERKLE_ROOT();
            proof = new bytes32[](0);
        } else if (junk % 3 == 1) {
            leaf = keccak256(abi.encode("forged leaf", junk));
        } else {
            bytes32[] memory longer = new bytes32[](proof.length + 1);
            for (uint256 j; j < proof.length; ++j) {
                longer[j] = proof[j];
            }
            longer[proof.length] = keccak256(abi.encode("forged node", junk));
            proof = longer;
        }
        _claim(_actor(actorSeed), indices[indexSeed % indices.length], leaf, proof, false);
    }

    function donate(uint256 actorSeed, uint256 amount) external {
        address from = _actor(actorSeed);
        amount = bound(amount, 0, 100 ether);
        _mint(from, amount);
        vm.warp(time);
        vm.prank(from);
        (bool ok,) = address(drop).call{value: amount}("");
        if (!ok) mismatch = "a donation was refused";
        else paidIn += amount;
    }

    function forceIn(uint256 amount) external {
        amount = bound(amount, 1, 1 ether);
        _mint(address(this), amount);
        new ForceFeeder{value: amount}(payable(address(drop)));
        paidIn += amount;
    }

    /// @dev Half the sweeps come from the owner; recipients include zero, the drop and contracts.
    function sweep(uint256 callerSeed, uint256 recipientSeed) external {
        address from = callerSeed % 2 == 0 ? OWNER : _actor(callerSeed / 2);
        uint256 pick = recipientSeed % (holders.length + 2);
        address to =
            pick < holders.length ? holders[pick] : pick == holders.length ? address(0) : address(drop);
        uint256 amount = address(drop).balance;

        bytes4 expected;
        if (from != OWNER) {
            expected = TimeLockMerkleDropH23.Unauthorized.selector;
        } else if (time < EXPIRY) {
            expected = TimeLockMerkleDropH23.NotYetExpired.selector;
        } else if (to == address(0) || to == address(drop)) {
            expected = TimeLockMerkleDropH23.InvalidSweepRecipient.selector;
        } else if (to == _rejecting && amount != 0) {
            expected = TimeLockMerkleDropH23.SweepFailed.selector;
        }

        vm.warp(time);
        vm.prank(from);
        (bool ok, bytes memory result) =
            address(drop).call(abi.encodeCall(drop.sweepAfterExpiry, (payable(to))));
        _compare(ok, result, expected, "a sweep");
        if (!ok) {
            ++rejectedSweeps;
            return;
        }
        ++sweeps;
        sweptOut += amount;
        if (to == _returning) paidIn += amount / 2; // it sends half straight back
    }

    // ---- Internals ----

    function _actor(uint256 seed) private view returns (address) {
        return holders[seed % 4];
    }

    function _mint(address to, uint256 amount) private {
        vm.deal(to, to.balance + amount);
        minted += amount;
    }

    function _claim(address from, uint256 index, bytes32 leaf, bytes32[] memory proof, bool valid) private {
        bytes4 expected;
        if (time < UNLOCK) expected = TimeLockMerkleDropH23.NotYetUnlocked.selector;
        else if (time >= EXPIRY) expected = TimeLockMerkleDropH23.DropExpired.selector;
        else if (claimed[index].at != 0) expected = TimeLockMerkleDropH23.AlreadyClaimed.selector;
        else if (!valid) expected = TimeLockMerkleDropH23.InvalidProof.selector;

        vm.warp(time);
        vm.prank(from);
        (bool ok, bytes memory result) = address(drop).call(abi.encodeCall(drop.claim, (index, leaf, proof)));
        _compare(ok, result, expected, "a claim");
        if (ok) {
            ++claims;
            claimed[index] = Claimed(from, leaf, time);
        } else {
            ++rejectedClaims;
        }
    }

    function _compare(bool ok, bytes memory result, bytes4 expected, string memory what) private {
        if (expected == bytes4(0)) {
            if (!ok) mismatch = string.concat(what, " reverted that should have succeeded");
        } else if (ok) {
            mismatch = string.concat(what, " succeeded that should have reverted");
        } else if (keccak256(result) != keccak256(abi.encodeWithSelector(expected))) {
            mismatch = string.concat(what, " reverted with the wrong error");
        }
    }
}
