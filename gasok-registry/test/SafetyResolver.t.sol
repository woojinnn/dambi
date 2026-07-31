// SPDX-License-Identifier: Apache-2.0
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {SafetyResolver} from "../src/SafetyResolver.sol";
import {
    Attestation,
    AttestationRequest,
    AttestationRequestData,
    IEAS,
    ISchemaResolver,
    MultiAttestationRequest,
    RevocationRequest,
    RevocationRequestData
} from "../src/eas/IEAS.sol";

/// @dev Stand-in for the GIWA EAS predeploy: stores attestations and drives the resolver
///      hooks the same way the real contract does, so the tests exercise the actual
///      attest -> index -> explain -> revoke path rather than poking storage directly.
contract MockEAS {
    mapping(bytes32 => Attestation) internal store;
    uint256 internal nonce;
    ISchemaResolver public resolver;

    function setResolver(ISchemaResolver r) external {
        resolver = r;
    }

    function attest(AttestationRequest calldata request) external payable returns (bytes32) {
        Attestation memory a = Attestation({
            uid: keccak256(abi.encode(++nonce)),
            schema: request.schema,
            time: uint64(block.timestamp),
            expirationTime: request.data.expirationTime,
            revocationTime: 0,
            refUID: request.data.refUID,
            recipient: request.data.recipient,
            attester: msg.sender,
            revocable: request.data.revocable,
            data: request.data.data
        });
        store[a.uid] = a;
        require(resolver.attest(a), "resolver rejected");
        return a.uid;
    }

    function revoke(RevocationRequest calldata request) external payable {
        Attestation storage a = store[request.data.uid];
        require(a.uid != bytes32(0), "not found");
        a.revocationTime = uint64(block.timestamp);
        require(resolver.revoke(a), "resolver rejected revoke");
    }

    function getAttestation(bytes32 uid) external view returns (Attestation memory) {
        return store[uid];
    }
}

