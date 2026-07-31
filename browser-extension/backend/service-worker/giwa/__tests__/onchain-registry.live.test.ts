/**
 * Live integration test against the deployed registry on GIWA Sepolia.
 *
 * The unit tests cover the enrichment logic in isolation; this one proves the parts that
 * only fail in reality — that the ABI matches the deployed contract, the address is right,
 * the viem client reaches GIWA, and the response decodes into the shape callers expect.
 *
 * Network-dependent, so it is opt-in:
 *
 *   GIWA_LIVE=1 npx vitest run backend/service-worker/giwa/__tests__/onchain-registry.live.test.ts
 *
 * Without the flag the suite skips rather than failing an offline CI run.
 */
import { beforeAll, describe, expect, it } from "vitest";

const LIVE = process.env.GIWA_LIVE === "1";

// Deployed 2026-07-31 on GIWA Sepolia (chainId 91342), verified on the explorer.
const RESOLVER = "0xcaeAD6743C3687A1E79093171F80C4aedCda95E8";

// GIWA's highest-traffic contract: the L1 withdrawal path.
const L2_TO_L1_MESSAGE_PASSER = "0x4200000000000000000000000000000000000016";
const INITIATE_WITHDRAWAL = "0xc2b3e5ac";
const WETH = "0x4200000000000000000000000000000000000006";
const UNWRAP = "0x2e1a7d4d";
const APPROVE = "0x095ea7b3";

type Mod = typeof import("../onchain-registry");
let mod: Mod;

describe.skipIf(!LIVE)("lookupGiwaSafety (live, GIWA Sepolia)", () => {
  beforeAll(async () => {
    // The module reads the resolver address once at import time.
    process.env.GIWA_SAFETY_RESOLVER = RESOLVER;
    mod = await import("../onchain-registry");
  });

  it("resolves a GIWA system contract through the chain tier", async () => {
    const out = await mod.lookupGiwaSafety(
      91342,
      L2_TO_L1_MESSAGE_PASSER,
      INITIATE_WITHDRAWAL,
    );

    expect(out).not.toBeNull();
    expect(out!.label).toBe("GIWA L1 출금");
    expect(out!.signature).toBe("initiateWithdrawal(address,uint256,bytes)");
    expect(out!.plainText).toContain("챌린지 기간");
    expect(out!.risk).toBe("caution");
    expect(out!.revoked).toBe(false);
    // A UID means the answer is backed by a real attestation the caller can verify
    // against EAS directly rather than trusting this index.
    expect(out!.uid).toMatch(/^0x[0-9a-f]{64}$/);
  });

  // The point of the global tier: a token nobody registered still gets its approval
  // flagged, because the hazard belongs to the action rather than to the address.
  it("flags approve on an address that was never registered", async () => {
    const out = await mod.lookupGiwaSafety(
      91342,
      "0x000000000000000000000000000000000000dEaD",
      APPROVE,
    );

    expect(out).not.toBeNull();
    expect(out!.signature).toBe("approve(address,uint256)");
    expect(out!.risk).toBe("danger");
    expect(out!.label).toBe("");
  });

  it("prefers the chain rule over the global rule for the same selector", async () => {
    const onWeth = await mod.lookupGiwaSafety(91342, WETH, UNWRAP);
    const elsewhere = await mod.lookupGiwaSafety(
      91342,
      "0x000000000000000000000000000000000000dEaD",
      UNWRAP,
    );

    expect(onWeth!.label).toBe("GIWA WETH");
    expect(elsewhere!.label).toBe("");
    // Same underlying function, different explanation depending on where it is called.
    expect(onWeth!.signature).toBe(elsewhere!.signature);
    expect(onWeth!.uid).not.toBe(elsewhere!.uid);
  });

  it("returns null for an unregistered selector rather than guessing", async () => {
    const out = await mod.lookupGiwaSafety(
      91342,
      "0x000000000000000000000000000000000000dEaD",
      "0x12345678",
    );
    expect(out).toBeNull();
  });

  it("returns null off GIWA without touching the network", async () => {
    expect(await mod.lookupGiwaSafety(1, WETH, APPROVE)).toBeNull();
    expect(await mod.lookupGiwaSafety(8453, WETH, APPROVE)).toBeNull();
  });

  it("serves repeat lookups from cache", async () => {
    mod.__resetGiwaRegistry();

    const t0 = Date.now();
    await mod.lookupGiwaSafety(91342, WETH, UNWRAP);
    const cold = Date.now() - t0;

    const t1 = Date.now();
    await mod.lookupGiwaSafety(91342, WETH, UNWRAP);
    const warm = Date.now() - t1;

    // A cached hit does no I/O at all; the cold one crossed the network.
    expect(warm).toBeLessThan(Math.max(cold, 5));
  });
});
