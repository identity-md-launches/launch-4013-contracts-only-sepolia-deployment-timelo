// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {TimeLockMerkleDropH23} from "../../src/TimeLockMerkleDropH23.sol";

/// @dev Sends ETH past `receive()`, which no contract can refuse.
contract ForceFeeder {
    constructor(address payable target) payable {
        selfdestruct(target);
    }
}

/// @dev A contract caller: the claim must be recorded for it, not for the wallet behind it.
contract ClaimForwarder {
    function claim(TimeLockMerkleDropH23 drop, uint256 index, bytes32 leaf, bytes32[] calldata proof)
        external
    {
        drop.claim(index, leaf, proof);
    }
}

/// @dev While receiving a sweep it tries every way back in, and keeps what each one answered.
contract ProbingReceiver {
    TimeLockMerkleDropH23 private immutable _drop;
    bytes32 private immutable _leaf;

    uint256 public calls;
    uint256 public dropBalanceDuringCall;
    bool public sweepSucceeded;
    bytes public sweepResult;
    bool public claimSucceeded;
    bytes public claimResult;

    event Received(uint256 amount);

    constructor(TimeLockMerkleDropH23 drop_, bytes32 leaf_) {
        _drop = drop_;
        _leaf = leaf_;
    }

    receive() external payable {
        ++calls;
        dropBalanceDuringCall = address(_drop).balance;
        (sweepSucceeded, sweepResult) =
            address(_drop).call(abi.encodeCall(_drop.sweepAfterExpiry, (payable(address(this)))));
        (claimSucceeded, claimResult) =
            address(_drop).call(abi.encodeCall(_drop.claim, (777, _leaf, new bytes32[](0))));
        emit Received(msg.value);
    }
}
