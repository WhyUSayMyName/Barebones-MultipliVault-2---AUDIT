# Multipli Vault V2 — Independent Security Review

> Real-world-asset delta-neutral yield protocol on Avalanche C-Chain — an ERC-4626 vault with **asynchronous request → fulfill** redemption, a UUPS-upgradeable core, an off-chain-reported `aggregatedUnderlyingBalances` oracle leg, and an atomic *move-and-report* fund-management layer (`VaultFundManager`).

| | |
|---|---|
| **Reviewer** | `WhyUSayMyName` |
| **Review type** | Independent security review (manual + dynamic PoC) |
| **Target** | Multipli Protocol V2 — public source release (xUSDC / xBTC.b) |
| **Commit / source** | `github.com/multipli-libs/Barebones-MultipliVault` (v2) |
| **Deployed** | Avalanche C-Chain — Vault `0xb63601A1…7AE9`, FundManager `0x01e676EA…368e`, Fee `0x4E5FEa91…8B72`, Authority `0xf580B985…2609` |
| **Date** | June 2026 |
| **Toolchain** | Solidity `0.8.30`, optimizer `8000`, OZ `5.1.0` + `…-upgradeable`, solmate `auth` |
| **Outcome** | No permissionless, in-scope exploitable vulnerability identified. Five permissionless attack hypotheses formally disproven via fuzzed PoCs. Three correctness/documentation defects confirmed (out-of-scope under program rules). |

> **Disclaimer.** This document is an independent review of a *public* source release performed for educational and portfolio purposes. It is not a guarantee of security and is not exhaustive. No live system was attacked; all dynamic testing was performed against verbatim copies of the source in a local sandbox. Where the protocol's own published "Known Issues" (Readme §8) cover an observation, this is stated explicitly.

---

## 1. Executive Summary

Multipli V2 lets users deposit a single asset (USDC / BTC.b) into an **ERC-4626 vault** whose capital is run through off-chain delta-neutral strategies. Because positions cannot be unwound synchronously, redemptions are **asynchronous**: a user calls `requestRedeem` (locking shares in the vault), and a trusted operator later settles the request through `VaultFundManager.addFundsAndFulfillRedeem`. The vault's accounting surface is `totalAssets() = balanceOf(vault) + aggregatedUnderlyingBalances`, where the second leg is reported by an authorized oracle and every fund movement updates **both legs atomically** so the share price cannot be perturbed mid-operation.

This review covered the full in-scope surface — `MultipliVault`, `VaultFundManager`, `VariableVaultFee`, the `RolesAuthority` wiring, and the (undeployed) `MultipliMigrator` — and focused on the only attack classes the program rewards: a **permissionless** exploit yielding theft, mint/burn imbalance, share inflation, or an invariant break.

**Result.** The protocol is defensively engineered around a deliberate trusted-operator model. Every value-moving entry point (fund movement, redemption settlement, balance reporting, admin mint/burn) is role-gated, and `VaultFundManager` enforces `totalAssets(before) == totalAssets(after)` atomically — neutralizing the share-price sandwich that is the canonical attack for this design. The unprivileged surface (`deposit`, `mint`, `requestRedeem`, share transfers, raw donations) is mathematically conservative in the vault's favour. I promoted the five highest-value permissionless hypotheses to **dynamic, fuzzed proofs-of-concept** against verbatim copies of the in-scope code:

| Hypothesis | Domain | Verdict |
|---|---|---|
| **H1** A deposit mints redeemable value greater than assets paid (rounding/inflation) | Mint accounting | **Disproven** — `convertToAssets(shares) ≤ assets`, 2 000 fuzz runs |
| **H2** A raw donation grants the donor extractable value | Share inflation | **Disproven** — donor holds 0 shares; price only rises |
| **H3** Donation rounds a `minDeposit` victim to zero shares | First-deposit inflation | **Disproven** — non-zero shares; round-to-zero needs ≈$1B unrecoverable |
| **H4** `requestRedeem` moves the share price | Async exit accounting | **Disproven** — supply/assets/PPS invariant |
| **H5** deposit → request → fulfil round-trips for profit | Value conservation | **Disproven** — user receives ≤ deposited, 2 000 fuzz runs |

