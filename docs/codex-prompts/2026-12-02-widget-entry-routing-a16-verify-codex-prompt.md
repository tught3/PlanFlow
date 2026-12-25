# Codex 지시서: 위젯 진입 경로 A16 기기 검증 (2026-12-02)

작업 폴더 `E:\FluxStudio\PlanFlow` / `main` @ `f3a2f017`(7d8d6aa4 포함, origin/main 일치)

## 0. 사용자 원문
- "검증 지시서"
- "아그리고 만약 코드수정한걸 테스트하고싶다면 다른거쓰지말고 a16에 설치해줘. 연결되어잇어. 앞으로도 게속. s23은 배포판만 테스트할거야 에뮬도 쓸필요없고 planflow는"

원래 요청(2026-11-30): 1x1 마이크 위젯 → 바로 음성입력(앱의 "음성으로 일정입력" 버튼과 같은 동작) / 앱 아이콘 → 홈 탭 / 달력 위젯 날짜 클릭 → 앱이 켜지고 일정 탭에서 그 날짜를 눌렀을 때 나오는 화면.

## 1. 목표
구현(`7d8d6aa4`)을 **실기기 A16**에서 검증한다. 직전 에뮬레이터 검증은 로그인 화면에 막혀 UNVERIFIED가 많았다. 이번에는 그 항목을 실측한다. **코드 수정은 하지 않는다.** 결함이 나오면 증거와 함께 보고하고 멈춘다.

## 2. 기기 규칙 (사용자 확정, 앞으로 계속 적용)
- 코드 수정 검증은 **A16에만** 설치한다. 에뮬레이터 A/B/C 풀 사용 금지. **S23에는 설치·접근하지 않는다**(S23은 Play 배포판 전용).
- 모든 ADB는 공용 큐 정본 절차를 거친다. `kill-server`, 큐 상태 편집, 래퍼 우회 금지.
- `adb devices -l`로 연결 기기를 확인하고 `ro.product.model`/`ro.product.name`으로 **A16**임을 식별해 serial을 고정한다. 모든 명령에 `-s <serial>`을 붙인다. A16이 안 보이거나 식별이 애매하면 설치하지 말고 멈춰 보고한다. 에뮬레이터나 S23만 보이면 그 기기에는 아무것도 하지 않는다.
- 빌드는 `--release` 1회만(`E:\AI_WIKI\scripts\flutter-build-guarded.ps1` 경유). debug APK 금지.
- **설치 전 확인**: `adb -s <serial> shell dumpsys package com.fluxstudio.planflow`로 설치 여부, versionName/Code, 서명을 본다. 서명 불일치로 `install -r`이 실패하면 **uninstall하지 말고 멈춘다**(로그인 세션이 지워진다). 사용자에게 승인을 요청한다.
- **로그인**: 비밀번호·인증 코드를 읽거나 입력하거나 출력하지 않는다. A16에 이미 로그인된 세션이 있으면 그대로 쓴다. 로그인이 필요하면 멈추고 "A16에서 로그인해 주세요"라고 사용자에게 한 문장으로 요청한다. 사용자가 로그인했다고 하면 이어간다. 시나리오 14는 OAuth(구글) 사용자 조작이 필요하다.

