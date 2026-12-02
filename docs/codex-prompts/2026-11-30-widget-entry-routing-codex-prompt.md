# Codex 지시서: 위젯·앱 아이콘 실행 경로 수정 (2026-11-30)

작업 폴더 `E:\FluxStudio\PlanFlow` / 기준 `main` @ `d58af67b` / 난이도 high_risk (전 항목 Complex, P7만 Simple)

## 0. 사용자 원문 (해석 기준, 바꾸지 말 것)
"이게 실행방법이 잘못되어잇어. 1x1 마이크 모양위젯은 누르면 바로 음성입력을할수있도록(앱에서 음성으로일정입력 버튼누른거와 같은 기능) 열려야되. 그리고 그냥 어플 아이콘을 클릭해서 들어오면 홈탭으로 가야하고. 달력위젯에서는 클릭한날짜로 연결되야해. 예를들어 10일을 클릭햇다면 어플켜지고 일정탭에 해당 날짜인 10일을 클릭하면 나오는 화면으로 연결이되야해. 근데지금은 그렇게 안되어잇는거같은니가 확인하고 그렇게 바꿔줘"

## 1. 완료 조건
1. 마이크 1x1 위젯: 콜드·백그라운드·실행 중·연속 탭 모두 음성 화면이 열리고 `_startVoiceFlow`(앱 안 '음성으로 일정 입력하기'와 같은 함수)가 자동 시작.
2. 앱 아이콘: 홈 탭(`/home`, Shell index 0). 이전 위젯 경로·업데이트 복원 경로 재생 없음.
3. 월간 달력 위젯 날짜: 일정 탭 + 그 날짜의 `DayEventsSheet`(앱 안 날짜 탭과 같은 `_showDayEventsSheet`). 콜드·웜, 다른 달, 같은 날짜 재탭, 시트 닫은 뒤, 다른 탭에서 재탭 포함.
4. 각 경로 테스트가 있고 통과.
5. 로그인, 필수 설정, 튜토리얼 게이트, auth-callback, ICS SEND, 알림 실행 회귀 없음.

## 2. 확인된 원인 (정적 분석. 기기 실측 전)
- `lib/core/home_widget_route_coordinator.dart:457-466`: 맨 위 경로+쿼리가 같으면(`alreadyThere`) 이동 생략. 같은 `/voice?autoStart=1` 재탭은 녹음이 안 되고, 같은 `/calendar?date=X` 재탭은 시트가 안 열리며 다른 탭이어도 이동하지 않는다.
- 같은 파일 `275-282, 528-544` + `lib/app.dart:1456-1472`: 남은 pending을 resume 때 다시 이동시켜 아이콘 진입에서도 옛 위젯 목적지가 재생된다.
- `MainActivity.kt:37-63`: 로그만 남긴다. 아이콘 진입을 홈으로 보내는 코드가 없고 `setIntent`, history/복원 필터도 없다.
- `lib/screens/shell_screen.dart:1030-1036`: 탭 전환은 `_currentIndex`만 바꾼다. `go(home)`만으로는 탭이 초기화되지 않을 수 있다.
- `lib/app.dart:849-877`: 업데이트 복원 경로에 만료가 없고 `/voice?autoStart=1`도 저장될 수 있다.

가설(P8에서 실측): H1 프로세스 종료 후 task 복원 시 옛 위젯 intent가 재생된다. H2 살아 있는 task에서 아이콘을 탭하면 `onNewIntent(MAIN+LAUNCHER)`가 온다. H3 Recents 실행에는 `FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY`가 붙는다.

