# Codex 보완 지시서 — 위젯/아이콘 진입 라우팅 리뷰 후속 (7d8d6aa4)

## 목표
커밋 7d8d6aa4 독립 리뷰의 MEDIUM 2건을 해소한다. 원 요청(마이크 위젯→즉시 음성입력, 아이콘→홈, 달력 위젯→해당 날짜 화면)의 동작은 바꾸지 않는다.

## 먼저 읽을 것 (절대경로)
- E:\FluxStudio\PlanFlow\lib\screens\voice\voice_input_screen.dart 60-70, 580-700 — `_screenCleanups`, `_maxScreenCleanupWait`, `_waitForVoiceHandoff`
- E:\FluxStudio\PlanFlow\test\screens\voice_widget_relaunch_test.dart 40-90 — 무한 대기를 고정한 테스트
- E:\FluxStudio\PlanFlow\lib\app.dart 1520-1580 (`_lastLauncherEntrySequence`, `_cancelWidgetRouteForLauncherEntry`), 2114-2150
- E:\FluxStudio\PlanFlow\test\app_launcher_entry_home_test.dart — 현재 하네스가 로직을 재구현함

## 작업
1. (MEDIUM-1) `_screenCleanups` 대기에 하드 상한(4초)을 둔다. 상한 초과 시 레지스트리 항목을 폐기하고 음성 시작을 진행한다. 네이티브 cancel/stop 무응답이어도 마이크가 영구히 막히지 않아야 한다. `voice_widget_relaunch_test.dart`에 "무응답 cleanup이 4초 후 풀린다" 테스트를 추가하고, 무한 대기를 고정한 기존 단언은 새 동작에 맞게 고친다(약화 금지, 사유를 보고에 적는다).
2. (MEDIUM-3) 실제 `PlanFlowApp`을 마운트하는 앱 레벨 테스트 1~2개 추가: (a) resume → takeLauncherEntry(LAUNCHER_ENTRY) → 홈 이동, (b) 새 token으로 같은 voice 위젯 재탭 시 `_consumeHomeWidgetLaunch`에 token 전달. 하네스 재구현이 아니라 실제 앱 상태를 써야 한다. 기존 `test/app_*` 마운트 패턴을 먼저 찾아 재사용한다.

## 수정 가능 파일
voice_input_screen.dart, lib/app.dart(테스트용 최소 seam만, 동작 불변), test/screens/voice_widget_relaunch_test.dart, test/app_launcher_entry_home_test.dart 또는 신규 test/app_*_test.dart.

## 금지
home_widget_route_coordinator.dart, router.dart, 위젯 Provider, AndroidManifest.xml, ios/**, stt_service.dart, 알림, OAuth, onboarding, pubspec, AGENTS.md, `.codex/tasks/**`, GeneratedPluginRegistrant.java. 요청 외 리팩터링 금지. 다른 세션의 미커밋 변경 건드리지 말 것.

## 완료 조건 / 검증 (recorder 경유, check_id 고정)
```
python E:\AI_WIKI\scripts\claude_hooks\flux_test_recorder.py --session <id> --check-id voice_relaunch_fix -- C:\src\flutter\bin\flutter.bat test test/screens/voice_widget_relaunch_test.dart test/screens/voice_input_screen_test.dart
python E:\AI_WIKI\scripts\claude_hooks\flux_test_recorder.py --session <id> --check-id app_level_launcher_test -- C:\src\flutter\bin\flutter.bat test test/app_launcher_entry_home_test.dart test/app_home_widget_route_test.dart
python E:\AI_WIKI\scripts\claude_hooks\flux_test_recorder.py --session <id> --check-id flutter_analyze -- C:\src\flutter\bin\flutter.bat analyze --no-pub
```
analyze 진단 수는 기준(38건)보다 늘면 안 된다.

## 마무리
본인 pathspec만 커밋·push. 보고: 변경 파일, 테스트 exit code, 약화/변경한 단언 목록, 남은 위험.

## 비범위 (별도)
A16 실기기 검증(H1~H3, Play 업데이트 후 재시작 intent)은 2026-12-02-widget-entry-routing-a16-verify-codex-prompt.md로 진행. 릴리스 빌드만, uninstall 전 사용자 확인.