Separately, three **correctness / documentation** defects were confirmed with passing PoCs (F-1…F-3). All require privileged actors or an owner action and therefore fall under the program's out-of-scope buckets (*"Governance assumptions requiring owner privileges"*, *"No DoS"*), but they are real divergences between the code and its own specification and are reported for hardening.

The negative results are themselves a deliverable: they map the protocol's defenses, explain *why* they hold, and document non-productive directions so future review effort can be allocated elsewhere.

---

## 2. Scope

### In scope

| Contract | Role |
|---|---|
| `MultipliVault` | ERC-4626 vault, UUPS core, async redemption, auth, pause, fee, fund-movement |
| `VaultFundManager` | Atomic *move-and-report* layer; flash-redeem; recipient whitelisting |
| `VariableVaultFee` | Per-asset flat/percentage fee tiers (deposit / withdrawal / instant / flash) |
| `RolesAuthority` (solmate) | Role-based capability gating wired by the deploy script |
| `MultipliMigrator` | V1→V2 migration layer — **present but not deployed**; reviewed for completeness |

Base modules in the compilation unit were reviewed as dependencies: `AuthUpgradeable`, `VaultFeeUpgradeable`, `FundMovementHelperUpgradeable`, `Compatible`, `Errors`, `Role`.

### Out of scope (per program rules, noted for completeness)

Trusted third-party libraries (OpenZeppelin, solmate); pure gas/style; deployment scripts; test/mock contracts; minor rounding without financial impact; MEV/front-running that does not break an invariant; **governance/owner/operator/oracle acting adversarially**; and DoS. Governance acting adversarially is excluded by the protocol's trust model.

---

## 3. Methodology

1. **Scope & trust-model ingestion.** Full read of the program rules (`RULES.txt`) and the protocol's published "Known Issues" (Readme §8: yield-update front-running, fee inconsistency between request/fulfil, asset/share mismatch in `fulfillRedeem`, transient pending-redeem price impact). This bounds what constitutes a *novel* finding versus an acknowledged trade-off.
2. **Static review.** Line-by-line reading of every in-scope contract and the auth / fee / fund-movement dependencies. Each external entry point was mapped to its authorization gate and its effect on protocol invariants.
3. **Threat-model derivation.** For each contract I derived the load-bearing invariants (§6) and asked: *which unprivileged actor can perturb them, and does any perturbation produce a token-unit loss or an unbacked change in the share price?*
4. **Dynamic verification.** The five surviving permissionless hypotheses were promoted to **Foundry proofs-of-concept** against verbatim copies of the in-scope source under the production compiler configuration, each with a *canary* test proving the invariant detector actually fires. The three confirmed correctness defects were captured as deterministic reproductions.

Static analysis classes applied: arithmetic precision / decimal handling, re-entrancy, state & access-control validation, staking / first-deposit & reward dilution, signature/replay (inapplicable — no signatures), oracle integration, slippage. Liquidation / CLM / auction classes were found inapplicable — the protocol has none.

---

## 4. Architecture