## 3. 먼저 읽을 파일
경로는 `E:\FluxStudio\PlanFlow\` 기준.

| 파일:줄 | 읽는 이유 |
|---|---|
| `android/app/src/main/kotlin/com/fluxstudio/planflow/MainActivity.kt:37-63, 106-143` | 진입 훅, 기존 채널 |
| `.../PlanFlowHomeWidgetProvider.kt:260-325` | 위젯 intent 형식 (읽기 전용) |
| `android/app/src/main/AndroidManifest.xml:65-139` | intent-filter (읽기 전용) |
| `lib/core/home_widget_route_coordinator.dart:245-282, 451-544` | alreadyThere·retained 계약 (수정 금지) |
| `lib/app.dart:60-148, 466-606, 824-965, 1382-1714, 1883-1990` | readiness, lifecycle, 업데이트 복원, 위젯 수신·매핑 |
| `lib/core/router.dart:63-129, 155-182, 236-245` | 게이트, Shell key, voice |
| `lib/screens/shell_screen.dart:241-254, 372, 995-1037` | 탭 인덱스 |
| `lib/screens/calendar/calendar_screen.dart:619-696, 1010-1068, 1295-1384, 1553-1576` | 날짜 수신과 시트 |
| `lib/screens/voice/voice_input_screen.dart:110-126, 175-182, 431-456, 661-686` | autoStart |
| `lib/services/stt_service.dart:881-893` | 전역 cancel (읽기 전용) |
| `lib/core/startup_route_gate.dart:79-110` | 게이트 |
| `test/app_home_widget_route_test.dart:77-130, 386-905, 1014-1066` | 기존 계약 |
| `E:\.pub-cache\hosted\pub.dev\home_widget-0.9.3\android\src\main\kotlin\es\antonborri\home_widget\HomeWidgetPlugin.kt:129-137, 334-357` | 플러그인의 intent 읽기. history 필터 없음, listen 전 이벤트는 버림 |
| `E:\.pub-cache\hosted\pub.dev\app_links-7.0.0\android\src\main\java\com\llfbandit\app_links\AppLinksPlugin.java:96-102, 129-186` | initialLink 고정 |

## 4. 확정 설계

### A. 새 탭과 재시도 구분: 네이티브 launch 토큰
- MainActivity가 `super.onCreate`/`super.onNewIntent` **이전에** intent를 분류한다. planflow 스킴이고 auth-callback·history·복원이 아니면 data에 `pf_launch=<프로세스nonce>-<seq>`를 붙인다. 이미 있으면 붙이지 않는다.
- Dart는 URI에서 `pf_launch`를 떼어 token으로 쓰고, `/voice`와 `/calendar` 목적지에만 `wl=<token>`을 붙여 submit한다. 같은 token은 프로세스당 한 번만 처리(최근 32개). token이 다르면 같은 경로도 새 탭. coordinator는 고치지 않는다.
- token 없는 입력: probe(초기 재시도·resume)는 `probe:<uri>`로 고정해 프로세스당 1회. 스트림 이벤트는 이벤트마다 새 token + 기존 2초·같은 경로 창으로 중복 제거.
- `onNewIntent`의 `setIntent`는 planflow 경로 intent와 런처 intent에만. SEND·알림에는 하지 않는다.

### B. 아이콘 진입
- 네이티브: `onNewIntent`에서 `ACTION_MAIN + CATEGORY_LAUNCHER`이고 history 플래그가 없으면 `pendingLauncherEntrySeq` 저장. 기존 `planflow/android_settings` 채널에 `takeLauncherEntry`(값 반환 후 비움, 없으면 null) 추가.
- 복원 정리: `onCreate`에서 `savedInstanceState != null` 또는 `LAUNCHED_FROM_HISTORY`이고 planflow 경로 intent(auth-callback 제외)면 `super.onCreate` 전에 `action=MAIN, data=null`.
- Dart: `onResume`에서 `_deferStartupLifecycleWork` 큐를 거치지 않고 즉시 `takeLauncherEntry`(시작 시에도 1회). 있으면 coordinator `cancel()` + dedupe 초기화, 정책이 goHome이면 `appRouter.go(AppRoutes.home)` + `HomeTabResetSignal`(ShellScreen이 `_goToTab(0)`), 그 resume에서는 위젯 kick 생략.
- Recents·앱 전환기·다른 앱 복귀·권한 창·업데이트 복귀는 마지막 화면 유지.
- H2가 거짓이면 런처 트램펄린을 **만들지 말고** PARTIAL로 보고한다(아이콘이 사라질 위험, CEO 승인 사항).

### C. 아이콘 진입에서 경로를 유지하는 경우(cancelOnly)
로그인 필요 / 필수 설정 미완료 / login·onboarding·root / 가이드 run active / 업데이트 오버레이 진행 / 저장 전 입력 화면(`/event/edit*`, `/voice/action`, `/voice/confirm`, `/groups/events/create*`). `/voice` 자체는 홈으로 보낸다. 위젯 탭에는 예외를 두지 않는다.

### D. 위젯 이동
콜드 또는 스택 없음이면 기존처럼 home seed 후 push. 맨 위 path가 목적지 path와 같으면 `pushReplacement`, 다르면 push. 음성 화면 교체 시 이전 인스턴스의 `deactivate`가 전역 cancel을 부르므로, 새 화면 autoStart는 다른 VoiceInputScreen 인스턴스가 사라질 때까지 최대 1.5초 대기 후 시작.

### E. 달력
위젯 진입은 지금처럼 같은 `_showDayEventsSheet`를 같은 인자로 연다. 투패인(태블릿)은 앱 안 탭처럼 시트 없이 날짜만 선택. 로드 실패 시 시트를 열지 않는 동작 유지.

### F. 업데이트 복원
저장 시 `wl`·`pf_launch`·`autoStart` 제거, `/voice*`는 저장 안 함. `startup:update_restore_route_saved_at` 기록, 30분 초과면 삭제. 시각 없는 기존 값은 1회 적용 후 삭제. 이 프로세스에 위젯/딥링크 submit이나 런처 진입이 있었으면 적용하지 않고 삭제.

### G. 불간섭(PASS_THROUGH)
`planflow://auth-callback`, SEND/SEND_MULTIPLE, 알림 intent(planflow 스킴 아님), content:// VIEW, 콜드 onCreate의 MAIN.

