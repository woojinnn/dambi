// SPDX-License-Identifier: Apache-2.0
pragma solidity ^0.8.24;

import {Script, console2} from "forge-std/Script.sol";
import {AttestationRequestData, IEAS, MultiAttestationRequest} from "../src/eas/IEAS.sol";
import {Publish} from "./Publish.s.sol";

/// @notice Prints the `multiAttest` calldata so it can be sent with `cast send`.
///
/// `forge script --broadcast` fork-simulates the transaction first, which reads enough
/// EAS storage to trip GIWA's public RPC rate limit (HTTP 429) before it ever broadcasts.
/// This path builds the same calldata entirely offline — no RPC at all — leaving `cast
/// send` to make exactly two calls (estimateGas + sendRawTransaction).
///
///   SCHEMA_UID=0x… forge script script/PrintCalldata.s.sol
///
/// then, for each printed blob:
///
///   cast send 0x4200000000000000000000000000000000000021 <CALLDATA> \
///     --private-key $PRIVATE_KEY --rpc-url https://sepolia-rpc.giwa.io
contract PrintCalldata is Script {
    address internal constant EAS_ADDR = 0x4200000000000000000000000000000000000021;

    function run() external {
        bytes32 schemaUid = vm.envBytes32("SCHEMA_UID");
        string memory json = vm.readFile("data/entries.json");

        Publish p = new Publish();

        _emit("GLOBAL (10 rules, selector-only)", schemaUid, p.buildGlobal(json));
        _emit("CHAIN  (10 rules, GIWA system contracts)", schemaUid, p.buildChain(json));

        console2.log("");
        console2.log("Send each with:");
        console2.log("  cast send %s <CALLDATA> \\", vm.toString(EAS_ADDR));
        console2.log("    --private-key $PRIVATE_KEY --rpc-url https://sepolia-rpc.giwa.io");
    }

    function _emit(string memory name, bytes32 schemaUid, AttestationRequestData[] memory data) private pure {
        MultiAttestationRequest[] memory reqs = new MultiAttestationRequest[](1);
        reqs[0] = MultiAttestationRequest({schema: schemaUid, data: data});

        bytes memory calldata_ = abi.encodeCall(IEAS.multiAttest, (reqs));

        console2.log("");
        console2.log("==================================================");
        console2.log(name);
        console2.log("  entries :", data.length);
        console2.log("  bytes   :", calldata_.length);
        console2.log("--------------------------------------------------");
        console2.log(vm.toString(calldata_));
    }
}
