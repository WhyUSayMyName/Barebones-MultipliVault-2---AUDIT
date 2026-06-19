#!/usr/bin/env bash
# Installs the exact dependency set used by the in-scope Multipli contracts.
# Mirrors the upstream remappings (nested OpenZeppelin path under the upgradeable repo).
set -euo pipefail

forge install OpenZeppelin/openzeppelin-contracts-upgradeable@v5.1.0 --no-commit
forge install transmissions11/solmate --no-commit
forge install foundry-rs/forge-std --no-commit

echo "Dependencies installed. Run: forge test -vv"
