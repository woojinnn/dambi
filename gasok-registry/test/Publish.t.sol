// SPDX-License-Identifier: Apache-2.0
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {Publish} from "../script/Publish.s.sol";
import {AttestationRequestData} from "../src/eas/IEAS.sol";
import {SafetyResolver} from "../src/SafetyResolver.sol";

/// @dev Proves data/entries.json actually encodes to what the resolver will decode,
///      before any of it is paid for on-chain. A mismatch between the publish script's
///      encoding and SafetyResolver._decode() would put 20 unreadable entries on a public
///      ledger, so this runs against the real file rather than a fixture.
contract PublishTest is Test {
    Publish internal publisher;
    string internal json;

    function setUp() public {
        publisher = new Publish();
        json = vm.readFile("data/entries.json");
    }

    function _decode(bytes memory data)
        internal
        pure
        returns (uint256, address, bytes4, uint8, string memory, string memory, string memory)
    {
        return abi.decode(data, (uint256, address, bytes4, uint8, string, string, string));
    }

    function test_globalEntries_encodeAsGlobalRules() public view {
        AttestationRequestData[] memory out = publisher.buildGlobal(json);
        assertEq(out.length, 10, "expected 10 unique global selectors");

        for (uint256 i; i < out.length; ++i) {
            (uint256 chainId, address target, bytes4 selector, uint8 risk,, string memory sig, string memory text) =
                _decode(out[i].data);

            // address(0) is what makes the resolver key these by selector alone.
            assertEq(target, address(0), "global rule must have no target");
            assertEq(chainId, 0);
            assertEq(selector, bytes4(keccak256(bytes(sig))), "selector must derive from its signature");
            assertTrue(risk <= uint8(SafetyResolver.Risk.Danger), "risk out of range");
            assertGt(bytes(text).length, 0, "every entry needs a plain-language description");
            assertTrue(out[i].revocable, "entries must stay retractable");
        }
    }

    function test_chainEntries_targetGiwaPredeploys() public view {
        AttestationRequestData[] memory out = publisher.buildChain(json);
        assertEq(out.length, 10, "expected 10 GIWA system-contract entries");

        for (uint256 i; i < out.length; ++i) {
            (uint256 chainId, address target, bytes4 selector, uint8 risk, string memory label, string memory sig,) =
                _decode(out[i].data);

            assertEq(chainId, 91342, "chain entries must be scoped to GIWA");
            assertTrue(target != address(0), "chain rule needs a target");
            assertEq(selector, bytes4(keccak256(bytes(sig))));
            assertTrue(risk <= uint8(SafetyResolver.Risk.Danger));
            assertGt(bytes(label).length, 0, "chain entries carry a human label");
        }
    }

    /// The withdraw-to-someone-else variants hand funds to an address the signer typed in,
    /// which is the drainer pattern the registry exists to flag. If these ever drop below
    /// Danger the registry is actively misleading, so pin them.
    function test_withdrawToVariants_areDanger() public view {
        AttestationRequestData[] memory out = publisher.buildChain(json);

        bytes4[3] memory toVariants = [
            bytes4(keccak256("withdrawTo(address,address,uint256,uint32,bytes)")),
            bytes4(keccak256("bridgeETHTo(address,uint32,bytes)")),
            bytes4(keccak256("bridgeERC20To(address,address,address,uint256,uint32,bytes)"))
        ];

        for (uint256 v; v < toVariants.length; ++v) {
            bool found;
            for (uint256 i; i < out.length; ++i) {
                (,, bytes4 selector, uint8 risk,,,) = _decode(out[i].data);
                if (selector == toVariants[v]) {
                    assertEq(risk, uint8(SafetyResolver.Risk.Danger), "recipient-redirecting call must be Danger");
                    found = true;
                }
            }
            assertTrue(found, "expected variant missing from entries.json");
        }
    }

    /// The GIWA WETH entries deliberately duplicate selectors that also exist as global
    /// rules. That is the point — it exercises the chain-over-global priority so an unwrap
    /// on the WETH predeploy reads as a WETH unwrap, not as a generic withdraw.
    function test_wethEntries_overlapGlobalSelectorsOnPurpose() public view {
        AttestationRequestData[] memory globals = publisher.buildGlobal(json);
        AttestationRequestData[] memory chains = publisher.buildChain(json);

        bytes4 unwrap = bytes4(keccak256("withdraw(uint256)"));

        bool inGlobal;
        for (uint256 i; i < globals.length; ++i) {
            (,, bytes4 s,,,,) = _decode(globals[i].data);
            if (s == unwrap) inGlobal = true;
        }

        bool inChain;
        for (uint256 i; i < chains.length; ++i) {
            (, address target, bytes4 s,, string memory label,,) = _decode(chains[i].data);
            if (s == unwrap) {
                assertEq(target, 0x4200000000000000000000000000000000000006, "unwrap override must be the WETH predeploy");
                assertEq(label, unicode"GIWA WETH");
                inChain = true;
            }
        }

        assertTrue(inGlobal && inChain, "withdraw(uint256) should exist in both tiers");
    }
}
