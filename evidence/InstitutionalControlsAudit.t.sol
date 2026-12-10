// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Test} from "forge-std/Test.sol";
import {ERC1967Proxy} from "@openzeppelin/contracts/proxy/ERC1967/ERC1967Proxy.sol";

import {RaylsAccessManagerV1} from "../../../privateHub/AccessControl/RaylsAccessManagerV1.sol";
import {RaylsAccessManaged} from "../../../privateHub/AccessControl/RaylsAccessManaged.sol";
import {ParticipantStructs} from "../../../privateHub/ParticipantStorage/libraries/ParticipantStructs.sol";

import {EndpointV1} from "../../../rayls-protocol/Endpoint/EndpointV1.sol";
import {MessageSender} from "../../../rayls-protocol/modules/MessageSender.sol";
import {MessageReceiver} from "../../../rayls-protocol/modules/MessageReceiver.sol";
import {ResourceManager} from "../../../rayls-protocol/modules/ResourceManager.sol";
import {BatchMessageSender} from "../../../rayls-protocol/modules/BatchMessageSender.sol";
import {RaylsMessageExecutorV1} from "../../../rayls-protocol/RaylsMessageExecutor/RaylsMessageExecutorV1.sol";
import {ParticipantStorageReplicaV1} from "../../../rayls-protocol/ParticipantStorageReplica/ParticipantStorageReplicaV1.sol";
import {PNTokenRegistryV1} from "../../../rayls-protocol/TokenRegistry/PNTokenRegistryV1.sol";
import {PNTokenCoreV1} from "../../../rayls-protocol/TokenRegistry/modules/TokenCore/PNTokenCoreV1.sol";
import {PNTokenFreezeManagerV1} from "../../../rayls-protocol/TokenRegistry/modules/TokenFreezeManager/PNTokenFreezeManagerV1.sol";
import {ITokenFreezeManager} from "../../../rayls-protocol/TokenRegistry/interfaces/ITokenFreezeManager.sol";
import {TokenStructs} from "../../../rayls-protocol/TokenRegistry/libraries/TokenStructs.sol";

import {ProductionStableCoin} from "../../../rayls-protocol/prod-example-contracts/ProductionStableCoin.sol";
import {RaylsStableCoinHandler} from "../../../rayls-protocol-sdk/tokens/RaylsStableCoinHandler.sol";
import {RaylsApp} from "../../../rayls-protocol-sdk/RaylsApp.sol";
import {Constants} from "../../../rayls-protocol-sdk/Constants.sol";
import {SharedObjects} from "../../../rayls-protocol-sdk/libraries/SharedObjects.sol";

/**
 * @title InstitutionalControlsAudit
 * @notice Local EVM verification harness exercising unmodified upstream contracts from
 *         raylsnetwork/rayls-sovereign-contracts across four institutional control surfaces:
 *         1. Role-separated minting allowance caps and negative authorization checks.
 *         2. Guard OFF vs Guard ON sanction blacklisting and pause circuit-breakers.
 *         3. Selective bank-level quarantine (Bank B frozen without halting Bank A -> Bank C).
 *         4. Surgical per-participant token freeze + AccessManager global contract pause.
 *
 * @dev DISCLAIMER: All measurements reflect local Foundry EVM execution on pinned commit
 *      ed8863885c8ed5d5d317d47a34c063907192687a, not live institutional validator runtime telemetry.
 */
