# Codex 보완 지시서 v2 (옵션 B) — 위젯/아이콘 진입 라우팅 (기준 7d8d6aa4)

이전 지시서(`2026-12-02-widget-entry-routing-review-fixes-codex-prompt.md`)는 BLOCKED로 폐기한다. 이 문서가 대체한다.

## 목표
1. 이전 시도가 남긴 미커밋 변경 중 **음성 4초 상한 관련 변경을 작업트리에서 제거**해 voice 화면을 7d8d6aa4 상태로 되돌린다. 4초 상한은 STT 서비스 내부 cancel 대기를 못 풀어 효과가 없고 늦은 cancel 위험만 키운다(독립 리뷰 HIGH). 이번 범위에서 포기하고 별도 작업으로 넘긴다.
2. 메모리 폭주를 일으킨 "실제 `PlanFlowApp` 전체 마운트" 테스트를 **좁은 seam 테스트**로 대체한다.

## 먼저 읽을 것
- `git diff -- lib/app.dart lib/screens/voice/voice_input_screen.dart test/app_launcher_entry_home_test.dart test/screens/voice_widget_relaunch_test.dart` — 현재 미커밋 변경 전체. 각 hunk를 "4초 상한 관련 / 앱 레벨 테스트 관련 / 기타"로 분류해 보고에 적는다.
- E:\FluxStudio\PlanFlow\lib\app.dart 1520-1580 (`_lastLauncherEntrySequence`, `_cancelWidgetRouteForLauncherEntry`) — 테스트로 보호할 배선.
- E:\FluxStudio\PlanFlow\test\app_launcher_entry_home_test.dart — 기존 하네스(재구현 방식).

## 작업
1. `voice_input_screen.dart`와 `test/screens/voice_widget_relaunch_test.dart`의 미커밋 변경을 `git checkout -- <두 파일>`로 되돌린다(이 두 파일의 미커밋 변경은 전부 이전 시도 산물이다. 다른 세션 변경이 섞였는지 diff로 먼저 확인하고, 섞였으면 중단·보고).
2. `lib/app.dart`: 동작을 바꾸는 hunk는 되돌린다. 테스트가 호출할 수 있는 **순수 함수/클래스 seam**(예: launcher entry 처리 + 중복 sequence 제거 + pending 취소를 묶은 함수)만 남긴다. seam 추출이 동작 불변인지 근거를 보고에 적는다. 추출이 어려우면 app.dart 변경을 전부 되돌리고 3번은 기존 하네스 보강으로 대체한다.
3. `test/app_launcher_entry_home_test.dart`: `PlanFlowApp` 전체를 마운트하지 말고 seam 단위로 검증한다. (a) 같은 sequence의 LAUNCHER_ENTRY가 두 번 와도 홈 이동 1회, (b) 새 sequence면 다시 처리, (c) cancelOnly면 pending 위젯 route 취소, (d) 새 token 재탭 시 consume에 token 전달. 테스트 한 파일의 메모리가 1GiB를 넘지 않는지 `--concurrency=1`로 단독 실행해 관찰한다.

## 수정 가능 파일
lib/app.dart(seam 추출만), test/app_launcher_entry_home_test.dart. 위 두 파일 외 되돌림 대상: voice_input_screen.dart, voice_widget_relaunch_test.dart.

## 금지
stt_service.dart, home_widget_route_coordinator.dart, router.dart, 위젯 Provider, AndroidManifest.xml, ios/**, 알림, OAuth, onboarding, pubspec, AGENTS.md, GeneratedPluginRegistrant.java, `.codex/tasks/**`, 기존 docs/codex-prompts 문서. `git reset --hard`·`git stash`·브랜치 전환 금지. 4초 상한을 다른 방식으로 재시도하지 말 것.

## 검증 (recorder, check_id 고정, session은 본인 ID)
```
python E:\AI_WIKI\scripts\claude_hooks\flux_test_recorder.py --session <id> --check-id voice_relaunch_fix -- C:\src\flutter\bin\flutter.bat test test/screens/voice_widget_relaunch_test.dart test/screens/voice_input_screen_test.dart
python E:\AI_WIKI\scripts\claude_hooks\flux_test_recorder.py --session <id> --check-id app_level_launcher_test -- C:\src\flutter\bin\flutter.bat test test/app_launcher_entry_home_test.dart test/app_home_widget_route_test.dart --concurrency=1
python E:\AI_WIKI\scripts\claude_hooks\flux_test_recorder.py --session <id> --check-id flutter_analyze -- C:\src\flutter\bin\flutter.bat analyze --no-pub
```
analyze 진단은 기준 38건보다 늘면 안 된다. 앱 테스트가 5분 넘게 끝나지 않으면 프로세스를 종료하고 BLOCKED로 보고한다(재시도 루프 금지).

## 마무리
본인 pathspec(lib/app.dart, test/app_launcher_entry_home_test.dart)만 커밋·push. 되돌린 두 파일은 커밋 대상이 아니다(HEAD와 같아짐). 커밋 메시지 끝에 Co-Authored-By 줄을 넣지 말 것(Codex 작업).

## 보고 형식
결과, hunk 분류표, 되돌린 파일, 테스트 exit code와 단독 실행 메모리 관찰, 변경 단언 목록, 남은 위험(MEDIUM-1 마이크 영구 차단 위험은 미해결로 명시).
