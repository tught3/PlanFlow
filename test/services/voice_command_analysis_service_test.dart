import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:planflow/core/env.dart';
import 'package:planflow/services/voice_command_analysis_service.dart';
import 'package:planflow/services/voice_text_cleanup_service.dart';

const String _proxyEndpoint =
    'https://xqvvfnvmytjlblcngipn.supabase.co/functions/v1/openai-proxy';

const _dec29FixtureYear = 2026;

void main() {
  group('VoiceCommandAnalysisService', () {
    const sessionValue = 'fixture-user-access';
    const lookupErrorMarker = 'fixture-auth-lookup-detail';
    final authCases = <(String, Future<String?> Function(), bool)>[
      ('a signed-in session', () async => sessionValue, false),
      ('no session', () async => null, true),
      ('an empty access token', () async => '', true),
      (
        'a failed lookup',
        () async => throw StateError(lookupErrorMarker),
        true
      ),
    ];

    for (final (description, readAccessToken, usesAnon) in authCases) {
      test('sends proxy authorization headers with $description', () async {
        final logs = <String?>[];
        final originalDebugPrint = debugPrint;
        debugPrint = (message, {wrapWidth}) => logs.add(message);
        addTearDown(() {
          debugPrint = originalDebugPrint;
        });
        final requests = <http.Request>[];
        final client = MockClient((request) async {
          requests.add(request);
          return http.Response('{}', 200);
        });
        addTearDown(client.close);
        final service = VoiceCommandAnalysisService(
          client: client,
          endpoint: Uri.parse(_proxyEndpoint),
          accessTokenForTesting: readAccessToken,
        );

        await service.analyze(
          'Team meeting tomorrow at ten',
          stage: VoiceCommandAnalysisStage.complete,
        );

        final request = requests.single;
        final expectedCredential =
            usesAnon ? AppEnv.supabaseAnonKey : sessionValue;
        expect(request.headers['authorization'], 'Bearer $expectedCredential');
        expect(request.headers['apikey'], AppEnv.supabaseAnonKey);
        expect(request.body, isNot(contains(sessionValue)));
        expect(
          logs.where((line) => line?.contains('stage=anon_fallback') ?? false),
          usesAnon
              ? const ['VoiceCommandAnalysisService stage=anon_fallback']
              : isEmpty,
        );
        expect(logs.join('\n'), isNot(contains(sessionValue)));
        expect(logs.join('\n'), isNot(contains(lookupErrorMarker)));
      });
    }

    test('uses cache for repeated normalized text and keeps budget low',
        () async {
      var requestCount = 0;
      late Map<String, dynamic> body;

      final client = MockClient((request) async {
        requestCount += 1;
        body = jsonDecode(request.body) as Map<String, dynamic>;

        final messages = body['messages'] as List<dynamic>;
        final systemPrompt =
            (messages.first as Map<String, dynamic>)['content'].toString();
        expect(systemPrompt, contains('normalized_text'));
        expect(systemPrompt, contains('intent'));
        expect(systemPrompt, contains('target_event_hint'));

        return http.Response(
          jsonEncode(<String, dynamic>{
            'choices': <Map<String, dynamic>>[
              <String, dynamic>{
                'message': <String, dynamic>{
                  'content': jsonEncode(<String, dynamic>{
                    'normalized_text': '내일 오전 10시 프로젝트 회의',
                    'intent': 'add',
                    'confidence': 0.91,
                    'uncertain_fields': <String>['location'],
                    'schedule_fields': <String, dynamic>{
                      'title': '프로젝트 회의',
                      'start_at': '2026-05-08T10:00:00.000',
                      'category': '업무',
                      'supplies': <String>[],
                      'pre_actions': <Map<String, dynamic>>[],
                    },
                    'requested_changes': <String>[],
                  }),
                },
              },
            ],
          }),
          200,
          headers: <String, String>{
            'content-type': 'application/json',
          },
        );
      });

      final service = VoiceCommandAnalysisService(
        client: client,
        endpoint: Uri.parse(_proxyEndpoint),
        now: () => DateTime(2026, 5, 7, 9, 0),
      );
      final budget = VoiceAnalysisRequestBudget(maxAiRequests: 2);

      final first = await service.analyze(
        '내일 오전 10시 프로젝트 회의',
        stage: VoiceCommandAnalysisStage.complete,
        budget: budget,
      );
      final second = await service.analyze(
        '내일 오전 10시 프로젝트 회의!',
        stage: VoiceCommandAnalysisStage.complete,
        budget: budget,
      );

      expect(requestCount, 1);
      expect(body['model'], 'gpt-6-luna');
      expect(body['reasoning_effort'], 'none');
      expect(body['max_completion_tokens'], 1500);
      expect(body.containsKey('max_tokens'), isFalse);
      expect(first.method, VoiceCommandAnalysisMethod.ai);
      expect(first.intent, VoiceCommandIntent.add);
      expect(first.normalizedText, '내일 오전 10시 프로젝트 회의');
      expect(first.scheduleFields['title'], '프로젝트 회의');
      expect(first.toParsedScheduleMap()['parse_failed'], isFalse);
      expect(second.method, VoiceCommandAnalysisMethod.cache);
      expect(second.normalizedText, '내일 오전 10시 프로젝트 회의');
      expect(budget.usedAiRequests, 1);
    });

    test('normalizes monthly recurrence, location, and explicit memo cues',
        () async {
      late Map<String, dynamic> body;

      final client = MockClient((request) async {
        body = jsonDecode(request.body) as Map<String, dynamic>;

        return http.Response(
          jsonEncode(<String, dynamic>{
            'choices': <Map<String, dynamic>>[
              <String, dynamic>{
                'message': <String, dynamic>{
                  'content': jsonEncode(<String, dynamic>{
                    'normalized_text': '우리회사에서 매월 월례 조회 메모에 주차장 B2 확인',
                    'intent': 'add',
                    'confidence': 0.93,
                    'uncertain_fields': <String>['start_at'],
                    'schedule_fields': <String, dynamic>{
                      'title': '우리회사에서 매월 월례 조회',
                      'location': null,
                      'memo': null,
                      'recurrence_rule': null,
                      'supplies': <String>[],
                      'pre_actions': <Map<String, dynamic>>[],
                    },
                    'requested_changes': <String>[],
                  }),
                },
              },
            ],
          }),
          200,
          headers: <String, String>{
            'content-type': 'application/json',
          },
        );
      });

      final service = VoiceCommandAnalysisService(
        client: client,
        endpoint: Uri.parse(_proxyEndpoint),
        now: () => DateTime(2026, 5, 7, 9, 0),
      );

      final result = await service.analyze(
        '우리회사에서 매월 월례 조회 메모에 주차장 B2 확인',
        stage: VoiceCommandAnalysisStage.complete,
        budget: VoiceAnalysisRequestBudget(maxAiRequests: 2),
      );

      final parsed = result.toParsedScheduleMap();
      expect(body['model'], 'gpt-6-luna');
      expect(body['reasoning_effort'], 'none');
      expect(result.method, VoiceCommandAnalysisMethod.ai);
      expect(result.scheduleFields['title'], '우리회사 월례 조회');
      expect(result.scheduleFields['location'], '우리회사');
      expect(result.scheduleFields['memo'], '주차장 B2 확인');
      expect(result.scheduleFields['recurrence_rule'], 'FREQ=MONTHLY');
      expect(parsed['title'], '우리회사 월례 조회');
      expect(parsed['location'], '우리회사');
      expect(parsed['memo'], '주차장 B2 확인');
      expect(parsed['recurrence_rule'], 'FREQ=MONTHLY');
    });

    test('preserves recipient name when AI over-classifies delivery place',
        () async {
      final client = MockClient((request) async {
        return http.Response(
          jsonEncode(<String, dynamic>{
            'choices': <Map<String, dynamic>>[
              <String, dynamic>{
                'message': <String, dynamic>{
                  'content': jsonEncode(<String, dynamic>{
                    'normalized_text':
                        '지금으로부터 3달뒤 부터 3개월마다 반복알람. 내용은 원주기독 정형외과 김두섭 리바로 갖다주기',
                    'intent': 'add',
                    'confidence': 0.91,
                    'uncertain_fields': <String>[],
                    'schedule_fields': <String, dynamic>{
                      'title': '리바로 갖다주기',
                      'location': '원주기독 정형외과 김두섭',
                      'start_at': null,
                      'recurrence_rule': null,
                      'supplies': <String>[],
                      'pre_actions': <Map<String, dynamic>>[],
                    },
                    'requested_changes': <String>[],
                  }),
                },
              },
            ],
          }),
          200,
          headers: <String, String>{'content-type': 'application/json'},
        );
      });

      final service = VoiceCommandAnalysisService(
        client: client,
        endpoint: Uri.parse(_proxyEndpoint),
        now: () => DateTime(2026, 5, 18, 14, 20),
      );

      final result = await service.analyze(
        '지금으로부터 3달뒤 부터 3개월마다 반복알람. 내용은 원주기독 정형외과 김두섭 리바로 갖다주기',
        stage: VoiceCommandAnalysisStage.complete,
        budget: VoiceAnalysisRequestBudget(maxAiRequests: 2),
      );

      final parsed = result.toParsedScheduleMap();
      expect(result.scheduleFields['title'], '김두섭 리바로 갖다주기');
      expect(result.scheduleFields['location'], '원주기독 정형외과');
      expect(result.scheduleFields['start_at'], '2026-08-18T09:00:00.000');
      expect(
          result.scheduleFields['recurrence_rule'], 'FREQ=MONTHLY;INTERVAL=3');
      expect(result.scheduleFields['memo'], isNull);
      expect(result.scheduleFields['supplies'], <String>['리바로']);
      expect(parsed['title'], '김두섭 리바로 갖다주기');
    });

    test('preserves later relative-day wording after an earlier time cue',
        () async {
      final client = MockClient((request) async {
        return http.Response(
          jsonEncode(<String, dynamic>{
            'choices': <Map<String, dynamic>>[
              <String, dynamic>{
                'message': <String, dynamic>{
                  'content': jsonEncode(<String, dynamic>{
                    'normalized_text': '오늘 오후 2시에 내일팀장님 동행방문하시는지 확인전화하기',
                    'intent': 'add',
                    'confidence': 0.9,
                    'uncertain_fields': <String>[],
                    'schedule_fields': <String, dynamic>{
                      'title': '내일팀장님 동행방문하시는지 확인전화하기',
                      'start_at': '2026-05-18T14:00:00.000',
                      'supplies': <String>[],
                      'pre_actions': <Map<String, dynamic>>[],
                    },
                    'requested_changes': <String>[],
                  }),
                },
              },
            ],
          }),
          200,
          headers: <String, String>{'content-type': 'application/json'},
        );
      });

      final service = VoiceCommandAnalysisService(
        client: client,
        endpoint: Uri.parse(_proxyEndpoint),
        now: () => DateTime(2026, 5, 18, 9),
      );

      final result = await service.analyze(
        '오늘 오후 2시에 내일팀장님 동행방문하시는지 확인전화하기',
        stage: VoiceCommandAnalysisStage.complete,
        budget: VoiceAnalysisRequestBudget(maxAiRequests: 2),
      );

      expect(result.scheduleFields['title'], startsWith('내일'));
      expect(result.scheduleFields['title'], contains('확인전화하기'));
      expect(result.scheduleFields['start_at'], '2026-05-18T14:00:00.000');
      expect(result.intent, VoiceCommandIntent.add);
    });

    test('prefers raw content after leading time cue over awkward AI title',
        () async {
      final client = MockClient((request) async {
        return http.Response(
          jsonEncode(<String, dynamic>{
            'choices': <Map<String, dynamic>>[
              <String, dynamic>{
                'message': <String, dynamic>{
                  'content': jsonEncode(<String, dynamic>{
                    'normalized_text': '오늘 4시에 팀장님 내일 오시는지 확인전화하기',
                    'intent': 'add',
                    'confidence': 0.9,
                    'uncertain_fields': <String>[],
                    'schedule_fields': <String, dynamic>{
                      'title': '오늘 팀장님 내일 확인전화하기',
                      'start_at': '2026-05-18T16:00:00.000',
                      'supplies': <String>[],
                      'pre_actions': <Map<String, dynamic>>[],
                    },
                    'requested_changes': <String>[],
                  }),
                },
              },
            ],
          }),
          200,
          headers: <String, String>{'content-type': 'application/json'},
        );
      });

      final service = VoiceCommandAnalysisService(
        client: client,
        endpoint: Uri.parse(_proxyEndpoint),
        now: () => DateTime(2026, 5, 18, 9),
      );

      final result = await service.analyze(
        '오늘 4시에 팀장님 내일 오시는지 확인전화하기',
        stage: VoiceCommandAnalysisStage.complete,
        budget: VoiceAnalysisRequestBudget(maxAiRequests: 2),
      );

      expect(result.scheduleFields['title'], '팀장님 내일 오시는지 확인전화하기');
      expect(result.scheduleFields['start_at'], '2026-05-18T16:00:00.000');
      expect(result.intent, VoiceCommandIntent.add);
    });

    test('preserves person words and extracts participants from add command',
        () async {
      final client = MockClient((request) async {
        return http.Response(
          jsonEncode(<String, dynamic>{
            'choices': <Map<String, dynamic>>[
              <String, dynamic>{
                'message': <String, dynamic>{
                  'content': jsonEncode(<String, dynamic>{
                    'normalized_text': '내일 오전 11시 팀장님 원주세브란스방문',
                    'intent': 'add',
                    'confidence': 0.9,
                    'uncertain_fields': <String>[],
                    'schedule_fields': <String, dynamic>{
                      'title': '원주세브란스 방문',
                      'start_at': '2026-05-20T11:00:00.000',
                      'location': '원주세브란스',
                      'participants': <String>[],
                      'targets': <String>[],
                      'supplies': <String>[],
                      'pre_actions': <Map<String, dynamic>>[],
                    },
                    'requested_changes': <String>[],
                  }),
                },
              },
            ],
          }),
          200,
          headers: <String, String>{'content-type': 'application/json'},
        );
      });

      final service = VoiceCommandAnalysisService(
        client: client,
        endpoint: Uri.parse(_proxyEndpoint),
        now: () => DateTime(2026, 5, 19, 9),
      );

      final result = await service.analyze(
        '내일 오전 11시 팀장님 원주세브란스방문',
        stage: VoiceCommandAnalysisStage.complete,
        budget: VoiceAnalysisRequestBudget(maxAiRequests: 2),
      );

      final parsed = result.toParsedScheduleMap();
      expect(result.scheduleFields['title'], '팀장님 원주세브란스 방문');
      expect(result.scheduleFields['participants'], <String>['팀장님']);
      expect(result.scheduleFields['targets'], isEmpty);
      expect(parsed['title'], '팀장님 원주세브란스 방문');
      expect(parsed['participants'], <String>['팀장님']);
    });

    test('preserves name-like action target when ai omits it from title',
        () async {
      final client = MockClient((request) async {
        return http.Response(
          jsonEncode(<String, dynamic>{
            'choices': <Map<String, dynamic>>[
              <String, dynamic>{
                'message': <String, dynamic>{
                  'content': jsonEncode(<String, dynamic>{
                    'normalized_text':
                        '내일 오후3시에 경탁이 전화해서 모래 강릉아산병원 혼자 올건지 물어보기',
                    'intent': 'add',
                    'confidence': 0.9,
                    'uncertain_fields': <String>[],
                    'schedule_fields': <String, dynamic>{
                      'title': '강릉아산병원 혼자 올건지 물어보기',
                      'start_at': '2026-05-20T15:00:00.000',
                      'location': '강릉아산병원',
                      'participants': <String>[],
                      'targets': <String>[],
                      'supplies': <String>[],
                      'pre_actions': <Map<String, dynamic>>[],
                    },
                    'requested_changes': <String>[],
                  }),
                },
              },
            ],
          }),
          200,
          headers: <String, String>{'content-type': 'application/json'},
        );
      });

      final service = VoiceCommandAnalysisService(
        client: client,
        endpoint: Uri.parse(_proxyEndpoint),
        now: () => DateTime(2026, 5, 19, 9),
      );

      final result = await service.analyze(
        '내일 오후3시에 경탁이 전화해서 모래 강릉아산병원 혼자 올건지 물어보기',
        stage: VoiceCommandAnalysisStage.complete,
        budget: VoiceAnalysisRequestBudget(maxAiRequests: 2),
      );

      final parsed = result.toParsedScheduleMap();
      expect(result.scheduleFields['title'], contains('경탁이'));
      expect(result.scheduleFields['title'], contains('모레'));
      expect(result.scheduleFields['targets'], <String>['경탁이']);
      expect(result.scheduleFields['participants'], isEmpty);
      expect(parsed['targets'], <String>['경탁이']);
    });

    test('restores omitted name before PM recipient phrase', () async {
      final client = MockClient((request) async {
        return http.Response(
          jsonEncode(<String, dynamic>{
            'choices': <Map<String, dynamic>>[
              <String, dynamic>{
                'message': <String, dynamic>{
                  'content': jsonEncode(<String, dynamic>{
                    'normalized_text': '김태형pm한테 날짜 괜찮냐고 물어보기',
                    'intent': 'add',
                    'confidence': 0.9,
                    'uncertain_fields': <String>[],
                    'schedule_fields': <String, dynamic>{
                      'title': '피엠한테 날짜 괜찮냐고 물어보기',
                      'start_at': '2026-05-20T09:00:00.000',
                      'location': null,
                      'participants': <String>[],
                      'targets': <String>[],
                      'supplies': <String>[],
                      'pre_actions': <Map<String, dynamic>>[],
                    },
                    'requested_changes': <String>[],
                  }),
                },
              },
            ],
          }),
          200,
          headers: <String, String>{'content-type': 'application/json'},
        );
      });

      final service = VoiceCommandAnalysisService(
        client: client,
        endpoint: Uri.parse(_proxyEndpoint),
        now: () => DateTime(2026, 5, 19, 9),
      );

      final result = await service.analyze(
        '김태형pm한테 날짜 괜찮냐고 물어보기',
        stage: VoiceCommandAnalysisStage.complete,
        budget: VoiceAnalysisRequestBudget(maxAiRequests: 2),
      );

      expect(result.scheduleFields['title'], '김태형 PM한테 날짜 괜찮냐고 물어보기');
    });

    test('keeps 경조사 title and removes time-only location from ai fields',
        () async {
      final client = MockClient((request) async {
        return http.Response(
          jsonEncode(<String, dynamic>{
            'choices': <Map<String, dynamic>>[
              <String, dynamic>{
                'message': <String, dynamic>{
                  'content': jsonEncode(<String, dynamic>{
                    'normalized_text': '내일 오전에 경조사 신청 4만원 하기',
                    'intent': 'add',
                    'confidence': 0.9,
                    'uncertain_fields': <String>[],
                    'schedule_fields': <String, dynamic>{
                      'title': '조사 신청 4만원 하기',
                      'start_at': '2026-05-20T09:00:00.000',
                      'location': '오전',
                      'participants': <String>[],
                      'targets': <String>[],
                      'supplies': <String>[],
                      'pre_actions': <Map<String, dynamic>>[],
                    },
                    'requested_changes': <String>[],
                  }),
                },
              },
            ],
          }),
          200,
          headers: <String, String>{'content-type': 'application/json'},
        );
      });

      final service = VoiceCommandAnalysisService(
        client: client,
        endpoint: Uri.parse(_proxyEndpoint),
        now: () => DateTime(2026, 5, 19, 9),
      );

      final result = await service.analyze(
        '내일 오전에 경조사 신청 4만원 하기',
        stage: VoiceCommandAnalysisStage.complete,
        budget: VoiceAnalysisRequestBudget(maxAiRequests: 2),
      );

      final parsed = result.toParsedScheduleMap();
      expect(result.scheduleFields['title'], '경조사 신청 4만원 하기');
      expect(result.scheduleFields['location'], isNull);
      expect(parsed['title'], '경조사 신청 4만원 하기');
      expect(parsed['location'], isNull);
    });

    test('falls back to local analysis when the budget is exhausted', () async {
      var requestCount = 0;

      final client = MockClient((request) async {
        requestCount += 1;
        return http.Response(
          jsonEncode(<String, dynamic>{
            'choices': <Map<String, dynamic>>[
              <String, dynamic>{
                'message': <String, dynamic>{
                  'content': jsonEncode(<String, dynamic>{
                    'normalized_text': '내일 오전 10시 프로젝트 회의',
                    'intent': 'add',
                    'confidence': 0.9,
                    'uncertain_fields': <String>[],
                    'schedule_fields': <String, dynamic>{
                      'title': '프로젝트 회의',
                      'start_at': '2026-05-08T10:00:00.000',
                      'category': '업무',
                      'supplies': <String>[],
                      'pre_actions': <Map<String, dynamic>>[],
                    },
                    'requested_changes': <String>[],
                  }),
                },
              },
            ],
          }),
          200,
          headers: <String, String>{
            'content-type': 'application/json',
          },
        );
      });

      final service = VoiceCommandAnalysisService(
        client: client,
        endpoint: Uri.parse(_proxyEndpoint),
        now: () => DateTime(2026, 5, 7, 9, 0),
      );
      final budget = VoiceAnalysisRequestBudget(maxAiRequests: 1);

      final first = await service.analyze(
        '내일 오전 10시 프로젝트 회의',
        stage: VoiceCommandAnalysisStage.complete,
        budget: budget,
      );
      final second = await service.analyze(
        '내일 오후 2시 고객 미팅',
        stage: VoiceCommandAnalysisStage.complete,
        budget: budget,
      );

      expect(requestCount, 1);
      expect(first.method, VoiceCommandAnalysisMethod.ai);
      expect(second.method, VoiceCommandAnalysisMethod.local);
      expect(second.normalizedText, '내일 오후 2시 고객 미팅');
      expect(budget.remainingAiRequests, 0);
    });

    test('parses the AI contract for edit-style draft analysis', () async {
      late Map<String, dynamic> body;

      final client = MockClient((request) async {
        body = jsonDecode(request.body) as Map<String, dynamic>;
        final messages = body['messages'] as List<dynamic>;
        final systemPrompt =
            (messages.first as Map<String, dynamic>)['content'].toString();
        expect(systemPrompt, contains('normalized_text'));
        expect(systemPrompt, contains('schedule_fields'));
        expect(systemPrompt, contains('target_event_hint'));
        expect(systemPrompt, contains('requested_changes'));

        return http.Response(
          jsonEncode(<String, dynamic>{
            'choices': <Map<String, dynamic>>[
              <String, dynamic>{
                'message': <String, dynamic>{
                  'content': jsonEncode(<String, dynamic>{
                    'normalized_text': '내일 오전 10시 프로젝트 회의 장소 바꿔줘',
                    'intent': 'edit',
                    'confidence': 0.84,
                    'uncertain_fields': <String>['location'],
                    'schedule_fields': <String, dynamic>{
                      'title': '프로젝트 회의',
                      'start_at': '2026-05-08T10:00:00.000',
                      'location': '회의실 B',
                      'category': '업무',
                      'supplies': <String>[],
                      'pre_actions': <Map<String, dynamic>>[],
                    },
                    'target_event_hint': <String, dynamic>{
                      'title': '프로젝트 회의',
                      'location': '회의실 A',
                      'score': 2,
                    },
                    'requested_changes': <String>['location'],
                  }),
                },
              },
            ],
          }),
          200,
          headers: <String, String>{
            'content-type': 'application/json',
          },
        );
      });

      final service = VoiceCommandAnalysisService(
        client: client,
        endpoint: Uri.parse(_proxyEndpoint),
        now: () => DateTime(2026, 5, 7, 9, 0),
      );

      final result = await service.analyze(
        '내일 오전 10시 프로젝트 회의 장소 바꿔줘',
        stage: VoiceCommandAnalysisStage.complete,
        context: VoiceTextCleanupContext.edit,
        candidates: <VoiceTextCleanupCandidate>[
          const VoiceTextCleanupCandidate(
            title: '프로젝트 회의',
            location: '회의실 A',
          ),
        ],
      );

      final parsed = result.toParsedScheduleMap();
      expect(body['model'], 'gpt-6-luna');
      expect(body['reasoning_effort'], 'none');
      expect(result.intent, VoiceCommandIntent.edit);
      expect(result.normalizedText, '내일 오전 10시 프로젝트 회의 장소 바꿔줘');
      expect(result.uncertainFields, contains('location'));
      expect(result.requestedChanges, contains('location'));
      expect(result.targetEventHint?['title'], '프로젝트 회의');
      expect(parsed['voice_intent'], 'edit');
      expect(parsed['requested_changes'], contains('location'));
      expect(parsed['target_event_hint'], isNotNull);
    });

    test('treats 이동 as an edit intent and requested change cue locally',
        () async {
      final service = VoiceCommandAnalysisService(
        endpoint: Uri.parse(_proxyEndpoint),
        now: () => DateTime(DateTime.now().year + 1, 5, 7, 9, 0),
        maxAiRequests: 0,
      );

      final result = await service.analyze(
        '내일 팀장님 동행방문 다음 주 수요일로 이동',
        stage: VoiceCommandAnalysisStage.complete,
        context: VoiceTextCleanupContext.edit,
      );

      expect(result.method, VoiceCommandAnalysisMethod.local);
      expect(result.intent, VoiceCommandIntent.edit);
      expect(result.requestedChanges, contains('start_at'));
      expect(result.normalizedText, contains('이동'));
    });

    test('detects meaningful text changes without punctuation-only churn', () {
      final service = VoiceCommandAnalysisService(
        endpoint: Uri.parse(_proxyEndpoint),
        now: () => DateTime(2026, 5, 7, 9, 0),
      );

      expect(
        service.hasMeaningfulChange(
          '내일 오전 10시 프로젝트 회의',
          '내일 오전 10시 프로젝트 회의!',
        ),
        isFalse,
      );
      expect(
        service.hasMeaningfulChange(
          '내일 오전 10시 프로젝트 회의',
          '내일 오후 2시 고객 미팅',
        ),
        isTrue,
      );
      expect(
        service.shouldRequestAi(
          '회의',
          stage: VoiceCommandAnalysisStage.partial,
        ),
        isFalse,
      );
    });

    test('treats 확인하기로 저장 as add but 일정 확인해줘 as query locally', () async {
      final service = VoiceCommandAnalysisService(
        endpoint: Uri.parse(_proxyEndpoint),
        now: () => DateTime(2026, 5, 7, 9, 0),
        maxAiRequests: 0,
      );

      final saveResult = await service.analyze(
        '내일 오전 원주 세브란스 병원 약재과 방문해서 제 2 세덱스 통과됐는지 확인하기로 저장',
        stage: VoiceCommandAnalysisStage.complete,
      );
      expect(saveResult.method, VoiceCommandAnalysisMethod.local);
      expect(saveResult.intent, VoiceCommandIntent.add);

      final queryResult = await service.analyze(
        '오늘 일정 확인해줘',
        stage: VoiceCommandAnalysisStage.complete,
      );
      expect(queryResult.method, VoiceCommandAnalysisMethod.local);
      expect(queryResult.intent, VoiceCommandIntent.query);

      final savedQueryResult = await service.analyze(
        '저장된 일정 보여줘',
        stage: VoiceCommandAnalysisStage.complete,
      );
      expect(savedQueryResult.method, VoiceCommandAnalysisMethod.local);
      expect(savedQueryResult.intent, VoiceCommandIntent.query);

      final ambiguousLookupResult = await service.analyze(
        '일정 조회',
        stage: VoiceCommandAnalysisStage.complete,
      );
      expect(ambiguousLookupResult.method, VoiceCommandAnalysisMethod.local);
      expect(ambiguousLookupResult.intent, VoiceCommandIntent.choose);
    });

    test('Dec 29 local analysis reads January as next year and a query',
        () async {
      final service = VoiceCommandAnalysisService(
        endpoint: Uri.parse(_proxyEndpoint),
        now: () => DateTime(_dec29FixtureYear, 12, 29, 12),
        maxAiRequests: 0,
      );
      final result = await service.analyze(
        '1월3일 무슨 일정',
        stage: VoiceCommandAnalysisStage.complete,
      );
      expect(result.intent, VoiceCommandIntent.query);
      expect(DateTime.parse(result.scheduleFields['start_at'] as String),
          DateTime(_dec29FixtureYear + 1, 1, 3));
    });

    test('Dec 29 AI analysis cannot replace a January query with a draft',
        () async {
      final client = MockClient((request) async => http.Response(
            jsonEncode({
              'choices': [
                {
                  'message': {
                    'content': jsonEncode({
                      'normalized_text': '오늘 미팅',
                      'intent': 'add',
                      'schedule_fields': {
                        'title': '미팅',
                        'start_at': '2026-12-29T12:00:00.000',
                      },
                    }),
                  },
                },
              ],
            }),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          ));
      final service = VoiceCommandAnalysisService(
        client: client,
        endpoint: Uri.parse(_proxyEndpoint),
        now: () => DateTime(_dec29FixtureYear, 12, 29, 12),
      );
      final result = await service.analyze(
        '1월3일 무슨 일정',
        stage: VoiceCommandAnalysisStage.complete,
      );
      expect(result.method, VoiceCommandAnalysisMethod.ai);
      expect(result.intent, VoiceCommandIntent.query);
      expect(DateTime.parse(result.scheduleFields['start_at'] as String),
          DateTime(_dec29FixtureYear + 1, 1, 3));
    });

    test('local date range wins over default one-hour end time', () async {
      final service = VoiceCommandAnalysisService(
        endpoint: Uri.parse(_proxyEndpoint),
        now: () => DateTime(2026, 5, 23, 12, 0),
        maxAiRequests: 0,
      );

      final result = await service.analyze(
        '5월 26일부터 6월 1일까지 원주집 임대',
        stage: VoiceCommandAnalysisStage.complete,
      );
      final parsed = result.toParsedScheduleMap();

      expect(result.method, VoiceCommandAnalysisMethod.local);
      expect(parsed['title'], '원주집 임대');
      expect(parsed['start_at'], DateTime(2026, 5, 26).toIso8601String());
      expect(
        parsed['end_at'],
        DateTime(2026, 6, 1, 23, 59, 59).toIso8601String(),
      );
      expect(parsed['is_all_day'], isTrue);
      expect(parsed['is_multi_day'], isTrue);
    });

    test('local analysis resolves relative dates and times', () async {
      final service = VoiceCommandAnalysisService(
          endpoint: Uri.parse(_proxyEndpoint),
          now: () => DateTime(2026, 12, 15, 9),
          maxAiRequests: 0);
      for (final entry in <String, DateTime>{
        '이번주 목요일에 오후1시에 원주세브란스기독병원에서 김형원교수님 1월9일 심포지엄 모객':
            DateTime(2026, 12, 17, 13),
        '내년 1월2일 오후1시에 일정': DateTime(2027, 1, 2, 13),
      }.entries) {
        final result = await service.analyze(entry.key,
            stage: VoiceCommandAnalysisStage.complete);
        expect(result.toParsedScheduleMap()['start_at'],
            entry.value.toIso8601String());
      }
    });

    test('local voice analysis applies 내년 to an explicit schedule date',
        () async {
      final service = VoiceCommandAnalysisService(
        endpoint: Uri.parse(_proxyEndpoint),
        now: () => DateTime(2026, 12, 7, 9, 0),
        maxAiRequests: 0,
      );

      final result = await service.analyze(
        '내년 1월 6일 회의 일정 추가해줘',
        stage: VoiceCommandAnalysisStage.complete,
      );
      final parsed = result.toParsedScheduleMap();

      expect(result.method, VoiceCommandAnalysisMethod.local);
      expect(parsed['title'], '회의');
      expect(parsed['start_at'], DateTime(2027, 1, 6).toIso8601String());
      expect(parsed['is_all_day'], isTrue);
    });

    test(
      'one utterance preserves weekly time, title, and important flag',
      () async {
        final service = VoiceCommandAnalysisService(
          endpoint: Uri.parse(_proxyEndpoint),
          // banned-ok: Fixed injected clock makes weekday parsing deterministic.
          now: () => DateTime(2027, 5, 7, 9, 0),
          maxAiRequests: 0,
        );

        final result = await service.analyze(
          '매주 월요일 오전9시 태블릿계기반찍기 중요한 일정으로 등록',
          stage: VoiceCommandAnalysisStage.complete,
        );
        final parsed = result.toParsedScheduleMap();

        expect(result.method, VoiceCommandAnalysisMethod.local);
        expect(result.intent, VoiceCommandIntent.add);
        expect(parsed['recurrence_rule'], 'FREQ=WEEKLY;BYDAY=MO');
        expect(
          parsed['start_at'],
          // banned-ok: Expected weekday is fixed to the injected clock's calendar.
          DateTime(2027, 5, 10, 9).toIso8601String(),
        );
        expect(parsed['is_critical'], isTrue);
        expect(parsed['use_strong_alarm'], isFalse);
        expect(parsed['title'].toString(), contains('태블릿계기반'));
        expect(parsed['title'].toString(), isNot(contains('중요한 일정')));

        final falsePositive = await service.analyze(
          '중요정형외과에서 진료',
          stage: VoiceCommandAnalysisStage.complete,
        );
        expect(falsePositive.toParsedScheduleMap()['is_critical'], isFalse);
      },
    );

    test('does not preserve an AI-only overnight end for a single-day command',
        () async {
      final client = MockClient((request) async {
        return http.Response(
          jsonEncode(<String, dynamic>{
            'choices': <Map<String, dynamic>>[
              <String, dynamic>{
                'message': <String, dynamic>{
                  'content': jsonEncode(<String, dynamic>{
                    'normalized_text': '내일 오후 3시 프로젝트 회의',
                    'intent': 'add',
                    'confidence': 0.9,
                    'uncertain_fields': <String>[],
                    'schedule_fields': <String, dynamic>{
                      'title': '프로젝트 회의',
                      'start_at': '2026-05-08T15:00:00.000',
                      'end_at': '2026-05-09T09:00:00.000',
                      'is_multi_day': true,
                      'supplies': <String>[],
                      'pre_actions': <Map<String, dynamic>>[],
                    },
                    'requested_changes': <String>[],
                  }),
                },
              },
            ],
          }),
          200,
          headers: <String, String>{'content-type': 'application/json'},
        );
      });
      final service = VoiceCommandAnalysisService(
        client: client,
        endpoint: Uri.parse(_proxyEndpoint),
        now: () =>
            DateTime(2026, 5, 7, 9), // banned-ok: mocked AI reference time.
      );

      final result = await service.analyze(
        '내일 오후 3시 프로젝트 회의',
        stage: VoiceCommandAnalysisStage.complete,
        budget: VoiceAnalysisRequestBudget(maxAiRequests: 1),
      );

      expect(result.scheduleFields['end_at'], isNull);
      expect(result.scheduleFields['is_multi_day'], isFalse);
    });

    test('local relative duration creates an all-day multi-day schedule',
        () async {
      final service = VoiceCommandAnalysisService(
        endpoint: Uri.parse(_proxyEndpoint),
        now: () => DateTime(2026, 6, 7, 12, 0),
        maxAiRequests: 0,
      );

      final result = await service.analyze(
        '오늘부터 2주간 원주집 단기렌트하기',
        stage: VoiceCommandAnalysisStage.complete,
      );
      final parsed = result.toParsedScheduleMap();

      expect(result.method, VoiceCommandAnalysisMethod.local);
      expect(parsed['title'], '원주집 단기렌트하기');
      expect(parsed['start_at'], DateTime(2026, 6, 7).toIso8601String());
      expect(
        parsed['end_at'],
        DateTime(2026, 6, 20, 23, 59, 59).toIso8601String(),
      );
      expect(parsed['is_all_day'], isTrue);
      expect(parsed['is_multi_day'], isTrue);
    });
  });
}
