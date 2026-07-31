import { describe, expect, it } from "vitest";

import type { VerdictDto } from "../../wasm-bridge.types";
import type { GiwaExplanation } from "../onchain-registry";
import {
  GIWA_REGISTRY_POLICY_ID,
  enrichVerdictWithGiwa,
  giwaReason,
} from "../verdict-enrichment";

function explanation(over: Partial<GiwaExplanation> = {}): GiwaExplanation {
  return {
    label: "",
    signature: "approve(address,uint256)",
    plainText: "이 앱이 당신의 토큰을 대신 꺼내 쓸 수 있게 허용합니다.",
    risk: "danger",
    revoked: false,
    uid: "0xabc",
    ...over,
  };
}

const PASS: VerdictDto = { kind: "pass" };
const WARN: VerdictDto = {
  kind: "warn",
  matched: [
    { policy_id: "local-warn", reason: "local reason", severity: "warn", origin: "tx" },
  ],
};
const FAIL: VerdictDto = {
  kind: "fail",
  matched: [
    { policy_id: "unlimited-approval-deny", reason: "blocked", severity: "deny", origin: "action" },
  ],
};

describe("enrichVerdictWithGiwa", () => {
  it("leaves the verdict untouched when there is no registry answer", () => {
    expect(enrichVerdictWithGiwa(PASS, null)).toBe(PASS);
    expect(enrichVerdictWithGiwa(FAIL, null)).toBe(FAIL);
  });

  it("escalates pass to warn on a danger entry", () => {
    const out = enrichVerdictWithGiwa(PASS, explanation());
    expect(out.kind).toBe("warn");
    expect(out.matched?.[0]?.policy_id).toBe(GIWA_REGISTRY_POLICY_ID);
    expect(out.matched?.[0]?.reason).toContain("대신 꺼내 쓸 수");
  });

  it("leaves pass alone for anything below danger", () => {
    for (const risk of ["unknown", "safe", "caution"] as const) {
      expect(enrichVerdictWithGiwa(PASS, explanation({ risk }))).toBe(PASS);
    }
  });

  // The registry must not be able to talk the engine out of a block it already made:
  // a compromised publisher key would otherwise be a way to unblock drains.
  it("never downgrades a local fail, even for a safe entry", () => {
    const out = enrichVerdictWithGiwa(FAIL, explanation({ risk: "safe" }));
    expect(out.kind).toBe("fail");
    expect(out.matched).toHaveLength(2);
    expect(out.matched?.[0]?.policy_id).toBe("unlimited-approval-deny");
  });

  it("never downgrades a local warn", () => {
    const out = enrichVerdictWithGiwa(WARN, explanation({ risk: "safe" }));
    expect(out.kind).toBe("warn");
    expect(out.matched?.[0]?.reason).toBe("local reason");
  });

  it("keeps the local reasons and appends its own", () => {
    const out = enrichVerdictWithGiwa(WARN, explanation());
    expect(out.matched?.map((m) => m.policy_id)).toEqual([
      "local-warn",
      GIWA_REGISTRY_POLICY_ID,
    ]);
  });

  // A revoked entry is not a vouch. It still carries text so the UI can explain why it
  // is no longer trusted, but it must not be the thing that raises an alarm on its own.
  it("does not escalate on a revoked entry", () => {
    const out = enrichVerdictWithGiwa(PASS, explanation({ revoked: true }));
    expect(out.kind).toBe("pass");
  });

  it("reports as warn severity, never deny", () => {
    const out = enrichVerdictWithGiwa(PASS, explanation());
    expect(out.matched?.[0]?.severity).toBe("warn");
  });
});

describe("giwaReason", () => {
  it("prefixes the label when there is one", () => {
    expect(giwaReason(explanation({ label: "GIWA L1 출금", plainText: "출금을 시작합니다." })))
      .toBe("GIWA L1 출금 — 출금을 시작합니다.");
  });

  it("falls back to the signature when there is no description", () => {
    expect(giwaReason(explanation({ plainText: "" }))).toBe("approve(address,uint256)");
  });

  it("flags revoked entries in the text", () => {
    expect(giwaReason(explanation({ revoked: true }))).toContain("폐기되어");
  });
});
