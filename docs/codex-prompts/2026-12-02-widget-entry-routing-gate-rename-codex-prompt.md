# Codex 지시서: pre-commit 오탐 회피용 변수명 변경 후 커밋·push (2026-12-02)

작업 폴더 `E:\FluxStudio\PlanFlow` / `main` @ `d58af67b` + staged 20파일(미커밋)

## 0. 사용자 승인 원문
"시니어 전문개발자라면 어떻게할거같은데" → Claude가 변수명 변경 방식을 제안 → 사용자 "승인".
승인 범위: 아래 4줄의 **지역 변수 이름 변경**과 그 뒤 재검증·커밋·`git push origin main`. 그 외 확장 없음.

## 1. 배경
`git commit`이 pre-commit 게이트(`E:\FluxStudio\.fluxos\utils\commit_guard.py` 규칙 `hardcoded-secret`)에 막혔다.
정규식(`E:\FluxStudio\.fluxos\utils\safety.py:68` `generic_env_secret`, 대소문자 무시):
`\b[A-Z0-9_]*(API_KEY|SECRET|TOKEN|PASSWORD)[A-Z0-9_]*\s*=\s*['"]?[A-Za-z0-9_./+=:-]{12,}`
변수명에 `token`이 있고 `= ` 뒤 값이 12자 이상이면 걸린다. 실제 시크릿이 아닌 오탐이다.

## 2. 먼저 읽을 것
| 대상 | 이유 |
|---|---|
| `lib/core/home_widget_launch_token.dart` 전체 | 18, 56줄 변수와 그 사용처 |
| `lib/app.dart:1580-1600` 부근 | 1588줄 변수와 사용처 |
| `test/app_launcher_entry_home_test.dart:145-170` 부근 | 152줄 변수와 사용처 |
| 원 지시서 `docs/codex-prompts/2026-11-30-widget-entry-routing-codex-prompt.md` | 범위·금지 사항 유지 |
| `.codex/tasks/planflow-widget-entry-routing-20261130.json` | 상태 갱신 대상(커밋 금지) |

## 3. 진행 순서
### S1. 기준 확인
`git branch --show-current`, `git status --short`, `git log -n 5 --oneline`, `git worktree list`, `git fetch`.
HEAD가 `d58af67b`이고 staged가 20파일 그대로인지 확인한다. 다르면 멈추고 보고한다.

### S2. 변수명 변경 (이름만, 4곳)
| 파일:줄 | 현재 | 변경 |
|---|---|---|
| `lib/core/home_widget_launch_token.dart:18` | `token` | `launchValue` |
| `lib/core/home_widget_launch_token.dart:56` | `nativeToken` | `nativeLaunchValue` |
| `lib/app.dart:1588` | `nativeToken` | `nativeLaunchValue` |
| `test/app_launcher_entry_home_test.dart:152` | `token` | `guideBinding` |

- 같은 스코프 안의 참조만 함께 바꾼다. 클래스·메서드·필드·파라미터 이름, 로직, 테스트 기대값은 바꾸지 않는다.
- 새 이름이 같은 스코프의 기존 이름과 충돌하면 다른 이름을 쓰고 보고한다.
- 바꾼 뒤 `= ` 오른쪽 12자 이상 값 + 이름에 `token|secret|password|api_key`가 남은 줄이 diff에 없는지 확인한다: `git diff --cached` 와 작업 트리 diff의 추가 줄을 대상으로 `Select-String` 한다.
- `// banned-ok` 주석은 쓰지 않는다. 게이트 우회·`--no-verify`·훅 수정 금지.

### S3. 재검증 (recorder, 같은 check_id 유지)
```
python E:\AI_WIKI\scripts\claude_hooks\flux_test_recorder.py --session cf7a4ca4-adfc-43eb-a173-285d1a8ec3d8 --check-id <id> -- <명령>
```
flutter는 `C:\src\flutter\bin\flutter.bat`.
1. `flutter_analyze` : `flutter.bat analyze`
2. `rename_focused` : `flutter.bat test test/core/home_widget_launch_token_test.dart test/app_home_widget_route_test.dart test/app_launcher_entry_home_test.dart test/app_update_restore_route_test.dart`
- 둘 다 exit 0이어야 한다. 실패하면 이름 변경 때문인지 기존 실패인지 구분해 보고하고 멈춘다. 테스트 삭제·skip·약화 금지.
- 전체 테스트는 다시 돌리지 않는다. 이름 변경만이라 직전 전체 결과(3630 통과 / 기존 6 실패)를 유지한다. 근거를 보고에 적는다.

### S4. 독립 검토
`flux-reviewer`에 이름 변경 diff 검토를 맡긴다(구현자와 분리). BLOCKER, HIGH 없음이 조건이다.

### S5. 커밋·push
- 조건: S3 통과 + S4 통과.
- 이름 변경한 3개 파일을 `git add <pathspec>`로 다시 staged에 올린다. 새 지시서(이 문서)도 추가한다.
- 커밋 대상: 기존 staged 20파일 + 이 문서. 제외: `AGENTS.md`, `CLAUDE.md`, `android/app/src/main/java/io/flutter/plugins/GeneratedPluginRegistrant.java`, `.codex/tasks/*`.
- `git add -A`, `git commit -a`, force push 금지.
- 커밋 메시지는 한국어 요약 한 줄 + 본문(위젯 진입 경로 수정: 마이크 위젯 음성 자동 시작, 아이콘 진입 홈 탭, 달력 위젯 날짜 시트, 업데이트 복원 경로). 말미에 `Co-Authored-By: Codex` 계열 표기는 원 지시서 방식을 따른다.
- pre-commit이 또 막으면 **멈추고** 막은 줄·규칙 ID를 보고한다. 우회하지 않는다.
- 통과하면 `git push origin main`. 실패 시 원인만 보고하고 재시도·force 금지.

### S6. 정리
`git worktree list`로 이 작업이 만든 `.tmp\baseline-d58af67b` 등 임시 worktree가 남았는지 확인하고 있으면 `git worktree remove`로 제거한다. 작업 JSON(`.codex/tasks/planflow-widget-entry-routing-20261130.json`)에 결과를 기록하되 커밋하지 않는다.

## 4. 같이 처리할 보고 정정
- 직전 보고의 APK SHA-256이 63자(오류)였다. 해당 APK에 `Get-FileHash -Algorithm SHA256`를 다시 실행해 64자 값으로 정정한다. 파일이 없으면 없다고 보고한다.
- P8 15개 시나리오 표를 보고에 포함한다(1~4 PASS, 5·10~13 PARTIAL, 6~9·14·15 UNVERIFIED 등 현재 상태 그대로, 증거 파일 경로 병기).

## 5. 금지
- 로직·공개 API·테스트 기대값 변경, 게이트 우회, 배포, 버전 변경, 에뮬레이터·ADB 사용(이번 범위 아님), 로그인·비밀번호 입력.

## 6. 보고 형식 (코드 펜스 하나, 중첩 금지)
결과 / 기준 브랜치·SHA / 변경한 4줄 diff 요약 / check_id별 명령·exit code·run_id / 독립 검토 결과 / 커밋 해시·push 결과·`git status --short` / APK SHA-256 정정값 / P8 15개 시나리오 표 / 남은 위험(기기 로그인 검증 미실시, 기존 실패 6건: iOS·빌드 정적 계약 5 + OAuth intro 10분 타임아웃 1)
