// SPDX-License-Identifier: Apache-2.0
pragma solidity ^0.8.24;

import {Attestation, IEAS, ISchemaResolver} from "./eas/IEAS.sol";

/// @title SafetyResolver
/// @notice Lookup index for Dambi transaction-safety attestations issued on GIWA.
///
/// @dev EAS is the ledger: safety labels are issued as attestations on the GIWA-native
///      EAS predeploy (`0x4200…0021`) and revoked with the EAS standard `revoke()`.
///      EAS has no reverse index, though — you can only fetch an attestation if you
///      already know its UID. This contract is registered as the schema's resolver so
///      that EAS calls it on every attest/revoke, letting it accrue the
///      `(chainId, target, selector) -> UID` index that a wallet actually needs at
///      signing time.
///
///      A wallet therefore needs one call — `explain()` — and gets the label, the
///      canonical function signature, a plain-language description, a risk level, and
///      whether the entry has been revoked.
///
/// Two tiers, resolved in order:
///   1. `chainRules`  — a specific (chainId, target, selector). Used for GIWA system
///                      contracts such as the L1 withdrawal path and WETH.
///   2. `globalRules` — keyed by selector alone (registered with `target == address(0)`).
///                      Standard hazards like `approve`/`setApprovalForAll` are properties
///                      of the *action*, not of any one address or chain, so they apply to
///                      every token and NFT without being enumerated.
///   3. Neither matches -> `Risk.Unknown`, which callers must treat as "not vouched for".
contract SafetyResolver is ISchemaResolver {
    enum Risk {
        Unknown,
        Safe,
        Caution,
        Danger
    }

    /// @dev The GIWA-native EAS predeploy.
    IEAS public immutable eas;

    /// @dev The only attester whose attestations are indexed. Anything else is rejected
    ///      outright, so the public ledger cannot be polluted with entries that would be
    ///      served to users as if Dambi had vouched for them.
    address public immutable publisher;

    /// @dev keccak256(abi.encode(chainId, target, selector)) => attestation UID
    mapping(bytes32 => bytes32) internal chainRules;
    /// @dev selector => attestation UID, for entries registered with target == address(0)
    mapping(bytes4 => bytes32) internal globalRules;

    uint256 public chainRuleCount;
    uint256 public globalRuleCount;

    event RuleIndexed(
        uint256 indexed chainId, address indexed target, bytes4 indexed selector, bytes32 uid, Risk risk
    );
    event RuleUnindexed(uint256 indexed chainId, address indexed target, bytes4 indexed selector, bytes32 uid);

    error NotEAS();

    constructor(IEAS _eas, address _publisher) {
        eas = _eas;
        publisher = _publisher;
    }

    modifier onlyEAS() {
        if (msg.sender != address(eas)) revert NotEAS();
        _;
    }

    // ---------------------------------------------------------------------
    // Reads
    // ---------------------------------------------------------------------

    /// @notice Everything a wallet needs to describe a pending call, in one call.
    /// @param chainId The chain the transaction is destined for.
    /// @param target  The contract being called.
    /// @param selector The 4-byte function selector.
    /// @return label A short name for the target ("GIWA L1 withdrawal"), empty for global rules.
    /// @return signature The canonical function signature, which lets the caller ABI-decode the arguments.
    /// @return plainText A human-readable description of what signing this does.
    /// @return risk The assessed risk level; `Unknown` when nothing is registered.
    /// @return revoked True when the underlying attestation has been revoked and must not be trusted.
    function explain(uint256 chainId, address target, bytes4 selector)
        external
        view
        returns (string memory label, string memory signature, string memory plainText, Risk risk, bool revoked)
    {
        bytes32 uid = chainRules[_key(chainId, target, selector)];
        if (uid == bytes32(0)) uid = globalRules[selector];
        if (uid == bytes32(0)) return ("", "", "", Risk.Unknown, false);

        Attestation memory a = eas.getAttestation(uid);
        if (a.uid == bytes32(0)) return ("", "", "", Risk.Unknown, false);

        (,,, uint8 rawRisk, string memory l, string memory sig, string memory text) = _decode(a.data);

        // A revoked entry keeps its text so the caller can explain *why* it is no longer
        // trusted, but the risk is forced back to Unknown: a revoked vouch is not a vouch.
        revoked = a.revocationTime != 0;
        return (l, sig, text, revoked ? Risk.Unknown : Risk(rawRisk), revoked);
    }

    /// @notice The attestation UID backing a lookup, for callers that want to verify
    ///         against EAS directly instead of trusting this index.
    function uidFor(uint256 chainId, address target, bytes4 selector) external view returns (bytes32) {
        bytes32 uid = chainRules[_key(chainId, target, selector)];
        return uid == bytes32(0) ? globalRules[selector] : uid;
    }

    // ---------------------------------------------------------------------
    // EAS resolver hooks
    // ---------------------------------------------------------------------

    function isPayable() external pure returns (bool) {
        return false;
    }

    function attest(Attestation calldata attestation) external payable onlyEAS returns (bool) {
        return _index(attestation);
    }

    function multiAttest(Attestation[] calldata attestations, uint256[] calldata)
        external
        payable
        onlyEAS
        returns (bool)
    {
        for (uint256 i; i < attestations.length; ++i) {
            if (!_index(attestations[i])) return false;
        }
        return true;
    }

    function revoke(Attestation calldata attestation) external payable onlyEAS returns (bool) {
        _unindex(attestation);
        return true;
    }

    function multiRevoke(Attestation[] calldata attestations, uint256[] calldata)
        external
        payable
        onlyEAS
        returns (bool)
    {
        for (uint256 i; i < attestations.length; ++i) {
            _unindex(attestations[i]);
        }
        return true;
    }

    // ---------------------------------------------------------------------
    // Internals
    // ---------------------------------------------------------------------

    /// @dev Returning false makes EAS revert the attestation, so this is the gate that
    ///      keeps the index curated even though anyone can see the schema.
    function _index(Attestation calldata a) private returns (bool) {
        if (a.attester != publisher) return false;
        if (a.data.length == 0) return false;

        (uint256 chainId, address target, bytes4 selector, uint8 rawRisk,,,) = _decode(a.data);
        if (rawRisk > uint8(Risk.Danger)) return false;
        if (selector == bytes4(0)) return false;

        if (target == address(0)) {
            if (globalRules[selector] == bytes32(0)) ++globalRuleCount;
            globalRules[selector] = a.uid;
        } else {
            bytes32 k = _key(chainId, target, selector);
            if (chainRules[k] == bytes32(0)) ++chainRuleCount;
            chainRules[k] = a.uid;
        }

        emit RuleIndexed(chainId, target, selector, a.uid, Risk(rawRisk));
        return true;
    }

    /// @dev Drop the pointer on revocation so a lookup falls through to the next tier
    ///      (a revoked chain rule falls back to the global rule) instead of dead-ending.
    ///      Only clears the slot if it still points at this attestation, so revoking a
    ///      superseded entry cannot unindex the one that replaced it.
    function _unindex(Attestation calldata a) private {
        if (a.data.length == 0) return;
        (uint256 chainId, address target, bytes4 selector,,,,) = _decode(a.data);

        if (target == address(0)) {
            if (globalRules[selector] != a.uid) return;
            delete globalRules[selector];
            --globalRuleCount;
        } else {
            bytes32 k = _key(chainId, target, selector);
            if (chainRules[k] != a.uid) return;
            delete chainRules[k];
            --chainRuleCount;
        }

        emit RuleUnindexed(chainId, target, selector, a.uid);
    }

    function _key(uint256 chainId, address target, bytes4 selector) private pure returns (bytes32) {
        return keccak256(abi.encode(chainId, target, selector));
    }

    /// @dev Mirrors the registered schema:
    ///      `uint256 chainId,address target,bytes4 selector,uint8 risk,string label,string signature,string plainText`
    function _decode(bytes memory data)
        private
        pure
        returns (uint256, address, bytes4, uint8, string memory, string memory, string memory)
    {
        return abi.decode(data, (uint256, address, bytes4, uint8, string, string, string));
    }
}
