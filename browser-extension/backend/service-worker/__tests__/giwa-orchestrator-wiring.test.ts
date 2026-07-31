/**
 * Proves the orchestrator actually reaches the GIWA registry on a GIWA transaction.
 *
 * The unit tests cover `enrichVerdictWithGiwa` in isolation and the live test proves the
 * lookup resolves against the deployed contract. Neither shows that `decideInner` calls
 * the lookup at all — that wiring was only ever confirmed by reading the code. This test
 * closes that gap without a wallet, a dApp, or a network: it drives `decideMessage` with a
 * synthetic GIWA transaction and asserts the lookup was invoked with the right arguments.
 *
 * The registry module itself is mocked here on purpose. What is under test is the call
 * site, not the contract.
 */
import { beforeEach, describe, expect, it, vi } from "vitest";
import { RequestType, type Message } from "@lib/types";

const ACTOR_A = "0x1111111111111111111111111111111111111111";
const ACTOR_B = "0x2222222222222222222222222222222222222222";
const ACTOR_C = "0x3333333333333333333333333333333333333333";
const GIWA_WETH = "0x4200000000000000000000000000000000000006";
const APPROVE_CALLDATA = `0x095ea7b3${"0".repeat(128)}`;

const mocks = vi.hoisted(() => {
  const store = new Map<string, unknown>();
  const read = async (keys?: unknown) => {
    if (keys === undefined || keys === null) return Object.fromEntries(store);
    if (typeof keys === "string") return { [keys]: store.get(keys) };
    if (Array.isArray(keys))
      return Object.fromEntries(keys.map((k) => [k, store.get(String(k))]));
    return Object.fromEntries(
      Object.entries(keys as Record<string, unknown>).map(([k, d]) => [
        k,
        store.has(k) ? store.get(k) : d,
      ]),
    );
  };
  const area = {
    get: vi.fn(read),
    set: vi.fn(async (entries: Record<string, unknown>) => {
      for (const [k, v] of Object.entries(entries)) store.set(k, v);
    }),
  };

  return {
    lookupGiwaSafety: vi.fn<(...a: unknown[]) => Promise<unknown>>(
      async () => null,
    ),
    browser: {
      storage: { session: area, local: area },
      windows: {
        create: vi.fn(async () => ({ id: 1 })),
        remove: vi.fn(async () => undefined),
        onRemoved: { addListener: vi.fn(), removeListener: vi.fn() },
      },
      runtime: {
        getURL: vi.fn((p: string) => `chrome-extension://dambi/${p}`),
        sendMessage: vi.fn(async () => undefined),
        onMessage: { addListener: vi.fn(), removeListener: vi.fn() },
      },
    },
  };
});

vi.mock("webextension-polyfill", () => ({ default: mocks.browser }));
vi.mock("../giwa/onchain-registry", () => ({
  lookupGiwaSafety: mocks.lookupGiwaSafety,
  isGiwaChain: (c: unknown) => Number(c) === 91342,
  GIWA_SEPOLIA_CHAIN_ID: 91342,
}));
vi.mock("../policies-loader", () => ({
  ensureDefaultPoliciesInstalled: vi.fn(async () => undefined),
}));
vi.mock("../storage", () => ({
  pendingPut: vi.fn(async () => undefined),
  pendingDelete: vi.fn(async () => undefined),
  auditAppend: vi.fn(async () => undefined),
}));
vi.mock("../wasm-bridge", () => ({
  EngineError: class extends Error {
    constructor(
      readonly kind: string,
      m: string,
    ) {
      super(m);
    }
  },
  planActionRpcV2: vi.fn(async () => []),
  // A clean pass, so anything other than `pass` in the result came from the GIWA path.
  evaluateActionV2: vi.fn(async () => ({ kind: "pass" })),
}));
vi.mock("../policy-store/resolve", () => ({
  resolveBundlesForWallet: vi.fn(async () => []),
  resolveBundlesForWalletWithFaults: vi.fn(async () => ({
    bundles: [],
    renderFaults: [],
  })),
  isWalletRegistered: vi.fn(async () => true),
  defRefForPolicyId: vi.fn(async () => null),
  filterForAction: (b: unknown[]) => b,
  collectActionMetas: () => [{}],
}));
vi.mock("../dashboard/current-user", () => ({
  getCurrentUserId: vi.fn(async () => "u-test"),
}));
vi.mock("../policy-rpc", () => ({
  dispatchCallsV2: vi.fn(async () => ({})),
  formatAuditMatched: () => [],
}));
vi.mock("../adapter-loader/declarative-route", () => ({
  tryDeclarativeRouteV3: vi.fn(async () => ({
    kind: "miss",
    reason: "bundle_not_installed",
  })),
}));
vi.mock("../sig-routing", () => ({
  routeTypedSignaturePayload: vi.fn(async () => null),
  TypedDataRouteError: class extends Error {},
  normalizeTypedDataPayload: (r: unknown) => r,
  typedDataDomainChainId: () => null,
}));
vi.mock("../venue/collect-hl-leverage", () => ({
  collectHlLeverage: vi.fn(async () => ({})),
  noteHlLeverageUpdate: vi.fn(() => undefined),
}));
vi.mock("../venue/collect-order-enrichment", () => ({
  collectOrderEnrichment: vi.fn(async () => ({})),
}));
vi.mock("../venue/resolve-order-symbol", () => ({
  resolveOrderSymbol: vi.fn(async () => undefined),
}));

