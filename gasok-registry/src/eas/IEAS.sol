// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @dev EAS types, vendored verbatim from the EAS implementation deployed on GIWA
///      Sepolia so the struct layouts match the live contract exactly.
///
///      EAS proxy           0x4200000000000000000000000000000000000021
///      EAS implementation  0xbEc660b456B84A081E90aF29BE43385BDa5bF7b6  (v1.4.1-beta.3)
///      SchemaRegistry      0x4200000000000000000000000000000000000020  (v1.3.1-beta.2)
///
///      Source: the verified `src/vendor/eas/Common.sol`,
///      `src/vendor/eas/IEAS.sol` and `src/vendor/eas/resolver/ISchemaResolver.sol`
///      published with the implementation above.

/// @dev A struct representing a single attestation.
struct Attestation {
    bytes32 uid; // A unique identifier of the attestation.
    bytes32 schema; // The unique identifier of the schema.
    uint64 time; // The time when the attestation was created (Unix timestamp).
    uint64 expirationTime; // The time when the attestation expires (Unix timestamp).
    uint64 revocationTime; // The time when the attestation was revoked (Unix timestamp).
    bytes32 refUID; // The UID of the related attestation.
    address recipient; // The recipient of the attestation.
    address attester; // The attester/sender of the attestation.
    bool revocable; // Whether the attestation is revocable.
    bytes data; // Custom attestation data.
}

struct AttestationRequestData {
    address recipient;
    uint64 expirationTime;
    bool revocable;
    bytes32 refUID;
    bytes data;
    uint256 value;
}

struct AttestationRequest {
    bytes32 schema;
    AttestationRequestData data;
}

struct MultiAttestationRequest {
    bytes32 schema;
    AttestationRequestData[] data;
}

struct RevocationRequestData {
    bytes32 uid;
    uint256 value;
}

struct RevocationRequest {
    bytes32 schema;
    RevocationRequestData data;
}

/// @notice The subset of the EAS interface this project uses.
interface IEAS {
    function attest(AttestationRequest calldata request) external payable returns (bytes32);
    function multiAttest(MultiAttestationRequest[] calldata multiRequests)
        external
        payable
        returns (bytes32[] memory);
    function revoke(RevocationRequest calldata request) external payable;
    function getAttestation(bytes32 uid) external view returns (Attestation memory);
    function isAttestationValid(bytes32 uid) external view returns (bool);
}

interface ISchemaRegistry {
    function register(string calldata schema, address resolver, bool revocable)
        external
        returns (bytes32);
}

/// @title ISchemaResolver
/// @notice The interface of an optional schema resolver. EAS calls these hooks.
interface ISchemaResolver {
    function isPayable() external pure returns (bool);
    function attest(Attestation calldata attestation) external payable returns (bool);
    function multiAttest(Attestation[] calldata attestations, uint256[] calldata values)
        external
        payable
        returns (bool);
    function revoke(Attestation calldata attestation) external payable returns (bool);
    function multiRevoke(Attestation[] calldata attestations, uint256[] calldata values)
        external
        payable
        returns (bool);
}