```
User (Avalanche)
  → MultipliVault  (ERC-4626, UUPS proxy)   totalAssets = balanceOf(vault) + aggregatedUnderlyingBalances
       ├── deposit / mint              (permissionless · whenNotPaused · minDeposit · fee-gated)
       ├── requestRedeem               (permissionless · shares locked into the vault, not burned)
       ├── requestInstantRedeem        (EXTERNAL_CURATOR)
       ├── adminMint / adminBurn       (ADMIN/owner)
       └── manage(target,data,value)   (FUND_MANAGER → authority.canCall → VaultFundManager)
  → VaultFundManager  (atomic move-and-report; asserts totalAssets invariant)
       ├── removeFundsFromVault        → vault.removeFunds + onUnderlyingBalanceUpdate(agg+amount)
       ├── addFundsAndFulfillRedeem    → transfer + vault.fulfillRedeem + onUnderlyingBalanceUpdate(agg−X)
       ├── updateUnderlyingBalance     → onUnderlyingBalanceUpdate(newAgg)         (yield report)
       └── flashRedeem                 (user/operator whitelist · NOT IN USE)
  → VariableVaultFee   (per-asset fee tiers: deposit / withdrawal / instant / flash)
  → RolesAuthority     (owner ≻ ADMIN ≻ FUND_MANAGER ≻ FUND_MANAGER_CONTRACT ≻ ORACLE ≻ EXTERNAL_CURATOR)
  → MultipliMigrator   (ETHEREUM_MIGRATOR_V1 · NOT DEPLOYED)
```

Three design principles dominate the security posture:

- **Two-leg ground truth.** `totalAssets()` is `balanceOf(vault) + aggregatedUnderlyingBalances`. The on-chain leg is real; the strategy leg is oracle-reported. A finding is only impactful if it produces an **unbacked** change in this sum or in the share price it feeds.
- **Atomic move-and-report.** Every operation that moves the on-chain leg simultaneously updates the oracle leg within a single transaction and asserts `totalAssets` is unchanged (`removeFundsFromVault`) or moved by exactly the settled amount (`addFundsAndFulfillRedeem`). This is the load-bearing reason temporary-state sandwiching does not apply.
- **Asynchronous, price-neutral exit.** `requestRedeem` *moves* shares into the vault (it does not burn them) and locks the payout at request-time value; `totalSupply`, `totalAssets`, and the price are unchanged until an operator settles. A `> maxPercentageChange` (default 1%) price move in `onUnderlyingBalanceUpdate` trips an **auto-pause** circuit breaker.

---

## 5. Access-Control & Trust Model

Authorization was verified exhaustively against the deploy wiring (`Base.s.sol`); **no in-scope entry point was found with a missing or weakened gate.**

| Surface | Gate | Notes |
|---|---|---|
| `deposit` / `mint` (+ slippage overloads) | `whenNotPaused` + `minDepositAmount` | Permissionless; fee computed via fee contract |
| `requestRedeem` | `owner == msg.sender` ∧ `balanceOf(owner) ≥ shares` | Permissionless; shares moved to vault |
| `requestInstantRedeem` | `requiresAuth` (EXTERNAL_CURATOR / owner) | Higher fee tier |
| `fulfillRedeem` / `fulfillInstantRedeem` | `requiresAuth` (FUND_MANAGER_CONTRACT) | Reached only via `addFundsAndFulfillRedeem` |
| `cancelRedeem` | `requiresAuth` | Returns shares; blocked while paused (I-5) |
| `onUnderlyingBalanceUpdate` | `requiresAuth` (FUND_MANAGER_CONTRACT) + once-per-block | Oracle leg; auto-pause on >1% move |
| `removeFunds` | `requiresAuth` (FUND_MANAGER_CONTRACT) + recipient whitelisted | Whitelist via `whitelistFundTransferRecipient` |
| `manage(...)` | `requiresAuth` (FUND_MANAGER) ∧ `authority.canCall(target,sig)` | Sole route into `VaultFundManager` |
| `pause` / `unpause` | `requiresAuth` (FUND_MANAGER) | |
| `adminMint` / `adminBurn` | `requiresAuth` (ADMIN/owner) | Blocked while paused — see I-1 |
| `setFeeContract` / `setAuthority` / `updateMaxPercentageChange` / `updateMinDepositAmount` / `_authorizeUpgrade` | `requiresAuth` (owner) | UUPS upgrade owner-gated |
| `VaultFundManager.*` | `onlyVault` (i.e. via `manage`) | Except `flashRedeem` = user/operator whitelist |
| `VariableVaultFee.*` | `onlyOwner` | |

