// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import { Test } from "forge-std/Test.sol";

import { ERC1967Proxy } from "@openzeppelin/contracts/proxy/ERC1967/ERC1967Proxy.sol";
import { IERC20 } from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

import { RolesAuthority } from "@solmate/auth/authorities/RolesAuthority.sol";
import { Authority } from "@solmate/auth/Auth.sol";

import { MultipliVault } from "../../src/vault/MultipliVault.sol";
import { VaultFundManager } from "../../src/managers/VaultFundManager.sol";
import { VariableVaultFee } from "../../src/fees/VariableVaultFee.sol";
import { IVariableVaultFee } from "../../src/interfaces/IVariableVaultFee.sol";
import { Role } from "../../src/common/Role.sol";

import { MockERC20 } from "./MockERC20.sol";

/**
 * @title BasePoC
 * @notice Self-contained deployment harness for the Multipli Vault V2 PoC suite.
 * @dev Reproduces, in-memory, the exact wiring performed by the production deploy
 *      script `script/deployment/common/Base.s.sol`:
 *        RolesAuthority -> VariableVaultFee(register asset) -> MultipliVault (UUPS proxy)
 *        -> setFeeContract -> setAuthority -> initial lock deposit -> minDeposit
 *        -> VaultFundManager -> role capabilities.
 *
 *      The deployed xUSDC configuration is mirrored:
 *        - asset: 6 decimals (USDC-like)
 *        - depositFee:          FLAT 0
 *        - withdrawalFee:       PERCENTAGE 0.1% (1e15)
 *        - instantWithdrawalFee: PERCENTAGE 0.5% (5e15)
 *        - flashRedeemFee:      PERCENTAGE 0.1% (1e15)
 *
 *      `owner` is the test contract itself, so owner-gated calls can be made directly
 *      (AuthUpgradeable.isAuthorized short-circuits `user == owner`).
 */
abstract contract BasePoC is Test {
    // ---- actors ----
    address internal owner; // = address(this)
    address internal feeRecipient;
    address internal fundManagerWallet;
    address internal alice; // permissionless user
    address internal bob; // permissionless user / attacker

    // ---- system ----
    MockERC20 internal asset;
    RolesAuthority internal authority;
    VariableVaultFee internal feeContract;
    MultipliVault internal vault;
    VaultFundManager internal fundManager;

    // ---- params ----
    uint8 internal constant DEC = 6;
    uint256 internal constant ONE = 10 ** DEC; // 1 token
    uint256 internal constant INITIAL_LOCK = 1_000 * ONE; // owner lock deposit
    uint256 internal constant MIN_DEPOSIT = ONE; // 1 token

    uint8 internal constant ADMIN_ROLE = uint8(Role.ADMIN);
    uint8 internal constant FUND_MANAGER_ROLE = uint8(Role.FUND_MANAGER);
    uint8 internal constant FUND_MANAGER_CONTRACT_ROLE = uint8(Role.FUND_MANAGER_CONTRACT);

    function setUp() public virtual {
        owner = address(this);
        feeRecipient = makeAddr("feeRecipient");
        fundManagerWallet = makeAddr("fundManagerWallet");
        alice = makeAddr("alice");
        bob = makeAddr("bob");

        // 1. asset
        asset = new MockERC20("USD Coin", "USDC", DEC);
        asset.mint(owner, INITIAL_LOCK);

        // 2. authority
        authority = new RolesAuthority(owner, Authority(address(0)));

        // 3. fee contract + register asset (mirrors deployed xUSDC config)
        feeContract = new VariableVaultFee(owner);
        IVariableVaultFee.AssetFeeConfig memory cfg = IVariableVaultFee.AssetFeeConfig({
            withdrawalFee: IVariableVaultFee.FeeConfig({
                feeType: IVariableVaultFee.FeeType.PERCENTAGE,
                feeAmount: 1e15
            }),
            depositFee: IVariableVaultFee.FeeConfig({
                feeType: IVariableVaultFee.FeeType.FLAT,
                feeAmount: 0
            }),
            instantWithdrawalFee: IVariableVaultFee.FeeConfig({
                feeType: IVariableVaultFee.FeeType.PERCENTAGE,
                feeAmount: 5e15
            }),
            flashRedeemFee: IVariableVaultFee.FeeConfig({
                feeType: IVariableVaultFee.FeeType.PERCENTAGE,
                feeAmount: 1e15
            }),
            feeRecipient: feeRecipient
        });
        feeContract.registerAsset(address(asset), cfg);

        // 4. vault (UUPS proxy)
        MultipliVault impl = new MultipliVault();
        bytes memory initData = abi.encodeWithSelector(
            MultipliVault.initialize.selector, IERC20(address(asset)), owner, "xUSDC", "xUSDC"
        );
        ERC1967Proxy proxy = new ERC1967Proxy(address(impl), initData);
        vault = MultipliVault(payable(address(proxy)));

        // 5. wire fee + authority
        vault.setFeeContract(feeContract);
        vault.setAuthority(authority);

        // 6. initial lock deposit (owner)
        asset.approve(address(vault), INITIAL_LOCK);
        vault.deposit(INITIAL_LOCK, owner);

        // 7. minimum deposit
        vault.updateMinDepositAmount(MIN_DEPOSIT);

        // 8. fund manager + capabilities (subset needed for PoCs)
        fundManager = new VaultFundManager(payable(address(vault)));

        authority.setUserRole(fundManagerWallet, FUND_MANAGER_ROLE, true);
        authority.setUserRole(address(fundManager), FUND_MANAGER_CONTRACT_ROLE, true);
        authority.setUserRole(owner, ADMIN_ROLE, true);

        authority.setRoleCapability(
            FUND_MANAGER_ROLE, address(vault), bytes4(keccak256("manage(address,bytes,uint256)")), true
        );
        authority.setRoleCapability(
            FUND_MANAGER_ROLE, address(fundManager), VaultFundManager.removeFundsFromVault.selector, true
        );
        authority.setRoleCapability(
            FUND_MANAGER_ROLE, address(fundManager), VaultFundManager.updateUnderlyingBalance.selector, true
        );
        authority.setRoleCapability(
            FUND_MANAGER_ROLE, address(fundManager), VaultFundManager.addFundsAndFulfillRedeem.selector, true
        );
        authority.setRoleCapability(FUND_MANAGER_ROLE, address(vault), MultipliVault.pause.selector, true);
        authority.setRoleCapability(FUND_MANAGER_ROLE, address(vault), MultipliVault.unpause.selector, true);

        authority.setRoleCapability(
            FUND_MANAGER_CONTRACT_ROLE, address(vault), MultipliVault.onUnderlyingBalanceUpdate.selector, true
        );
        authority.setRoleCapability(
            FUND_MANAGER_CONTRACT_ROLE, address(vault), MultipliVault.removeFunds.selector, true
        );
        authority.setRoleCapability(
            FUND_MANAGER_CONTRACT_ROLE, address(vault), MultipliVault.fulfillRedeem.selector, true
        );
    }

    // ---------------------------------------------------------------------
    // helpers
    // ---------------------------------------------------------------------

    /// @dev Fund `user` with `amount` asset and deposit it into the vault from `user`.
    function _userDeposit(address user, uint256 amount) internal returns (uint256 shares) {
        asset.mint(user, amount);
        vm.startPrank(user);
        asset.approve(address(vault), amount);
        shares = vault.deposit(amount, user);
        vm.stopPrank();
    }

    /// @dev price per share scaled to 1e18, as the vault computes it internally.
    function _pps() internal view returns (uint256) {
        return (vault.totalAssets() * 1e18) / vault.totalSupply();
    }
}
