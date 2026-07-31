// SPDX-License-Identifier: Apache-2.0
pragma solidity ^0.8.24;

import {Script, console2} from "forge-std/Script.sol";
import {AttestationRequestData, IEAS, MultiAttestationRequest} from "../src/eas/IEAS.sol";

/// @dev Field order matters: `vm.parseJson` emits struct members sorted alphabetically by
///      JSON key, so these must stay in alphabetical order to decode correctly.
struct GlobalEntry {
    string plainText;
    uint256 risk;
    bytes selector; // declared in the JSON for review; the script re-derives it below
    string signature;
    string source;
}

struct ChainEntry {
    uint256 chainId;
    string label;
    string plainText;
    uint256 risk;
    bytes selector;
    string signature;
    string source;
    address target;
}

/// @notice Publishes data/entries.json to EAS in two batched transactions.
///
///   SCHEMA_UID=0x… PRIVATE_KEY=0x… forge script script/Publish.s.sol \
///     --rpc-url giwa_sepolia --broadcast
///
/// Selectors are re-derived here from the canonical signature rather than taken from the
/// JSON's `selector` field. scripts/verify-entries.sh already checks that the two agree,
/// so deriving independently means a typo in that field cannot reach the chain — it would
/// have to be wrong in the signature itself, which is the part a reviewer can read.
contract Publish is Script {
    IEAS internal constant EAS = IEAS(0x4200000000000000000000000000000000000021);

    /// @dev Which slice to publish. Publishing all 20 in one transaction makes forge's
    ///      fork simulation read enough EAS storage to trip the public RPC's rate limit
    ///      (HTTP 429), so the run is splittable:
    ///
    ///        TIER=global  — the 10 selector-only rules
    ///        TIER=chain   — the 10 GIWA system-contract rules
    ///        TIER=all     — both, one transaction (default; needs a permissive RPC)
    ///
    ///      Re-running a tier is harmless: the resolver overwrites the index entry for a
    ///      key it already has and `globalRuleCount`/`chainRuleCount` do not double-count.
    function run() external {
        uint256 pk = vm.envUint("PRIVATE_KEY");
        bytes32 schemaUid = vm.envBytes32("SCHEMA_UID");
        string memory tier = vm.envOr("TIER", string("all"));

        string memory json = vm.readFile("data/entries.json");
        bool wantGlobal = _eq(tier, "all") || _eq(tier, "global");
        bool wantChain = _eq(tier, "all") || _eq(tier, "chain");
        require(wantGlobal || wantChain, "TIER must be global | chain | all");

        MultiAttestationRequest[] memory reqs =
            new MultiAttestationRequest[]((wantGlobal ? 1 : 0) + (wantChain ? 1 : 0));
        uint256 n;

        if (wantGlobal) {
            AttestationRequestData[] memory globals = buildGlobal(json);
            console2.log("global entries:", globals.length);
            reqs[n++] = MultiAttestationRequest({schema: schemaUid, data: globals});
        }
        if (wantChain) {
            AttestationRequestData[] memory chains = buildChain(json);
            console2.log("chain  entries:", chains.length);
            reqs[n++] = MultiAttestationRequest({schema: schemaUid, data: chains});
        }

        vm.startBroadcast(pk);
        bytes32[] memory uids = EAS.multiAttest(reqs);
        vm.stopBroadcast();

        console2.log("attestations issued:", uids.length);
    }

    function _eq(string memory a, string memory b) private pure returns (bool) {
        return keccak256(bytes(a)) == keccak256(bytes(b));
    }

    // ------------------------------------------------------------------

    function buildGlobal(string memory json) public pure returns (AttestationRequestData[] memory out) {
        GlobalEntry[] memory entries = abi.decode(vm.parseJson(json, ".global"), (GlobalEntry[]));

        out = new AttestationRequestData[](entries.length);
        for (uint256 i; i < entries.length; ++i) {
            GlobalEntry memory e = entries[i];
            // chainId 0 + target address(0) is the marker the resolver reads as "global
            // rule — key this by selector alone, on every chain and every address".
            out[i] = _request(
                abi.encode(
                    uint256(0), address(0), _selector(e.signature), uint8(e.risk), "", e.signature, e.plainText
                )
            );
        }
    }

    function buildChain(string memory json) public pure returns (AttestationRequestData[] memory out) {
        ChainEntry[] memory entries = abi.decode(vm.parseJson(json, ".chain"), (ChainEntry[]));

        out = new AttestationRequestData[](entries.length);
        for (uint256 i; i < entries.length; ++i) {
            ChainEntry memory e = entries[i];
            out[i] = _request(
                abi.encode(
                    e.chainId, e.target, _selector(e.signature), uint8(e.risk), e.label, e.signature, e.plainText
                )
            );
        }
    }

    function _request(bytes memory data) private pure returns (AttestationRequestData memory) {
        return AttestationRequestData({
            recipient: address(0), // the label describes a contract call, not a person
            expirationTime: 0, // never expires; retract with EAS revoke() instead
            revocable: true,
            refUID: bytes32(0),
            data: data,
            value: 0
        });
    }

    function _selector(string memory signature) private pure returns (bytes4) {
        return bytes4(keccak256(bytes(signature)));
    }
}
