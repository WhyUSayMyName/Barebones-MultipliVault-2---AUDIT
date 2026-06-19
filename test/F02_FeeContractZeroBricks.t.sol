// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import { BasePoC } from "./utils/BasePoC.t.sol";
import { IVariableVaultFee } from "../src/interfaces/IVariableVaultFee.sol";

/**
 * @title F-02 — Setting the fee contract to address(0) bricks deposits / mints / fulfilment
 *
 * Claim under test:
 *   README §9(7) states the fee contract "can be set to address(0) if needed". But
 *   `VaultFeeUpgradeable._calculateFee` reverts `ConfiguredIncorrectly` when the fee contract
 *   is the zero address. Consequently `deposit`, `mint`, and redemption fulfilment all revert,
 *   while `requestRedeem` (which uses `super.previewRedeem`, no fee) keeps accepting requests —
 *   so user shares can be locked into `pendingRedeem` that cannot be fulfilled until an admin
 *   restores a fee contract.
 *
 * Result: CONFIRMED (deterministic). Trigger is an owner action (governance), recoverable.
 */
contract F02_FeeContractZeroBricks is BasePoC {
    bytes4 internal constant CONFIGURED_INCORRECTLY = bytes4(keccak256("ConfiguredIncorrectly(bytes4)"));

    function test_F2_zeroFeeContract_bricksDeposit() public {
        vault.setFeeContract(IVariableVaultFee(address(0)));

        asset.mint(alice, 10 * ONE);
        vm.startPrank(alice);
        asset.approve(address(vault), 10 * ONE);
        vm.expectRevert(CONFIGURED_INCORRECTLY);
        vault.deposit(10 * ONE, alice);
        vm.stopPrank();
    }

    function test_F2_zeroFeeContract_bricksMint() public {
        vault.setFeeContract(IVariableVaultFee(address(0)));

        asset.mint(alice, 100 * ONE);
        vm.startPrank(alice);
        asset.approve(address(vault), 100 * ONE);
        vm.expectRevert(CONFIGURED_INCORRECTLY);
        vault.mint(10 * ONE, alice);
        vm.stopPrank();
    }

    /**
     * requestRedeem still works with a zero fee contract, but the resulting pending request
     * can no longer be fulfilled — shares sit idle in the vault.
     */
    function test_F2_requestRedeem_accepted_but_fulfil_bricks() public {
        // alice deposits while the fee contract is valid
        uint256 shares = _userDeposit(alice, 100 * ONE);

        // owner sets the fee contract to zero (the "supported" configuration per README)
        vault.setFeeContract(IVariableVaultFee(address(0)));

        // requestRedeem succeeds (no fee path) and pulls alice's shares into the vault
        vm.prank(alice);
        vault.requestRedeem(shares, alice, alice);
        (uint256 pendingAssets, uint256 pendingShares) = vault.pendingRedeemRequest(alice);
        assertEq(pendingShares, shares, "request accepted");
        assertGt(pendingAssets, 0);

        // ...but fulfilment reverts: shares are now stuck while fee contract is zero
        vm.expectRevert(CONFIGURED_INCORRECTLY);
        vault.fulfillRedeem(alice, pendingShares, pendingAssets);

        // Recovery: restoring a fee contract un-bricks fulfilment (proves it is recoverable).
        vault.setFeeContract(feeContract);
        vault.fulfillRedeem(alice, pendingShares, pendingAssets);
        assertGt(asset.balanceOf(alice), 0, "alice paid out after recovery");
    }
}
