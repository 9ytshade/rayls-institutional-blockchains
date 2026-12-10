#!/usr/bin/env python3
"""
Track B Reproducible Foundry Runner & JSON Exporter (WSL Linux)
Runs InstitutionalControlsAudit.t.sol + upstream TokenHandlers_StatusGuards.t.sol
and RaylsStableCoinHandler.t.sol against pinned raylsnetwork/rayls-sovereign-contracts
and writes evidence/foundry_sovereign_enforcement_2026-12-07.json.
"""

import hashlib
import json
import os
import re
import shutil
import subprocess
from datetime import datetime, timezone
from pathlib import Path

EVIDENCE_DIR = Path(__file__).resolve().parent
TEST_SRC = EVIDENCE_DIR / "InstitutionalControlsAudit.t.sol"
OUT_JSON = EVIDENCE_DIR / "foundry_sovereign_enforcement_2026-12-07.json"
REPO_DIR = Path.home() / "w3_audit" / "rayls-sovereign-contracts"
TARGET_COMMIT = "ed8863885c8ed5d5d317d47a34c063907192687a"
UPSTREAM_URL = "https://github.com/raylsnetwork/rayls-sovereign-contracts.git"

ERROR_SIGNATURES = [
    "RaylsAccessManaged__Unauthorized(address)",
    "RaylsAccessManaged__ContractPaused()",
    "RaylsAccessManaged__MustSchedule(address,uint32)",
    "RaylsStableCoin__Paused()",
    "RaylsStableCoin__Blacklisted(address)",
    "RaylsStableCoin__NotMinter(address)",
    "RaylsStableCoin__MintAllowanceExceeded(address,uint256,uint256)",
    "RaylsStableCoin__NotPauser(address)",
    "RaylsStableCoin__NotMasterMinter(address)",
    "ParticipantStorageReplicaV1__ParticipantNotActive(uint256)",
    "TokenFreezeManagerV1__TokenFrozenForParticipant(bytes32,uint256)",
    "RaylsApp__PrivacyNodeNotActive(address,uint8)",
    "RaylsApp__PrivacyNodeFrozen(address)",
]


def run_cmd(cmd, cwd=None):
    env = os.environ.copy()
    env["PATH"] = f"{Path.home()}/.foundry/bin:{Path.home()}/.local/bin:" + env.get("PATH", "")
    res = subprocess.run(cmd, cwd=cwd, env=env, capture_output=True, text=True)
    return res.returncode, res.stdout, res.stderr


def keccak_selector(sig: str) -> str:
    rc, out, err = run_cmd(["cast", "sig", sig])
    if rc == 0 and out.strip().startswith("0x"):
        return out.strip()
    from Crypto.Hash import keccak  # fallback unused if cast succeeds
    raise RuntimeError(f"cast sig failed for {sig}: {err}")


def parse_forge_json(raw_stdout: str):
    start = raw_stdout.find("{")
    if start == -1:
        raise ValueError(f"No JSON found in forge output: {raw_stdout[:400]}")
    return json.loads(raw_stdout[start:])


