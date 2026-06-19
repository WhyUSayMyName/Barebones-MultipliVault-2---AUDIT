// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import { BasePoC } from "./utils/BasePoC.t.sol";

/**
 * @title Permissionless invariant suite (attack hypotheses — DISPROVEN)
 *
 * The reward-bearing classes in scope (theft / mint-burn imbalance / share inflation /
 * invariant break) require a *permissionless* exploit. This suite encodes the candidate
 * attacks an unprivileged user can mount (deposit / mint / requestRedeem / direct donation)
 * and proves the vault's accounting holds in every case.
 *
 *   H1 — a deposit never mints redeemable value greater than assets paid       => holds
 *   H2 — a donation grants the donor no extractable value                       => holds
 *   H3 — realistic donations cannot round a >= minDeposit victim to zero shares => holds
 *   H4 — requestRedeem does not move the share price                            => holds
 *   H5 — deposit -> requestRedeem -> fulfil round-trip never profits the user   => holds
 *
 * A canary test proves the conservation detector actually fires on a fabricated break.
 */
contract H_PermissionlessInvariants is BasePoC {
    /// Conservation predicate shared by the fuzz tests and the canary.
    function _createsFreeValue(uint256 deposited, uint256 redeemableNow) internal pure returns (bool) {
        return redeemableNow > deposited;
    }

    // -----------------------------------------------------------------
    // H1: deposit conservation
    // -----------------------------------------------------------------
    function testFuzz_H1_depositMintsNoFreeValue(uint256 amount) public {
        amount = bound(amount, MIN_DEPOSIT, 1_000_000 * ONE);
        uint256 shares = _userDeposit(alice, amount);

        uint256 redeemable = vault.convertToAssets(shares); // gross value of minted shares
        assertFalse(_createsFreeValue(amount, redeemable), "deposit must not create value");
        assertLe(redeemable, amount, "minted shares worth <= assets paid");
    }

    // -----------------------------------------------------------------
    // H2: donation yields the donor nothing extractable
    // -----------------------------------------------------------------
    function testFuzz_H2_donationGivesDonorNothing(uint256 donation) public {
        donation = bound(donation, ONE, 1_000_000 * ONE);

        uint256 ppsBefore = _pps();
        asset.mint(bob, donation);
        vm.prank(bob);
        asset.transfer(address(vault), donation); // raw donation inflates totalAssets

        // donor holds zero shares -> nothing to redeem, price only went up for existing holders
        assertEq(vault.balanceOf(bob), 0, "donor minted no shares");
        assertGe(_pps(), ppsBefore, "donation can only raise price");

        // a victim deposit afterwards still receives a fair, non-zero amount of shares
        uint256 vShares = _userDeposit(alice, 100 * ONE);
        assertGt(vShares, 0, "victim still gets shares");
        assertLe(vault.convertToAssets(vShares), 100 * ONE, "victim not overcharged into free value");
    }

    // -----------------------------------------------------------------
    // H3: classic ERC4626 inflation is neutralised (virtual offset + lock deposit)
    // -----------------------------------------------------------------
    function test_H3_realisticDonation_noRoundToZero() public {
        // Donate 1,000x the lock deposit — far beyond any realistic griefing budget.
        uint256 donation = 1_000_000 * ONE;
        asset.mint(bob, donation);
        vm.prank(bob);
        asset.transfer(address(vault), donation);

        // A minimum-size victim deposit still mints > 0 shares.
        uint256 shares = _userDeposit(alice, MIN_DEPOSIT);
        assertGt(shares, 0, "minDeposit victim is not rounded to zero");
        // NB: forcing a round-to-zero on a 1-token deposit needs a donation > ~1e9 tokens,
        // which is irrational and unrecoverable (redemptions are async + operator-gated).
    }

    // -----------------------------------------------------------------
    // H4: requestRedeem is price-neutral
    // -----------------------------------------------------------------
    function test_H4_requestRedeem_priceNeutral() public {
        uint256 shares = _userDeposit(alice, 500 * ONE);

        uint256 supplyBefore = vault.totalSupply();
        uint256 assetsBefore = vault.totalAssets();
        uint256 ppsBefore = _pps();

        vm.prank(alice);
        vault.requestRedeem(shares, alice, alice);

        assertEq(vault.totalSupply(), supplyBefore, "supply unchanged by request");
        assertEq(vault.totalAssets(), assetsBefore, "assets unchanged by request");
        assertEq(_pps(), ppsBefore, "price unchanged by request");
    }

    // -----------------------------------------------------------------
    // H5: full round-trip never profits the user
    // -----------------------------------------------------------------
    function testFuzz_H5_roundTripNeverProfits(uint256 amount) public {
        amount = bound(amount, MIN_DEPOSIT, 100_000 * ONE);

        uint256 startBal = asset.balanceOf(alice); // 0
        uint256 shares = _userDeposit(alice, amount);
        assertEq(asset.balanceOf(alice), startBal, "spent the deposit");

        vm.prank(alice);
        vault.requestRedeem(shares, alice, alice);

        (uint256 pendingAssets, uint256 pendingShares) = vault.pendingRedeemRequest(alice);

        // operator fulfils from vault liquidity (owner bypass for an isolated PoC)
        vault.fulfillRedeem(alice, pendingShares, pendingAssets);

        uint256 received = asset.balanceOf(alice);
        assertLe(received, amount, "user never receives more than deposited (fee makes it strictly less)");
    }

    // -----------------------------------------------------------------
    // Canary: prove the conservation detector fires on a real break
    // -----------------------------------------------------------------
    function test_Z_canary_detectorWorks() public pure {
        assertTrue(_createsFreeValue(100e6, 100e6 + 1), "canary: must flag value creation");
        assertFalse(_createsFreeValue(100e6, 100e6), "canary: must accept conservation");
    }
}
