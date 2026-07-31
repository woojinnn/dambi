#!/usr/bin/env bash
# verify-entries — recompute every selector in data/entries.json from its own signature
# and fail on any mismatch. Run this before publishing: a wrong selector would make the
# registry label the wrong call, which is worse than labelling nothing.
#
# Needs only foundry (`cast`) and node, both of which this project already requires.
#
#   bash scripts/verify-entries.sh
#
# Exit 0 = every selector reproduces. Non-zero = at least one does not.
set -uo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.." || exit 1

ENTRIES="data/entries.json"
[ -f "$ENTRIES" ] || { echo "FATAL: $ENTRIES not found"; exit 2; }

RC=0
TOTAL=0

# tier<TAB>selector<TAB>signature
while IFS=$'\t' read -r tier declared signature; do
  [ -z "${signature:-}" ] && continue
  TOTAL=$((TOTAL + 1))
  computed="$(cast sig "$signature" 2>/dev/null)"
  if [ "$computed" != "$declared" ]; then
    printf '  MISMATCH [%s] %s\n    declared: %s\n    computed: %s\n' \
      "$tier" "$signature" "$declared" "${computed:-<cast failed>}"
    RC=1
  fi
done < <(node -e '
  const j = require("./data/entries.json");
  for (const e of j.global) console.log(["global", e.selector, e.signature].join("\t"));
  for (const e of j.chain)  console.log(["chain",  e.selector, e.signature].join("\t"));
')

if [ "$RC" = "0" ]; then
  echo "selector 재현 OK ✓  (${TOTAL}건 전부 일치)"
else
  echo "selector 재현 실패 — 위 항목을 고치기 전에는 발행하지 말 것"
fi
exit "$RC"
