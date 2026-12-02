# Codex 지시서: 위젯 진입 경로 작업 재시도 (2026-12-01)

작업 폴더 `E:\FluxStudio\PlanFlow` / `main` @ `d58af67b` + 미커밋 구현분

## 0. 사용자 요청
직전 BLOCKED 보고를 받고 사용자가 한 말: "다시 시도해 주세요"
이 말은 새 재시도 요청이다. 상위 모델 예외(Astra 등) 승인은 아니다. 테스트는 기본 티어부터 시작한다. 정책상 재실행이 막히면 필요한 승인 내용을 한 문장으로 보고하고 멈춘다.

## 1. 목표
전체 테스트 실패 7건이 기존 실패인지 이번 변경의 회귀인지 **실행으로** 확정한다. 신규 실패가 0이면 P8, 커밋, push까지 끝낸다.
P1~P6 구현은 다시 하지 않는다. 원 지시서 `docs/codex-prompts/2026-11-30-widget-entry-routing-codex-prompt.md`의 설계, 파일 범위, 금지 사항은 그대로다. 아래 §5, §6에서 바꾼 부분만 이 문서가 우선한다.

## 2. 먼저 읽을 것
| 대상 | 이유 |
|---|---|
| `.codex/tasks/planflow-widget-entry-routing-20261130.json` | 실행 이력, 실패 목록 |
| 원 지시서 §4~§9 | 설계, 범위, P8 시나리오 |
| `E:\CODEX~1\USER-T~1\planflow-widget-recovery1-flutter_test_full-39696.log` 939, 1003, 2762, 6580, 16582, 17275, 18660줄 부근 | 실패 7건 원문 |
| `test/integration/oauth_callback_required_feature_tour_test.dart:43-142` | 10분 타임아웃 테스트 |
| `test/widget_transport_receipt_store_test.dart:64-74`, `tool/widget_launch_qa/transport_receipt_store.dart:110-165` | 30초 타임아웃 |

## 3. Claude의 읽기 전용 조사 (2026-12-01, 실행 검증 아님)
- `git status`에서 `ios`, `.github`, `scripts`, `test/tooling`, `test/ios_*` 계약 테스트 3개 파일에 변경이 없었다. 정적 계약 실패 5건은 기존 실패일 가능성이 높다. S2에서 확정한다.
- 영수증 저장 테스트: 테스트가 직접 import하는 프로젝트 코드는 `tool/widget_launch_qa/transport_receipt_store.dart`뿐이고 변경이 없다. 행을 127번 쓰며 매번 exists, length, 전체 읽기, flush 쓰기를 한다. 전체 병렬 실행의 디스크 부하로 30초를 넘겼다는 것은 **가설**이다. `PathNotFoundException`은 타임아웃 뒤 tearDown이 임시 폴더를 지운 후속 오류로 보인다.
- OAuth 테스트: `lib/app.dart`를 직접 import하지 않고 `createAppRouter`를 쓴다. `router.dart`는 변경이 없다. 이번 diff 중 확인한 연결점은 `shell_screen.dart`의 5줄(HomeTabResetSignal 리스너 등록·해제)이다. `calendar_screen.dart` 변경(8줄)과 간접 import는 확인하지 않았으므로 회귀가 아니라고 단정하지 않는다. `_pumpUntil`은 횟수 상한이 있으니 멈춘 곳은 어떤 `await`일 가능성이 높지만 위치는 미확인이다.

## 4. 진행 순서
모든 테스트는 recorder로 실행한다. 재시도는 같은 check_id를 쓴다. flutter는 `C:\src\flutter\bin\flutter.bat`.
```
python E:\AI_WIKI\scripts\claude_hooks\flux_test_recorder.py --session cf7a4ca4-adfc-43eb-a173-285d1a8ec3d8 --check-id <check_id> -- <명령>
```

### S1. 기준 확인
`git branch --show-current`, `git status --short`, `git log -n 5 --oneline`, `git worktree list`, `git fetch`, `git branch -a --sort=-committerdate`.
HEAD나 origin/main이 `d58af67b`가 아니거나 JSON `changed_files` 밖의 새 dirty가 있으면(이 문서, 작업 JSON 2개, `AGENTS.md` 제외) 보고하고 그 파일은 건드리지 않는다. 다른 작업이 같은 파일을 바꾸는 중이면 멈춘다.

### S2. 실패 7건 단독 실행, 기준과 비교
대상 파일은 로그에서 확인한다. 7건이 속한 파일만 실행한다.
1. 현재 트리: OAuth 테스트 파일 → `oauth_tour_isolated`, 영수증 테스트 파일 → `receipt_store_isolated`, 정적 계약 파일 묶음 → `static_contract_current`.
2. 기준 트리: `git worktree add --detach E:\FluxStudio\PlanFlow\.tmp\baseline-d58af67b d58af67b`. 그 폴더에서 `flutter.bat pub get --offline` 후 같은 파일을 `baseline_oauth_tour`, `baseline_receipt_store`, `baseline_static_contract`로 실행한다.
   - 현재 트리에서 reset, stash, 브랜치 전환 금지.
   - 비밀 파일은 복사하지 않는다. 환경 파일이 없어 못 돌면 그 사실을 보고한다.
   - 체크아웃 줄바꿈 차이로 SHA 계약 결과가 달라질 수 있으니 실제 해시값까지 비교한다.
