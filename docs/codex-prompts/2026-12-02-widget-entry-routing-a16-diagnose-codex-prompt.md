# Codex 지시서 — A16 위젯 실패 시나리오 진단 재측정 (코드 수정 없음)

기준: main @ f3a2f017 이후. 이미 A16에 설치된 릴리스 APK(versionCode 207)를 그대로 쓴다. **재빌드·재설치·uninstall 금지, 코드·커밋 변경 금지.**

## 목적
이전 A16 검증에서 실패한 시나리오(#2 #3 #5 #6 #8 #9)의 원인을 가르기 위해, 이전에 없던 **Dart 쪽 로그(flutter 태그)**를 함께 수집해 재측정한다. 네이티브 분류는 정상으로 확정됐다(달력 탭은 TAG_ROUTE, LAUNCHER_ENTRY 아님).

## 먼저 읽을 것
- E:\FluxStudio\PlanFlow\docs\codex-prompts\2026-12-02-widget-entry-routing-a16-verify-codex-prompt.md — A16 절차, ADB 공용 임대, 금지 사항(V1~).
- E:\FluxStudio\PlanFlow\.codex\tasks\planflow-widget-entry-routing-20261130.json — 이전 결과(읽기·결과 추가만).

## 절차
공용 ADB 임대를 받고 A16(SM-A165N)만 사용한다. 시나리오마다 직전에 `adb logcat -c`, 직후에 아래 필터로 수집해 시나리오별 파일로 저장한다(비식별 처리).
```
adb logcat -d -v threadtime PlanFlowWidgetIntent:D flutter:I PlanFlowStt:D ActivityTaskManager:I *:S
```
수집해서 표로 정리할 키: `[WidgetRoute] launch accepted`, `arrival confirmed`, `arrival not confirmed ... retained`, `consumeHomeWidgetLaunch arrival_confirmed`, `[LauncherEntry]`, `VoiceInput lifecycle=exit`, `VoiceInput lifecycle=stt_cleanup_timeout`, `CalendarScreen reload queued/running queued reload`, `[STT] phase=`.

재측정 시나리오 (각각 결과 + 위 로그 + 실패 직후 스크린샷 + `adb shell uiautomator dump`로 **뒤로가기 화살표 유무와 선택된 탭**을 기록):
1. #5 앱 백그라운드 → 달력 위젯 12/10 탭
2. #8 앱 홈 탭 상태 → 달력 위젯 탭
3. #9 **진짜 콜드**: `adb shell am force-stop com.fluxstudio.planflow` 후 달력 위젯 탭. 로그에 `source=onCreate`가 찍혀야 유효. onNewIntent면 무효로 표시하고 다시 한다.
4. #6 다른 달 날짜를 달력 위젯에서 탭(콜드). 실제 탭한 날짜(연-월-일)와 시트가 열려야 할 날짜를 기록, JSON의 "2026-01-10" 불일치도 정정해 기록.
5. #2 마이크 위젯 → 음성 화면 → 홈키로 백그라운드 → 마이크 위젯 재탭
6. #3 마이크 위젯 연속 2회 탭(1초 간격)

각 시나리오 끝에 판정(PASS/FAIL)과 함께 "화면이 push된 Shell인지 홈 Shell인지"(뒤로가기 화살표, 탭 선택)를 적는다.

## 금지
코드 수정, 커밋, 재빌드·재설치·uninstall, 로그인/로그아웃 조작, 다른 앱 조작. 시작 전 기준·ADB 임대 확인(V1)을 따른다. 잠금 화면에 막히면 사용자에게 알리고 멈춘다.

## 보고
시나리오별 표(판정, 핵심 로그 줄, 화면 상태), 가장 의심되는 원인 후보와 근거 로그, 증거 파일 경로, ADB 임대 반납 확인. 코드 변경 없음을 명시.
