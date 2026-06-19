// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import { BasePoC } from "./utils/BasePoC.t.sol";
import { IVariableVaultFee } from "../src/interfaces/IVariableVaultFee.sol";

/**
 * @title F-03 — Redemption type (NORMAL vs INSTANT) is not bound to the pending request
 *
 * Claim under test:
 *   `PendingRedeem { assets, shares }` stores no redemption type. A NORMAL request created via
 *   `requestRedeem` can be settled by the operator with `fulfillInstantRedeem`, charging the
 *   higher INSTANT fee (0.5%) instead of the NORMAL fee (0.1%). Nothing on-chain binds the fee
 *   tier charged at fulfilment to the tier the user requested.
 *
 * Result: CONFIRMED. Requires a (trusted) operator; included to demonstrate the missing invariant
 *         and its measurable economic delta.
 */
contract F03_RedeemTypeNotBound is BasePoC {
    function test_F3_normalRequest_settledWithInstantFee() public {
        uint256 shares = _userDeposit(alice, 100 * ONE);

        // NORMAL request
        vm.prank(alice);
        vault.requestRedeem(shares, alice, alice);

        (uint256 pendingAssets, uint256 pendingShares) = vault.pendingRedeemRequest(alice);

        // Fee deltas straight from the fee contract for the same gross amount.
        uint256 normalFee =
            feeContract.feeOnTotal(address(asset), pendingAssets, IVariableVaultFee.FeeOperation.WITHDRAWAL);
        uint256 instantFee = feeContract.feeOnTotal(
            address(asset), pendingAssets, IVariableVaultFee.FeeOperation.INSTANT_WITHDRAWAL
        );
        assertGt(instantFee, normalFee, "instant tier must be the more expensive one");

        uint256 before = asset.balanceOf(alice);

        // Operator settles the NORMAL request using the INSTANT path — accepted, no binding check.
        vault.fulfillInstantRedeem(alice, pendingShares, pendingAssets);

        uint256 received = asset.balanceOf(alice) - before;

        // alice was charged the INSTANT fee on a request she made as NORMAL.
        assertEq(received, pendingAssets - instantFee, "settled at INSTANT tier");
        assertLt(received, pendingAssets - normalFee, "user received less than the NORMAL tier promised");

        // measurable loss to the user = (instant fee - normal fee)
        assertEq((pendingAssets - normalFee) - received, instantFee - normalFee, "loss == fee tier delta");
    }
}