import { decideMessage } from "../orchestrator";

/**
 * `decideMessage` serialises per actor, and these tests deliberately leave their decisions
 * parked on the confirm window. A shared `from` would make the second test queue behind
 * the first forever, so each case gets its own actor.
 */
function tx(
  chainId: number,
  to: string,
  data: string,
  requestId: string,
  from: string,
): Message {
  return {
    requestId,
    data: {
      type: RequestType.TRANSACTION,
      chainId,
      hostname: "app.example",
      transaction: { from, to, value: "0x0", data },
    },
  } as Message;
}

/**
 * A warn/fail verdict parks `decideMessage` on a confirm window waiting for the user, so
 * awaiting it here would hang. What this file is proving is that the registry gets
 * queried at all, which happens well before that — so fire the decision, wait for the
 * call, and let the pending promise go. Verdict-shaping is covered by the
 * `verdict-enrichment` unit tests, which need no orchestrator at all.
 */
function decide(message: Message): void {
  void decideMessage(message, { onAwaitingUser: vi.fn() }).catch(() => undefined);
}

describe("orchestrator → GIWA registry wiring", () => {
  beforeEach(() => {
    mocks.lookupGiwaSafety.mockReset();
    mocks.lookupGiwaSafety.mockResolvedValue(null);
  });

  it("queries the registry with the chain, target and selector of a GIWA transaction", async () => {
    decide(tx(91342, GIWA_WETH, APPROVE_CALLDATA, "giwa-1", ACTOR_A));

    await vi.waitFor(() => expect(mocks.lookupGiwaSafety).toHaveBeenCalled());

    const [chainId, target, selector] = mocks.lookupGiwaSafety.mock.calls[0]!;
    expect(chainId).toBe(91342);
    expect(String(target).toLowerCase()).toBe(GIWA_WETH.toLowerCase());
    expect(selector).toBe("0x095ea7b3");
  });

  // The module short-circuits off-GIWA on its own, but the call site must still hand it
  // the real chain id rather than assuming GIWA.
  it("passes the actual chain id through on a non-GIWA transaction", async () => {
    decide(tx(1, GIWA_WETH, APPROVE_CALLDATA, "mainnet-1", ACTOR_B));

    await vi.waitFor(() => expect(mocks.lookupGiwaSafety).toHaveBeenCalled());
    expect(mocks.lookupGiwaSafety.mock.calls[0]![0]).toBe(1);
  });

  // Advisory means advisory: a registry outage must not stop the decision from reaching
  // a verdict. If the rejection were unhandled the orchestrator would never get there.
  it("keeps going when the registry lookup rejects", async () => {
    mocks.lookupGiwaSafety.mockRejectedValue(new Error("rpc down"));

    decide(tx(91342, GIWA_WETH, APPROVE_CALLDATA, "giwa-boom", ACTOR_C));

    await vi.waitFor(() => expect(mocks.lookupGiwaSafety).toHaveBeenCalled());
    // Reaching the confirm-window stage at all means the rejection did not escape.
    await vi.waitFor(() => expect(mocks.browser.windows.create).toHaveBeenCalled());
  });
});