contract SafetyResolverTest is Test {
    MockEAS internal eas;
    SafetyResolver internal resolver;

    address internal publisher = address(0xDA46B1);
    address internal stranger = address(0xBAD);

    bytes32 internal constant SCHEMA = keccak256("dambi.safety.v1");

    // Real values from the GIWA deployment the registry targets.
    uint256 internal constant GIWA = 91342;
    address internal constant L2_TO_L1_MESSAGE_PASSER = 0x4200000000000000000000000000000000000016;
    bytes4 internal constant APPROVE = 0x095ea7b3;
    bytes4 internal constant INITIATE_WITHDRAWAL = 0xc2b3e5ac;

    function setUp() public {
        eas = new MockEAS();
        resolver = new SafetyResolver(IEAS(address(eas)), publisher);
        eas.setResolver(ISchemaResolver(address(resolver)));
    }

    // ------------------------------------------------------------------
    // helpers
    // ------------------------------------------------------------------

    function _encode(
        uint256 chainId,
        address target,
        bytes4 selector,
        SafetyResolver.Risk risk,
        string memory label,
        string memory signature,
        string memory plainText
    ) internal pure returns (bytes memory) {
        return abi.encode(chainId, target, selector, uint8(risk), label, signature, plainText);
    }

    function _attest(address who, bytes memory data) internal returns (bytes32) {
        vm.prank(who);
        return eas.attest(
            AttestationRequest({
                schema: SCHEMA,
                data: AttestationRequestData({
                    recipient: address(0),
                    expirationTime: 0,
                    revocable: true,
                    refUID: bytes32(0),
                    data: data,
                    value: 0
                })
            })
        );
    }

    function _attestGlobalApprove() internal returns (bytes32) {
        return _attest(
            publisher,
            _encode(
                0,
                address(0),
                APPROVE,
                SafetyResolver.Risk.Danger,
                "",
                "approve(address,uint256)",
                unicode"이 앱이 당신의 토큰을 대신 사용할 수 있게 허용합니다."
            )
        );
    }

    // ------------------------------------------------------------------
    // reads
    // ------------------------------------------------------------------

    function test_unregistered_isUnknown() public view {
        (string memory label, string memory sig, string memory text, SafetyResolver.Risk risk, bool revoked) =
            resolver.explain(GIWA, address(0xDEAD), bytes4(0x12345678));
        assertEq(bytes(label).length, 0);
        assertEq(bytes(sig).length, 0);
        assertEq(bytes(text).length, 0);
        assertEq(uint8(risk), uint8(SafetyResolver.Risk.Unknown));
        assertFalse(revoked);
    }

    /// A global rule is keyed by selector alone, so it must fire on an address that was
    /// never registered — that is the whole point of the tier.
    function test_globalRule_appliesToAnyAddressAndChain() public {
        _attestGlobalApprove();

        (, string memory sig,, SafetyResolver.Risk risk,) = resolver.explain(GIWA, address(0xFEED), APPROVE);
        assertEq(sig, "approve(address,uint256)");
        assertEq(uint8(risk), uint8(SafetyResolver.Risk.Danger));

        // Same answer on a chain that was never registered.
        (,,, SafetyResolver.Risk mainnetRisk,) = resolver.explain(1, address(0xBEEF), APPROVE);
        assertEq(uint8(mainnetRisk), uint8(SafetyResolver.Risk.Danger));
    }

    function test_chainRule_takesPriorityOverGlobal() public {
        _attestGlobalApprove();
        _attest(
            publisher,
            _encode(
                GIWA,
                L2_TO_L1_MESSAGE_PASSER,
                APPROVE,
                SafetyResolver.Risk.Safe,
                unicode"GIWA L1 출금",
                "approve(address,uint256)",
                unicode"기와 시스템 컨트랙트에 대한 승인입니다."
            )
        );

        (string memory label,,, SafetyResolver.Risk risk,) =
            resolver.explain(GIWA, L2_TO_L1_MESSAGE_PASSER, APPROVE);
        assertEq(label, unicode"GIWA L1 출금");
        assertEq(uint8(risk), uint8(SafetyResolver.Risk.Safe));

        // Any other address still gets the global Danger.
        (,,, SafetyResolver.Risk other,) = resolver.explain(GIWA, address(0xFEED), APPROVE);
        assertEq(uint8(other), uint8(SafetyResolver.Risk.Danger));
    }

    function test_uidFor_matchesLookupOrder() public {
        bytes32 globalUid = _attestGlobalApprove();
        assertEq(resolver.uidFor(GIWA, address(0xFEED), APPROVE), globalUid);

        bytes32 chainUid = _attest(
            publisher,
            _encode(GIWA, L2_TO_L1_MESSAGE_PASSER, APPROVE, SafetyResolver.Risk.Safe, "l", "s", "t")
        );
        assertEq(resolver.uidFor(GIWA, L2_TO_L1_MESSAGE_PASSER, APPROVE), chainUid);
    }

    // ------------------------------------------------------------------
    // curation gate
    // ------------------------------------------------------------------

    /// Anyone can attest to a public schema; only the publisher's attestations may be
    /// served as if Dambi vouched for them.
    function test_nonPublisherAttestation_isRejected() public {
        vm.expectRevert("resolver rejected");
        _attest(
            stranger,
            _encode(GIWA, address(0xFEED), APPROVE, SafetyResolver.Risk.Safe, "fake", "approve(address,uint256)", "safe!")
        );
    }

    function test_outOfRangeRisk_isRejected() public {
        bytes memory bad = abi.encode(GIWA, address(0xFEED), APPROVE, uint8(99), "", "", "");
        vm.expectRevert("resolver rejected");
        _attest(publisher, bad);
    }

    function test_zeroSelector_isRejected() public {
        vm.expectRevert("resolver rejected");
        _attest(publisher, _encode(GIWA, address(0xFEED), bytes4(0), SafetyResolver.Risk.Safe, "", "", ""));
    }

    function test_hooksRejectNonEASCaller() public {
        Attestation memory a;
        a.attester = publisher;
        vm.expectRevert(SafetyResolver.NotEAS.selector);
        resolver.attest(a);

        vm.expectRevert(SafetyResolver.NotEAS.selector);
        resolver.revoke(a);
    }

    // ------------------------------------------------------------------
    // revocation
    // ------------------------------------------------------------------

    function test_revoke_clearsRiskAndFallsThrough() public {
        _attestGlobalApprove();
        bytes32 chainUid = _attest(
            publisher,
            _encode(
                GIWA,
                L2_TO_L1_MESSAGE_PASSER,
                APPROVE,
                SafetyResolver.Risk.Safe,
                unicode"GIWA L1 출금",
                "approve(address,uint256)",
                unicode"안전합니다."
            )
        );

        vm.prank(publisher);
        eas.revoke(RevocationRequest({schema: SCHEMA, data: RevocationRequestData({uid: chainUid, value: 0})}));

        // The specific rule is gone, so the lookup falls back to the global Danger rule
        // rather than dead-ending on a revoked entry.
        (,,, SafetyResolver.Risk risk, bool revoked) = resolver.explain(GIWA, L2_TO_L1_MESSAGE_PASSER, APPROVE);
        assertEq(uint8(risk), uint8(SafetyResolver.Risk.Danger));
        assertFalse(revoked);
        assertEq(resolver.chainRuleCount(), 0);
    }

    /// With no lower tier to fall back to, a revoked entry must never keep vouching.
    function test_revokedGlobalRule_becomesUnknown() public {
        bytes32 uid = _attestGlobalApprove();

        vm.prank(publisher);
        eas.revoke(RevocationRequest({schema: SCHEMA, data: RevocationRequestData({uid: uid, value: 0})}));

        (,,, SafetyResolver.Risk risk,) = resolver.explain(GIWA, address(0xFEED), APPROVE);
        assertEq(uint8(risk), uint8(SafetyResolver.Risk.Unknown));
        assertEq(resolver.globalRuleCount(), 0);
    }

    /// Revoking an entry that was already superseded must not unindex its replacement.
    function test_revokingSupersededEntry_leavesReplacementIntact() public {
        bytes32 first = _attest(
            publisher,
            _encode(GIWA, L2_TO_L1_MESSAGE_PASSER, INITIATE_WITHDRAWAL, SafetyResolver.Risk.Safe, "v1", "s", "t")
        );
        bytes32 second = _attest(
            publisher,
            _encode(GIWA, L2_TO_L1_MESSAGE_PASSER, INITIATE_WITHDRAWAL, SafetyResolver.Risk.Caution, "v2", "s", "t")
        );
        assertEq(resolver.uidFor(GIWA, L2_TO_L1_MESSAGE_PASSER, INITIATE_WITHDRAWAL), second);

        vm.prank(publisher);
        eas.revoke(RevocationRequest({schema: SCHEMA, data: RevocationRequestData({uid: first, value: 0})}));

        (string memory label,,, SafetyResolver.Risk risk,) =
            resolver.explain(GIWA, L2_TO_L1_MESSAGE_PASSER, INITIATE_WITHDRAWAL);
        assertEq(label, "v2");
        assertEq(uint8(risk), uint8(SafetyResolver.Risk.Caution));
        assertEq(resolver.uidFor(GIWA, L2_TO_L1_MESSAGE_PASSER, INITIATE_WITHDRAWAL), second);
    }

    // ------------------------------------------------------------------
    // counts
    // ------------------------------------------------------------------

    function test_reAttestingSameKey_doesNotDoubleCount() public {
        _attestGlobalApprove();
        _attestGlobalApprove();
        assertEq(resolver.globalRuleCount(), 1);
    }

    function test_isPayable_isFalse() public view {
        assertFalse(resolver.isPayable());
    }
}
