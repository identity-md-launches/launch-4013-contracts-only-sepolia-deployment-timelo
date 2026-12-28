// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {MerkleProof} from "@openzeppelin/contracts/utils/cryptography/MerkleProof.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";

/// @title TimeLockMerkleDropH23
/// @notice Hour 23 claim registry for cee.wtf's Secret Santa (#simsanta).
/// @dev Leaves are opaque bytes32 values. Membership does not bind index or msg.sender.
///      Claims record participation; they do not mint tokens or transfer ETH.
contract TimeLockMerkleDropH23 is ReentrancyGuard {
    uint8 public constant DROP_HOUR = 23;
    uint256 public constant UNLOCK_AT = 1_798_732_800;
    uint256 public constant EXPIRES_AT = 1_798_819_200;
    bytes32 public constant MERKLE_ROOT = 0x95a9da20f8f40f9111b36cfeb8a1b551ddd12b9e43faa813f9176dea8491bed5;

    /// @notice The launch's fixed owner. Deployment through a factory grants it no authority.
    address public constant owner = 0x293a101C65A367263141E0F354f1c6fCD190CEf3;

    struct ClaimRecord {
        address claimant;
        uint64 claimedAt;
        bytes32 leaf;
    }

    mapping(uint256 word => uint256 bits) private _claimedBitMap;
    mapping(uint256 index => ClaimRecord record) private _claimRecords;

    error NotYetUnlocked();
    error DropExpired();
    error AlreadyClaimed();
    error InvalidProof();
    error Unauthorized();
    error NotYetExpired();
    error InvalidSweepRecipient();
    error SweepFailed();

    event DropClaimed(
        uint8 indexed dropHour,
        uint256 indexed index,
        address indexed claimant,
        bytes32 leaf,
        uint64 claimedAt
    );
    event NativeReceived(address indexed sender, uint256 amount);
    event NativeSwept(address indexed to, uint256 amount);

    /// @dev No arguments, external calls, or time-dependent deployment restrictions.
    constructor() {}

    modifier onlyOwner() {
        if (msg.sender != owner) revert Unauthorized();
        _;
    }

    /// @notice Optional native ETH donations are sweepable by the owner after expiry.
    receive() external payable {
        emit NativeReceived(msg.sender, msg.value);
    }

    function symbol() external pure returns (string memory) {
        return "TLMD23";
    }

    function totalSupply() external pure returns (uint256) {
        return 0;
    }

    function isWindowOpen() external view returns (bool) {
        return block.timestamp >= UNLOCK_AT && block.timestamp < EXPIRES_AT;
    }

    /// @notice The bitmap prevents a second claim at the same index, regardless of caller or leaf.
    function isClaimed(uint256 index) public view returns (bool) {
        uint256 mask = uint256(1) << (index & 255);
        return (_claimedBitMap[index >> 8] & mask) != 0;
    }

    function claimRecord(uint256 index)
        external
        view
        returns (address claimant, bytes32 leaf, uint64 claimedAt)
    {
        ClaimRecord storage record = _claimRecords[index];
        return (record.claimant, record.leaf, record.claimedAt);
    }

    /// @notice Checks OpenZeppelin sorted-pair membership independently of time or claim state.
    /// @dev Exactly `MerkleProof.verify`: it is true for (MERKLE_ROOT, []), which `claim` refuses.
    function verifyLeaf(bytes32 leaf, bytes32[] calldata proof) external pure returns (bool) {
        return MerkleProof.verify(proof, MERKLE_ROOT, leaf);
    }

    /// @notice Record a valid leaf at an unused index during the half-open claim window.
    /// @dev Error precedence is time, index, proof. Index and caller are not part of verification.
    ///      An empty proof is never a claim: OpenZeppelin returns the leaf itself for a zero-length
    ///      proof, so without this the public MERKLE_ROOT would pass as a "leaf" for any caller.
    ///      `verifyLeaf` stays the plain OpenZeppelin check and still answers true for that pair.
    function claim(uint256 index, bytes32 leaf, bytes32[] calldata proof) external {
        if (block.timestamp < UNLOCK_AT) revert NotYetUnlocked();
        if (block.timestamp >= EXPIRES_AT) revert DropExpired();
        if (isClaimed(index)) revert AlreadyClaimed();
        if (proof.length == 0 || !MerkleProof.verify(proof, MERKLE_ROOT, leaf)) revert InvalidProof();

        _claimedBitMap[index >> 8] |= uint256(1) << (index & 255);
        // The expiry check bounds timestamp well below type(uint64).max.
        uint64 claimedAt = uint64(block.timestamp);
        _claimRecords[index] = ClaimRecord({claimant: msg.sender, claimedAt: claimedAt, leaf: leaf});

        emit DropClaimed(DROP_HOUR, index, msg.sender, leaf, claimedAt);
    }

    /// @notice Send the entire optional ETH balance to the owner's chosen recipient after expiry.
    /// @dev Rejects zero/self recipients. An empty balance succeeds without calling the recipient.
    function sweepAfterExpiry(address payable to) external nonReentrant onlyOwner {
        if (block.timestamp < EXPIRES_AT) revert NotYetExpired();
        if (to == address(0) || to == address(this)) revert InvalidSweepRecipient();

        uint256 amount = address(this).balance;
        emit NativeSwept(to, amount);
        if (amount != 0) {
            (bool success,) = to.call{value: amount}("");
            if (!success) revert SweepFailed();
        }
    }
}
