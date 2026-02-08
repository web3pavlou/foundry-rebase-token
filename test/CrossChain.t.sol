//SPDX-License-Identifier:MIT

pragma solidity ^0.8.28;

import {Test, console} from "forge-std/Test.sol";
import {RebaseToken} from "../src/RebaseToken.sol";
import {Vault} from "../src/Vault.sol";
import {RebaseTokenPool} from "../src/RebaseTokenPool.sol";
import {IRebaseToken} from "../src/interfaces/IRebaseToken.sol";
import {CCIPLocalSimulatorFork, Register} from "@chainlink/local/src/ccip/CCIPLocalSimulatorFork.sol";
import {IERC20} from "@openzeppelin/contracts@4.8.3/token/ERC20/IERC20.sol";
import {
    RegistryModuleOwnerCustom
} from "@chainlink/contracts-ccip/contracts/tokenAdminRegistry/RegistryModuleOwnerCustom.sol";
import {TokenAdminRegistry} from "@chainlink/contracts-ccip/contracts/tokenAdminRegistry/TokenAdminRegistry.sol";
import {TokenPool} from "@chainlink/contracts-ccip/contracts/pools/TokenPool.sol";
import {RateLimiter} from "@chainlink/contracts-ccip/contracts/libraries/RateLimiter.sol";
import {Client} from "@chainlink/contracts-ccip/contracts/libraries/Client.sol";
import {IRouterClient} from "@chainlink/contracts-ccip/contracts/interfaces/IRouterClient.sol";

