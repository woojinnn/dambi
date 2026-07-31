/**
 * Folds a GIWA on-chain registry answer into a locally-computed verdict.
 *
 * The rule is one-directional: on-chain data may only ever add caution. It can escalate
 * a `pass` to `warn`, and it can attach an explanation to an existing `warn`/`fail`, but
 * it can never downgrade a verdict the local policy engine reached on its own. A `safe`
 * label is context for the user, not permission — otherwise a compromised publisher key
 * could talk the extension out of a block it had already decided on.
 */
import type { MatchedPolicyDto, VerdictDto } from "../wasm-bridge.types";
import type { GiwaExplanation } from "./onchain-registry";

/** Policy id the enrichment reports under, so audit rows show where the reason came from. */
export const GIWA_REGISTRY_POLICY_ID = "giwa-onchain-registry";

/**
 * Render an explanation as the sentence the user sees. Prefers the plain-language text
 * from the attestation; falls back to the label or signature so an entry with a thin
 * description still says something more useful than a bare selector.
 */
export function giwaReason(e: GiwaExplanation): string {
  const head = e.label ? `${e.label} — ` : "";
  const body = e.plainText || e.signature || "";
  const tail = e.revoked
    ? " (이 항목은 폐기되어 더 이상 신뢰할 수 없습니다.)"
    : "";
  return `${head}${body}${tail}`.trim();
}

function toMatched(e: GiwaExplanation): MatchedPolicyDto {
  return {
    policy_id: GIWA_REGISTRY_POLICY_ID,
    reason: giwaReason(e),
    // `deny` is reserved for the local engine's own blocks; the registry only ever warns.
    severity: "warn",
    origin: "tx",
  };
}

/**
 * @param verdict the verdict the local policy engine produced
 * @param explanation the registry answer, or null when there was none
 * @returns the verdict to use — the original object when nothing applies
 */
export function enrichVerdictWithGiwa(
  verdict: VerdictDto,
  explanation: GiwaExplanation | null,
): VerdictDto {
  if (!explanation) return verdict;

  // A revoked entry is not a vouch. It still carries its text (so the UI can say why it
  // is no longer trusted) but must not drive an escalation on its own.
  const escalates = explanation.risk === "danger" && !explanation.revoked;

  if (verdict.kind === "pass") {
    if (!escalates) return verdict;
    return { kind: "warn", matched: [toMatched(explanation)] };
  }

  // Already warn/fail: keep the kind and the local reasons, append ours so the user sees
  // both why the engine stopped and what the call actually does.
  return {
    ...verdict,
    matched: [...verdict.matched, toMatched(explanation)],
  };
}
