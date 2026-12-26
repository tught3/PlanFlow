<!-- [WIKI:START] Personal Wiki Reference - 직접 수정 금지 -->
<!-- 작업 경로: E:\FluxStudio\planflow -->
<!-- 생성: 2026-05-24 09:48 -->

## 참조 문서 (원본 위치 — 필요 시 직접 Read)
- Codex Common Rules: `00_Constitution/agents-common.md`
- Resource Optimization Rules: `00_Constitution/resource-optimization.md`
- AI Behavior Rules: `00_Constitution/ai-behavior-rules.md`
- Anti-Patterns: `00_Constitution/anti-patterns.md`
- 프로젝트 노트 (PlanFlow): `03_Projects/FLUXSTUDIO/planflow.md`

## 확정 선호 (CEO 승인)
전체 목록: `04_Memory/Preference/` (status: confirmed, 총 14개). 작업과 관련 있어 보이면 열람할 것.

최근 확정 5건:
- **escalation_and_ai_handoff**:  (`04_Memory/Preference/escalation_and_ai_handoff.md`)
- **보고양식맞춰서_완료보고해줘**: 모든 구현 작업이 끝나면 사용자가 요청한 항목별 결과를 빠짐없이 대조한 완료보고를 즉시 제공한다. 보고서는 한 번에 복사해 붙여넣기 쉽도록 하나의 자기완결형 Ma... (`04_Memory/Preference/보고양식맞춰서_완료보고해줘.md`)
- **production_app_emulator_test**:  (`04_Memory/Preference/production_app_emulator_test.md`)
- **instruction_md_auto_optimize**: 모든 세션·모든 도구에서 AGENTS.md·CLAUDE.md·preference 등 지시 문서를 추가/변경/삭제할 때, CEO에게 요청받지 않아도 자동으로 최적화... (`04_Memory/Preference/instruction_md_auto_optimize.md`)
- **auto-finish-after-main-merge**:  (`04_Memory/Preference/auto-finish-after-main-merge.md`)