contract CrossChainTest is Test {
    address owner = makeAddr("owner");
    address user = makeAddr("user");
    uint8 constant LOCAL_TOKEN_DECIMALS = 18;
    uint256 constant SEND_VALUE = 1e5;

    uint256 sepoliaFork;
    uint256 arbSepoliaFork;

    CCIPLocalSimulatorFork ccipLocalSimulatorFork;

    RebaseToken sepoliaToken;
    RebaseToken arbSepoliaToken;

    Vault vault;
    RebaseTokenPool sepoliaPool;
    RebaseTokenPool arbSepoliaPool;

    Register.NetworkDetails sepoliaNetworkDetails;
    Register.NetworkDetails arbSepoliaNetworkDetails;

    function setUp() public {
        string memory sepoliaUrl = vm.envOr("SEPOLIA_RPC_URL", string(""));
        string memory arbUrl = vm.envOr("ARB_SEPOLIA_RPC_URL", string(""));

        if (bytes(sepoliaUrl).length == 0 || bytes(arbUrl).length == 0) {
            console.log("Skipping CrossChain fork tests: missing RPC env vars");
            vm.skip(true);
        }
        sepoliaFork = vm.createSelectFork(sepoliaUrl);
        arbSepoliaFork = vm.createFork(arbUrl);

        ccipLocalSimulatorFork = new CCIPLocalSimulatorFork();
        vm.makePersistent(address(ccipLocalSimulatorFork));

        //deploy and config on sepolia
        sepoliaNetworkDetails = ccipLocalSimulatorFork.getNetworkDetails(block.chainid);
        vm.startPrank(owner);
        sepoliaToken = new RebaseToken();
        vault = new Vault(IRebaseToken(address(sepoliaToken)));
        sepoliaPool = new RebaseTokenPool(
            IERC20(address(sepoliaToken)),
            LOCAL_TOKEN_DECIMALS,
            new address[](0),
            sepoliaNetworkDetails.rmnProxyAddress,
            sepoliaNetworkDetails.routerAddress
        );
        sepoliaToken.grantMintAndBurnRole(address(vault));
        sepoliaToken.grantMintAndBurnRole(address(sepoliaPool));
        RegistryModuleOwnerCustom(sepoliaNetworkDetails.registryModuleOwnerCustomAddress)
            .registerAdminViaOwner(address(sepoliaToken));
        TokenAdminRegistry(sepoliaNetworkDetails.tokenAdminRegistryAddress).acceptAdminRole(address(sepoliaToken));
        TokenAdminRegistry(sepoliaNetworkDetails.tokenAdminRegistryAddress)
            .setPool(address(sepoliaToken), address(sepoliaPool));
        vm.stopPrank();

        //deploy and config on arb-sepolia
        vm.selectFork(arbSepoliaFork);
        arbSepoliaNetworkDetails = ccipLocalSimulatorFork.getNetworkDetails(block.chainid);
        vm.startPrank(owner);
        arbSepoliaToken = new RebaseToken();
        arbSepoliaPool = new RebaseTokenPool(
            IERC20(address(arbSepoliaToken)),
            LOCAL_TOKEN_DECIMALS,
            new address[](0),
            arbSepoliaNetworkDetails.rmnProxyAddress,
            arbSepoliaNetworkDetails.routerAddress
        );
        arbSepoliaToken.grantMintAndBurnRole(address(arbSepoliaPool));
        RegistryModuleOwnerCustom(arbSepoliaNetworkDetails.registryModuleOwnerCustomAddress)
            .registerAdminViaOwner(address(arbSepoliaToken));
        TokenAdminRegistry(arbSepoliaNetworkDetails.tokenAdminRegistryAddress).acceptAdminRole(address(arbSepoliaToken));
        TokenAdminRegistry(arbSepoliaNetworkDetails.tokenAdminRegistryAddress)
            .setPool(address(arbSepoliaToken), address(arbSepoliaPool));
        vm.stopPrank();
        configureTokenPool(
            sepoliaFork,
            address(sepoliaPool),
            arbSepoliaNetworkDetails.chainSelector,
            address(arbSepoliaPool),
            address(arbSepoliaToken)
        );
        configureTokenPool(
            arbSepoliaFork,
            address(arbSepoliaPool),
            sepoliaNetworkDetails.chainSelector,
            address(sepoliaPool),
            address(sepoliaToken)
        );
    }

    function configureTokenPool(
        uint256 fork,
        address localPool,
        uint64 remoteChainSelector,
        address remotePool,
        address remoteTokenAddress
    ) public {
        vm.selectFork(fork);
        vm.prank(owner);
        bytes[] memory remotePoolAddresses = new bytes[](1);
        remotePoolAddresses[0] = abi.encode(remotePool);
        TokenPool.ChainUpdate[] memory chainsToAdd = new TokenPool.ChainUpdate[](1);
        chainsToAdd[0] = TokenPool.ChainUpdate({
            remoteChainSelector: remoteChainSelector,
            remotePoolAddresses: remotePoolAddresses,
            remoteTokenAddress: abi.encode(remoteTokenAddress),
            outboundRateLimiterConfig: RateLimiter.Config({isEnabled: false, capacity: 0, rate: 0}),
            inboundRateLimiterConfig: RateLimiter.Config({isEnabled: false, capacity: 0, rate: 0})
        });
        TokenPool(localPool).applyChainUpdates(new uint64[](0), chainsToAdd);
    }

    function bridgeTokens(
        uint256 amountToBridge,
        uint256 localFork,
        uint256 remoteFork,
        Register.NetworkDetails memory localNetworkDetails,
        Register.NetworkDetails memory remoteNetworkDetails,
        RebaseToken localToken,
        RebaseToken remoteToken
    ) public {
        // Create the message to send tokens cross-chain
        vm.selectFork(localFork);
        vm.startPrank(user);
        Client.EVMTokenAmount[] memory tokenToSendDetails = new Client.EVMTokenAmount[](1);
        Client.EVMTokenAmount memory tokenAmount =
            Client.EVMTokenAmount({token: address(localToken), amount: amountToBridge});
        tokenToSendDetails[0] = tokenAmount;
        // Approve the router to burn tokens on user's behalf
        IERC20(address(localToken)).approve(localNetworkDetails.routerAddress, amountToBridge);

        Client.EVM2AnyMessage memory message = Client.EVM2AnyMessage({
            receiver: abi.encode(user), // abi.encode(receiver address) for dest EVM chains.
            data: "", // Data payload(empty).
            tokenAmounts: tokenToSendDetails, // Token transfers - this needs to be of type EVMTokenAmount[] as you could send multiple tokens
            feeToken: localNetworkDetails.linkAddress, // Address of feeToken.
            extraArgs: "" // Populate this with _argsToBytes(EVMExtraArgsV2).
        });
        // Get and approve the fees
        vm.stopPrank();

        // Give the user the fee amount of LINK
        ccipLocalSimulatorFork.requestLinkFromFaucet(
            user, IRouterClient(localNetworkDetails.routerAddress).getFee(remoteNetworkDetails.chainSelector, message)
        );
        vm.startPrank(user);
        IERC20(localNetworkDetails.linkAddress)
            .approve(
                localNetworkDetails.routerAddress,
                IRouterClient(localNetworkDetails.routerAddress).getFee(remoteNetworkDetails.chainSelector, message)
            ); // Approve the fee

        uint256 balanceBeforeBridge = IERC20(address(localToken)).balanceOf(user);
        console.log("Local balance before bridge: %d", balanceBeforeBridge);

        IRouterClient(localNetworkDetails.routerAddress).ccipSend(remoteNetworkDetails.chainSelector, message); // Send the message

        uint256 sourceBalanceAfterBridge = IERC20(address(localToken)).balanceOf(user);
        console.log("Local balance after bridge: %d", sourceBalanceAfterBridge);
        assertEq(sourceBalanceAfterBridge, balanceBeforeBridge - amountToBridge);

        vm.selectFork(remoteFork);
        vm.warp(block.timestamp + 900);

        uint256 initialArbBalance = IERC20(address(remoteToken)).balanceOf(user);
        console.log("Remote balance before bridge: %d", initialArbBalance);
        vm.selectFork(localFork); // In this version of chainlink-local, it assumes you are currently on the local fork before calling switchChainAndRouteMessage
        ccipLocalSimulatorFork.switchChainAndRouteMessage(remoteFork);
        console.log("Remote user interest rate: %d", remoteToken.getUserInterestRate(user));

        uint256 destBalance = IERC20(address(remoteToken)).balanceOf(user);
        console.log("Remote balance after bridge: %d", destBalance);
        assertEq(destBalance, initialArbBalance + amountToBridge);
    }

    function bridgeTokensAndAssertUserRate(
        uint256 amountToBridge,
        uint256 localFork,
        uint256 remoteFork,
        Register.NetworkDetails memory localNetworkDetails,
        Register.NetworkDetails memory remoteNetworkDetails,
        RebaseToken localToken,
        RebaseToken remoteToken,
        uint256 expectedUserRate
    ) public {
        vm.selectFork(localFork);
        vm.startPrank(user);

        Client.EVMTokenAmount[] memory tokenToSendDetails = new Client.EVMTokenAmount[](1);

        IERC20(address(localToken)).approve(localNetworkDetails.routerAddress, amountToBridge);

        tokenToSendDetails[0] = Client.EVMTokenAmount({token: address(localToken), amount: amountToBridge});

        Client.EVM2AnyMessage memory message = Client.EVM2AnyMessage({
            receiver: abi.encode(user),
            data: "",
            tokenAmounts: tokenToSendDetails,
            feeToken: localNetworkDetails.linkAddress,
            extraArgs: ""
        });

        uint256 fee =
            IRouterClient(localNetworkDetails.routerAddress).getFee(remoteNetworkDetails.chainSelector, message);

        vm.stopPrank();

        // fund user with LINK for fees
        ccipLocalSimulatorFork.requestLinkFromFaucet(user, fee);

        vm.startPrank(user);
        IERC20(localNetworkDetails.linkAddress).approve(localNetworkDetails.routerAddress, fee);

        uint256 balanceBefore = IERC20(address(localToken)).balanceOf(user);
        IRouterClient(localNetworkDetails.routerAddress).ccipSend(remoteNetworkDetails.chainSelector, message);
        uint256 balanceAfter = IERC20(address(localToken)).balanceOf(user);
        assertEq(balanceAfter, balanceBefore - amountToBridge);

        // route message
        vm.selectFork(remoteFork);
        vm.warp(block.timestamp + 900);

        vm.selectFork(localFork);
        ccipLocalSimulatorFork.switchChainAndRouteMessage(remoteFork);

        // assert destination state
        vm.selectFork(remoteFork);

        uint256 destRate = remoteToken.getUserInterestRate(user);
        assertEq(destRate, expectedUserRate, "bridged userInterestRate mismatch");

        assertEq(IERC20(address(remoteToken)).balanceOf(user), amountToBridge, "dest balance mismatch");
    }

    function testBridgeAllTokens() public {
        vm.selectFork(sepoliaFork);
        vm.deal(user, SEND_VALUE);
        vm.startPrank(user);
        Vault(payable(address(vault))).deposit{value: SEND_VALUE}();
        console.log("Bridging %d tokens", SEND_VALUE);
        uint256 startBalance = IERC20(address(sepoliaToken)).balanceOf(user);
        assertEq(startBalance, SEND_VALUE);
        vm.stopPrank();
        assertEq(sepoliaToken.balanceOf(user), SEND_VALUE);
        bridgeTokens(
            SEND_VALUE,
            sepoliaFork,
            arbSepoliaFork,
            sepoliaNetworkDetails,
            arbSepoliaNetworkDetails,
            sepoliaToken,
            arbSepoliaToken
        );
    }

    function testUserInterestRateBridgesSepoliaToArbSepolia() public {
        // 1) Make the two chains have different GLOBAL rates,
        //    so we can prove the destination user rate came from sourcePoolData.
        uint256 sepoliaRate = 4e10;
        uint256 arbGlobalRate = 1e10;

        vm.selectFork(sepoliaFork);
        vm.prank(owner);
        sepoliaToken.setInterestRate(sepoliaRate);

        vm.selectFork(arbSepoliaFork);
        vm.prank(owner);
        arbSepoliaToken.setInterestRate(arbGlobalRate);

        // 2) Mint on Sepolia via Vault (this should set user's per-user rate on Sepolia)
        vm.selectFork(sepoliaFork);
        vm.deal(user, SEND_VALUE);
        vm.prank(user);
        Vault(payable(address(vault))).deposit{value: SEND_VALUE}();

        uint256 expectedUserRate = sepoliaToken.getUserInterestRate(user);
        assertEq(expectedUserRate, sepoliaRate, "source user rate not set as expected");

        // 3) Bridge Sepolia -> Arb, assert per-user rate arrived correctly
        bridgeTokensAndAssertUserRate(
            SEND_VALUE,
            sepoliaFork,
            arbSepoliaFork,
            sepoliaNetworkDetails,
            arbSepoliaNetworkDetails,
            sepoliaToken,
            arbSepoliaToken,
            expectedUserRate
        );

        // 4) Extra sanity: destination user rate should NOT equal destination global rate (in this test)
        vm.selectFork(arbSepoliaFork);
        assertEq(arbSepoliaToken.getUserInterestRate(user), expectedUserRate);
        assertEq(arbSepoliaToken.getInterestRate(), arbGlobalRate);
        assertTrue(arbSepoliaToken.getUserInterestRate(user) != arbSepoliaToken.getInterestRate());
    }

    function testBridgeAllTokensBack() public {
        // NOTE: Pools are already configured in setUp(). Re-configuring here would revert (ChainAlreadyExists).

        // Source chain (Sepolia)
        vm.selectFork(sepoliaFork);

        vm.deal(user, SEND_VALUE);
        vm.startPrank(user);
        Vault(payable(address(vault))).deposit{value: SEND_VALUE}();

        uint256 startBalance = IERC20(address(sepoliaToken)).balanceOf(user);
        assertEq(startBalance, SEND_VALUE);
        vm.stopPrank();

        // Bridge Sepolia -> ArbSepolia (TOKEN -> TOKEN)
        bridgeTokens(
            SEND_VALUE,
            sepoliaFork,
            arbSepoliaFork,
            sepoliaNetworkDetails,
            arbSepoliaNetworkDetails,
            sepoliaToken,
            arbSepoliaToken
        );

        // Wait 1 hour on destination chain (ArbSepolia)
        vm.selectFork(arbSepoliaFork);
        vm.warp(block.timestamp + 3600);

        uint256 amountToBridgeBack = IERC20(address(arbSepoliaToken)).balanceOf(user);
        console.log("Amount bridging back %d tokens ", amountToBridgeBack);

        // Bridge back ArbSepolia -> Sepolia (TOKEN -> TOKEN)
        bridgeTokens(
            amountToBridgeBack,
            arbSepoliaFork,
            sepoliaFork,
            arbSepoliaNetworkDetails,
            sepoliaNetworkDetails,
            arbSepoliaToken,
            sepoliaToken
        );
    }

    function testBridgeTwice() public {
        // NOTE: Pools are already configured in setUp(). Re-configuring here would revert (ChainAlreadyExists).

        // Source chain (Sepolia)
        vm.selectFork(sepoliaFork);

        vm.deal(user, SEND_VALUE);
        vm.startPrank(user);
        Vault(payable(address(vault))).deposit{value: SEND_VALUE}();

        uint256 startBalance = IERC20(address(sepoliaToken)).balanceOf(user);
        assertEq(startBalance, SEND_VALUE);
        vm.stopPrank();

        // 1) Bridge half Sepolia -> ArbSepolia
        console.log("Bridging %d tokens (first bridging event)", SEND_VALUE / 2);
        bridgeTokens(
            SEND_VALUE / 2,
            sepoliaFork,
            arbSepoliaFork,
            sepoliaNetworkDetails,
            arbSepoliaNetworkDetails,
            sepoliaToken,
            arbSepoliaToken
        );

        // 2) Wait 1 hour on Sepolia so remaining tokens accrue interest (if your token model updates on interaction)
        vm.selectFork(sepoliaFork);
        vm.warp(block.timestamp + 3600);

        uint256 remainingSourceBalance = IERC20(address(sepoliaToken)).balanceOf(user);

        console.log("Bridging %d tokens (second bridging event)", remainingSourceBalance);
        bridgeTokens(
            remainingSourceBalance,
            sepoliaFork,
            arbSepoliaFork,
            sepoliaNetworkDetails,
            arbSepoliaNetworkDetails,
            sepoliaToken,
            arbSepoliaToken
        );

        // 3) Wait 1 hour on ArbSepolia then bridge everything back
        vm.selectFork(arbSepoliaFork);
        vm.warp(block.timestamp + 3600);

        uint256 destBalance = IERC20(address(arbSepoliaToken)).balanceOf(user);
        console.log("Amount bridging back %d tokens ", destBalance);

        bridgeTokens(
            destBalance,
            arbSepoliaFork,
            sepoliaFork,
            arbSepoliaNetworkDetails,
            sepoliaNetworkDetails,
            arbSepoliaToken,
            sepoliaToken
        );
    }
}