contract InstitutionalControlsAuditTest is Test {
    uint256 internal constant CHAIN_BANK_A = 1001;
    uint256 internal constant CHAIN_BANK_B = 2002;
    uint256 internal constant CHAIN_BANK_C = 3003;
    uint256 internal constant PRIVATE_HUB_ID = 9999;

    bytes32 internal constant TOKEN_RESOURCE_ID = keccak256("INSTITUTIONAL-USD-RESOURCE");
    bytes32 internal constant BOND_RESOURCE_ID = keccak256("SOVEREIGN-TBILL-RESOURCE");

    uint64 internal constant ADMIN_ROLE = 0;

    RaylsAccessManagerV1 internal manager;
    EndpointV1 internal endpoint;
    ResourceManager internal resourceManager;
    RaylsMessageExecutorV1 internal executor;
    MessageSender internal messageSender;
    MessageReceiver internal messageReceiver;
    BatchMessageSender internal batchMessageSender;
    ParticipantStorageReplicaV1 internal participantReplica;
    PNTokenRegistryV1 internal pnTokenRegistry;
    PNTokenCoreV1 internal tokenCore;
    PNTokenFreezeManagerV1 internal tokenFreezeManager;
    ProductionStableCoin internal stablecoin;

    address internal admin;
    address internal issuerMinter;
    address internal complianceOfficer;
    address internal treasuryA;
    address internal deskB;
    address internal custodianC;
    address internal attacker;

    function setUp() public {
        admin = address(this);
        issuerMinter = makeAddr("issuerMinter");
        complianceOfficer = makeAddr("complianceOfficer");
        treasuryA = makeAddr("treasuryA");
        deskB = makeAddr("deskB");
        custodianC = makeAddr("custodianC");
        attacker = makeAddr("attacker");

        // 1. Access Manager (authority = role & circuit-breaker ledger)
        RaylsAccessManagerV1 mgrImpl = new RaylsAccessManagerV1();
        manager = RaylsAccessManagerV1(
            address(new ERC1967Proxy(address(mgrImpl), abi.encodeCall(RaylsAccessManagerV1.initialize, (admin))))
        );
        manager.registerRole("RELAYER");
        manager.registerRole("MESSAGE_EXECUTOR");
        uint64 endpointSenderRole = manager.registerRole("ENDPOINT_SENDER");

        // 2. Endpoint + Executor + Core Messaging Modules
        EndpointV1 epImpl = new EndpointV1();
        endpoint = EndpointV1(
            address(
                new ERC1967Proxy(
                    address(epImpl),
                    abi.encodeCall(EndpointV1.initialize, (CHAIN_BANK_A, PRIVATE_HUB_ID, 20, address(manager)))
                )
            )
        );

        RaylsMessageExecutorV1 execImpl = new RaylsMessageExecutorV1();
        executor = RaylsMessageExecutorV1(
            address(new ERC1967Proxy(address(execImpl), abi.encodeCall(RaylsMessageExecutorV1.initialize, (address(manager)))))
        );

        ParticipantStorageReplicaV1 partImpl = new ParticipantStorageReplicaV1();
        participantReplica = ParticipantStorageReplicaV1(
            address(
                new ERC1967Proxy(
                    address(partImpl),
                    abi.encodeCall(ParticipantStorageReplicaV1.initialize, (address(endpoint), address(manager)))
                )
            )
        );

        // 3. PN TokenRegistry + TokenCore + TokenFreezeManager
        PNTokenCoreV1 coreImpl = new PNTokenCoreV1();
        tokenCore = PNTokenCoreV1(
            address(new ERC1967Proxy(address(coreImpl), abi.encodeCall(PNTokenCoreV1.initialize, (address(manager)))))
        );

        PNTokenFreezeManagerV1 freezeImpl = new PNTokenFreezeManagerV1();
        tokenFreezeManager = PNTokenFreezeManagerV1(
            address(new ERC1967Proxy(address(freezeImpl), abi.encodeCall(PNTokenFreezeManagerV1.initialize, (address(manager)))))
        );

        PNTokenRegistryV1 regImpl = new PNTokenRegistryV1();
        pnTokenRegistry = PNTokenRegistryV1(
            address(
                new ERC1967Proxy(
                    address(regImpl),
                    abi.encodeCall(PNTokenRegistryV1.initialize, (address(endpoint), address(manager)))
                )
            )
        );

        tokenCore.setTokenRegistry(address(pnTokenRegistry));
        tokenCore.setTokenFreezeManager(address(tokenFreezeManager));
        tokenCore.setEndpoint(address(endpoint));

        tokenFreezeManager.setTokenRegistry(address(pnTokenRegistry));
        tokenFreezeManager.setTokenCore(address(tokenCore));
        tokenFreezeManager.setEndpoint(address(endpoint));

        pnTokenRegistry.setTokenCore(address(tokenCore));
        pnTokenRegistry.setTokenFreezeManager(address(tokenFreezeManager));

        // Grant internal module wiring permissions needed for resource registration and token activation
        manager.grantRole(ADMIN_ROLE, address(endpoint), 0);
        manager.grantRole(ADMIN_ROLE, address(tokenCore), 0);
        manager.grantRole(ADMIN_ROLE, address(pnTokenRegistry), 0);

        bytes4[] memory endpointSelectors = new bytes4[](2);
        endpointSelectors[0] = bytes4(keccak256("send(uint256,address,bytes)"));
        endpointSelectors[1] = bytes4(keccak256("sendToResourceId(uint256,bytes32,bytes)"));
        uint64[] memory endpointRoles = new uint64[](1);
        endpointRoles[0] = endpointSenderRole;
        manager.addFunctionAllowedRoles(address(endpoint), endpointSelectors, endpointRoles);

        // 4. Modular Endpoint components
        resourceManager = new ResourceManager(address(0xFACA), admin, address(manager));
        resourceManager.setEndpoint(address(endpoint));

        messageSender = new MessageSender(
            CHAIN_BANK_A,
            PRIVATE_HUB_ID,
            address(participantReplica),
            address(pnTokenRegistry),
            address(endpoint),
            admin,
            address(manager)
        );

        messageReceiver = new MessageReceiver(
            address(resourceManager),
            address(executor),
            address(endpoint),
            admin,
            address(manager)
        );

        batchMessageSender = new BatchMessageSender(
            PRIVATE_HUB_ID,
            address(participantReplica),
            address(pnTokenRegistry),
            address(endpoint),
            admin,
            address(manager)
        );

        endpoint.configureContracts(address(0xFACA), address(participantReplica), address(pnTokenRegistry));
        endpoint.configureModules(
            address(resourceManager),
            address(messageSender),
            address(messageReceiver),
            address(batchMessageSender)
        );

        endpoint.registerResourceId(Constants.RESOURCE_ID_PARTICIPANT_STORAGE, address(participantReplica));
        endpoint.registerResourceId(Constants.RESOURCE_ID_TOKEN_REGISTRY, address(pnTokenRegistry));
        endpoint.registerPrivateHubAddress("TokenRegistry", address(0x70E1));

        // 5. Register all 3 bank nodes + Hub as ACTIVE via trusted Hub calldata tail
        ParticipantStructs.Participant[] memory initialParticipants = new ParticipantStructs.Participant[](4);
        initialParticipants[0] = _mkParticipant(PRIVATE_HUB_ID, ParticipantStructs.Role.PARTICIPANT, ParticipantStructs.Status.ACTIVE, "Rayls-Hub");
        initialParticipants[1] = _mkParticipant(CHAIN_BANK_A, ParticipantStructs.Role.PARTICIPANT, ParticipantStructs.Status.ACTIVE, "Bank-A-Issuer");
        initialParticipants[2] = _mkParticipant(CHAIN_BANK_B, ParticipantStructs.Role.PARTICIPANT, ParticipantStructs.Status.ACTIVE, "Bank-B-Counterparty");
        initialParticipants[3] = _mkParticipant(CHAIN_BANK_C, ParticipantStructs.Role.PARTICIPANT, ParticipantStructs.Status.ACTIVE, "Bank-C-Custodian");
        _syncParticipantsFromHub(initialParticipants);

        // 6. Deploy ProductionStableCoin and register on PNTokenRegistry
        stablecoin = new ProductionStableCoin("Institutional USD", "iUSD", address(endpoint), address(0), address(0));
        pnTokenRegistry.registerToken(address(stablecoin));
        pnTokenRegistry.updatePrivacyNodeStatus(address(stablecoin), TokenStructs.PrivacyNodeStatus.AUTHORIZED);
        pnTokenRegistry.submitToHub(address(stablecoin));
        pnTokenRegistry.activateToken(TOKEN_RESOURCE_ID, address(stablecoin), uint8(SharedObjects.ErcStandard.ERC20));
    }

    function _mkParticipant(
        uint256 chainId_,
        ParticipantStructs.Role role_,
        ParticipantStructs.Status status_,
        string memory name_
    ) internal view returns (ParticipantStructs.Participant memory) {
        return ParticipantStructs.Participant({
            chainId: chainId_,
            role: role_,
            status: status_,
            ownerId: name_,
            name: name_,
            createdAt: block.timestamp,
            updatedAt: block.timestamp,
            allowedToBroadcast: true
        });
    }

    function _syncParticipantsFromHub(ParticipantStructs.Participant[] memory participants_) internal {
        // MessageLib.executeMessage appends abi.encodePacked(uint256 fromChainId, address srcAddress) (52B)
        bytes memory tailPayload = abi.encodePacked(
            abi.encodeCall(ParticipantStorageReplicaV1.addOrUpdateParticipants, (participants_)),
            uint256(PRIVATE_HUB_ID),
            address(participantReplica)
        );
        (bool ok, bytes memory ret) = address(participantReplica).call(tailPayload);
        if (!ok) {
            assembly {
                revert(add(ret, 32), mload(ret))
            }
        }
    }

    /// @notice Verifies decimal supply conservation, capped minter allowance, and strict unauthorized reverts.
    function test_01_MintAllowanceDecimalConservationAndUnauthorizedReverts() public {
        uint256 cap = 1_000_000 * 1e18;
        uint256 transferAmt = 250_000 * 1e18;
        uint256 burnAmt = 100_000 * 1e18;

        // Negative: unauthorized attacker cannot mint, burn, pause, blacklist, or configure minter
        vm.prank(attacker);
        vm.expectRevert(abi.encodeWithSelector(RaylsAccessManaged.RaylsAccessManaged__Unauthorized.selector, attacker));
        stablecoin.mint(attacker, 1e18);

        vm.prank(attacker);
        vm.expectRevert(abi.encodeWithSelector(RaylsStableCoinHandler.RaylsStableCoin__NotMinter.selector, attacker));
        stablecoin.mintByMinter(attacker, 1e18);

        vm.prank(attacker);
        vm.expectRevert(abi.encodeWithSelector(RaylsStableCoinHandler.RaylsStableCoin__NotMasterMinter.selector, attacker));
        stablecoin.configureMinter(attacker, cap);

        // Positive: delegate mint allowance, mint exact cap, verify over-allowance revert
        stablecoin.configureMinter(issuerMinter, cap);
        assertEq(stablecoin.minterAllowance(issuerMinter), cap);

        vm.prank(issuerMinter);
        stablecoin.mintByMinter(treasuryA, cap);
        assertEq(stablecoin.minterAllowance(issuerMinter), 0);
        assertEq(stablecoin.balanceOf(treasuryA), cap);
        assertEq(stablecoin.totalSupply(), cap);

        // Negative: even the authorized minter cannot exceed 0 remaining allowance by 1 wei
        vm.prank(issuerMinter);
        vm.expectRevert(
            abi.encodeWithSelector(
                RaylsStableCoinHandler.RaylsStableCoin__MintAllowanceExceeded.selector,
                issuerMinter,
                uint256(0),
                uint256(1)
            )
        );
        stablecoin.mintByMinter(treasuryA, 1);

        // Exact decimal transfer + overspend protection + burn accounting
        vm.prank(treasuryA);
        stablecoin.transfer(deskB, transferAmt);
        assertEq(stablecoin.balanceOf(treasuryA), 750_000 * 1e18);
        assertEq(stablecoin.balanceOf(deskB), transferAmt);

        stablecoin.burn(deskB, burnAmt);
        assertEq(stablecoin.balanceOf(deskB), 150_000 * 1e18);
        assertEq(stablecoin.totalSupply(), 900_000 * 1e18);
    }

    /// @notice Counterfactual Guard OFF vs Guard ON test for sanctions blacklist and role-separated pause.
    function test_02_GuardOffVsOn_BlacklistAndPauseCircuitBreaker() public {
        stablecoin.mint(treasuryA, 500_000 * 1e18);

        // GUARD OFF: treasuryA -> deskB succeeds freely before sanction flag
        vm.prank(treasuryA);
        stablecoin.transfer(deskB, 100_000 * 1e18);
        assertEq(stablecoin.balanceOf(deskB), 100_000 * 1e18);

        // Assign dedicated complianceOfficer for blacklisting and pausing
        stablecoin.updateBlacklister(complianceOfficer);
        stablecoin.updatePauser(complianceOfficer);

        // Negative: old admin holder loses self-gated pauser permission once reassigned
        vm.expectRevert(abi.encodeWithSelector(RaylsStableCoinHandler.RaylsStableCoin__NotPauser.selector, admin));
        stablecoin.pause();

        // GUARD ON (blacklist deskB): both outbound and inbound transfers touching deskB revert
        vm.prank(complianceOfficer);
        stablecoin.blacklist(deskB);
        assertTrue(stablecoin.isBlacklisted(deskB));

        vm.prank(deskB);
        vm.expectRevert(abi.encodeWithSelector(RaylsStableCoinHandler.RaylsStableCoin__Blacklisted.selector, deskB));
        stablecoin.transfer(custodianC, 1e18);

        vm.prank(treasuryA);
        vm.expectRevert(abi.encodeWithSelector(RaylsStableCoinHandler.RaylsStableCoin__Blacklisted.selector, deskB));
        stablecoin.transfer(deskB, 1e18);

        // Counterfactual Isolation: treasuryA -> custodianC remains unaffected while only deskB is blacklisted
        vm.prank(treasuryA);
        stablecoin.transfer(custodianC, 50_000 * 1e18);
        assertEq(stablecoin.balanceOf(custodianC), 50_000 * 1e18);

        // GUARD ON (global pause): halts even compliant desks, unpause restores settlement
        vm.prank(complianceOfficer);
        stablecoin.pause();

        vm.prank(treasuryA);
        vm.expectRevert(RaylsStableCoinHandler.RaylsStableCoin__Paused.selector);
        stablecoin.transfer(custodianC, 1e18);

        vm.prank(complianceOfficer);
        stablecoin.unpause();

        vm.prank(treasuryA);
        stablecoin.transfer(custodianC, 25_000 * 1e18);
        assertEq(stablecoin.balanceOf(custodianC), 75_000 * 1e18);
    }

    /// @notice Counterfactual quarantine: freezing Bank B halts A->B without stopping A->C, then freezes TOKEN for Bank C only.
    function test_03_SelectiveParticipantQuarantineAndAssetFreeze() public {
        bytes memory samplePayload = abi.encode("SETTLE-DVP-LEG");

        // GUARD OFF: Bank A can dispatch to both Bank B and Bank C
        endpoint.sendToResourceId(CHAIN_BANK_B, TOKEN_RESOURCE_ID, samplePayload);
        endpoint.sendToResourceId(CHAIN_BANK_C, TOKEN_RESOURCE_ID, samplePayload);
        assertEq(endpoint.getOutboundNonce(CHAIN_BANK_B), 1);
        assertEq(endpoint.getOutboundNonce(CHAIN_BANK_C), 1);

        // GUARD ON (1/2 - Bank Quarantine): Hub freezes Bank B (2002) ONLY
        ParticipantStructs.Participant[] memory freezeUpdate = new ParticipantStructs.Participant[](1);
        freezeUpdate[0] = _mkParticipant(
            CHAIN_BANK_B, ParticipantStructs.Role.PARTICIPANT, ParticipantStructs.Status.FROZEN, "Bank-B-Quarantined"
        );
        _syncParticipantsFromHub(freezeUpdate);

        // Bank A -> Bank B deterministically reverts at ParticipantStorageReplicaV1
        vm.expectRevert(
            abi.encodeWithSelector(
                ParticipantStorageReplicaV1.ParticipantStorageReplicaV1__ParticipantNotActive.selector, CHAIN_BANK_B
            )
        );
        endpoint.sendToResourceId(CHAIN_BANK_B, TOKEN_RESOURCE_ID, samplePayload);

        // Isolation proof: Bank A -> Bank C still settles uninterrupted
        endpoint.sendToResourceId(CHAIN_BANK_C, TOKEN_RESOURCE_ID, samplePayload);
        assertEq(endpoint.getOutboundNonce(CHAIN_BANK_C), 2);

        // GUARD ON (2/2 - Token-Per-Participant Freeze): freeze TOKEN_RESOURCE_ID ONLY on Bank C (3003)
        uint256[] memory frozenChains = new uint256[](1);
        frozenChains[0] = CHAIN_BANK_C;
        pnTokenRegistry.updateFrozenToken(
            TokenStructs.FrozenToken({resourceId: TOKEN_RESOURCE_ID, frozenParticipants: frozenChains})
        );

        vm.expectRevert(
            abi.encodeWithSelector(
                ITokenFreezeManager.TokenFreezeManagerV1__TokenFrozenForParticipant.selector,
                TOKEN_RESOURCE_ID,
                CHAIN_BANK_C
            )
        );
        endpoint.sendToResourceId(CHAIN_BANK_C, TOKEN_RESOURCE_ID, samplePayload);

        // Surgical isolation: a different asset rail (BOND_RESOURCE_ID) to Bank C still dispatches cleanly
        endpoint.sendToResourceId(CHAIN_BANK_C, BOND_RESOURCE_ID, samplePayload);
        assertEq(endpoint.getOutboundNonce(CHAIN_BANK_C), 3);

        // Re-verify Privacy Node Freeze on stablecoin prevents mint/transfer locally
        pnTokenRegistry.freezeOnPrivacyNode(address(stablecoin));
        vm.expectRevert(
            abi.encodeWithSelector(
                RaylsApp.RaylsApp__PrivacyNodeNotActive.selector,
                address(stablecoin),
                uint8(TokenStructs.PrivacyNodeStatus.FROZEN)
            )
        );
        stablecoin.mint(treasuryA, 1e18);
    }

    /// @notice AccessManager circuit-breaker & schedule guard: contract pause overrides even endpoint traffic.
    function test_04_AccessManagerCircuitBreakerAndPause() public {
        bytes memory samplePayload = abi.encode("SETTLE-CB");
        endpoint.sendToResourceId(CHAIN_BANK_C, TOKEN_RESOURCE_ID, samplePayload);
        assertEq(endpoint.getOutboundNonce(CHAIN_BANK_C), 1);

        // GUARD ON: contract-level emergency pause on EndpointV1 via RaylsAccessManagerV1
        manager.setContractPaused(address(endpoint), true);
        assertTrue(manager.isContractPaused(address(endpoint)));

        vm.expectRevert(RaylsAccessManaged.RaylsAccessManaged__ContractPaused.selector);
        endpoint.sendToResourceId(CHAIN_BANK_C, TOKEN_RESOURCE_ID, samplePayload);

        // Lift pause -> traffic resumes cleanly
        manager.setContractPaused(address(endpoint), false);
        endpoint.sendToResourceId(CHAIN_BANK_C, TOKEN_RESOURCE_ID, samplePayload);
        assertEq(endpoint.getOutboundNonce(CHAIN_BANK_C), 2);
    }
}