3. OAuth가 타임아웃되면 `--timeout 90s`를 붙여 짧게 재현하고, 멈춘 `await`를 임시 출력으로 찾는다. 임시 출력은 확인 후 모두 제거한다.

### S3. 판정 (테스트 이름 하나씩)
| 기준 트리 | 현재 트리 | 판정과 처리 |
|---|---|---|
| 같은 오류로 실패 | 실패 | 기존 실패. 고치지 않고 목록에 기록 |
| 통과 | 단독에서도 실패 | **회귀**. 허용 파일 안에서 근본 원인을 고치고 RED→GREEN 기록 후 P7부터 다시. 금지 파일이 필요하면 멈추고 보고 |
| 통과 | 단독 통과, 전체에서만 실패 | 부하성 가설. S4 전체 실행에서 다시 확인 |
| 실행 불가 | 상관없음 | 미분류. 이유를 보고하고 멈춤 |

기존 실패라도 오류 내용이 달라졌으면 회귀 후보로 본다.

### S4. 전체 재실행 1회
`flutter_analyze` → `flutter_test_full`.
통과 조건: 실패 테스트가 모두 S2에서 **기준 트리 실패가 실측된 항목**이어야 한다. 부하성 항목이 전체에서 또 실패하면 같은 `--concurrency` 값으로 기준 트리 전체도 1회 실행해 비교한다(`baseline_flutter_test_full`). 기준에서 재현되지 않으면 BLOCKED로 보고한다.
소스를 수정했다면 원 지시서의 집중 검사(P1~P7)도 해당 범위를 다시 실행하고 독립 리뷰를 다시 받는다.

### S5. P8 기기 검증
원 지시서 P8의 15개 시나리오와 H1~H3. 조건: S4 통과(신규 실패 0).

## 5. P8에서 바꾸는 점
- **`adb shell monkey` 사용 금지.** 아이콘 실행은 `adb shell am start -a android.intent.action.MAIN -c android.intent.category.LAUNCHER -n com.fluxstudio.planflow/.MainActivity -f 0x10200000`. `am start`가 실제 런처 탭과 다를 수 있으므로 H1, H2 관련 시나리오(10~12)는 에뮬레이터 홈 화면의 아이콘 탭으로도 1회 확인한다.
- 모든 ADB는 공용 큐(`adb-queue` 정본 절차)를 거친다. `kill-server`, 큐 상태 편집, 래퍼 우회 금지. 에뮬레이터 A/B/C 풀만 쓰고 CEO 실기기에는 접근하지 않는다.
- 코드를 고쳐야 하면 임대를 먼저 반납한다.
- `--release` 빌드 1회(`E:\AI_WIKI\scripts\flutter-build-guarded.ps1` 경유).
- P8 시나리오가 FAIL이면 커밋하지 않고 증거와 함께 보고한다. H2가 거짓이면 원 지시서대로 트램펄린 없이 PARTIAL.

## 6. 마무리
- 기준 worktree 제거: 이 작업이 만든 `.tmp\baseline-d58af67b`만 `git worktree remove` 후 `git worktree list`로 확인한다. 판정 결과와 무관하게 항상 정리한다.
- 커밋 조건: 신규 실패 0 + 독립 리뷰 PASS(HIGH, BLOCKER 없음) + P8 FAIL 없음. 본인 pathspec만 커밋(원 지시서와 이 문서 포함) 후 `origin main` push.
- 커밋 제외: `AGENTS.md`, `CLAUDE.md`, `.codex/tasks/planflow-deployment-status-20261130.json`. `git add -A`, `git commit -a` 금지.
- 판정: 기존 실패가 남으면 push했더라도 전체 결과는 `PARTIAL`로 쓰고 남은 실패를 이름별로 적는다. 기존 실패 5건 수정은 이번 범위가 아니다.
- 금지: 테스트 삭제·skip·약화, 타임아웃 늘려 통과시키기, 기대 SHA 값 갱신, 배포, 버전 변경.

## 7. 보고 형식 (코드 펜스 하나, 중첩 금지)
결과 / 기준 브랜치·SHA / 실패 7건 표(테스트 이름, 기준 트리, 현재 단독, 전체, 판정, run_id) / OAuth가 멈춘 위치 / 수정한 파일과 이유(없으면 없음) / check_id별 명령·exit code·run_id / P8 15개 시나리오와 H1~H3 / worktree 정리 확인 / 커밋·push·`git status --short` / 못한 검증과 남은 위험
