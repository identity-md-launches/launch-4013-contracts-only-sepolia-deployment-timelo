// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {TimeLockMerkleDropH23} from "../../src/TimeLockMerkleDropH23.sol";

contract RejectingReceiver {
    receive() external payable {
        revert("receiver rejected ETH");
    }
}

contract RecordingReceiver {
    uint256 public received;
    uint256 public calls;

    receive() external payable {
        received += msg.value;
        ++calls;
    }
}

/// @dev Used only by tests, including by etching this runtime onto the fixed owner.
contract ReenteringReceiver {
    TimeLockMerkleDropH23 private immutable _drop;
    bool public attempted;
    bool public nestedSucceeded;
    bytes public nestedResult;

    constructor(TimeLockMerkleDropH23 drop_) {
        _drop = drop_;
    }

    receive() external payable {
        attempted = true;
        (nestedSucceeded, nestedResult) = address(_drop)
            .call(abi.encodeCall(TimeLockMerkleDropH23.sweepAfterExpiry, (payable(address(this)))));
    }
}

contract ReturningReceiver {
    TimeLockMerkleDropH23 private immutable _drop;

    constructor(TimeLockMerkleDropH23 drop_) {
        _drop = drop_;
    }

    receive() external payable {
        (bool success,) = address(_drop).call{value: msg.value / 2}("");
        require(success, "return failed");
    }
}

contract DropDeploymentFactory {
    function deploy(bytes32 salt) external returns (TimeLockMerkleDropH23) {
        return new TimeLockMerkleDropH23{salt: salt}();
    }
}
