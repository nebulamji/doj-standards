// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Script, console2} from "forge-std/Script.sol";
import {ControlEpochResolverV1_2} from "../src/ControlEpochResolverV1_2.sol";

/// Deploys two Standard No. 1 v1.2 resolver instances on Robinhood Chain, mirroring the two v1.1 instances' lists
/// (0x841d… walks AccountV3; 0x8955… also walks IndenturedAccount), plus v1.2's Safe allowlists: the SafeProxy runtime
/// codes of 1.4.1 and 1.3.0 and the six canonical Safe singletons (all read from chain on 11-28). Stateless, no owner.
/// The key comes from the environment (DEPLOYER_KEY), never argv.
/// Simulate: forge script script/DeployControlEpochResolverV1_2.s.sol --fork-url $RPC
/// Broadcast: DEPLOYER_KEY=… forge script script/DeployControlEpochResolverV1_2.s.sol --rpc-url $RPC --broadcast
contract DeployControlEpochResolverV1_2 is Script {
    address constant ACCOUNT_REGISTRY = 0x000000006551c19487814612e58FE06813775758; // ERC-6551 registry
    address constant AGENT_REGISTRY = 0x8004A169FB4a3325136EB29fA0ceB6D2e539a432; // ERC-8004 identity registry
    address constant BINDER = 0x000000009d62675362a58911e3f32FEcf46F5E18; // ERC-8217 binder
    address constant ACCOUNT_V3 = 0x41C8f39463A868d3A88af00cd0fe7102F30E44eC; // Tokenbound AccountV3
    address constant INDENTURED = 0x3006Ca0832C3D2ebEe52357cFd831D34fdD1026B; // IndenturedAccount
    address constant GENESIS = 0xB3D33Af2cE8cE0792942B487E2213ac665DD83E2; // JazzCats Genesis (epoch source)

    function _safeLists() internal pure returns (bytes32[] memory proxies, address[] memory singletons) {
        proxies = new bytes32[](2);
        proxies[0] = 0xd7d408ebcd99b2b70be43e20253d6d92a8ea8fab29bd3be7f55b10032331fb4c; // SafeProxy 1.4.1
        proxies[1] = 0xb89c1b3bdf2cf8827818646bce9a8f6e372885f8c55e5c07acbd307cb133b000; // GnosisSafeProxy 1.3.0
        singletons = new address[](6);
        singletons[0] = 0x29fcB43b46531BcA003ddC8FCB67FFE91900C762; // SafeL2 1.4.1
        singletons[1] = 0x41675C099F32341bf84BFc5382aF534df5C7461a; // Safe 1.4.1
        singletons[2] = 0x3E5c63644E683549055b9Be8653de26E0B4CD36E; // GnosisSafeL2 1.3.0
        singletons[3] = 0xd9Db270c1B5E3Bd161E8c8503c55cEABeE709552; // GnosisSafe 1.3.0
        singletons[4] = 0xfb1bffC9d739B8D520DaF37dF666da4C687191EA; // GnosisSafeL2 1.3.0 (eip155)
        singletons[5] = 0x69f4D1788e39c87893C980c06EdF4b7f686e2938; // GnosisSafe 1.3.0 (eip155)
    }

    function run() external returns (ControlEpochResolverV1_2 accountV3, ControlEpochResolverV1_2 indentured) {
        (bytes32[] memory proxies, address[] memory singletons) = _safeLists();
        address[] memory sources = new address[](1);
        sources[0] = GENESIS;
        address[] memory a = new address[](1);
        a[0] = ACCOUNT_V3;
        address[] memory b = new address[](2);
        b[0] = ACCOUNT_V3;
        b[1] = INDENTURED;
        uint256 pk = vm.envOr("DEPLOYER_KEY", uint256(0));
        if (pk == 0) vm.startBroadcast();
        else vm.startBroadcast(pk);
        accountV3 = new ControlEpochResolverV1_2(ACCOUNT_REGISTRY, a, AGENT_REGISTRY, BINDER, sources, proxies, singletons);
        indentured = new ControlEpochResolverV1_2(ACCOUNT_REGISTRY, b, AGENT_REGISTRY, BINDER, sources, proxies, singletons);
        vm.stopBroadcast();
        console2.log("ControlEpochResolverV1_2 (AccountV3)", address(accountV3));
        console2.log("ControlEpochResolverV1_2 (AccountV3 + IndenturedAccount)", address(indentured));
    }
}
