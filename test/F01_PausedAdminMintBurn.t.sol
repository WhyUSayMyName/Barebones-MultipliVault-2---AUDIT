// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import { BasePoC } from "./utils/BasePoC.t.sol";

/**
 * @title F-01 — adminMint / adminBurn revert while paused (NatSpec contradiction)
 *
 * Claim under test:
 *   MultipliVault.adminMint / adminBurn carry the NatSpec promise:
 *     "This function can be called even when the contract is paused, unlike other methods"
 *   but both route through the overridden `_update`, which is gated by `whenNotPaused`.
 *   Therefore both revert while the vault is paused — defeating the documented emergency
 *   capability and breaking the migrator (`MultipliMigrator.adminMint*`) during any pause.
 *
 * Result: CONFIRMED (deterministic).
 */
contract F01_PausedAdminMintBurn is BasePoC {
    bytes4 internal constant ENFORCED_PAUSE = bytes4(keccak256("EnforcedPause()"));

    /// Sanity: both work while unpaused.
    function test_F1_adminMintBurn_work_whenNotPaused() public {
        vault.adminMint(alice, 10 * ONE);
        assertEq(vault.balanceOf(alice), 10 * ONE, "mint should succeed unpaused");

        vault.adminBurn(alice, 4 * ONE);
        assertEq(vault.balanceOf(alice), 6 * ONE, "burn should succeed unpaused");
    }

    /// Core: adminMint reverts while paused, contradicting its NatSpec.
    function test_F1_adminMint_revertsWhenPaused() public {
        vault.pause();
        assertTrue(vault.paused());

        vm.expectRevert(ENFORCED_PAUSE);
        vault.adminMint(alice, 1 * ONE); // NatSpec says this must succeed
    }

    /// Core: adminBurn reverts while paused, contradicting its NatSpec.
    function test_F1_adminBurn_revertsWhenPaused() public {
        vault.adminMint(alice, 5 * ONE);

        vault.pause();
        assertTrue(vault.paused());

        vm.expectRevert(ENFORCED_PAUSE);
        vault.adminBurn(alice, 1 * ONE); // NatSpec says this must succeed
    }

    /**
     * Realistic impact: the vault AUTO-pauses inside `onUnderlyingBalanceUpdate` when the
     * price-per-share moves more than `maxPercentageChange` (default 1%). In exactly that
     * emergency the admin cannot `adminBurn` to remediate (e.g. claw back shares), because
     * the auto-pause blocks `_update`.
     */
    function test_F1_autoPause_blocks_adminRemediation() public {
        // Establish a baseline lastPricePerShare (first update: oldPrice == 0 => no pause).
        uint256 tb = vault.totalAssets(); // == INITIAL_LOCK (agg still 0)
        vault.onUnderlyingBalanceUpdate(0);
        assertFalse(vault.paused(), "no pause on first update");

        // Next block: report a +2% jump in aggregated underlying balances => auto-pause.
        vm.roll(block.number + 1);
        uint256 jump = (tb * 2) / 100; // 2% > 1% threshold
        vault.onUnderlyingBalanceUpdate(jump);
        assertTrue(vault.paused(), "vault must auto-pause on >1% move");

        // The documented emergency tool is now unavailable.
        vm.expectRevert(ENFORCED_PAUSE);
        vault.adminBurn(owner, 1 * ONE);

        vm.expectRevert(ENFORCED_PAUSE);
        vault.adminMint(alice, 1 * ONE);
    }
}