<!-- [AI_WIKI_COMMON_RULES:START] -->
## AI_WIKI 공통 규칙
- **최소 구조·기존 정상 경로 우선 (Ponytail, 모든 프로젝트·AI·전 단계)**: 기존 기능·공용 컴포넌트·공식 경로부터 재사용하고 단순·직관적인 최소 변경을 한다. 불필요한 추상화·중복 코드/검사·과잉 문맥을 제거해 디버깅·유지보수·토큰 효율을 높인다. 가독성·정확성·보안·품질 유지. 상세: E:/AI_WIKI/00_Constitution/coding-standards.md.
- **OrcaLab 공통 구조·최소 조건 (CEO 2026-12-15 최신, 모든 프로젝트·모델·역할·현재/신규 세션)**: OrcaLab은 Orca 공통 구조 자체를 개발하는 프로젝트다. 모든 OrcaLab 구조 변경은 예외 없이 전체 프로젝트에 공용 실행기/규칙으로 적용하며 특정 프로젝트 전용 우회·복제·수동 설정을 금지한다. 테스트 프로젝트와 적용 범위를 구분한다. 기존 정상 OS/Orca 권한·공식 실행기·구독 워커 재사용, 역할/입력/판정만 최소 변경. 불필요한 자체 인증·증빙·사전 관측·형식·경로·샌드박스·중복 검사는 제거·통합·기록 전환한다. 실제 한도/비용, 승인 범위, 독립 검토, 중복 방지, 비밀/개인/타 작업 보호, 원채팅 결과 반환·회수 및 외부 서비스/운영 앱 보안만 유지한다. 정상 실동작과 필요한 회귀로 검증하며 위와 무관한 조건으로 차단하지 않는다. 상세: E:/AI_WIKI/04_Memory/Preference/global_autonomy_senior_judgement.md. 정상 경로의 중복 인증 금지: 기존 공식 Orca 결과를 단일 기준으로 사용한다. 동일 작업·내용을 이미 검증했다면 원문 바이트·개행·해시·별도 HMAC/영수증/양식·추가 사전조건을 다시 요구하지 않는다. 실제 품질·필수 테스트, 명백한 오배정/중복 실행 및 데이터 손실 방지에 직접 필요한 최소 검사만 유지한다. 결과 전달·ACK·회수 같은 후속 단계는 검토 이전 조건으로 사용하지 않는다. 개별 오류를 막는 새 인증 대신 공통 정상 경로 전체를 단순화하고 회귀 검증하며 동일 원인 검사를 반복 추가하지 않는다. 현재 요청 범위 우선·과거 복구 재발주 금지: 현재 사용자가 구현하려는 목표에 직접 필요한 작업만 진행한다. 무관한 과거 복구/실험/미정산 기록은 보존하되 새 구현·검토·재작업·모델 호출을 하지 않으며, 현재 작업의 실제 PASS 결과 보고를 차단하지 않는다. 현재 목표 자체의 품질 확인 및 필수 정리는 유지하고 과거 이력의 PASS나 종료 상태를 위조하지 않는다.
- **OrcaLab·FluxStudio 세션 작업 범위 (CEO 2026-12-16)**: 두 프로젝트의 세션은 Orca 공통 구조 개선만 한다. 개별 프로젝트의 기능 개발·수정·QA·배포, 별도 지시 없는 과거 작업 복구·미완료 기능 개발 금지. 개별 프로젝트 실업무는 Orca 운영 검증 대상으로 관찰만 하고, 거기서 드러난 Orca 자체 결함만 고친다. 이미 커밋된 변경은 임의로 되돌리지 않는다. 개별 프로젝트 자기 Main의 사용자 지시 작업에는 적용하지 않는다. 관측은 기존 자동 체계와 정상 업무를 우선하며, 사용자 지정 통합 실측 외에는 관측만을 위한 추가 발주를 하지 않는다. 실제 결함이나 유의미한 절감이 확인될 때 보고한다. 현재 Orca 안정화 기간 일반 프로젝트 신규 대규모 개발은 보류하며, 핵심 자동화가 운영 실측으로 입증되면 전체 100% 전이라도 조율 담당이 즉시 사용자에게 재개 가능을 알린다(실측 판단 기준: ORCA_HANDOVER.md §0; 사용자 요청 없이 자동 재발주 금지).
- **진행률·병행 지원·마무리**: 작업 완료·규칙 변경마다 별도 요청 없이 정본과 실제 진행률·증거·알림을 갱신하고 중복·충돌/폐기 규칙을 최적화한다. OrcaLab·FluxStudio는 공통 목표 아래 역할을 나눈 독립 병렬 흐름으로 운영한다. 각 프로젝트 완료 보고 시 그 프로젝트의 후속 작업과 보관된 상대편 요청을 우선순위별 통합 지시 1건으로 발주하며, 현재 작업 중에는 새 지시를 누적하지 않는다(즉시 해결해야 하는 장애·안전 문제만 예외). 각 흐름 내부도 비충돌 작업 최대 병렬, 공유 파일 단일 작성자, 중복 발주 금지. 조율 담당은 규칙·정본을 직접 갱신·최적화한다. Orca 소리 알림은 Main 최종 완료 1회와 입력 필요·장애만(중간 구현·검토·재작업·정상 복구는 무음, 새 토스트 경로 추가 금지). Orca 현재 상세 정본: E:/FluxStudio/OrcaLab/ORCA_HANDOVER.md. 문서 편집/공식 전파·최적화: E:/AI_WIKI/04_Memory/Preference/instruction_md_auto_optimize.md; 진행률: E:/AI_WIKI/04_Memory/Preference/progress_percentage_report_on_large_tasks.md.
- **단독 실행 예외 (최우선)**: 아래 역할 분담은 **Orca Desktop 협업 세션(`ORCA_AGENT_SESSION_ID` / `ORCA_STRUCTURED_SESSION=1`)**에서만 적용한다. **Orca 밖에서 사용자가 개별 모델/앱(Codex·Claude Code·Antigravity·Kiro·MiniMax·ZCode 등)에 직접 단독 지시한 작업**은 역할 제한을 이유로 거부하지 않고, 해당 도구가 조사·분석·계획·구현·테스트·리뷰까지 자율 완수한다.
- **조사·분석·계획·지시서 작성 (Orca 5 Main)**: Claude·Antigravity 동일 최우선 역할군, 적격 Main 자동 승계/상위 복귀 및 원채팅 반환; 다음 M4→GLM→Ergo, 기존 M4 운영 비활성/보호 유지. 일반 구현은 Codex. 구체 배정·한도·임시 GPT 조율/독립감사 범위: E:/FluxStudio/OrcaLab/ORCA_HANDOVER.md.
  - Orca 내부 차단: Claude `flux_delivery_gate.py`, Antigravity `flux-ceo-rules/hooks.json`(Orca 세션 한정), Kiro `orca_kiro_role_guard.py`.
  - 상세: `E:/AI_WIKI/04_Memory/Preference/claude_plans_codex_implements.md`, `antigravity_plans_codex_implements.md`.
