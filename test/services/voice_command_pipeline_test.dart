import 'package:flutter_test/flutter_test.dart';
import 'package:planflow/services/voice_command_pipeline.dart';
import 'package:planflow/services/voice_text_cleanup_service.dart';

void main() {
  const pipeline = VoiceCommandPipeline();

  test('ordinal compound edit separates the new time and location', () {
    final result = pipeline.analyze(
      '첫 번째 일정을 오전7시40분으로 변경해주고 장소를 인천 그랜드cc로 변경해줘',
    );
    expect(result.intent, VoiceCommandPipelineIntent.edit);
    expect(result.targetText, contains('첫 번째 일정'));
    expect(result.requestedChanges, containsAll(['start_at', 'location']));
    expect(result.requestedFieldValues['location'], '인천 그랜드cc');
  });

  test('location edits preserve the name of a road', () {
    final result = pipeline.analyze('첫 번째 일정 장소는 테헤란로로 설정해줘');
    expect(result.intent, VoiceCommandPipelineIntent.edit);
    expect(result.targetText, '첫 번째 일정');
    expect(result.requestedFieldValues['location'], '테헤란로');
  });

  test('an ordinal location addition keeps its destination separate', () {
    final result = pipeline.analyze('4번에 강릉 건도리횟집 장소추가');
    expect(result.intent, VoiceCommandPipelineIntent.edit);
    expect(result.targetText, '4번에');
    expect(result.requestedFieldValues['location'], '강릉 건도리횟집');
  });

  test('uses an ordinal target for a title setting without changing creation',
      () {
    final edit = pipeline.analyze('두 번째 일정 제목을 팀 회의로 설정해줘');
    expect(edit.intent, VoiceCommandPipelineIntent.edit);
    expect(edit.requestedFieldValues['title'], '팀 회의');
    expect(pipeline.analyze('내일 오후 2시 환경 설정 회의 등록해줘').intent,
        VoiceCommandPipelineIntent.add);
  });

  test('the final registration request overrides a title verb', () {
    expect(pipeline.analyze('기획서 수정 회의 등록해줘').intent,
        VoiceCommandPipelineIntent.add);
  });

  test('strong alarm edits distinguish activation and deactivation', () {
    expect(pipeline.analyze('첫 번째 일정 강한 알람 켜줘').requestedChanges,
        contains('is_critical_true'));
    expect(pipeline.analyze('첫 번째 일정 강한 알람 꺼줘').requestedChanges,
        contains('is_critical_false'));
  });

  group('수정 명령 우선 분류', () {
    const pipeline = VoiceCommandPipeline();

    test('회의 제목과 시간이 있어도 바꿔줘는 새 일정 생성이 아니다', () {
      final plan = pipeline.analyze('김민수와 프로젝트 회의 일정을 오후 4시로 바꿔줘');

      expect(plan.intent, VoiceCommandPipelineIntent.edit);
      expect(plan.targetText, contains('김민수와 프로젝트 회의'));
      expect(plan.requestedChanges, contains('start_at'));
    });
  });

  group('VoiceCommandPipeline', () {
    const pipeline = VoiceCommandPipeline();

    test('장소 추가 명령은 대상 일정과 새 장소를 분리한다', () {
      final plan = pipeline.analyze(
        '이번 주 금요일 6시에 있는 일정에 강릉 건도리 횟집 장소 추가',
        context: VoiceTextCleanupContext.edit,
      );

      expect(plan.intent, VoiceCommandPipelineIntent.edit);
      expect(plan.targetText, contains('이번 주 금요일'));
      expect(plan.targetText, contains('6시'));
      expect(plan.targetText, isNot(contains('강릉 건도리 횟집')));
      expect(plan.changeText, contains('강릉 건도리 횟집'));
      expect(plan.requestedChanges, contains('location'));
      expect(plan.requestedFieldValues['location'], '강릉 건도리 횟집');
      expect(plan.targetQuery, contains('6시'));
      expect(plan.targetQuery, isNot(contains('강릉')));
      expect(plan.safeDirectApply, isFalse);
    });

    test('대상과 장소가 분리되지 않는 장소 추가 명령은 선택으로 남긴다', () {
      final plan = pipeline.analyze(
        '내일 오전 10시 일정 장소 추가',
        context: VoiceTextCleanupContext.edit,
      );

      expect(plan.intent, VoiceCommandPipelineIntent.choose);
      expect(plan.requestedChanges, contains('location'));
      expect(plan.requestedFieldValues, isNot(contains('location')));
      expect(plan.requiresUserChoice, isTrue);

      final noTarget = pipeline.analyze('강릉 건도리 횟집 장소 추가');
      expect(noTarget.intent, VoiceCommandPipelineIntent.choose);
      expect(noTarget.requiresUserChoice, isTrue);
    });

    test('삭제 명령은 바로 실행 가능한 명령으로 취급하지 않는다', () {
      final plan = pipeline.analyze(
        '내일 오전 10시 교보생명 시험 삭제',
        context: VoiceTextCleanupContext.delete,
      );

      expect(plan.intent, VoiceCommandPipelineIntent.delete);
      expect(plan.targetText, contains('교보생명'));
      expect(plan.targetText, contains('시험'));
      expect(plan.targetText, isNot(contains('삭제')));
      expect(plan.requiresUserChoice, isTrue);
      expect(plan.safeDirectApply, isFalse);
    });

    test('시간 변경 명령은 기존 일정 조건과 새 시간 값을 분리한다', () {
      final plan = pipeline.analyze(
        '내일 회의 다음 주 수요일 오전 9시로 변경',
        intent: VoiceCommandPipelineIntent.edit,
        context: VoiceTextCleanupContext.edit,
      );

      expect(plan.intent, VoiceCommandPipelineIntent.edit);
      expect(plan.targetText, contains('내일'));
      expect(plan.targetText, contains('회의'));
      expect(plan.targetText, isNot(contains('다음 주 수요일')));
      expect(plan.changeText, contains('다음 주 수요일'));
      expect(plan.changeText, contains('오전 9시'));
      expect(plan.requestedChanges, contains('start_at'));
      expect(plan.safeDirectApply, isTrue);
    });

    test('장소와 시간 변경은 동일한 대상에서 두 필드를 함께 분리한다', () {
      final plan = pipeline.analyze(
        '1번 일정 장소를 서울오크우드 호텔로 변경하고 시간을 오후 5시로 변경해줘',
        intent: VoiceCommandPipelineIntent.edit,
        context: VoiceTextCleanupContext.edit,
      );

      expect(plan.targetText, '1번 일정');
      expect(plan.changeText, contains('서울오크우드 호텔'));
      expect(plan.changeText, contains('오후 5시'));
      expect(
          plan.requestedChanges, containsAll(<String>['location', 'start_at']));
      expect(plan.requestedFieldValues['location'], '서울오크우드 호텔');
    });

    test('중요한 일정 동의어는 is_critical_true로 분류한다', () {
      final plan = pipeline.analyze(
        '이 일정 중요한 일정으로 표시해줘',
        intent: VoiceCommandPipelineIntent.edit,
        context: VoiceTextCleanupContext.edit,
      );

      expect(plan.intent, VoiceCommandPipelineIntent.edit);
      expect(plan.requestedChanges, contains('is_critical_true'));
      expect(plan.requestedFieldValues['is_critical'], 'true');
      expect(plan.safeDirectApply, isTrue);
    });

    test('강한 알림 동의어는 is_critical_true로 분류한다', () {
      final plan = pipeline.analyze(
        '이 일정 강한 알람으로 바꿔줘',
        intent: VoiceCommandPipelineIntent.edit,
        context: VoiceTextCleanupContext.edit,
      );

      expect(plan.requestedChanges, contains('is_critical_true'));
      expect(plan.requestedFieldValues['is_critical'], 'true');
      expect(plan.safeDirectApply, isTrue);
    });

    test('상대 날짜 이동 명령은 start_at 수정으로 분류하고 변경 문구를 분리한다', () {
      final plan = pipeline.analyze(
        '1번 일정 그 다음날로 변경해줘',
        intent: VoiceCommandPipelineIntent.edit,
        context: VoiceTextCleanupContext.edit,
      );

      expect(plan.intent, VoiceCommandPipelineIntent.edit);
      expect(plan.requestedChanges, contains('start_at'));
      expect(plan.targetText, contains('1번 일정'));
      expect(plan.targetText, isNot(contains('다음날')));
      expect(plan.changeText, contains('다음날'));
      expect(plan.safeDirectApply, isTrue);
    });

    test('시작시간 변경 명령은 시간 문구를 변경값으로 분리한다', () {
      final plan = pipeline.analyze(
        '1번 일정 시작시간 8시반으로 해줘',
        intent: VoiceCommandPipelineIntent.edit,
        context: VoiceTextCleanupContext.edit,
      );

      expect(plan.intent, VoiceCommandPipelineIntent.edit);
      expect(plan.requestedChanges, contains('start_at'));
      expect(plan.targetText, contains('1번 일정'));
      expect(plan.targetText, isNot(contains('8시반')));
      expect(plan.changeText, contains('8시반'));
      expect(plan.safeDirectApply, isTrue);
    });

    test('일반/보통 알림 변경 요청은 is_critical_false로 분류한다', () {
      final plan = pipeline.analyze(
        '첫번째 일정 일반 알림으로 바꿔줘',
        intent: VoiceCommandPipelineIntent.edit,
        context: VoiceTextCleanupContext.edit,
      );

      expect(plan.intent, VoiceCommandPipelineIntent.edit);
      expect(plan.requestedChanges, contains('is_critical_false'));
      expect(plan.requestedFieldValues['is_critical'], 'false');
      expect(plan.safeDirectApply, isTrue);
    });

    test('중요한 일정 해제 요청은 is_critical_false로 분류한다', () {
      final plan = pipeline.analyze(
        '첫번째 일정 중요한 일정 해제해줘',
        intent: VoiceCommandPipelineIntent.edit,
        context: VoiceTextCleanupContext.edit,
      );

      expect(plan.requestedChanges, contains('is_critical_false'));
      expect(plan.requestedFieldValues['is_critical'], 'false');
      expect(plan.safeDirectApply, isTrue);
    });

    test('중요한 알림 꺼줘 요청은 is_critical_false로 분류한다', () {
      final plan = pipeline.analyze(
        '첫번째 일정 중요한 알림 꺼줘',
        intent: VoiceCommandPipelineIntent.edit,
        context: VoiceTextCleanupContext.edit,
      );

      expect(plan.requestedChanges, contains('is_critical_false'));
      expect(plan.requestedFieldValues['is_critical'], 'false');
      expect(plan.safeDirectApply, isTrue);
    });

    test('명확한 새 일정 추가와 조회 명령을 구분한다', () {
      final add = pipeline.analyze('내일 오후 3시 강남역 미팅 추가');
      final query = pipeline.analyze(
        '오늘 일정 알려줘',
        context: VoiceTextCleanupContext.query,
      );

      expect(add.intent, VoiceCommandPipelineIntent.add);
      expect(add.targetText, contains('강남역'));
      expect(query.intent, VoiceCommandPipelineIntent.query);
      expect(query.targetText, contains('오늘'));
    });

    test('제목에 변경이 들어간 애매한 발화는 선택으로 남긴다', () {
      expect(pipeline.analyze('내일 추가원 변경하기').intent,
          VoiceCommandPipelineIntent.choose);
      expect(pipeline.analyze('비밀번호 변경').intent,
          VoiceCommandPipelineIntent.choose);
    });

    test('목표 시간으로 변경하는 명령은 수정으로 분류한다', () {
      expect(pipeline.analyze('내일 3시로 변경해줘').intent,
          VoiceCommandPipelineIntent.edit);
    });

    test('변경 표현 뒤 명시적 추가가 있으면 새 일정으로 분류한다', () {
      expect(pipeline.analyze('내일 추가원 변경하기 추가해줘').intent,
          VoiceCommandPipelineIntent.add);
    });

    test('명사형 변경 표현은 선택으로 남기고 바꾸기 제목은 새 일정으로 둔다', () {
      expect(pipeline.analyze('내일 추가원 변경하기').intent,
          VoiceCommandPipelineIntent.choose);
      expect(pipeline.analyze('비밀번호 변경').intent,
          VoiceCommandPipelineIntent.choose);
      expect(pipeline.analyze('기저귀 바꾸기').intent,
          VoiceCommandPipelineIntent.add);
    });

    test('수정 명령 어미와 부사 삽입을 수정으로 분류한다', () {
      expect(pipeline.analyze('회의 시간 바꿔줘').intent,
          VoiceCommandPipelineIntent.edit);
      expect(pipeline.analyze('정오로 잠시 옮겨줘').intent,
          VoiceCommandPipelineIntent.edit);
      expect(pipeline.analyze('수정해 주세요').intent,
          VoiceCommandPipelineIntent.edit);
      expect(pipeline.analyze('바꿔 주세요').intent,
          VoiceCommandPipelineIntent.edit);
    });

    test('편집 컨텍스트는 모호한 수정 단어보다 우선한다', () {
      expect(
        pipeline.resolveIntent('변경하기', context: VoiceTextCleanupContext.edit),
        VoiceCommandPipelineIntent.edit,
      );
    });

    test('query cues like 몇시야 and 있어? resolve to query intent', () {
      final fewOClock = pipeline.analyze('내일 회의 몇시야?');
      final hasSomething = pipeline.analyze('이번 주 일정 있어?');
      final whereIsIt = pipeline.analyze('그 일정 어디야?');

      expect(fewOClock.intent, VoiceCommandPipelineIntent.query);
      expect(hasSomething.intent, VoiceCommandPipelineIntent.query);
      expect(whereIsIt.intent, VoiceCommandPipelineIntent.query);
    });

    test('취소가 제목 내용이면 삭제가 아니라 새 일정으로 분류한다', () {
      final plan = pipeline.analyze('내일 오후 3시 김다미한테 전화해서 휴가 취소하기');

      expect(plan.intent, VoiceCommandPipelineIntent.add);
      expect(plan.targetText, contains('김다미'));
      expect(plan.targetText, contains('휴가 취소'));
    });

    test('월례조회처럼 일정 제목의 조회는 조회 명령으로 오인하지 않는다', () {
      final add = pipeline.analyze('내일 오후 3시 월례조회');
      final query = pipeline.analyze(
        '내일 일정 조회',
        context: VoiceTextCleanupContext.query,
      );

      expect(add.intent, VoiceCommandPipelineIntent.add);
      expect(query.intent, VoiceCommandPipelineIntent.query);
    });

    test('팀 일정을 개인 일정으로 변경 요청은 convert_to_personal로 분류한다', () {
      final plan = pipeline.analyze(
        '이 팀 일정 개인 일정으로 바꿔줘',
        intent: VoiceCommandPipelineIntent.edit,
        context: VoiceTextCleanupContext.edit,
      );

      expect(plan.requestedChanges, contains('convert_to_personal'));
    });

    test('내 일정으로 옮겨줘는 convert_to_personal로 분류한다', () {
      final plan = pipeline.analyze(
        '내 일정으로 옮겨줘',
        intent: VoiceCommandPipelineIntent.edit,
        context: VoiceTextCleanupContext.edit,
      );

      expect(plan.requestedChanges, contains('convert_to_personal'));
    });

    test('개인일정으로 변경해줘는 convert_to_personal로 분류한다', () {
      final plan = pipeline.analyze(
        '개인일정으로 변경해줘',
        intent: VoiceCommandPipelineIntent.edit,
        context: VoiceTextCleanupContext.edit,
      );

      expect(plan.requestedChanges, contains('convert_to_personal'));
    });

    test('장소를 강남으로 바꿔줘는 convert_to_personal을 감지하지 않는다 (회귀)', () {
      final plan = pipeline.analyze(
        '장소를 강남으로 바꿔줘',
        intent: VoiceCommandPipelineIntent.edit,
        context: VoiceTextCleanupContext.edit,
      );

      expect(plan.requestedChanges, isNot(contains('convert_to_personal')));
    });

    test('제목을 회의로 바꿔줘는 convert_to_personal을 감지하지 않는다 (회귀)', () {
      final plan = pipeline.analyze(
        '제목을 회의로 바꿔줘',
        intent: VoiceCommandPipelineIntent.edit,
        context: VoiceTextCleanupContext.edit,
      );

      expect(plan.requestedChanges, isNot(contains('convert_to_personal')));
    });
  });
}