## 5. 파일 범위
**수정 가능**
- `android/app/src/main/kotlin/com/fluxstudio/planflow/MainActivity.kt`
- `android/app/src/main/kotlin/com/fluxstudio/planflow/PlanFlowLaunchIntentClassifier.kt` (신규, Android 의존 없는 순수 함수)
- `android/app/build.gradle.kts` (`testImplementation("junit:junit:4.13.2")` 한 줄만)
- `android/app/src/test/kotlin/com/fluxstudio/planflow/PlanFlowLaunchIntentClassifierTest.kt` (신규)
- `lib/app.dart`, `lib/core/home_widget_launch_token.dart`(신규), `lib/core/launcher_entry_policy.dart`(신규)
- `lib/screens/shell_screen.dart`, `lib/screens/calendar/calendar_screen.dart`(투패인 일치만), `lib/screens/voice/voice_input_screen.dart`(autoStart 대기만)
- `test/**`, 이 지시서 파일

**수정 금지**: `home_widget_route_coordinator.dart`, `router.dart`, 두 위젯 Provider, `AndroidManifest.xml`, `ios/**`, `stt_service.dart`, `lib/services/notification*`, OAuthCallbackHandler, `lib/onboarding/**`, `pubspec.yaml`, 버전/빌드번호, `AGENTS.md`(지시서 작성 시점에 이미 수정된 상태이며 이 작업 소유 아님, 커밋 금지), `.codex/tasks/planflow-deployment-status-20261130.json`(다른 작업 소유, 커밋 금지)

**범위 밖**: 그룹 달력 위젯, 주간 위젯의 일정 제목 탭, iOS 기기 검증, 설정 `voiceAutoStart` 의미 변경, 배포.

## 6. 진행 순서
1. 기준 확인: `git branch --show-current`, `git status --short`, `git log -n 5 --oneline`, `git worktree list`, `git fetch`, `git branch -a --sort=-committerdate`. HEAD가 `d58af67b`와 다르거나 모르는 미커밋 변경이 있으면 보고하고 그 파일은 건드리지 않는다.
2. `lib/` 전체에서 `'/calendar?'`, `queryParameters['date']`, `== AppRoutes.home`, `uri.query`를 grep해 `wl` 쿼리의 영향을 받는 비교를 보고에 적는다.
3. 항목마다 RED 테스트를 먼저 만들고 recorder로 실패를 기록한다(컴파일에 필요한 빈 선언은 허용).
4. P1·P4·P5는 파일이 겹치지 않는다. P2 → P3 → P6은 모두 `app.dart`라 순서대로. 그다음 P7, P8.

