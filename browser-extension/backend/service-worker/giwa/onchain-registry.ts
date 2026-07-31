/**
 * GIWA on-chain safety registry — the extension's first server-independent fact source.
 *
 * Every other fact Dambi uses is fetched from the registry proxy or the policy-rpc host.
 * This one is read straight off GIWA, so a GIWA transaction can still be explained when
 * that infrastructure is unreachable.
 *
 * The contract (`SafetyResolver`) indexes attestations issued on the GIWA-native EAS
 * predeploy and answers one question:
 *
 *     explain(chainId, target, selector)
 *       -> (label, signature, plainText, risk, revoked)
 *
 * Lookups resolve chain-specific rules first, then fall back to global rules keyed by
 * selector alone (`approve`, `setApprovalForAll`, …), so a token nobody has ever
 * registered still gets its approval flagged. Nothing registered at all -> `Unknown`,
 * which callers must treat as "not vouched for" rather than "safe".
 *
 * ADVISORY ONLY. Every failure path returns null: this must never be able to block a
 * signature that the local policy engine would have allowed, and it must never delay the
 * decision past its budget. See `lookupGiwaSafety` for the timeout.
 */
import { createPublicClient, http, type Address, type Hex } from "viem";

/** GIWA Sepolia. `cast chain-id` against the public RPC returns this. */
export const GIWA_SEPOLIA_CHAIN_ID = 91342;

const GIWA_RPC_URL = "https://sepolia-rpc.giwa.io";

/**
 * Deployed `SafetyResolver`. Injected at build time so a redeploy does not require a
 * code change; when unset the whole path stays dormant and every lookup returns null.
 */
const RESOLVER_ADDRESS: string =
  (typeof process !== "undefined" && process.env && process.env.GIWA_SAFETY_RESOLVER) ||
  "";

/** Mirrors `SafetyResolver.Risk`. Index is the on-chain uint8. */
export const GIWA_RISK = ["unknown", "safe", "caution", "danger"] as const;
export type GiwaRisk = (typeof GIWA_RISK)[number];

export interface GiwaExplanation {
  /** Human label for the target contract, e.g. "GIWA L1 출금". Empty for global rules. */
  readonly label: string;
  /** Canonical function signature, which lets the caller ABI-decode the arguments. */
  readonly signature: string;
  /** Plain-language description of what signing this does. */
  readonly plainText: string;
  readonly risk: GiwaRisk;
  /** True when the attestation was revoked; `risk` is forced to `unknown` on-chain. */
  readonly revoked: boolean;
  /** The attestation this answer came from, so callers can verify against EAS directly. */
  readonly uid: Hex;
}

const EXPLAIN_ABI = [
  {
    type: "function",
    name: "explain",
    stateMutability: "view",
    inputs: [
      { name: "chainId", type: "uint256" },
      { name: "target", type: "address" },
      { name: "selector", type: "bytes4" },
    ],
    outputs: [
      { name: "label", type: "string" },
      { name: "signature", type: "string" },
      { name: "plainText", type: "string" },
      { name: "risk", type: "uint8" },
      { name: "revoked", type: "bool" },
    ],
  },
  {
    type: "function",
    name: "uidFor",
    stateMutability: "view",
    inputs: [
      { name: "chainId", type: "uint256" },
      { name: "target", type: "address" },
      { name: "selector", type: "bytes4" },
    ],
    outputs: [{ type: "bytes32" }],
  },
] as const;

const giwaChain = {
  id: GIWA_SEPOLIA_CHAIN_ID,
  name: "GIWA Sepolia",
  nativeCurrency: { name: "Ether", symbol: "ETH", decimals: 18 },
  rpcUrls: { default: { http: [GIWA_RPC_URL] } },
} as const;

let client: ReturnType<typeof createPublicClient> | null = null;
function rpc() {
  if (!client) {
    client = createPublicClient({
      chain: giwaChain,
      transport: http(GIWA_RPC_URL, { timeout: LOOKUP_TIMEOUT_MS }),
    });
  }
  return client;
}

/**
 * The decision path has a hard budget and this is advisory, so it gets a short slice of
 * it. Overrunning yields null, exactly like a miss.
 */
const LOOKUP_TIMEOUT_MS = 1_500;

/**
 * Registry entries change on the order of releases, not seconds, and a signing prompt
 * often re-asks for the same (target, selector) pair. Cache both hits and misses so a
 * page hammering `approve` costs one round trip.
 */
const CACHE_TTL_MS = 5 * 60_000;
const cache = new Map<string, { at: number; value: GiwaExplanation | null }>();

export function isGiwaChain(chainId: unknown): boolean {
  return Number(chainId) === GIWA_SEPOLIA_CHAIN_ID;
}

/** Test seam — clears memoised client and cache. */
export function __resetGiwaRegistry(): void {
  client = null;
  cache.clear();
}

/**
 * Look up what a pending GIWA call does.
 *
 * @returns the explanation, or null when the chain is not GIWA, the resolver is not
 *          configured, nothing is registered, or anything at all goes wrong. Callers
 *          must treat null as "no information", never as "safe".
 */
export async function lookupGiwaSafety(
  chainId: unknown,
  target: string | undefined,
  selector: string | undefined,
): Promise<GiwaExplanation | null> {
  if (!isGiwaChain(chainId)) return null;
  if (!RESOLVER_ADDRESS) return null;
  if (!target || !/^0x[0-9a-fA-F]{40}$/.test(target)) return null;
  if (!selector || !/^0x[0-9a-fA-F]{8}$/.test(selector)) return null;

  const key = `${target.toLowerCase()}:${selector.toLowerCase()}`;
  const hit = cache.get(key);
  if (hit && Date.now() - hit.at < CACHE_TTL_MS) return hit.value;

  let value: GiwaExplanation | null = null;
  try {
    const args = [
      BigInt(GIWA_SEPOLIA_CHAIN_ID),
      target as Address,
      selector as Hex,
    ] as const;

    const [result, uid] = await withTimeout(
      Promise.all([
        rpc().readContract({
          address: RESOLVER_ADDRESS as Address,
          abi: EXPLAIN_ABI,
          functionName: "explain",
          args,
        }),
        rpc().readContract({
          address: RESOLVER_ADDRESS as Address,
          abi: EXPLAIN_ABI,
          functionName: "uidFor",
          args,
        }),
      ]),
      LOOKUP_TIMEOUT_MS,
    );

    const [label, signature, plainText, rawRisk, revoked] = result;
    const risk = GIWA_RISK[Number(rawRisk)] ?? "unknown";

    // Nothing registered. Cached as a miss so repeated prompts stay cheap.
    value = risk === "unknown" && !revoked && !signature ? null : {
      label,
      signature,
      plainText,
      risk,
      revoked,
      uid,
    };
  } catch (err) {
    console.debug("[Dambi] giwa.registry lookup failed (advisory)", err);
    value = null;
  }

  cache.set(key, { at: Date.now(), value });
  return value;
}

function withTimeout<T>(p: Promise<T>, ms: number): Promise<T> {
  return new Promise<T>((resolve, reject) => {
    const t = setTimeout(() => reject(new Error("giwa registry lookup timeout")), ms);
    p.then(
      (v) => {
        clearTimeout(t);
        resolve(v);
      },
      (e) => {
        clearTimeout(t);
        reject(e);
      },
    );
  });
}
