// SPDX-License-Identifier: Apache-2.0
pragma solidity ^0.8.24;

import {Script, console2} from "forge-std/Script.sol";
import {SafetyResolver} from "../src/SafetyResolver.sol";
import {IEAS, ISchemaRegistry} from "../src/eas/IEAS.sol";

/// @notice Deploys the resolver and registers the schema against it on GIWA.
///
///   forge script script/Deploy.s.sol --rpc-url giwa_sepolia --broadcast
///
/// Two steps, in this order — the schema has to name the resolver at registration time,
/// so the resolver must exist first. Both addresses are printed at the end; the schema
/// UID is what Publish.s.sol needs.
contract Deploy is Script {
    // GIWA-native predeploys. Verified on the explorer:
    //   EAS            v1.4.1-beta.3
    //   SchemaRegistry v1.3.1-beta.2   (EAS.getSchemaRegistry() returns this address)
    IEAS internal constant EAS = IEAS(0x4200000000000000000000000000000000000021);
    ISchemaRegistry internal constant SCHEMA_REGISTRY =
        ISchemaRegistry(0x4200000000000000000000000000000000000020);

    /// Field order here is the ABI encoding the resolver decodes. Changing it without
    /// changing SafetyResolver._decode() would silently corrupt every entry.
    string internal constant SCHEMA =
        "uint256 chainId,address target,bytes4 selector,uint8 risk,string label,string signature,string plainText";

    function run() external {
        uint256 pk = vm.envUint("PRIVATE_KEY");
        address publisher = vm.addr(pk);

        vm.startBroadcast(pk);

        SafetyResolver resolver = new SafetyResolver(EAS, publisher);

        // revocable: true — revocation is the whole point. A bad label has to be
        // retractable in one transaction rather than waiting on a client release.
        bytes32 schemaUid = SCHEMA_REGISTRY.register(SCHEMA, address(resolver), true);

        vm.stopBroadcast();

        console2.log("publisher      :", publisher);
        console2.log("SafetyResolver :", address(resolver));
        console2.log("schema UID     :", vm.toString(schemaUid));
        console2.log("");
        console2.log("Export these before running Publish.s.sol:");
        console2.log(string.concat("  export RESOLVER=", vm.toString(address(resolver))));
        console2.log(string.concat("  export SCHEMA_UID=", vm.toString(schemaUid)));
    }
}