### P1 네이티브 분류·태깅·정리
- 분류기 입력: action, categories, scheme, host, flags, isRestore, fromNewIntent, alreadyTagged. 결과: `TAG_ROUTE / LAUNCHER_ENTRY / SANITIZE_STALE / PASS_THROUGH`.
- 진단 로그(`PlanFlowWidgetIntent`)에 분류 결과와 token 추가. 기존 채널 메서드 변경 금지.
- 테스트: `widgetLaunchActionWithPlanflowData_isTagged`, `viewPlanflowCalendar_isTagged`, `authCallback_isPassThrough`, `sendIcs_isPassThrough`, `notificationIntent_isPassThrough`, `launcherOnNewIntent_isLauncherEntry`, `launcherWithHistoryFlag_isNotLauncherEntry`, `restoreWithWidgetIntent_isSanitized`, `historyFlagWithWidgetIntent_isSanitized`, `alreadyTagged_isNotRetagged`

### P2 Dart token·dedupe·이동
- `extract(Uri)`는 (`pf_launch`를 뗀 Uri, token?) 반환. `resolveHomeWidgetRoute`의 기존 기대 문자열 유지.
- `test/core/home_widget_launch_token_test.dart`: pf_launch 제거와 token 반환 / voice-launcher는 `/voice?autoStart=1&wl=token` / calendar는 date 유지 + wl / probe와 app_links의 같은 token은 1회 / 다른 token 같은 경로는 새 탭 / token 없는 probe는 프로세스당 1회 / token 없는 스트림은 2초 안에서만 dedupe / auth-callback은 라우팅·토큰화 안 함
- `test/app_home_widget_route_test.dart` 추가: 새 wl 재탭은 다시 이동 / 한 submit의 재시도는 두 번 push 안 함 / 같은 path가 맨 위면 pushReplacement. 기존 케이스는 수정 없이 통과.

### P3 아이콘 진입 → 홈
- `resolveLauncherEntryAction`(순수 함수) + `HomeTabResetSignal`.
- `test/core/launcher_entry_policy_test.dart`: goHome 1개 + C의 cancelOnly 분기 전부.
- `test/app_launcher_entry_home_test.dart`(실제 라우터): 남은 위젯 route가 resume에 재생 안 됨 / `/voice?autoStart=1`에서 홈 index 0 / 홈 Shell이 일정 탭이면 index 0으로 전환 / 런처 진입 없는 resume은 화면 유지

### P4 달력 날짜
- `calendar_screen.dart`는 투패인이면 시트 생략·선택만.
- `test/screens/calendar_widget_date_entry_test.dart`: 콜드 진입 시트의 날짜·개인/그룹 목록이 앱 안 탭과 동일 / 다른 달 포커스+시트 / 닫은 뒤 새 wl 재탭 시 재오픈 / 홈 탭 상태에서 재탭 시 일정 탭+시트 / 투패인은 시트 없음

### P5 음성 재시작
- `test/screens/voice_widget_relaunch_test.dart`(가짜 STT 호출 순서 기록): 듣는 중 위젯 재진입은 이전 cancel 후 다시 listening / autoStart 대기는 1.5초 상한 / `voiceAutoStart=false`여도 `autoStart=1&wl` 진입은 시작

### P6 업데이트 복원
- `sanitizeUpdateRestoreRoute`, `shouldApplyUpdateRestoreRoute`를 `@visibleForTesting` 순수 함수로 분리.
- `test/app_update_restore_route_test.dart`: F의 규칙 4개를 각각 검증.

### P7 회귀
`test/app_onboarding_widget_replay_test.dart`, `test/screens/shell_required_setup_widget_replay_test.dart`, `test/app_widget_seeded_callback_test.dart`, `test/widget_voice_autostart_retry_test.dart`, `test/android_deep_link_guard_test.dart`, `test/ios_widget_url_delivery_contract_test.dart`, `test/screens/calendar_screen_test.dart`, `test/screens/calendar_day_events_sheet_test.dart`, `test/screens/voice_input_screen_test.dart`, 그다음 `flutter analyze`, `flutter test` 전체. 기존 실패와 신규 실패를 구분(의심되면 `d58af67b`에서의 결과와 비교하되 reset·stash·브랜치 전환 금지).

