# Reproducible Evidence Bundle: Week 3 (Q6)

This directory contains all scripts, unmodified-upstream Foundry tests, saved JSON captures, and SHA-256 checksums backing **"What is the best blockchain for institutional finance?"** (`as of 2026-12-07`).

## Files & Manifest

| Artifact | Purpose | SHA-256 Digest |
| :--- | :--- | :--- |
| `verify_multichain_evidence.py` | Track A dual-RPC verification (`Ethereum`, `Base`, Rayls `72957` & `7295799`), `Decimal` math, and SHA-256 tamper check | `bf2ce8679c8a8ba45be68f6ec9f8f2ab19cec2bd30e6eceab0457570dd16a112` |
| `multichain_jpmd_dual_rpc_2026-12-07.json` | Dual-RPC verification of `JPMD` on Base (`1,001,000.00`, active) & Ethereum (`0.00`, paused) plus `USDr`/`RLS` | `74b7e44fb76d7640f782459d9ad4f670f0d1f4e69a29d2dc47333cf07230ef22` |
| `rayls_mainnet_and_enygma_pilot_2026-12-07.json` | Mainnet `100`-block cadence scan, P-256 configuration check (`Prague` default; `Osaka` disabled in the saved configuration), and `Enygma Public` Testnet `transferV2` receipt math | `46b3c9cc1601ae6ed3f58723e45469350093cd1dba6e814a942461c7c508f2b1` |
| `InstitutionalControlsAudit.t.sol` | Track B Foundry harness wiring upstream `RaylsAccessManagerV1`, `EndpointV1`, `ParticipantStorageReplicaV1`, `PNTokenRegistryV1`, and `ProductionStableCoin` proxies | `611f104c2bb20a499f50716c2d1ef7cb15c1d6ab96bb462bcf2998f9e0c440fa` |
| `run_track_b_foundry.py` | Track B WSL runner & JSON exporter, checking out pinned upstream commit `ed8863885c8ed5d5d317d47a34c063907192687a` before running the suites | `19b106b960179d971a1c16f6766878fd2aead4f48292f1ca9584bbfcd937f3d6` |
| `foundry_sovereign_enforcement_2026-12-07.json` | Complete Track B output, exact 4-byte error selectors (`cast sig`), gas used, and pinned repo SHAs | `1cf6f8f1dd64732546dd827521cafc63dbcc2ce6e72833023e7c32b6ef411b68` |
| `CHECKSUMS.sha256` | Standard `sha256sum` manifest covering all 6 artifacts above | Verified via `sha256sum -c CHECKSUMS.sha256` |

---

## Scope & Method Separation

* **Track A (`Live Public Chain Telemetry`):** Queries public Ethereum (`chainId 1`), Base (`chainId 8453`), Rayls Public Chain Mainnet (`72957`), and Rayls Testnet (`7295799` where `Enygma Public` runs as a testnet pilot). Both Ethereum and Base checks pin two independent RPC endpoints per chain to `shared_anchor_block = min(tip_1, tip_2) - 2` to avoid pruned-history `-32602` mismatches. Note that private institutional ledgers (`Rayls Sovereign`, `Canton` private sub-transactions, `Prividium` sequencers) do not expose public RPC telemetry by design.
* **Track B (`Local Foundry EVM Simulation`):** Runs locally under WSL Linux (`forge 1.8.6`, `solc 0.8.24`, `evm_version=paris`) against unmodified contracts in `raylsnetwork/rayls-sovereign-contracts` at commit `ed8863885c8ed5d5d317d47a34c063907192687a` (plus source audit of `raylsnetwork/axyl` at `8bf37e5c8352fc97250a2891739682f9945bd75d`). Local Foundry gas and counterfactual revert results verify smart-contract enforcement mechanics rather than live bank validator telemetry.

## Reproduction Commands (WSL Linux / Ubuntu)

```bash
# Run these commands from the evidence directory.
cd evidence

# Step 1: Verify local integrity against CHECKSUMS.sha256
sha256sum -c CHECKSUMS.sha256

# Step 2: Re-run Track A live cross-chain verification (uses Python decimal.Decimal)
python3 verify_multichain_evidence.py

# Step 3: Re-run Track B Foundry verification against pinned rayls-sovereign-contracts
# Prerequisites: Foundry (forge/cast), Node/npm, and solc 0.8.24
git clone --depth 1 https://github.com/raylsnetwork/rayls-sovereign-contracts.git ~/w3_audit/rayls-sovereign-contracts
git -C ~/w3_audit/rayls-sovereign-contracts fetch --depth 1 origin ed8863885c8ed5d5d317d47a34c063907192687a
git -C ~/w3_audit/rayls-sovereign-contracts checkout --detach ed8863885c8ed5d5d317d47a34c063907192687a
(cd ~/w3_audit/rayls-sovereign-contracts && npm ci --ignore-scripts)
python3 /path/to/evidence/run_track_b_foundry.py
```
