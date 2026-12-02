# Codex 추가 지시서: 63줄 오탐 + analyze 실패 진단 (2026-12-02)

선행 지시서 `2026-12-02-widget-entry-routing-gate-rename-codex-prompt.md`의 보충이다. 아래 §1, §2만 바꾸고 나머지(금지, 커밋 조건, 보고 형식)는 선행 지시서를 따른다.

## 0. 사용자 승인
사용자가 선행 지시서(변수명 변경 방식)를 "승인"했다. 이 보충은 같은 승인 범위의 후속이다: **같은 파일 안 지역 변수 이름 변경만** 추가 허용. 로직·공개 API·테스트 기대값·게이트·훅 변경은 여전히 금지.

## 1. 원인 (Claude 읽기 전용 조사)
- `lib/core/home_widget_launch_token.dart:63` `token = nativeLaunchValue;`가 새로 걸린다.
- 원래 값은 `nativeToken`(11자)이라 정규식의 값 12자 조건에 안 걸렸다. 이번 이름 변경으로 값이 17자가 되어 걸린다. 즉 변경이 새 오탐을 만들었다.
- 규칙: 이름에 `token|secret|password|api_key`가 들어간 이름 = 값(12자 이상 `[A-Za-z0-9_./+=:-]`)이면 걸린다. 이름에 이 단어가 없으면 안 걸린다.

## 2. 진행 순서
### S1. 이름 변경 마무리
- `home_widget_launch_token.dart:57,63` 및 그 변수를 쓰는 아래 줄(80줄 이후)의 지역 변수 `token`을 `launchId`로 바꾼다. 레코드 필드 `token:`(18~21줄 반환 레코드, `HomeWidgetLaunch.token` 등 공개 필드)은 **바꾸지 않는다**. 공개 필드를 `x = y`로 대입하는 줄만 점검한다.
- 이름 충돌 시 다른 이름을 쓰고 보고한다.

### S2. 게이트 정규식 사전 점검 (커밋 전)
staged와 작업 트리 diff의 추가 줄(`.dart`)에 아래 정규식을 대소문자 무시로 적용해 매치가 0인지 확인한다. 읽기 전용 점검이며 파일을 수정하지 않는다.
`\b[A-Z0-9_]*(API_KEY|SECRET|TOKEN|PASSWORD)[A-Z0-9_]*\s*=\s*['"]?[A-Za-z0-9_./+=:-]{12,}`
매치가 남으면 같은 방식으로 이름만 바꾼다(추가 파일 변경은 금지, 필요하면 멈추고 보고). 근거는 `E:\FluxStudio\.fluxos\utils\safety.py:68`, `commit_guard.py:972`.

### S3. analyze 실패 진단 (선행 지시서 S3 보다 먼저)
직전 `flutter_analyze` 실패(run `d9175c6d1e6f4af0bd8dd3a7575a9f68`, 38건)는 이전 통과(run `20d7570cf41347598ec7c16f4ad38c2a`, exit 0)와 다르다. 원인을 확정한다.
1. `flutter.bat analyze` 전체 출력을 파일로 저장한다(예: `E:\.codex\tmp\planflow-widget-entry-routing-20261202\analyze_full.txt`). 38건 전부의 파일 경로·규칙·심각도를 표로 만든다.
2. 38건 중 이번 변경 파일(20파일 + 이름 변경 3개)에 속하는 항목이 있는지 구분한다.
3. 나머지가 `integration_test/` 등 변경 없는 경로면 기준 커밋 `d58af67b`의 임시 worktree(`git worktree add --detach E:\FluxStudio\PlanFlow\.tmp\baseline-d58af67b d58af67b`)에서 같은 analyze를 돌려 비교한다. 현재 트리에서 reset, stash, 브랜치 전환 금지. 비밀 파일은 복사하지 않는다. 끝나면 worktree를 제거하고 `git worktree list`로 확인한다.
4. 직전 통과 때와 달라진 이유 후보(작업 트리의 새 파일, 임시 출력 폴더, `.tmp` worktree 잔존, pub cache 변화)를 확인하고 보고한다.
5. 판정: 기준에서도 같은 항목이 나오면 "기존". 이번 변경 파일에서 새로 나오면 "회귀"(이름 변경 범위 안에서만 수정, 아니면 멈춤). analyze exit code가 info 때문에 1인지도 확인해 보고한다. `--no-fatal-infos` 같은 옵션으로 기준을 바꾸지 않는다.

### S4. 이후
S1~S3 통과 시 선행 지시서 S3(focused 테스트) → S4(독립 검토) → S5(커밋·push) 순서로 진행한다. 커밋 대상에 선행 지시서와 이 추가 지시서 2개 문서를 포함한다.
analyze가 "기존 실패만"으로 확정되면 기존 실패 목록을 보고에 남기고 진행한다. 새 실패가 남으면 커밋하지 않고 멈춘다.

## 3. 보고
선행 지시서 보고 형식 + 38건 표 + 정규식 사전 점검 결과(매치 0 확인) + 기준 worktree 정리 확인.
