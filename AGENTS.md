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
- 공통 규칙 전문은 각 도구의 전역 지침에 이미 로드된다(중복 주입 금지). 전역 지침이 없는 환경에서는 아래 정본을 읽는다.
- **최소 구조·기존 정상 경로 우선 (Ponytail, 모든 프로젝트·AI·전 단계)**: 기존 기능·공용 컴포넌트·공식 경로부터 재사용하고 단순·직관적인 최소 변경을 한다. 불필요한 추상화·중복 코드/검사·과잉 문맥을 제거해 디버깅·유지보수·토큰 효율을 높인다. 가독성·정확성·보안·품질 유지. 상세: E:/AI_WIKI/00_Constitution/coding-standards.md.
- Orca 세션은 Claude·Antigravity가 계획·검토하고 Codex가 구현한다. 독립 검토는 GLM이 맡고, 소진 시 MiniMax가 대신한다. 단독 세션은 모든 역할을 수행할 수 있다.
- 유료 API 사용과 추가 결제는 사용자 승인 후 진행한다.
- 다른 세션의 미커밋 변경과 스테이징을 보존하고 본인 변경 경로만 지정해 커밋한다.
- 게시·결제·프로덕션 데이터 변경은 사용자 승인 후 진행한다.
- 완료 보고는 결과·검증 증거·변경 파일·남은 위험을 Markdown 코드 펜스 하나에 담는다.
- AI_WIKI common rules: E:/AI_WIKI/00_Constitution/global-common-rules.md
<!-- [AI_WIKI_COMMON_RULES:END] -->

<!-- [WIKI:END] -->

## 과거 기록 보관
비관리 영역에 있던 과거 기록(원인 로그 등)은 `AGENTS_ARCHIVE.md`로 이전했다. 필요 시 열람.