The roles form a clean hierarchy (`owner ≻ ADMIN ≻ FUND_MANAGER ≻ FUND_MANAGER_CONTRACT ≻ ORACLE ≻ EXTERNAL_CURATOR`). `owner` short-circuits the authority in `AuthUpgradeable.isAuthorized`; the FUND_MANAGER EOA can only act through `manage`, which is itself constrained by per-target/per-selector capabilities, so it cannot call the vault's value-moving primitives directly — those are reserved to the `VaultFundManager` contract, which enforces the invariants. These are protocol trust assumptions, not weaknesses.

---

## 6. Core Invariants Examined

| Component | Invariant | Status |
|---|---|---|
| `MultipliVault.totalAssets` | `= balanceOf(vault) + aggregatedUnderlyingBalances`; moved atomically by `VaultFundManager` | Holds; reconciliation traced in §8.3 |
| `deposit` / `mint` | `convertToAssets(mintedShares) ≤ assetsPaid` (OZ floor + virtual `+1/+1` offset) | **Verified by PoC** (§8.1 / H1) |
| Share inflation | A raw donation grants the donor nothing; price can only rise for existing holders | **Verified by PoC** (§8.1 / H2, H3) |
| `requestRedeem` | Price-neutral: shares moved (not burned) ⇒ `totalSupply`, `totalAssets`, PPS unchanged | **Verified by PoC** (§8.1 / H4) |
| Round-trip | deposit → request → fulfil pays the user `≤ deposited` (fee makes it strictly less) | **Verified by PoC** (§8.1 / H5) |
| `addFundsAndFulfillRedeem` | `agg' = agg − assetsWithFee`, `supply' = supply − shares`; no double counting | Holds; exact ledger in §8.3 |
| `removeFundsFromVault` | `(B − amount) + (A + amount) = B + A` (totalAssets constant) | Holds; asserted on-chain by the function |
| Redemption settlement | Pending `{assets, shares}` decremented; payout backed by funds the FundManager adds first | Holds; funds-first ordering not bypassable (§8.3) |
| Circuit breaker | `> maxPercentageChange` PPS move ⇒ `_pause()` | Holds; once-per-block + threshold |

---

## 7. Observations (Informational)

These are correctness, availability, and hardening notes. None is a permissionless in-scope vulnerability; each either requires a privileged actor / owner action, is a documentation divergence, or is demonstrably non-exploitable. F-numbers cross-reference the finding IDs used in the PoC suite.

### I-1 (F-1) — `adminMint` / `adminBurn` revert while paused (contradicts NatSpec) · *PoC: `test/F01_PausedAdminMintBurn.t.sol`*
Both functions carry the NatSpec promise *"can be called even when the contract is paused, unlike other methods"*, yet both route through `_mint`/`_burn` → the overridden `_update`, which is gated by `whenNotPaused`. They therefore **revert while paused**. Impact is sharpest because the vault **auto-pauses** inside `onUnderlyingBalanceUpdate` on a >1% move: in exactly that emergency the documented remediation tools are unavailable, and `MultipliMigrator.adminMint*` reverts during any pause. The PoC reproduces all three: works unpaused, reverts under manual pause, reverts under a realistic +2% auto-pause. *Owner-privilege; admin can `unpause` — likely out-of-scope, reported as a spec divergence.* **Fix:** pause-independent internal mint/burn path, or correct the NatSpec.

### I-2 (F-2) — `feeContract = address(0)` bricks deposit / mint / fulfilment · *PoC: `test/F02_FeeContractZeroBricks.t.sol`*
Readme §9(7) states the fee contract "can be set to `address(0)`". But `VaultFeeUpgradeable._calculateFee` reverts `ConfiguredIncorrectly` on the zero address, so `deposit`, `mint`, and `_executeWithdrawal` (i.e. fulfilment) all revert. `requestRedeem` still works (no fee path), so user shares can be locked into `pendingRedeem` that cannot be settled until a fee contract is restored. The PoC shows the brick and the recovery. *Owner action, recoverable — out-of-scope; documentation divergence.* **Fix:** treat zero as zero-fee, or forbid the zero address and correct the README.

