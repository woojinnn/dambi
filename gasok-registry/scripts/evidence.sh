#!/usr/bin/env bash
# evidence — one screenshot's worth of proof that the deployed contract drives the MVP.
#
#   bash scripts/evidence.sh
#
# Checks, in order:
#   1. the contract exists on GIWA and is wired to the EAS predeploy
#   2. it is Verified on the explorer
#   3. all 20 entries are published
#   4. the two lookup tiers answer correctly, including the cross-chain fallback
#   5. the browser extension's own lookup function resolves against it (live test)
set -uo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.." || exit 1

RESOLVER="${RESOLVER:-0xcaeAD6743C3687A1E79093171F80C4aedCda95E8}"
RPC="${RPC:-https://sepolia-rpc.giwa.io}"
EAS="0x4200000000000000000000000000000000000021"
EXT_DIR="../browser-extension"

L2_TO_L1="0x4200000000000000000000000000000000000016"
WETH="0x4200000000000000000000000000000000000006"
WITHDRAW_SEL="0xc2b3e5ac"
UNWRAP_SEL="0x2e1a7d4d"
APPROVE_SEL="0x095ea7b3"
UNREGISTERED="0x000000000000000000000000000000000000dEaD"

EXPLAIN_SIG="explain(uint256,address,bytes4)(string,string,string,uint8,bool)"

hr() { printf '%s\n' "────────────────────────────────────────────────────────────"; }
head() { printf '\n\033[1m%s\033[0m\n' "$*"; hr; }

printf '\033[1m GIWA 거래 안전 레지스트리 — 동작 증거 \033[0m\n'
printf ' resolver : %s\n' "$RESOLVER"
printf ' chain    : GIWA Sepolia (91342)\n'
printf ' 시각      : %s\n' "$(date '+%Y-%m-%d %H:%M:%S %Z')"

head "1. 배포 및 EAS 연결"
CODE="$(cast code "$RESOLVER" --rpc-url "$RPC")"
printf '  블록번호        : %s\n' "$(cast block-number --rpc-url "$RPC")"
printf '  배포 바이트코드   : %s bytes\n' "$(( (${#CODE} - 2) / 2 ))"
printf '  eas()           : %s\n' "$(cast call "$RESOLVER" 'eas()(address)' --rpc-url "$RPC")"
printf '  publisher()     : %s\n' "$(cast call "$RESOLVER" 'publisher()(address)' --rpc-url "$RPC")"

head "2. 익스플로러 소스 검증 상태"
curl -s "https://sepolia-explorer.giwa.io/api/v2/addresses/${RESOLVER}" \
  | node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>{const j=JSON.parse(s);
      console.log("  is_verified     :", j.is_verified);
      console.log("  name            :", j.name);})'
printf '  URL             : https://sepolia-explorer.giwa.io/address/%s\n' "$RESOLVER"

head "3. 등재 건수"
printf '  globalRuleCount : %s\n' "$(cast call "$RESOLVER" 'globalRuleCount()(uint256)' --rpc-url "$RPC")"
printf '  chainRuleCount  : %s\n' "$(cast call "$RESOLVER" 'chainRuleCount()(uint256)' --rpc-url "$RPC")"

head "4-a. chain tier — 기와 최다 트래픽 컨트랙트 (L1 출금)"
cast call "$RESOLVER" "$EXPLAIN_SIG" 91342 "$L2_TO_L1" "$WITHDRAW_SEL" --rpc-url "$RPC" | sed 's/^/  /'

head "4-b. global tier — 등재된 적 없는 주소의 approve"
cast call "$RESOLVER" "$EXPLAIN_SIG" 91342 "$UNREGISTERED" "$APPROVE_SEL" --rpc-url "$RPC" | sed 's/^/  /'

head "4-c. 다체인 — 등재된 적 없는 체인(이더리움 메인넷) 질의"
cast call "$RESOLVER" "$EXPLAIN_SIG" 1 "$UNREGISTERED" "$APPROVE_SEL" --rpc-url "$RPC" | sed 's/^/  /'

head "4-d. 우선순위 — 같은 selector, 다른 주소"
printf '  [GIWA WETH predeploy]\n'
cast call "$RESOLVER" "$EXPLAIN_SIG" 91342 "$WETH" "$UNWRAP_SEL" --rpc-url "$RPC" | sed 's/^/    /'
printf '  [임의 주소 — global 폴백]\n'
cast call "$RESOLVER" "$EXPLAIN_SIG" 91342 "$UNREGISTERED" "$UNWRAP_SEL" --rpc-url "$RPC" | sed 's/^/    /'

head "4-e. 미등재 selector — Unknown fail-safe"
cast call "$RESOLVER" "$EXPLAIN_SIG" 91342 "$UNREGISTERED" 0x12345678 --rpc-url "$RPC" | sed 's/^/  /'

head "5. 브라우저 확장이 이 컨트랙트를 실제로 조회하는가"
if [ -d "$EXT_DIR" ]; then
  ( cd "$EXT_DIR" && GIWA_LIVE=1 GIWA_SAFETY_RESOLVER="$RESOLVER" \
      npx vitest run \
        backend/service-worker/giwa \
        backend/service-worker/__tests__/giwa-orchestrator-wiring.test.ts \
        --reporter=verbose 2>&1 \
      | grep -E "✓|✗|×|Tests|Test Files" | sed 's/^/  /' )
else
  printf '  (browser-extension 디렉터리를 찾을 수 없어 건너뜀)\n'
fi

head "6. 확장 전체 테스트 — 기존 동작 회귀 없음"
if [ -d "$EXT_DIR" ]; then
  ( cd "$EXT_DIR" && npx vitest run 2>&1 | grep -E "Test Files|Tests " | sed 's/^/  /' )
fi

hr
printf '\033[1m 요약 \033[0m\n'
printf '  (a) GIWA 테스트넷 배포   : 위 1번\n'
printf '  (c) 익스플로러 URL       : 위 2번\n'
printf '  (d) Verified             : 위 2번\n'
printf '  (b) MVP 구동             : 위 5번 — 확장의 조회 함수가 배포 컨트랙트에서 값을 받아옴\n'
hr
