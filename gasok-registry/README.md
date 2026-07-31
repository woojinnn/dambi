# GIWA 거래 안전 레지스트리

**배포됨 — GIWA Sepolia (chainId 91342)**

| | |
|---|---|
| `SafetyResolver` | [`0xcaeAD6743C3687A1E79093171F80C4aedCda95E8`](https://sepolia-explorer.giwa.io/address/0xcaeAD6743C3687A1E79093171F80C4aedCda95E8) — Verified |
| 스키마 UID | `0x5114032f38ad19ea68f67c57fe6f97e7024ee4e7c2dd7c877928d6a6c305bab5` |
| 등재 | global 10건 · chain 10건 |

익스플로러 **Read Contract** 탭에서 `explain`에 아래를 넣으면 바로 확인된다.
`91342` / `0x4200000000000000000000000000000000000016` / `0xc2b3e5ac`


기와 사용자가 **서명하기 직전에** 그게 무슨 거래이고 얼마나 위험한지를 사람의 말로 알려준다.
그 판단 사전이 담비 서버가 아니라 **기와 체인 위에** 공개돼 있어서, 담비 인프라가 멈춰도 조회되고
잘못된 항목은 한 트랜잭션으로 회수된다.

```
지갑 서명 요청
   │
   ▼
담비 확장 (가로채기 → 디코딩)
   │  chainId == 91342 일 때만
   ▼
SafetyResolver.explain(chainId, target, selector)      ← 이 리포가 배포하는 컨트랙트
   │  (chainId,target,selector) → attestation UID
   ▼
EAS  0x4200…0021  (기와 네이티브 predeploy)             ← 원장. 우리가 만들지 않음
   │
   ▼
"GIWA L1 출금 — 이더리움(L1)으로 출금을 시작합니다.
 챌린지 기간이 끝나야 L1에서 찾을 수 있어 즉시 도착하지 않습니다."
```

## 왜 EAS 위에 올리는가

기와에는 **EAS가 네이티브 predeploy로 이미 배포돼 있다.**

| 주소 | 컨트랙트 | 구현 | 버전 |
|---|---|---|---|
| `0x4200000000000000000000000000000000000021` | EAS | `0xbEc660b456B84A081E90aF29BE43385BDa5bF7b6` | 1.4.1-beta.3 |
| `0x4200000000000000000000000000000000000020` | SchemaRegistry | `0x70DE55BC0bfBC52C5D0CCA1DA5816c2428886A34` | 1.3.1-beta.2 |

기와는 이 위에 **Dojang**("a service that issues offchain information as onchain attestations
on the GIWA chain")을 올려 *검증된 오프체인 사실을 온체인 attestation으로 발행한다*는 패턴을
이미 확립했다. Dojang이 다루는 것은 Verified Address·Balance 같은 **사람(지갑)에 대한 사실**이다.

이 레지스트리가 다루는 것은 **거래에 대한 사실** — "이 호출은 무슨 동작이고 얼마나 위험한가".
주제가 다르니 기능이 겹치지 않고, 레일은 같다. 옆에 자체 원장을 짓는 대신 기와가 깔아둔
프리미티브를 쓴다.

부수적으로 폐기(`revoke`)가 EAS 표준으로 따라온다. 담비의 기존 아키텍처에는 잘못 나간 항목을
회수할 수단이 없다 — 키 로테이션조차 확장 스토어 릴리스에 묶여 있다.

## 왜 resolver 컨트랙트가 따로 필요한가

EAS에는 `(chainId, target, selector) → attestation` **역인덱스가 없다.** UID를 이미 알아야만
조회된다. 지갑은 서명 시점에 "이 주소의 이 selector가 뭐냐"를 물어야 하므로 그대로는 못 쓴다.

`SafetyResolver`를 스키마의 resolver로 등록하면 EAS가 attest/revoke마다 이 컨트랙트를 호출하고,
그때 인덱스를 적립한다. 지갑은 **`explain()` 한 번**이면 된다.

### 2단 조회

| 단계 | 키 | 용도 |
|---|---|---|
| 1. chainRules | `(chainId, target, selector)` | 기와 시스템 컨트랙트 — L1 출금 경로, 공식 브리지, WETH |
| 2. globalRules | `selector` 단독 (`target == address(0)`) | `approve`·`setApprovalForAll` 같은 표준 위험. **동작**의 성질이지 특정 주소의 성질이 아니므로, 등재된 적 없는 신규 토큰에도 그대로 걸린다 |
| 3. 둘 다 없음 | — | `Unknown`. 호출자는 이걸 "안전"이 아니라 **"보증된 바 없음"**으로 처리해야 한다 |

## 등재 내용 (20건)

**global 10건** — `registryV2/manifests/standard/`에서 추출. 매니페스트 14건이지만
`approve`·`transferFrom`·`setApprovalForAll`이 ERC-20/721/1155에 걸쳐 중복이라 고유 selector 10건으로 접힌다.

| selector | 시그니처 | 위험도 |
|---|---|---|
| `0x095ea7b3` | `approve(address,uint256)` | Danger |
| `0xa22cb465` | `setApprovalForAll(address,bool)` | Danger |
| `0xd505accf` | `permit(address,address,uint256,uint256,uint8,bytes32,bytes32)` | Danger |
| `0x23b872dd` `0x42842e0e` `0xa9059cbb` `0xb88d4fde` `0xf242432a` | 전송 계열 | Caution |
| `0xd0e30db0` `0x2e1a7d4d` | WETH `deposit`/`withdraw` | Safe |

**chain 10건** — 기와 시스템 컨트랙트. 전부 익스플로러에서 verified 확인.

| 컨트랙트 | 등재 함수 |
|---|---|
| `0x4200…0016` L2ToL1MessagePasser | `initiateWithdrawal` (기와 최다 트래픽 컨트랙트) |
| `0x4200…0010` L2StandardBridge | `withdraw` `withdrawTo` `bridgeETH` `bridgeETHTo` `bridgeERC20` `bridgeERC20To` |
| `0x4200…0006` WETH | `deposit` `withdraw` (기와 트래픽 2위) |
| `0x4200…0007` L2CrossDomainMessenger | `sendMessage` |

수신자를 지정하는 `…To` 변형은 전부 **Danger**다. 서명자가 입력한 주소로 자금이 가는 형태이고,
그게 이 레지스트리가 존재하는 이유인 드레이너 패턴이다. 테스트로 못박아 두었다
(`test_withdrawToVariants_areDanger`).

WETH의 `deposit`/`withdraw`는 global에도 있는 selector를 **일부러 중복 등재**했다. chainRules가
우선하므로 기와 WETH 주소에서는 "GIWA WETH" 라벨이 붙은 설명이 나오고, 다른 곳에서는 일반
설명이 그대로 나온다 — 2단 조회가 실제로 동작한다는 증거다.

## 실행

```bash
# 0. 의존성 (forge-std) — 클론 직후 1회
forge install foundry-rs/forge-std

# 1. selector 재현 검증 — 발행 전 게이트
bash scripts/verify-entries.sh          # → selector 재현 OK ✓ (20건 전부 일치)

# 1. 테스트
forge test -vvv
forge test --gas-report

# 2. 배포 + 스키마 등록 (resolver를 스키마에 연결)
#    --verify 를 붙이지 말 것. GIWA(91342)가 foundry 내장 체인 목록에 없어서
#    "Chain 91342 not supported" 로 스크립트가 시작도 못 한다. 검증은 3번에서 따로.
PRIVATE_KEY=0x… forge script script/Deploy.s.sol --rpc-url giwa_sepolia --broadcast

# 3. 소스 검증 (별도 단계, --chain-id 로 숫자 직접 지정)
forge verify-contract <RESOLVER> src/SafetyResolver.sol:SafetyResolver \
  --chain-id 91342 \
  --verifier blockscout \
  --verifier-url https://sepolia-explorer.giwa.io/api/ \
  --constructor-args $(cast abi-encode "constructor(address,address)" \
      0x4200000000000000000000000000000000000021 <PUBLISHER>)

# 4. 20건 발행 (multiAttest 2배치)
SCHEMA_UID=0x… PRIVATE_KEY=0x… forge script script/Publish.s.sol \
  --rpc-url giwa_sepolia --broadcast
```

배포 실측(GIWA RPC 시뮬레이션): **1,498,924 gas ≈ 0.0000015 ETH**.

## 확인 방법

익스플로러 **Read Contract** 탭에서 바로 쳐볼 수 있다.

```bash
# 기와 최다 트래픽 컨트랙트 — L1 출금
cast call <RESOLVER> "explain(uint256,address,bytes4)(string,string,string,uint8,bool)" \
  91342 0x4200000000000000000000000000000000000016 0xc2b3e5ac \
  --rpc-url https://sepolia-rpc.giwa.io
#   → "GIWA L1 출금", "initiateWithdrawal(address,uint256,bytes)",
#     "이더리움(L1)으로 출금을 시작합니다…", 2 (Caution), false

# 전역 규칙 폴백 — 등재한 적 없는 주소·체인에서도 approve 경고가 나오는지
cast call <RESOLVER> "explain(uint256,address,bytes4)(string,string,string,uint8,bool)" \
  1 0x000000000000000000000000000000000000dEaD 0x095ea7b3 \
  --rpc-url https://sepolia-rpc.giwa.io
#   → "", "approve(address,uint256)", "이 앱이 당신의 토큰을…", 3 (Danger), false

# 원장에서 직접 확인 — resolver를 믿지 않고 EAS로 교차검증
cast call <RESOLVER> "uidFor(uint256,address,bytes4)(bytes32)" 91342 0x4200…0016 0xc2b3e5ac \
  --rpc-url https://sepolia-rpc.giwa.io
cast call 0x4200000000000000000000000000000000000021 "getAttestation(bytes32)" <UID> \
  --rpc-url https://sepolia-rpc.giwa.io
```

## 확장 프로그램 연동

`browser-extension/backend/service-worker/giwa/` 2개 파일 + `orchestrator.ts` 1군데.

- `onchain-registry.ts` — GIWA RPC로 `explain()` 조회. 5분 캐시, 1.5초 타임아웃.
  **모든 실패 경로가 null을 반환**한다. 이 경로가 로컬 정책 엔진이 허용한 서명을 막거나
  결정 예산을 넘기는 일이 없어야 한다.
- `verdict-enrichment.ts` — 조회 결과를 verdict에 접는다. **단방향이다: 온체인 데이터는
  주의를 더할 수만 있고 뺄 수 없다.** `pass`를 `warn`으로 올릴 수는 있어도, 로컬 엔진이
  내린 차단을 `safe` 라벨로 되돌릴 수는 없다 — 그게 가능하면 발행자 키가 털렸을 때
  드레인을 통과시키는 경로가 된다. 테스트로 못박아 두었다.

기존 fail-closed 번들 파이프라인은 건드리지 않았다. 확장 전체 테스트 1,236건이 그대로 통과한다.

`GIWA_SAFETY_RESOLVER` 환경변수가 비어 있으면 이 경로는 통째로 잠들고 아무 영향이 없다.

## 한계 (숨기지 않음)

- **큐레이션이 담비 단일 발행자다.** 퍼미션리스가 아니다. resolver가 발행자 외의
  attestation을 거부한다 — 공개 스키마라 누구나 attest할 수 있기 때문에, 담비가 보증한 것처럼
  사용자에게 서빙되는 일을 막으려면 이 문이 필요하다.
- **커버리지가 좁다.** 20건이고 나머지는 전부 `Unknown`이다. 다만 global 10건은 주소가 아니라
  **동작**을 잡으므로 기와의 모든 토큰·NFT에 걸린다.
- **아직 아무도 안 쓴다.** GIWA Wallet이나 다른 dApp이 읽을 수 있는 구조일 뿐 실제 채택은 없다.
- **정책 판정은 온체인이 아니다.** 차단할지 경고할지는 확장 안의 Cedar 엔진이 정한다.
  온체인에 있는 것은 사전과 폐기 플래그까지다.
- **테스트넷 배포**이고 메인넷 운영 실적이 없다.

## 라이선스

Apache-2.0 (리포 루트 `LICENSE`를 따름).
