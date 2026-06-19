# Multipli Vault V2 — Independent Security Review & PoC Suite

![tests](https://img.shields.io/badge/tests-Foundry-success)
![fuzz](https://img.shields.io/badge/fuzz-2%2C000%20runs-blue)
![solc](https://img.shields.io/badge/solc-0.8.30-informational)
![framework](https://img.shields.io/badge/built%20with-Foundry-orange)

An independent, source-level security review of **Multipli Protocol V2** — the ERC-4626
asynchronous-redemption vault (xUSDC / xBTC.b on Avalanche C-Chain) — backed by a runnable
Foundry suite that **proves** the confirmed findings and **disproves** the candidate
permissionless attacks.

> Full write-up: [`reports/Multipli-Vault-V2-Security-Review.md`](reports/Multipli-Vault-V2-Security-Review.md)

---

## TL;DR

The reward-eligible bug classes (theft / mint-burn imbalance / share inflation / invariant break)
require a **permissionless** exploit. After a full pass of the unprivileged surface
(`deposit`, `mint`, `requestRedeem`, share transfers, donations) and the cross-contract
`MultipliVault ↔ VaultFundManager` accounting:

**No permissionless, critical/high, fund-loss or invariant-break vulnerability was found.**
The risky surface is gated behind trusted roles; the unprivileged surface is mathematically
conservative in the vault's favour (verified by 2,000-run fuzz invariants).

Confirmed issues are correctness / availability / documentation problems (F-1…F-9) that, under
the program rules, mostly land in out-of-scope buckets (owner-privilege, DoS, style).

| # | Confirmed finding | Severity | PoC | Program eligibility (our read) |
|---|---|---|---|---|
| F-1 | `adminMint`/`adminBurn` revert while paused (contradicts NatSpec) | Medium* | ✅ | Likely out-of-scope (owner-privilege) |
| F-2 | `feeContract = address(0)` bricks deposit/mint/fulfil | Low/Med | ✅ | Out-of-scope (owner action) |
| F-3 | Redeem type not bound to pending request → wrong fee tier | Low | ✅ | Out-of-scope (operator-gated) |
| F-4…F-9 | DoS / dead-code / hardening | Info–Low | doc | Out-of-scope |

| Attack hypothesis (permissionless) | Result | Runs |
|---|---|---|
| H1 — deposit mints free value | **Disproven** | 2,000 |
| H2 — donation extractable by donor | **Disproven** | 2,000 |
| H3 — inflation rounds victim to zero | **Disproven** | — |
| H4 — `requestRedeem` moves price | **Disproven** | — |
| H5 — deposit→request→fulfil profits user | **Disproven** | 2,000 |

\* Medium by correctness severity; see the report's eligibility note.

---

## Repository layout

```
reports/
  Multipli-Vault-V2-Security-Review.md   # full findings write-up
src/                                      # verbatim copies of the in-scope contracts
test/
  utils/BasePoC.t.sol                     # self-contained deployment harness (mirrors Base.s.sol)
  utils/MockERC20.sol                     # 6-decimal USDC-like mock
  F01_PausedAdminMintBurn.t.sol           # F-1 (confirmed)
  F02_FeeContractZeroBricks.t.sol         # F-2 (confirmed)
  F03_RedeemTypeNotBound.t.sol            # F-3 (confirmed)
  H_PermissionlessInvariants.t.sol        # disproven attack hypotheses + canary
foundry.toml  remappings.txt  setup.sh
```

The contracts in `src/` are copied verbatim from the in-scope repository so the PoCs build
against the real code.

---

## Setup & run

Requires [Foundry](https://book.getfoundry.sh/).

```bash
# 1. install the exact dependency set (OZ v5 upgradeable + nested OZ, solmate, forge-std)
bash setup.sh            # or: npm run setup

# 2. build
forge build

# 3. run everything
forge test -vv

# focused runs
npm run test:findings    # F-01..F-03 confirmed-bug PoCs
npm run test:invariants  # H1..H5 disproven attack hypotheses
```

`setup.sh` runs:
```bash
forge install OpenZeppelin/openzeppelin-contracts-upgradeable@v5.1.0 --no-commit
forge install transmissions11/solmate --no-commit
forge install foundry-rs/forge-std --no-commit
```

---

## The PoCs

### Confirmed findings

**`F01_PausedAdminMintBurn.t.sol`**
- `test_F1_adminMintBurn_work_whenNotPaused` — baseline
- `test_F1_adminMint_revertsWhenPaused` — contradicts NatSpec
- `test_F1_adminBurn_revertsWhenPaused` — contradicts NatSpec
- `test_F1_autoPause_blocks_adminRemediation` — auto-pause (+2%) then admin tools unavailable

**`F02_FeeContractZeroBricks.t.sol`**
- `test_F2_zeroFeeContract_bricksDeposit`
- `test_F2_zeroFeeContract_bricksMint`
- `test_F2_requestRedeem_accepted_but_fulfil_bricks` — request stuck until fee contract restored

**`F03_RedeemTypeNotBound.t.sol`**
- `test_F3_normalRequest_settledWithInstantFee` — NORMAL request charged the INSTANT tier; loss = fee delta

### Disproven attack hypotheses (`H_PermissionlessInvariants.t.sol`)
- `testFuzz_H1_depositMintsNoFreeValue`
- `testFuzz_H2_donationGivesDonorNothing`
- `test_H3_realisticDonation_noRoundToZero`
- `test_H4_requestRedeem_priceNeutral`
- `testFuzz_H5_roundTripNeverProfits`
- `test_Z_canary_detectorWorks`

---

## Scope & disclosure

Independent / educational review; not a commissioned engagement and not exhaustive. The `src/`
contracts retain their original MIT headers and Multipli Team copyright; the review text and
`test/` harness are MIT (see `LICENSE`). Do not disclose any submission publicly — coordinate
through the official program channel.