### I-3 (F-3) — Redemption type is not bound to the pending request · *PoC: `test/F03_RedeemTypeNotBound.t.sol`*
`PendingRedeem { assets, shares }` stores no redemption type; NORMAL and INSTANT requests share one mapping, and at settlement the operator independently picks `fulfillRedeem` (0.1%) or `fulfillInstantRedeem` (0.5%). Nothing on-chain binds the fee tier charged to the tier requested. The PoC settles a NORMAL request with the INSTANT path; the user's loss equals `instantFee − normalFee`. *Operator-gated — out-of-scope; missing invariant.* **Fix:** persist `RedeemType` in `PendingRedeem` and assert it in `_processFulfillment`.

### I-4 (F-4) — Fund-manager operations serialised to one per block
`onUnderlyingBalanceUpdate` gates `block.number > lastBlockUpdated`, and all three `VaultFundManager` operations call it — so at most one of `removeFundsFromVault` / `addFundsAndFulfillRedeem` / `updateUnderlyingBalance` executes per block. Redemption throughput is throttled to 1/block. *Operational/DoS — out-of-scope.* **Fix:** keep the 1/block gate on the yield-report path only; route balance-neutral operations through a path that does not bump `lastBlockUpdated`.

### I-5 (F-5) — Auto-pause also freezes `cancelRedeem`
`cancelRedeem` returns shares via `_update` (gated by `whenNotPaused`). Readme §8(2) proposes `cancelRedeem` as the mitigation for a fee/price mismatch — but a mismatch is exactly what auto-pauses the vault, during which both `cancelRedeem` and `fulfillRedeem` are unavailable; pending redeemers are frozen until manual `unpause`. **Fix:** allow `cancelRedeem` while paused (returning already-locked shares opens no new risk), or document the limitation.

### I-6 (F-6) — Dead / production-unsafe code
`VaultFundManager` imports `forge-std/console.sol` in production; `removeFundsNative` is unreachable (the manager has no `receive`/`fallback` and can never hold native balance); `Compatible.sol` is inherited by neither core contract although `manage(...,value)` can forward ETH; `_calculatePercentageChange` is unused. **Fix:** strip before release.

### I-7 (F-7) — No `_decimalsOffset`; donations inflate `totalAssets` · *PoC: `test/H_PermissionlessInvariants.t.sol` (H2/H3)*
`_decimalsOffset()` is not overridden (= 0); inflation protection rests on OZ's virtual `+1/+1` and the mandatory initial lock deposit. Because `totalAssets` counts the raw balance, anyone can donate to raise the price permanently — but forcing a `minDeposit` victim to round to zero needs a donation > ≈1e9 tokens (≈$1B), unrecoverable given async/operator-gated redemptions. Demonstrably non-viable. **Fix:** consider `_decimalsOffset() > 0`; document the behaviour.