### P8 기기 검증 (공용 에뮬레이터 A/B/C 풀)
- 코드 수정 중에는 슬롯·ADB 임대를 잡지 않는다. 수정이 끝나면 임대를 받아 `--release`로 한 번만 빌드(`E:\AI_WIKI\scripts\flutter-build-guarded.ps1` 경유), 검증 후 반납. debug APK 금지. CEO 실기기에는 설치하지 않는다.
- 로그: `PlanFlowWidgetIntent`, DiagLogger의 WidgetRoute/LauncherEntry.
- 위젯 흉내: `adb shell am start -n com.fluxstudio.planflow/.MainActivity -a es.antonborri.home_widget.action.LAUNCH -d "planflow://voice-launcher" -f 0x14000000` (달력은 `-d "planflow://calendar?date=YYYY-MM-DD"`). 아이콘: `adb shell monkey -p com.fluxstudio.planflow -c android.intent.category.LAUNCHER 1`. 종료 재현: 백그라운드에서 `adb shell am kill com.fluxstudio.planflow`. 실제 위젯 탭도 마이크·달력 각 1회 이상.
- 시나리오: 1 콜드 마이크 / 2 백그라운드 마이크 / 3 실행 중 마이크 2회 연속 / 4 kill 후 마이크 / 5 콜드 달력 10일 / 6 다른 달 / 7 시트 닫고 같은 날짜 재탭 / 8 홈 탭 상태에서 재탭 / 9 kill 후 달력 / 10 위젯 사용 후 아이콘 / 11 런처로 만든 task에서 위젯 후 아이콘(H2) / 12 kill 후 아이콘(H1) / 13 Recents 복귀(H3) / 14 로그인 OAuth 복귀 / 15 로그아웃 상태 위젯 → 로그인 → 목적지
- 로그인이 필요해 못 하는 시나리오는 UNVERIFIED로 적는다. 비밀번호 입력을 시도하지 않는다.

## 7. 테스트 실행 (recorder 필수, 재시도는 같은 check_id)
```
python E:\AI_WIKI\scripts\claude_hooks\flux_test_recorder.py --session cf7a4ca4-adfc-43eb-a173-285d1a8ec3d8 --check-id <check_id> -- <명령>
```
flutter는 `flutter.bat` 전체 경로로 실행한다.

| check_id | 대상 |
|---|---|
| `android_launch_classifier_unit` | `android\gradlew.bat -p android :app:testDebugUnitTest --tests com.fluxstudio.planflow.PlanFlowLaunchIntentClassifierTest` (테스트 실행용, APK 설치 안 함) |
| `widget_launch_token_test` | `test/core/home_widget_launch_token_test.dart` |
| `app_home_widget_route_test` | `test/app_home_widget_route_test.dart` |
| `launcher_entry_home_test` | P3 테스트 2개 |
| `calendar_widget_date_sheet_test` | P4 테스트 |
| `voice_widget_relaunch_test` | P5 테스트 |
| `update_restore_route_hygiene_test` | P6 테스트 |
| `gate_replay_regression` | P7 파일 목록 |
| `flutter_analyze` | `flutter analyze` |
| `flutter_test_full` | `flutter test` |
| `device_launch_matrix` | P8 판정 스크립트 또는 실행 명령 |

## 8. 금지·정지 조건
- 수정 금지 파일이나 coordinator 계약을 바꿔야 하면 멈추고 보고.
- 프로세스 강제 종료, 데몬 재기동, `git reset --hard`, `git stash`, `git add -A`, `git commit -a` 금지.
- 배포, 버전 변경, 런처 트램펄린은 CEO 승인 없이는 하지 않는다.
- 테스트를 약화·삭제해서 통과시키지 않는다. placeholder, 임시 우회 금지.

## 9. 마무리
본인 pathspec만 커밋(이 지시서 포함) 후 `origin main` push. 새 브랜치·worktree를 만들었다면 병합 후 정리.

## 10. 보고 형식 (코드 펜스 하나, 중첩 금지)
결과(COMPLETE/PARTIAL/BLOCKED) / 기준 브랜치·SHA / P1~P8별 상태 / 변경 파일 / check_id별 명령·exit code·run_id / 2단계 grep 결과 / 15개 시나리오 표와 H1~H3 판정(로그 발췌) / 커밋 해시·push 결과·`git status --short` / 못한 검증과 남은 위험