## 3. 먼저 읽을 것
| 대상 | 이유 |
|---|---|
| `docs/codex-prompts/2026-11-30-widget-entry-routing-codex-prompt.md` §4~§9, 특히 P8(123~128줄) | 설계, 시나리오, H1~H3 |
| `docs/codex-prompts/2026-12-01-widget-entry-routing-retry-codex-prompt.md` §5 | `monkey` 금지, 아이콘 실행 대체 명령 |
| `E:\.codex\tmp\planflow-widget-entry-routing-20261201\` | 이전 증거와 로그(`p8_s01..s04`) |
| `android/app/src/main/kotlin/com/fluxstudio/planflow/PlanFlowLaunchIntentClassifier.kt` | 결정값 TAG_ROUTE/LAUNCHER_ENTRY/SANITIZE_STALE/PASS_THROUGH |
| `.codex/tasks/planflow-widget-entry-routing-20261130.json` | 상태 기록(커밋 금지) |

## 4. 진행 순서
### V1. 기준 확인
`git branch --show-current`, `git status --short`, `git log -n 5 --oneline`, `git worktree list`, `git fetch`. HEAD가 `f3a2f017`(7d8d6aa4 이후 커밋 포함, origin/main 일치) 또는 그 이후 커밋이어도 `git merge-base --is-ancestor 7d8d6aa4 HEAD`가 성공하고 위젯 라우팅 파일(`lib/app.dart`, `MainActivity.kt`)에 미커밋 변경이 없으면 정상으로 보고 진행한다. 7d8d6aa4가 조상이 아니면 보고하고 멈춘다. 기존 dirty(`GeneratedPluginRegistrant.java`, `.codex/tasks/*`)는 건드리지 않는다.

### V2. A16 식별과 임대
§2 규칙대로 A16 serial을 확정하고 큐에서 임대를 받는다. 검증이 끝나면 반납한다.

### V3. release 빌드와 설치
1. `flutter-build-guarded.ps1` 경유 `--release` 빌드 1회. `build_sha256`은 `Get-FileHash -Algorithm SHA256`으로 **64자** 값을 기록한다.
2. 설치 전 상태 기록 후 `adb -s <serial> install -r <apk>`. 실패 시 §2 규칙.
3. 설치된 `versionCode`가 방금 빌드와 일치하는지 확인한다.
4. 위젯: A16 홈 화면에 PlanFlow 1x1 마이크 위젯과 달력 위젯이 있는지 확인한다. 없으면 사용자에게 "A16 홈에 위젯 추가"를 요청하고 멈춘다(위젯 추가는 사용자 조작이다).

### V4. 시나리오 실행 (로그 `PlanFlowWidgetIntent`, DiagLogger WidgetRoute/LauncherEntry)
시나리오마다 `adb -s <serial> logcat -c` → 조작 → logcat 저장 → 스크린샷/`uiautomator dump`로 화면 판정. 비밀값·개인 일정 내용은 로그에서 마스킹해 저장한다. 증거 폴더: `E:\.codex\tmp\planflow-widget-entry-routing-20261202\`.

- **실제 위젯 탭을 우선** 사용한다(마이크, 달력 날짜). 흉내 명령은 보조: `adb -s <serial> shell am start -n com.fluxstudio.planflow/.MainActivity -a es.antonborri.home_widget.action.LAUNCH -d "planflow://voice-launcher" -f 0x14000000`, 달력은 `-d "planflow://calendar?date=YYYY-MM-DD"`.
- 아이콘 실행에 `adb shell monkey`는 **금지**(게이트와 자동회전 부작용). 대체: `am start -a android.intent.action.MAIN -c android.intent.category.LAUNCHER -n com.fluxstudio.planflow/.MainActivity -f 0x10200000`. 시나리오 10~13은 **A16 런처에서 실제 아이콘 탭**도 1회 확인한다.
- 프로세스 종료 재현: 앱을 백그라운드로 보낸 뒤 `adb -s <serial> shell am kill com.fluxstudio.planflow`.

| # | 시나리오 | 통과 조건 |
|---|---|---|
| 1 | 콜드 상태 마이크 위젯 | 음성 입력 화면이 열리고 듣기(STT)가 자동 시작 |
| 2 | 백그라운드에서 마이크 | 같음 |
| 3 | 앱 실행 중 마이크 2회 연속 | 두 번째도 음성 화면이 새로 시작(중복·멈춤 없음) |
| 4 | kill 후 마이크 | 같음 |
| 5 | 콜드 달력 위젯 10일 | 일정 탭에서 10일을 눌렀을 때의 날짜 시트가 열림 |
| 6 | 달력 위젯 다른 달 날짜 | 해당 달·날짜 시트 |
| 7 | 시트 닫고 같은 날짜 위젯 재탭 | 시트가 다시 열림 |
| 8 | 홈 탭 상태에서 달력 위젯 탭 | 일정 탭 날짜 시트 |
| 9 | kill 후 달력 위젯 | 날짜 시트 |
| 10 | 위젯 사용 후 아이콘 탭 | **홈 탭**(음성·달력 화면 아님) |
| 11 | 런처로 만든 task에서 위젯 후 아이콘 (H2) | 홈 탭, `onNewIntent(MAIN+LAUNCHER)` 로그 |
| 12 | kill 후 아이콘 (H1) | 홈 탭, 옛 위젯 intent 재생 없음(SANITIZE_STALE 로그) |
| 13 | Recents 복귀 (H3) | 이전 위젯 화면으로 재생되지 않음, `LAUNCHED_FROM_HISTORY` 로그 |
| 14 | 로그인 OAuth 복귀 | 로그인 후 올바른 화면. **사용자 조작 필요**, 못 하면 UNVERIFIED |
| 15 | 로그아웃 상태 위젯 → 로그인 → 목적지 | 로그인 후 위젯 목적지. 로그아웃은 사용자 조작 필요, 못 하면 UNVERIFIED |

- 판정은 PASS / FAIL / UNVERIFIED만 쓴다. 증거가 없으면 PASS로 쓰지 않는다.
- H1, H2, H3는 로그로 참/거짓을 따로 판정한다. H2가 거짓이면 트램펄린을 만들지 않는다(원 지시서 57줄).

### V5. 정리
- 임대 반납, 임시 파일 정리. 앱은 A16에 그대로 둔다(제거하지 않는다).
- 작업 JSON(`.codex/tasks/planflow-widget-entry-routing-20261130.json`)에 결과를 기록하되 **커밋하지 않는다**.
- 코드·지시서 변경이 없으면 커밋·push 없음. 검증 중 문서나 증거를 저장소에 남길 필요가 생기면 멈추고 보고한다.

## 5. 금지
- 코드·테스트 수정, 게이트 우회, 배포, 버전 변경, 에뮬레이터 사용, S23 접근, 비밀번호·인증 코드 입력/출력, uninstall(승인 전), `git add -A`.
- FAIL 시나리오를 고치려고 코드를 건드리지 않는다. 증거(로그 발췌, 스크린샷 경로)와 의심 원인만 보고한다.

## 6. 보고 형식 (코드 펜스 하나, 중첩 금지)
결과(PASS/PARTIAL/FAIL/BLOCKED) / 기준 브랜치·SHA / A16 식별 근거(model, serial 앞 4자만) / 빌드·설치(versionCode, SHA-256 64자, 서명 확인 결과) / 15개 시나리오 표(결과, 판정 근거 로그 한 줄, 증거 경로) / H1~H3 판정 / FAIL 항목별 증상·의심 원인 / 사용자 조작이 필요했던 항목 / 정리 확인(임대 반납, git status) / 못한 검증과 남은 위험