### I-8 (F-8) — `totalPendingAssets` tracked but unused
The accumulator is never consulted in price, limits, or invariants; combined with the operator-controlled independent decrements in `cancelRedeem`/`fulfillRedeem` (Readme known-issue #3) it can silently drift with no on-chain consequence. **Fix:** use it (e.g. `effectiveSupply = totalSupply − pendingShares`) or remove it.

### I-9 (F-9) — `updateMaxPercentageChange` has no lower bound
Only the upper bound (`< 1e17`) is checked; setting `0` auto-pauses on essentially any price move. *Owner footgun.* **Fix:** enforce a sane lower bound.

---

## 8. Dynamic Verification (Proofs of Concept)

The accompanying Foundry suite deploys the **full system from verbatim source** via `BasePoC` (UUPS proxy + `VariableVaultFee` + `RolesAuthority` + `VaultFundManager`), mirroring the production deploy wiring (`Base.s.sol`) and the deployed xUSDC fee configuration (deposit FLAT 0, withdrawal 0.1%, instant 0.5%, flash 0.1%). Each suite asserts a conservation/no-inflation invariant and includes a **canary** proving the detector fires on a real defect.

### 8.1 — Permissionless value conservation (hypotheses disproven)

**Hypotheses.** The reward-eligible classes restricted to what an unprivileged account can call: deposit value creation (H1), donation extraction (H2), first-deposit inflation (H3), request-time price perturbation (H4), and a profitable round-trip (H5).

**Harness.** `H_PermissionlessInvariants.t.sol`. A shared conservation predicate `_createsFreeValue(deposited, redeemableNow)` drives both the fuzz tests and the canary. Permissionless actors (`alice`, `bob`) interact only through `deposit`, `requestRedeem`, share transfers, and raw donations.

```
[PASS] testFuzz_H1_depositMintsNoFreeValue   (runs: 2000)
[PASS] testFuzz_H2_donationGivesDonorNothing (runs: 2000)
[PASS] test_H3_realisticDonation_noRoundToZero
[PASS] test_H4_requestRedeem_priceNeutral
[PASS] testFuzz_H5_roundTripNeverProfits     (runs: 2000)
[PASS] test_Z_canary_detectorWorks
6 passed; 0 failed
```

**Why it holds.** OZ v5 conversions use the virtual `+1/+1` offset with floor rounding, so `convertToAssets(convertToShares(x)) ≤ x` always — a deposit can never mint redeemable value above assets paid (H1), and the round-trip only loses the withdrawal fee (H5). A raw donation mints the donor no shares and merely raises the price for existing holders (H2); rounding a `minDeposit` victim to zero requires an economically absurd, unrecoverable donation (H3). `requestRedeem` moves shares into the vault rather than burning them, leaving `totalSupply`, `totalAssets`, and the price unchanged (H4).

### 8.2 — Confirmed correctness defects (reproduced)

These prove the I-1…I-3 divergences are real, not theoretical. They are out-of-scope under the program's owner/operator-privilege rules but demonstrate the spec contradictions concretely.

```
F01_PausedAdminMintBurn.t.sol
  [PASS] test_F1_adminMintBurn_work_whenNotPaused
  [PASS] test_F1_adminMint_revertsWhenPaused
  [PASS] test_F1_adminBurn_revertsWhenPaused
  [PASS] test_F1_autoPause_blocks_adminRemediation
F02_FeeContractZeroBricks.t.sol
  [PASS] test_F2_zeroFeeContract_bricksDeposit
  [PASS] test_F2_zeroFeeContract_bricksMint
  [PASS] test_F2_requestRedeem_accepted_but_fulfil_bricks
F03_RedeemTypeNotBound.t.sol
  [PASS] test_F3_normalRequest_settledWithInstantFee
```

### 8.3 — Cross-contract reconciliation (analysed, balanced)

For `addFundsAndFulfillRedeem` with on-chain balance `B`, aggregate `A`, supply `S`, settled gross `X`, fee `f`, burned `shares`:

```
+X to vault          → balance B+X
fulfillRedeem        → pay (X−f) to receiver, f to feeRecipient → balance back to B, supply S−shares
onUnderlyingBalanceUpdate(A−X) → totalAssets = B + (A−X)
```

`aggregatedUnderlyingBalances` reconciles exactly; there is no double counting. `removeFundsFromVault` preserves `(B−amount)+(A+amount)=B+A` atomically and asserts it on-chain. The only way to desynchronize the aggregate is for a **trusted operator** to pass mismatched `shares` / `assetsWithFee` (Readme known-issue #3) — not reachable permissionlessly. The capability to call `vault.fulfillRedeem` is granted solely to the `VaultFundManager` contract, whose only path to it adds funds first, so a "pay without funding" sequence is not constructible by an unprivileged caller.

### Reproduction

```bash
bash setup.sh                 # OZ-upgradeable 5.1.0 (+ nested OZ), solmate, forge-std
FOUNDRY_FUZZ_RUNS=2000 forge test -vv
# F-01..F-03 reproduced; H1..H5 disproven
```

---

## 9. Areas Reviewed and Considered Robust

- **ERC-4626 share math** — virtual-offset conversions are decimal-consistent (6-dec asset ↔ 6-dec shares); fees round up (`Ceil`), user amounts round down (`Floor`); no division-before-multiplication and no downcasts anywhere in `src` (all arithmetic is `mulDiv`).
- **`VaultFundManager` move-and-report** — `removeFundsFromVault`, `addFundsAndFulfillRedeem`, `updateUnderlyingBalance` keep both accounting legs in lock-step within one transaction and assert the `totalAssets` invariant; the canonical share-price sandwich does not apply.
- **Re-entrancy** — `deposit`, `mint`, `requestRedeem`, `flashRedeem` carry `nonReentrant`; external token transfers sit inside the guard, and the vault's own share token has no callback surface beyond `_update`. CEI is followed in `_processFulfillment` (state updated before transfer). Deployed assets (USDC, BTC.b) have no transfer hooks.
- **Auto-pause circuit breaker** — `onUnderlyingBalanceUpdate` is once-per-block and trips a pause on a >`maxPercentageChange` PPS move in either direction, bounding oracle-report blast radius.
- **First-depositor inflation** — precluded by the mandatory initial lock deposit plus the OZ virtual offset and `minDepositAmount`.

---

## 10. Conclusion

Multipli V2 is a defensively-engineered ERC-4626 vault with a coherent trusted-operator model and an atomic move-and-report fund layer. Across a full static review, five fuzzed permissionless attack PoCs, and a cross-contract reconciliation analysis, **no permissionless, in-scope exploitable vulnerability was identified**, and the five most promising permissionless hypotheses were formally disproven with conservation/no-inflation invariants holding across 6 000+ fuzz iterations.

The value-moving surface is reserved to trusted roles and protected by the `totalAssets` invariant; the unprivileged surface is conservative in the vault's favour. The three confirmed defects (I-1…I-3) are genuine divergences between the code and its own specification, but under the program's rules they fall into out-of-scope buckets (owner privileges, DoS) and are offered as hardening rather than reward-eligible findings.

This review pairs invariant-driven static analysis with reproducible dynamic verification, and treats a rigorously-established negative result as a first-class deliverable.

---

## Appendix A — In-scope file inventory reviewed

```
src/vault/MultipliVault.sol
src/managers/VaultFundManager.sol
src/fees/VariableVaultFee.sol
src/migrator/MultipliMigrator.sol            (present, not deployed)
src/base/AuthUpgradeable.sol
src/base/VaultFeeUpgradeable.sol
src/base/FundMovementHelperUpgradeable.sol
src/base/Compatible.sol
src/common/Role.sol
src/libraries/Errors.sol
src/interfaces/{IMultipliVault,IVariableVaultFee,IMultipliVaultCallee,IWETH9}.sol
lib/solmate/src/auth/authorities/RolesAuthority.sol   (wiring reviewed)
```

## Appendix B — PoC suite

```
test/utils/BasePoC.t.sol                — full-system deployment harness (mirrors Base.s.sol)
test/utils/MockERC20.sol                — 6-decimal USDC-like mock
test/F01_PausedAdminMintBurn.t.sol      — I-1, 4 tests (incl. auto-pause)
test/F02_FeeContractZeroBricks.t.sol    — I-2, 3 tests
test/F03_RedeemTypeNotBound.t.sol       — I-3, 1 test (fee-tier delta)
test/H_PermissionlessInvariants.t.sol   — H1..H5 disproven + canary, fuzz 2000
```

*Severity ratings in this report reflect the reviewer's assessment of a public source release and are not a determination by the protocol team.*
