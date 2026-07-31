# gasok-registry

On-chain **transaction-safety metadata** for GIWA.

Dambi is a pre-sign permission-scope analyzer (a browser extension). Decoding tells the
user *which function with which arguments*; it does not tell them what that call means or
how dangerous it is. This registry publishes that second layer — a human label, the
canonical signature, a plain-language description, and a risk level — as **EAS
attestations on GIWA**, so a wallet can resolve it at signing time with a single
`explain()` call and without reaching any Dambi server.

| | |
|---|---|
| `SafetyResolver` | [`0xcaeAD6743C3687A1E79093171F80C4aedCda95E8`](https://sepolia-explorer.giwa.io/address/0xcaeAD6743C3687A1E79093171F80C4aedCda95E8) — Verified |
| Network | GIWA Sepolia (chainId `91342`) |
| Schema UID | `0x5114032f38ad19ea68f67c57fe6f97e7024ee4e7c2dd7c877928d6a6c305bab5` |
| Registered | 10 global rules, 10 chain rules |

```
   data/entries.json          script/Publish.s.sol            EAS  0x4200…0021
   (authored)                 (selector re-derived from       (GIWA native predeploy)
       │                       the canonical signature)                │
       ▼                                │                              │ multiAttest
   scripts/verify-entries.sh ──gate──►  ├──────────────────────────────┤
   (cast sig reproduces every                                          │ onAttest hook
    declared selector)                                                 ▼
                                                          SafetyResolver  ← this repo
                                                          (chainId,target,selector) → UID
                                                                        │
                                                                        ▼ explain()
                                            browser extension · mobile wallet · dApp
```

> **Trust anchor:** EAS is the ledger and holds the attestations; this repo deploys only
> the lookup index. A client that does not trust the index can take the UID from
> `uidFor()` and read the attestation from EAS directly.

> **Curation:** the schema is public, so anyone can attest against it. The resolver
> indexes only attestations whose `attester` is the publisher; everything else is rejected
> at `onAttest` and never becomes readable through `explain()`.

---

## Repository layout

| Path | Tracked? | What it is |
|---|---|---|
| `data/entries.json` | source | The registered entries. The only file you hand-edit to change what the registry says. |
| `src/SafetyResolver.sol` | source | The lookup index and EAS resolver hooks. Deployed contract. |
| `src/eas/IEAS.sol` | source | EAS types vendored **verbatim** from the implementation deployed on GIWA, so struct layouts match the live contract. |
| `script/Deploy.s.sol` | source | Deploys the resolver, then registers the schema against it. |
| `script/Publish.s.sol` | source | Builds and broadcasts the `multiAttest` batches. |
| `script/PrintCalldata.s.sol` | source | Emits the same calldata offline, for the `cast send` path (see [HTTP 429](#when-step-3-hits-http-429)). |
| `scripts/verify-entries.sh` | source | Pre-publish gate: recomputes every selector with `cast sig`. |
| `scripts/evidence.sh` | source | Runs the on-chain checks and the extension integration tests in one pass. |
| `out/`, `cache/`, `broadcast/`, `out-calldata/` | gitignored | Foundry and script output. All reproducible. |
| `lib/` | gitignored | `forge install foundry-rs/forge-std`. |

---

## The lookup model

`explain(chainId, target, selector)` resolves in a fixed order:

| Tier | Key | Covers |
|---|---|---|
| 1. chain rule | `(chainId, target, selector)` | A specific contract. GIWA system contracts — the L1 withdrawal path, the standard bridge, WETH. |
| 2. global rule | `selector` alone (registered with `target == address(0)`) | Hazards that belong to the **action** rather than to any one address: `approve`, `setApprovalForAll`, `permit`. |
| 3. neither | — | `Unknown`. Callers must read this as *"nothing is vouched for"*, not as *"safe"*. |

The global tier exists because the risk in a standard-interface call is a property of the
interface, not of the deployment. An unlimited `approve` is the same hazard on a token
nobody has ever registered, so keying those by selector alone means coverage does not have
to be enumerated per address.

`explain()` returns `(label, signature, plainText, risk, revoked)`. A revoked entry keeps
its text — so a client can say *why* it is no longer trusted — but its risk is forced back
to `Unknown`: a retracted vouch is not a vouch.

---

## Why EAS

GIWA ships EAS as a native predeploy:

| Address | Contract | Implementation | Version |
|---|---|---|---|
| `0x4200000000000000000000000000000000000021` | EAS | `0xbEc660b456B84A081E90aF29BE43385BDa5bF7b6` | 1.4.1-beta.3 |
| `0x4200000000000000000000000000000000000020` | SchemaRegistry | `0x70DE55BC0bfBC52C5D0CCA1DA5816c2428886A34` | 1.3.1-beta.2 |

GIWA already runs **Dojang** on top of it — *"a service that issues offchain information as
onchain attestations on the GIWA chain"*. Dojang attests to facts about **wallets**
(Verified Address, Balance); this registry attests to facts about **calls**. Different
subjects, same storage layer, so there is no reason to stand up a parallel ledger.

Revocation is the other reason. `revoke` is part of the EAS standard, which means a
mis-registered entry is retracted in one transaction and every client sees it immediately —
no client release, no cache invalidation protocol to design.

---

## Why a resolver contract

EAS looks attestations up by UID and offers no reverse index. A wallet at signing time has
`(chainId, target, selector)` and no UID, so EAS alone cannot answer the question that
matters.

Registering `SafetyResolver` as the schema's resolver makes EAS call it on every attest and
revoke. The hook maintains the reverse index at write time, which keeps the read path to a
single `view` call. That also gates curation: `onAttest` returning `false` makes EAS revert
the attestation, so the publisher check lives in the same place as the index.

Deployment cost, measured against GIWA RPC: **1,498,924 gas (~0.0000015 ETH)**.

---

## What is registered

### Global rules (10)

Derived from `../registryV2/manifests/standard/`. There are 14 manifests, but `approve`,
`transferFrom` and `setApprovalForAll` share selectors across ERC-20/721/1155, so they
collapse to 10 unique selectors.

| Selector | Signature | Risk |
|---|---|---|
| `0x095ea7b3` | `approve(address,uint256)` | Danger |
| `0xa22cb465` | `setApprovalForAll(address,bool)` | Danger |
| `0xd505accf` | `permit(address,address,uint256,uint256,uint8,bytes32,bytes32)` | Danger |
| `0x23b872dd` `0x42842e0e` `0xa9059cbb` `0xb88d4fde` `0xf242432a` | transfer family | Caution |
| `0xd0e30db0` `0x2e1a7d4d` | WETH `deposit` / `withdraw` | Safe |

### Chain rules (10)

GIWA system contracts, all verified on the explorer.

| Contract | Registered functions |
|---|---|
| `0x4200…0016` L2ToL1MessagePasser | `initiateWithdrawal` — the L1 withdrawal path, 7M+ calls |
| `0x4200…0010` L2StandardBridge | `withdraw` `withdrawTo` `bridgeETH` `bridgeETHTo` `bridgeERC20` `bridgeERC20To` |
| `0x4200…0006` WETH | `deposit` `withdraw` — 170k+ calls |
| `0x4200…0007` L2CrossDomainMessenger | `sendMessage` |

Every `…To` variant is **Danger**. Those take the recipient as an argument, which is the
shape phishing and drainer flows abuse: the call looks routine and only the destination is
swapped. `test_withdrawToVariants_areDanger` pins the classification.

WETH's `deposit` and `withdraw` are registered as chain rules even though the same
selectors exist as global rules. That overlap is deliberate — it exercises tier precedence
against the live deployment. On the WETH predeploy the answer carries the `GIWA WETH`
label; anywhere else the global description is returned.

---

## Relationship to registryV2

Both are called registries and they are easy to confuse. They do different jobs.

| | [`../registryV2`](../registryV2) | this repo |
|---|---|---|
| Answers | *which function, which arguments* (calldata decoding) | *what it means, how risky* (labelling) |
| Payload | decoder bundles — ABI fragment, trigger, `policy_rpc` | attestations — label, signature, plainText, risk |
| Storage | private GCS bucket behind a Cloud Run proxy | GIWA on-chain EAS |
| Integrity | detached KMS signature, public key pinned into the extension build | on-chain publisher check + EAS `revoke` |
| Retraction | requires a client release | one transaction |

They are not alternatives. The extension still decodes with registryV2 bundles; this
registry adds meaning and risk on top, and the lookup runs *after* the existing verdict
pipeline has finished.

registryV2 is also the upstream for the data: the selectors and canonical signatures of the
10 global rules were extracted from `manifests/standard/`, while the risk levels and
descriptions were written here. The two formats differ, so there is no automatic sync —
extraction is a manual step that updates `data/entries.json`.

---

## Extension integration

Two modules under `../browser-extension/backend/service-worker/giwa/`, plus one call site
in `orchestrator.ts`.

- **`onchain-registry.ts`** — reads `explain()` over GIWA RPC. 5-minute cache, 1.5s
  timeout, and **every failure path returns null**. Every other fact the extension uses
  arrives through the registry proxy or the policy-rpc host; this is the one that does not.
- **`verdict-enrichment.ts`** — merges the answer into the Verdict under the one-directional
  rule described in [Design constraints](#design-constraints).

The existing fail-closed bundle pipeline is untouched. Outside the new block, the only edit
to `orchestrator.ts` is `const { verdict }` becoming a `let`, and the extension's full
suite of 1,239 tests still passes.

Integration is verified in three layers, kept separate because each one passes while the
next is broken:

| Test | What it establishes |
|---|---|
| `verdict-enrichment.test.ts` | The merge respects the one-directional constraint. |
| `onchain-registry.live.test.ts` | The lookup resolves against the **deployed** contract (`GIWA_LIVE=1`). |
| `giwa-orchestrator-wiring.test.ts` | `decideMessage` actually reaches the lookup, with the right chainId, target and selector. |

---

## Quick start

```bash
forge install foundry-rs/forge-std

bash scripts/verify-entries.sh   # gate: cast sig reproduces all 20 declared selectors
forge test -vvv
forge test --gas-report
```

## Deploy & publish

```bash
# 1. deploy the resolver + register the schema against it
#    Do NOT pass --verify. GIWA (91342) is not in foundry's built-in chain list, and
#    configuring it makes the script abort with "Chain 91342 not supported" before it
#    runs. Verification is step 2.
PRIVATE_KEY=0x… forge script script/Deploy.s.sol --rpc-url giwa_sepolia --broadcast

# 2. verify the source (--chain-id takes the number directly)
forge verify-contract <RESOLVER> src/SafetyResolver.sol:SafetyResolver \
  --chain-id 91342 \
  --verifier blockscout \
  --verifier-url https://sepolia-explorer.giwa.io/api/ \
  --constructor-args $(cast abi-encode "constructor(address,address)" \
      0x4200000000000000000000000000000000000021 <PUBLISHER>)

# 3. publish the 20 entries as two multiAttest batches
SCHEMA_UID=0x… PRIVATE_KEY=0x… forge script script/Publish.s.sol \
  --rpc-url giwa_sepolia --broadcast
```

Re-running a batch is harmless: the resolver overwrites the index slot for a key it already
holds, and the rule counters do not double-count.

### When step 3 hits HTTP 429

`forge script` records a transaction by *executing* it against a fork, so `multiAttest`
reads EAS storage for all 20 attestations in a burst. GIWA's public RPC rate-limits that.
Throttling does not help — `--compute-units-per-second`, `--fork-retry-backoff` and
`--skip-simulation` all still trip it, because the script has to run the call locally
either way.

Building the calldata offline avoids execution entirely and leaves `cast send` with two RPC
calls (`eth_estimateGas`, `eth_sendRawTransaction`):

```bash
SCHEMA_UID=0x… forge script script/PrintCalldata.s.sol
cast send 0x4200000000000000000000000000000000000021 <CALLDATA> \
  --private-key $PRIVATE_KEY --rpc-url https://sepolia-rpc.giwa.io
```

---

## Verification

```bash
# chain rule — the L1 withdrawal path
cast call <RESOLVER> "explain(uint256,address,bytes4)(string,string,string,uint8,bool)" \
  91342 0x4200000000000000000000000000000000000016 0xc2b3e5ac \
  --rpc-url https://sepolia-rpc.giwa.io
#   → "GIWA L1 출금", "initiateWithdrawal(address,uint256,bytes)", "…", 2 (Caution), false

# global fallback — an address and a chain that were never registered
cast call <RESOLVER> "explain(uint256,address,bytes4)(string,string,string,uint8,bool)" \
  1 0x000000000000000000000000000000000000dEaD 0x095ea7b3 \
  --rpc-url https://sepolia-rpc.giwa.io
#   → "", "approve(address,uint256)", "…", 3 (Danger), false

# cross-check against the ledger, bypassing the index
cast call <RESOLVER> "uidFor(uint256,address,bytes4)(bytes32)" \
  91342 0x4200000000000000000000000000000000000016 0xc2b3e5ac \
  --rpc-url https://sepolia-rpc.giwa.io
cast call 0x4200000000000000000000000000000000000021 "getAttestation(bytes32)" <UID> \
  --rpc-url https://sepolia-rpc.giwa.io
```

The same calls are runnable from the explorer's **Read Contract** tab.
`scripts/evidence.sh` runs all of the above plus the extension integration tests in one
pass.

---

## Design constraints

- **On-chain holds metadata only.** The registry says what a call is and how risky it
  looks; whether to warn or block stays with the Cedar policy engine inside the extension.
  Splitting the two means judgement changes need no on-chain migration, and metadata
  updates need no client release.
- **Risk can only be raised.** Enrichment may escalate a `pass` to `warn` and may attach an
  explanation to an existing warn/fail, but it can never soften a verdict the local engine
  reached on its own. Without that rule a compromised publisher key would be a way to talk
  a client out of a block it had already decided on. `verdict-enrichment.test.ts` pins it.
- **Only the publisher is indexed.** `onAttest` rejects any other attester, so a third
  party cannot get a label served as though Dambi had vouched for it.
- **Selectors are re-derived, never trusted.** `Publish.s.sol` computes each selector from
  the canonical signature rather than reading the `selector` field, and
  `scripts/verify-entries.sh` gates on the two agreeing. A typo would have to be in the
  signature itself, which is the part a reviewer can read.
- **Advisory at the client.** The lookup has a 1.5s budget and returns null on any failure,
  so a registry outage cannot delay or block a signature the local engine already cleared.

---

## What this adds to Dambi

- A data path that **does not depend on Dambi infrastructure**. Everything else routes
  through the registry proxy or the policy-rpc host; clients read this one straight off the
  chain.
- **Retraction.** Correcting a bad entry previously meant waiting on a client release; it is
  now one transaction, effective for every client at once.
- **Third-party read access.** `explain()` is a public `view` function — no API key, no
  agreement. It is the first path by which a wallet or dApp outside the Dambi extension can
  use data Dambi curates.
- **Chain coverage becomes a data problem.** `chainId` is part of the lookup key, so
  supporting another EVM chain means registering entries, not redeploying the contract.

## Next

- **Registration automation.** registryV2 holds ABIs and selectors for 21 protocols and can
  serve as the extraction source, but the formats differ and there is no sync today. Wrapping
  the recurring extract-and-verify loop in a script comes first.
- **More publishers.** `_index()` currently accepts a single publisher. Widening that to an
  allowlist is the first step; opening it further is a direction, not a validated design.
- **Composite transactions.** Lookups answer per `(target, selector)`. Multicall is covered
  by the same data if the client decomposes the inner calls and queries each one — that
  decomposition lives in the extension and is not implemented yet.
- **Mainnet.** `SafetyResolver` takes the EAS address as a constructor argument, so the
  contract carries no deployment-target dependency. The same code deploys and the entries
  are re-registered; the testnet registry stays as staging.

## License

Apache-2.0 (follows the repository root `LICENSE`).