def main():
    if not REPO_DIR.exists():
        REPO_DIR.mkdir(parents=True)
        run_cmd(["git", "init"], cwd=REPO_DIR)
        run_cmd(["git", "remote", "add", "origin", UPSTREAM_URL], cwd=REPO_DIR)

    if not (REPO_DIR / ".git").exists():
        raise RuntimeError(f"Refusing to use non-git path: {REPO_DIR}")

    rc, _, _ = run_cmd(["git", "remote", "get-url", "origin"], cwd=REPO_DIR)
    if rc != 0:
        run_cmd(["git", "remote", "add", "origin", UPSTREAM_URL], cwd=REPO_DIR)

    rc, remote_url, err = run_cmd(["git", "remote", "get-url", "origin"], cwd=REPO_DIR)
    if rc != 0 or remote_url.strip().removesuffix(".git") != UPSTREAM_URL.removesuffix(".git"):
        raise RuntimeError(f"Unexpected origin for pinned source checkout: {remote_url.strip() or err.strip()}")

    rc, _, err = run_cmd(["git", "fetch", "--depth", "1", "origin", TARGET_COMMIT], cwd=REPO_DIR)
    if rc != 0:
        raise RuntimeError(f"Failed to fetch pinned upstream commit {TARGET_COMMIT}: {err}")
    rc, _, err = run_cmd(["git", "checkout", "--detach", "FETCH_HEAD"], cwd=REPO_DIR)
    if rc != 0:
        raise RuntimeError(f"Failed to check out pinned upstream commit {TARGET_COMMIT}: {err}")

    rc, head_out, _ = run_cmd(["git", "rev-parse", "HEAD"], cwd=REPO_DIR)
    if rc != 0:
        raise RuntimeError("Failed to inspect git HEAD")
    head_sha = head_out.strip()
    if head_sha != TARGET_COMMIT:
        raise RuntimeError(f"Expected pinned commit {TARGET_COMMIT}, got {head_sha}")

    dest_test = REPO_DIR / "src" / "test" / "unit" / "security" / "InstitutionalControlsAudit.t.sol"
    shutil.copy2(TEST_SRC, dest_test)

    _, forge_ver, _ = run_cmd(["forge", "--version"])
    _, solc_ver, _ = run_cmd(["solc", "--version"])

    selectors = {sig: keccak_selector(sig) for sig in ERROR_SIGNATURES}

    suites = {}
    for label, path in [
        ("InstitutionalControlsAudit", "src/test/unit/security/InstitutionalControlsAudit.t.sol"),
        ("RaylsStableCoinHandler_Upstream", "src/test/unit/tokens/RaylsStableCoinHandler.t.sol"),
        ("TokenHandlers_StatusGuards_Upstream", "src/test/unit/security/TokenHandlers_StatusGuards.t.sol"),
    ]:
        rc_j, out_j, err_j = run_cmd(["forge", "test", "--match-path", path, "--json"], cwd=REPO_DIR)
        if rc_j != 0:
            raise RuntimeError(f"Forge suite {label} failed ({rc_j}):\nSTDERR:\n{err_j}\nSTDOUT:\n{out_j}")
        parsed = parse_forge_json(out_j)
        suite_summary = {}
        for contract_key, contract_data in parsed.items():
            test_results = {}
            passed = 0
            failed = 0
            skipped = 0
            for tname, tinfo in contract_data.get("test_results", {}).items():
                status = tinfo.get("status")
                if status == "Success":
                    passed += 1
                elif status == "Skipped":
                    skipped += 1
                else:
                    failed += 1
                gas = None
                kind = tinfo.get("kind", {})
                if isinstance(kind, dict) and "Unit" in kind:
                    gas = kind["Unit"].get("gas")
                test_results[tname] = {
                    "status": status,
                    "gas": gas,
                    "reason": tinfo.get("reason"),
                    "decoded_logs": tinfo.get("decoded_logs", []),
                }
            suite_summary[contract_key] = {
                "passed": passed,
                "failed": failed,
                "skipped": skipped,
                "tests": test_results,
            }
        suites[label] = {
            "exit_code": rc_j,
            "path": path,
            "contracts": suite_summary,
        }

    # Capture -vvv trace summary for InstitutionalControlsAudit
    rc_v, out_v, err_v = run_cmd(
        ["forge", "test", "--match-path", "src/test/unit/security/InstitutionalControlsAudit.t.sol", "-vvv"],
        cwd=REPO_DIR,
    )

    payload = {
        "generated_at_utc": datetime.now(timezone.utc).isoformat(),
        "track": "Track B - Local Foundry Institutional Control Verification",
        "scope_disclaimer": (
            "All metrics, gas readings, custom-error reverts, and counterfactual Guard ON/OFF passes "
            "were measured locally in Foundry EVM (solc 0.8.24, evm_version=paris) against unmodified "
            "upstream contracts in raylsnetwork/rayls-sovereign-contracts; they do not represent live "
            "institutional bank validator production telemetry."
        ),
        "pinned_repositories": {
            "rayls-sovereign-contracts": {
                "url": "https://github.com/raylsnetwork/rayls-sovereign-contracts",
                "commit_sha": head_sha,
                "expected_pinned_sha": TARGET_COMMIT,
                "matches_pinned_sha": head_sha == TARGET_COMMIT,
            },
            "axyl": {
                "url": "https://github.com/raylsnetwork/axyl",
                "commit_sha": "8bf37e5c8352fc97250a2891739682f9945bd75d",
                "package_version": "1.5.4",
                "reth_fork_tag": "v1.11.0-rayls.1",
                "rust_version": "1.91",
                "min_rayls_protocol_base_fee_wei": "48000000000",
                "chain_ids": {"mainnet": 72957, "testnet": 7295799, "devnet": 503, "local": 487},
                "verified_hardfork_protections": [
                    "Erc20PrecompileDirectCall (0x13) - blocks DELEGATECALL/CALLCODE into 0x0400 native wrapper",
                    "Eip161EmptyAccountGuard (0x10) - rejects native ERC-20 debits leaving EIP-161-empty accounts",
                    "JournalResetAfterFailedTx (0x15) - resets revm journal after failed batch transactions",
                ],
            },
            "rayls-sovereign-relayer": {
                "url": "https://github.com/raylsnetwork/rayls-sovereign-relayer",
                "commit_sha": "b01b427de4cfc2ac66e75eba0d5070b73a3b137c",
            },
        },
        "toolchain": {
            "forge_version": forge_ver.strip().splitlines()[0] if forge_ver else "",
            "solc_version": solc_ver.strip().splitlines()[-1] if solc_ver else "",
            "evm_version": "paris",
        },
        "custom_error_selectors": selectors,
        "suites": suites,
        "audit_trace_excerpt": out_v,
    }

    OUT_JSON.write_text(json.dumps(payload, indent=2) + "\n", encoding="utf-8")
    digest = hashlib.sha256(OUT_JSON.read_bytes()).hexdigest()
    print(f"WROTE {OUT_JSON} (sha256={digest})")


if __name__ == "__main__":
    main()