- **구현 전담 (CEO 2026-12-10)**: **Codex**가 난이도와 관계없이 모든 구현을 전담한다(추론 강도 `medium`/`high`/`xhigh` 차등).
  - **MiniMax(M4)는 구현에 배정하지 않는다.** 조사·분석·계획 보조에만 쓴다. Codex 한도 소진 시 구현을 MiniMax로 넘기지 않고 작업·증거를 보존한 채 Codex 회복까지 보류한다. DeepSeek Harness는 CEO 직접 지시 작업을 수행한다. **예외(CEO 2026-12-24 19:33, 감독 확정 — 앞 문장보다 우선)**: Codex 잔량 10% 미만이면 중난이도 구현은 MiniMax로 전환한다. 고난이도는 Codex 유지, 잔량 10% 이상은 Codex, 저난이도는 기존 규칙, 잔량 미확인은 전환 금지·대기. 구현과 독립 검토 분리는 유지(MiniMax 구현분은 MiniMax가 검토하지 않는다). 코드 반영 전에는 운영 동작이 바뀌지 않는다.
- **독립 검토 및 Ember 1.1 (최신 Orca 공통)**: GLM 난도별 우선, 실제 소진 시 기존 MiniMax 구독 워커 자동 폴백, 양쪽 부적격이면 대기; Claude/Antigravity 자동 차용 금지. 기존 공식 start-review 경로; REQUEST_CHANGES 후 자동 Codex 재작업/재검토, PASS 시 최초 Main 반환·알림·회수. Ember는 계획·구현·검토 전 역할의 검증된 담당 범위에서 Main·공급자 무관 본작업을 우선 대체하며, 1회 실패 시 동일 난도 회귀 없이 해당 역할 다음 상위 난도(계획 적격 Main, 구현 Codex, 검토 GLM→MiniMax XHigh)로 즉시 에스컬레이션(불가 시 기존 라우팅 폴백)한다. 기존 라우팅은 보존하고 공용 설정(`~/.orca-coordinator/ember-routing.json`)으로 전역·역할·난도별 활성화/즉시 복귀를 지원한다(현재 유료 구독 확인 전까지 `enabled: false` 일시 비활성화·P2 자산 보존·P3 최우선, 추가 결제/유료 API 금지). 최신 상세: E:/FluxStudio/OrcaLab/ORCA_HANDOVER.md. Main 보고·승계 연속성: 최초 지시 Main이 사용 가능하면 최종 결과는 그 세션으로 반환한다(5개 모두 동일). 적용 한도 잔량 10% 이하가 되면 신규 작업 발주를 중단하고 기존 Run/Task/dispatch·워커를 유지한 채 안전 경계에서 우선순위상 적격 기존 Main에게 조율권과 미수신 결과를 승계한다. 최초 Main의 적용 한도 실제 0%/소진으로 결과 처리가 불가능하면 기존 적격 Main(Claude→Antigravity→M4→GLM→Ergo, 현재 적격 최고 순위)에 동일 결과와 후속 작업을 자동 인계·보고하며 사용자에게 원래 Main 및 대체 Main을 표시한다. 원 세션 식별/기록 보존, 중복 작업/보고/신규 Main 생성 금지. 전부 부적격이면 결과를 보존하고 알림 후 초기화 시 이어서 처리한다. 10% 이하에서도 현재 작업 마무리·보고 허용, 0%에서만 불능 원 Main 대신 보고; 기존 5시간 20% 인계 준비 및 모델별 보호량 유지.
- **프로덕션 배포 앱의 수정 검증**은 공용 에뮬레이터 A/B/C 풀에서만 한다. 코드 수정 전에 점유 중인 에뮬레이터 슬롯·ADB 임대를 반납하고 수정 후 재검증에 필요한 권한을 다시 획득한다.
- **완료·결과 보고**는 결과, 수행 내역, 검증 증거, 변경 파일·마무리 상태, 남은 위험을 마지막 줄까지 Markdown 코드 펜스 하나로 감싼다. 중첩 삼중 백틱은 금지하며 CEO 액션은 눈에 띄게 표시한다. 코드 펜스 내부 각 줄은 Orca 창에서 줄바꿈 버튼 없이 읽을 수 있도록 표시 폭 약 90~95컬럼(한글 약 45~50자) 이내로 줄바꿈한다(단, URL·경로·명령어 등 단일 토큰은 예외).
- **역량 실패 승격**(CEO 2026-12-11, V3 §5): 실행 증거로 확인된 첫 모델 역량 실패 시 같은 모델·추론 조합을 재시도하지 않고 등록된 상위 단계로 한 단계만 전환한다. 환경·연결·권한·한도·ACK 지연·과금 오류와 UNKNOWN은 승격 사유가 아니다. Codex는 최대 Astra까지 승격하며, Astra 진입은 Sol xhigh/max 역량 실패 이후에만 한다. Astra에서도 역량 실패하면 BLOCKED로 보고하고 인수인계 자료를 준비한다. 상위 Codex 한도가 부족하면 기다리며, 제공자나 유료 API로 자동 전환하지 않는다. Claude·ZCode·Antigravity도 등록된 최상위 티어까지 진행하고, 최상위 티어가 실패하면 인수인계 자료를 준비해 보고한다.
- **조사·분석 전 기준 확인**은 프로젝트 루트에서 `git branch --show-current`, `git status --short`, `git log -n 5 --oneline`, `git worktree list`, `git fetch`, `git branch -a --sort=-committerdate`로 최신 상태를 실측·보고한다(출력이 길면 상위 20줄과 전체 개수만 읽고 보고하며 전체 목록을 대화에 싣지 않는다). 보고 첫 줄에 기준 브랜치와 커밋 SHA를 적고 과거 메모리·백업을 현재 코드의 근거로 쓰지 않는다.
- **도구 출력·단계 예산**: 읽기는 필요한 범위(offset/limit)만 읽고 2,000줄 넘는 파일 전체 읽기와 같은 범위 재읽기를 하지 않는다. 검색은 상위 30건과 전체 개수만, 쉘 출력은 상위 50줄과 개수만 본다(긴 로그는 파일로 저장 후 필요한 줄만). 검토·조사 세션은 30단계 안의 판정을 목표로 하고 40단계에 도달하면 판정에 필수인 확인만 남겨 판정·근거·남은 확인 목록을 요약 보고한다(남은 확인은 조율자가 새 세션으로 이어가며 판정에 필요한 확인은 생략하지 않는다).
- **JW 콜 작업**(특이사항콜·추가콜·AI 코칭 X 보고): 해당 요청 시 먼저 `E:/AI_WIKI/04_Memory/Preference/특이사항콜_입력해주고_다하면_콜추가_10명도해줘.md` 와 `E:/Project/simple/auto s&t/CODEX_CALL_WORKFLOW.md` 를 읽고 따른다. 특이사항콜은 기본 추가콜 10건 동반, 제품 순서는 유형별로 섞지 않는다. **코칭 X는 개수·항목명만 집계해 보고한다**(CEO 2026-12-21: "그냥 x나와도 x몇건인지만 기록하고 쓸데없이 보완하지마"): 노트는 원문 1회 저장 후 제출하고, 제출 직전에 X 개수·항목명을 읽어 기록한다. 2026-12-17의 X 사유·개선안 보고와 보완 재저장·재집계 반복 규칙은 폐기된다(12/18·12/21 3회 반복에서 X가 1→1→1로 줄지 않았고 잔존 X는 원문 정보 부족 때문). **작업 파일은 바탕화면·사용자 홈에 폴더를 쌓지 않는다**(CEO 2026-12-24: "왜 자꾸 바탕화면에 jw로 시작하는 폴더 만드는거야"): 에고 작업 폴더(`C:\Users\tught\ego\jw-call-<날짜>-<시각>`)는 실행 후 즉시 휴지통 정리하고, 실행 폴더(스크립트·원장 JSON)는 작업 후 `C:\Users\tught\jw-archive\jw-call-<날짜>\` 한 곳에 통합해 보관한다(저장소에는 요약만 커밋). 보관이 필요하면 `C:\Users\tught\jw-archive\` 한 곳만 쓴다. **콜 작업 날짜 기준은 항상 오늘**(CEO 2026-12-24: "당연히 제일먼저 오늘날짜를 파악해서 오늘날짜에 맞춰서 해야지 이전날짜에 맞추면안되지"): 날짜·요일·예정 일자는 스크립트에 하드코딩하지 말고 실행 시점 `new Date()`에서 자동 산출하고, 모달 방문 일자가 그 값과 다르면 저장하지 않는다.
- **CEO 규칙 추가·변경**은 대화에서 확정되는 즉시 관련 `04_Memory/Preference/` 정본에 저장·병합한다. 저장·갱신·최적화 절차 자체도 유지한다(`ceo_new_rules_auto_preference_registration.md`). 중복·충돌을 정리하고 `global-common-rules.md` 정본을 갱신한 뒤 `sync-ai-rules-hub.ps1` 실행 → `optimize_instruction_md.py --check --strict --json` 검증 순서로 전파한다. 생성 파일은 허브로 갱신한다.
- **영상·글 지적 즉시 반영** (CEO 2026-12-23): 결과물 수정과 함께 제작 시 읽는 참조 파일에 병합·최적화한다(`ceo_new_rules_auto_preference_registration.md`).
- AI_WIKI common rules: E:/AI_WIKI/00_Constitution/global-common-rules.md
<!-- [AI_WIKI_COMMON_RULES:END] -->

<!-- [WIKI:END] -->

## 과거 기록 보관
비관리 영역에 있던 과거 기록(원인 로그 등)은 `AGENTS_ARCHIVE.md`로 이전했다. 필요 시 열람.

<!-- FINISH-RULE:START -->
## Default finish rule (mandatory, user rule 2026-12-23)
The user hates accumulated artifacts, branches and worktrees. Finishing any
work means ALL of: commit uncommitted changes -> clean/delete dirty files and
artifacts -> merge into main -> push -> remove the worktree -> delete the
branch. Leave main only. Do not leave branches/worktrees/dirty files behind
"for later". If something truly cannot be merged (conflict, unfinished,
active), say so explicitly with the reason instead of silently leaving it.
<!-- FINISH-RULE-BASELINE --> The integration baseline is origin/main.
Never commit directly to a local main that is behind origin/main; start new
work from origin/main and close it by pushing, so local and remote main
cannot silently diverge.
<!-- FINISH-RULE:END -->

<!-- FINISH-RULE-V2:START -->
## Finish rule v2 + global apply (mandatory, user rule 2026-12-25)
Always do everything that can be done. Commit uncommitted changes; when
mixed with other work, commit your own share separately. When work ends,
always delete dirty files, worktrees and artifacts, merge into main and
push when possible, delete the branch: all automatic, always, in every
project. A completion report must not go out before that closure; run
the finish gate first (OrcaLab/orca_finish_gate.py check_closure) and
close or directly take over anything it flags instead of reporting done.
<!-- GLOBAL-APPLY-RULE:START -->
Every user instruction and every Muse fix or structure change applies
immediately to ALL projects, including projects created later, always.
Never count a single-project fix as done: roll it out through the
common instruction body, the auto-discovery scope (global_scope) and
the guards, and measure applied/total with zero missing as the goal.
<!-- GLOBAL-APPLY-RULE:END -->
<!-- FINISH-RULE-V2:END -->

<!-- IMPL-ROUTING-GUARD:START -->
## Implementation routing by Codex quota (all projects)
- Before starting implementation, check the route:
  python E:\FluxStudio\.tools\direct-takeover\impl_routing.py check --task "<task summary>" [--difficulty low|normal|high]
- Codex weekly remaining >= 10%: Codex implements (as before).
- Codex remaining < 10%: low/normal difficulty implementation goes to
  MiniMax; high difficulty (structure/security/payment/concurrency/
  global scope) stays with Codex. Decide at task start only; never
  switch in-progress work. When quota recovers, routing returns.
- Lane fallback (OR): MiniMax remaining also < 10% sends low/normal to
  GLM (GLM-5.3-Flash); Codex exhausted (0%) sends high to GLM (GLM-5.3
  high, then GLM-5.4 high on failure). GLM implementation never
  breaches the review reserve: known GLM remaining <= 30% waits with
  the reason recorded. GLM-authored work is reviewed by MiniMax/main,
  never by GLM itself.
- Route minimax/glm: automatic. Define the Task with its difficulty
  and submit start-task; the gateway reads live quota + difficulty and
  starts the MiniMax/GLM implementation worker itself. Do not delegate
  manually and do not start Codex. (run-minimax in impl_routing.py is
  only for work outside the Orca Task flow.)
  Route wait: only at/below the GLM 30% review reserve floor; do not
  start implementation until quota recovers.
- A dispatch message carrying an [구현 담당] line already decided the
  route; follow it instead of re-deciding.
<!-- IMPL-ROUTING-GUARD:END -->

<!-- TOKEN-STRUCTURE-GUARD:START -->
## 토큰 구조 장치 사용 규칙 (필수)
장치: `E:\FluxStudio\.tools\direct-takeover\token_structure_guard.py` (예약 작업 DirectTakeover-TokenStructure 매일 09:25 operate, 장부 `.runtime\direct-takeover\token-structure-ledger.jsonl`)
- 검토·리뷰 전: 대상 파일을 통째로 다시 읽지 말고 `python E:\FluxStudio\.tools\direct-takeover\token_structure_guard.py review-context <파일...>` 를 실행해 그 출력(변경 파일 전문 + 미변경 파일 캐시 요약)을 검토 문맥으로 쓴다.
- 계획·지시 발행 전: `python E:\FluxStudio\.tools\direct-takeover\token_structure_guard.py plan-check "<계획 요지>"` 를 실행하고 `accepted:false`(duplicate/surge)면 같은 계획을 다시 발행하지 않는다.
- 구현 출력·긴 로그를 문맥에 넣기 전: 표준입력으로 `python E:\FluxStudio\.tools\direct-takeover\token_structure_guard.py cap-output` 에 통과시켜 상한(8,000자) 적용본만 쓴다. 예: `명령 | python E:\FluxStudio\.tools\direct-takeover\token_structure_guard.py cap-output`
- 이 블록을 지우거나 명령을 바꾸지 않는다. 전역 적용 감시(global_apply_guard.py)가 누락을 검출해 깨끗한 파일에 자동 적용한다.
<!-- TOKEN-STRUCTURE-GUARD:END -->
