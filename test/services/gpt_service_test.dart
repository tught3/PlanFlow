import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:planflow/core/env.dart';
import 'package:planflow/services/api_usage_guard.dart';
import 'package:planflow/services/gpt_service.dart';
import 'package:planflow/services/stt_service.dart';
import 'package:planflow/services/voice_text_cleanup_service.dart';

const String _proxyEndpoint =
    'https://xqvvfnvmytjlblcngipn.supabase.co/functions/v1/openai-proxy';

const _dec29FixtureYear = 2026;

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues(<String, Object>{});
    try {
      Supabase.instance;
    } catch (_) {
      await Supabase.initialize(
        url: 'https://example.com',
        anonKey: 'public-anon-key',
        authOptions: const FlutterAuthClientOptions(
          detectSessionInUri: false,
          autoRefreshToken: false,
        ),
      );
    }
  });

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    ApiUsageGuard.resetForTesting();
  });

  group('GptService', () {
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
          return http.Response(
            '{"choices":[{"message":{"content":"Test briefing"}}]}',
            200,
          );
        });
        addTearDown(client.close);
        final service = GptService(
          client: client,
          endpoint: Uri.parse(_proxyEndpoint),
          accessTokenForTesting: readAccessToken,
        );

        expect(await service.generateMorningBriefing('Today'), 'Test briefing');

        final request = requests.single;
        final expectedCredential =
            usesAnon ? AppEnv.supabaseAnonKey : sessionValue;
        expect(request.headers['authorization'], 'Bearer $expectedCredential');
        expect(request.headers['apikey'], AppEnv.supabaseAnonKey);
        expect(request.body, isNot(contains(sessionValue)));
        expect(
          logs.where((line) => line?.contains('stage=anon_fallback') ?? false),
          usesAnon
              ? const ['GptService parse_completion stage=anon_fallback']
              : isEmpty,
        );
        expect(logs.join('\n'), isNot(contains(sessionValue)));
        expect(logs.join('\n'), isNot(contains(lookupErrorMarker)));
      });
    }

    GptService monthlyLocalService() {
      final client = MockClient((request) async => http.Response(
            jsonEncode(<String, dynamic>{
              'choices': <Map<String, dynamic>>[
                <String, dynamic>{
                  'message': <String, dynamic>{'content': 'not valid json'},
                },
              ],
            }),
            200,
            headers: <String, String>{'content-type': 'application/json'},
          ));
      return GptService(
        client: client,
        endpoint: Uri.parse(_proxyEndpoint),
        now: () => DateTime(2026, 5, 1,
            9), // banned-ok: Fixed calendar regression fixture; independent of current clock.
      );
    }

    final monthlyCases = <(String, String, String)>[
      ('G1', '매달 마지막 금요일 회의', 'FREQ=MONTHLY;BYDAY=-1FR'),
      ('G2', '매달 15일 병원', 'FREQ=MONTHLY;BYMONTHDAY=15'),
      ('G3', '매달 회비 납부', 'FREQ=MONTHLY'),
      ('G4', '매월 마지막 금요일 회의', 'FREQ=MONTHLY;BYDAY=-1FR'),
      ('G5', '매월 첫째 월요일', 'FREQ=MONTHLY;BYDAY=1MO'),
      ('G7', '3달마다 점검', 'FREQ=MONTHLY;INTERVAL=3'),
      ('G8', '매달마다 회의', 'FREQ=MONTHLY'),
      ('G9', '매달에 한 번 점검', 'FREQ=MONTHLY'),
    ];
    for (final (id, input, expected) in monthlyCases) {
      test('$id local monthly recurrence: $input', () async {
        final result = await monthlyLocalService().parseSchedule(input);
        expect(result['recurrence_rule'], expected);
      });
    }

    test('G6 매달다 verb forms do not become monthly recurrence', () async {
      final service = monthlyLocalService();
      for (final input in ['현수막 매달기', '풍선 매달아 두기']) {
        final result = await service.parseSchedule(input);
        expect(result['recurrence_rule'], isNot(startsWith('FREQ=MONTHLY')));
      }
    });

    for (final input in [
      '매달기',
      '매달아 두기',
      '매달려 있는 물건 정리',
      '매달리기 훈련',
    ]) {
      test('monthly suffix does not recognize verb: $input', () async {
        final result = await monthlyLocalService().parseSchedule(input);
        expect(result['recurrence_rule'], isNull);
      });
    }

    test('defaults an AI-supplied time to 09:00 when the request has no time',
        () async {
      final reference = DateTime(DateTime.now().year + 1, 8, 1, 14, 20);
      final aiStart = DateTime(
        reference.year,
        reference.month,
        reference.day,
        16,
        45,
      );
      final client = MockClient((request) async {
        return http.Response(
          jsonEncode(<String, dynamic>{
            'choices': <Map<String, dynamic>>[
              <String, dynamic>{
                'message': <String, dynamic>{
                  'content': jsonEncode(<String, dynamic>{
                    'title': '프로젝트 회의',
                    'start_at': aiStart.toIso8601String(),
                    'end_at': null,
                    'is_all_day': false,
                    'supplies': <String>[],
                    'pre_actions': <Map<String, dynamic>>[],
                  }),
                },
              },
            ],
          }),
          200,
          headers: <String, String>{'content-type': 'application/json'},
        );
      });
      final service = GptService(
        client: client,
        endpoint: Uri.parse(_proxyEndpoint),
        now: () => reference,
      );

      final result = await service.parseSchedule('프로젝트 회의 일정으로 저장');

      expect(
        result['start_at'],
        DateTime(reference.year, reference.month, reference.day, 9)
            .toIso8601String(),
      );
    });

    test('keeps an explicitly written 24-hour clock time', () async {
      final reference = DateTime(DateTime.now().year + 1, 8, 1, 14, 20);
      final aiStart = DateTime(
        reference.year,
        reference.month,
        reference.day,
        15,
        30,
      );
      final client = MockClient((request) async {
        return http.Response(
          jsonEncode(<String, dynamic>{
            'choices': <Map<String, dynamic>>[
              <String, dynamic>{
                'message': <String, dynamic>{
                  'content': jsonEncode(<String, dynamic>{
                    'title': '프로젝트 회의',
                    'start_at': aiStart.toIso8601String(),
                    'end_at': null,
                    'is_all_day': false,
                    'supplies': <String>[],
                    'pre_actions': <Map<String, dynamic>>[],
                  }),
                },
              },
            ],
          }),
          200,
          headers: <String, String>{'content-type': 'application/json'},
        );
      });
      final service = GptService(
        client: client,
        endpoint: Uri.parse(_proxyEndpoint),
        now: () => reference,
      );

      final result = await service.parseSchedule('프로젝트 회의 15:30 일정으로 저장');

      expect(result['start_at'], aiStart.toIso8601String());
    });

    test('cleans suspicious STT text with AI JSON when confidence is high',
        () async {
      final client = MockClient((request) async {
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        final messages = body['messages'] as List<dynamic>;
        expect(
          (messages.first as Map<String, dynamic>)['content'].toString(),
          contains('Korean STT cleanup assistant'),
        );

        return http.Response(
          jsonEncode(<String, dynamic>{
            'choices': <Map<String, dynamic>>[
              <String, dynamic>{
                'message': <String, dynamic>{
                  'content': jsonEncode(<String, dynamic>{
                    'cleaned_text': '내일 서울성남에서 아이스크림 전달일정 변경',
                    'changed': true,
                    'reason': '후보 일정과 맞는 장소명 조사 오류 보정',
                    'confidence': 0.91,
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

      final service = GptService(
        client: client,
        endpoint: Uri.parse(_proxyEndpoint),
      );

      final result = await service.cleanupVoiceText(
        '내일 서울에서 성남에서 아이스크림 전달일정 변경',
        context: VoiceTextCleanupContext.edit,
      );

      expect(result.method, VoiceTextCleanupMethod.ai);
      expect(result.cleanedText, '내일 서울성남에서 아이스크림 전달일정 변경');
    });

    test('keeps local cleanup when AI confidence is low', () async {
      final client = MockClient((request) async {
        return http.Response(
          jsonEncode(<String, dynamic>{
            'choices': <Map<String, dynamic>>[
              <String, dynamic>{
                'message': <String, dynamic>{
                  'content': jsonEncode(<String, dynamic>{
                    'cleaned_text': '내일 완전히 다른 일정',
                    'changed': true,
                    'reason': 'uncertain',
                    'confidence': 0.4,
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

      final service = GptService(
        client: client,
        endpoint: Uri.parse(_proxyEndpoint),
      );

      final result = await service.cleanupVoiceText(
        '내일 서울에서 성남에서 미팅 변경',
        context: VoiceTextCleanupContext.edit,
      );

      expect(result.method, VoiceTextCleanupMethod.none);
      expect(result.cleanedText, '내일 서울에서 성남에서 미팅 변경');
    });

    test('returns fallback data when schedule JSON parsing fails', () async {
      final client = MockClient((request) async {
        expect(request.url.toString(), _proxyEndpoint);
        expect(
          request.headers['authorization'],
          'Bearer ${AppEnv.supabaseAnonKey}',
        );
        expect(request.headers['apikey'], AppEnv.supabaseAnonKey);

        final body = jsonDecode(request.body) as Map<String, dynamic>;
        expect(body['model'], 'gpt-6-luna');
        expect(body['reasoning_effort'], 'none');

        return http.Response(
          jsonEncode(<String, dynamic>{
            'choices': <Map<String, dynamic>>[
              <String, dynamic>{
                'message': <String, dynamic>{
                  'content': 'not valid json',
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

      final service = GptService(
        client: client,
        endpoint: Uri.parse(_proxyEndpoint),
      );

      final result = await service.parseSchedule('meeting tomorrow at 3pm');

      expect(result['parse_failed'], isTrue);
      expect(result['raw_text'], 'meeting tomorrow at 3pm');
      expect(result['title'], 'meeting tomorrow at 3pm');
    });

    test('returns fallback data when schedule request times out', () async {
      final client = MockClient((request) async {
        await Future<void>.delayed(const Duration(milliseconds: 50));
        return http.Response('late', 200);
      });

      final service = GptService(
        client: client,
        endpoint: Uri.parse(_proxyEndpoint),
        completionTimeout: const Duration(milliseconds: 1),
      );

      final result = await service.parseSchedule('5월 25일부터 6월 1일까지 원주집');

      expect(result['parse_failed'], isTrue);
      expect(result['raw_text'], '5월 25일부터 6월 1일까지 원주집');
      expect(result['title'], '원주집');
    });

    test('fallback parsing supports monthly ordinal recurrence expressions',
        () async {
      final client = MockClient((request) async {
        return http.Response(
          jsonEncode(<String, dynamic>{
            'choices': <Map<String, dynamic>>[
              <String, dynamic>{
                'message': <String, dynamic>{
                  'content': 'not valid json',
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

      final service = GptService(
        client: client,
        endpoint: Uri.parse(_proxyEndpoint),
        now: () => DateTime(2026, 5, 1, 12),
      );

      final result = await service.parseSchedule('매월 첫 번째 월요일 법인카드 정리 반복');

      expect(result['parse_failed'], isTrue);
      expect(result['start_at'], '2026-05-04T09:00:00.000');
      expect(result['title'], '법인카드 정리');
      expect(result['recurrence_rule'], 'FREQ=MONTHLY;BYDAY=1MO');
    });

    test('fallback parsing resolves 다다음주 and its weekday from week start',
        () async {
      final client = MockClient((request) async {
        return http.Response(
          jsonEncode(<String, dynamic>{
            'choices': <Map<String, dynamic>>[
              <String, dynamic>{
                'message': <String, dynamic>{'content': 'not valid json'},
              },
            ],
          }),
          200,
          headers: <String, String>{'content-type': 'application/json'},
        );
      });
      final service = GptService(
        client: client,
        endpoint: Uri.parse(_proxyEndpoint),
        now: () => DateTime(2026, 5, 20, 12), // 수요일
      );

      final bare = await service.parseSchedule('다다음주 회의');
      final friday = await service.parseSchedule('다다음주 금요일 회의');

      expect(bare['start_at'], '2026-06-01T09:00:00.000');
      expect(friday['start_at'], '2026-06-05T09:00:00.000');
    });

    test('fallback parsing resolves STT-spaced 다 다음주', () async {
      final client = MockClient((request) async {
        return http.Response(
          jsonEncode(<String, dynamic>{
            'choices': <Map<String, dynamic>>[
              <String, dynamic>{
                'message': <String, dynamic>{'content': 'not valid json'},
              },
            ],
          }),
          200,
          headers: <String, String>{'content-type': 'application/json'},
        );
      });
      final service = GptService(
        client: client,
        endpoint: Uri.parse(_proxyEndpoint),
        now: () => DateTime(2026, 5, 20, 12),
      );

      final result = await service.parseSchedule('다 다음주 금요일 회의');

      expect(result['start_at'], '2026-06-05T09:00:00.000');
    });

    test(
        'fallback parsing strips date time noise and preserves explicit memo cues',
        () async {
      final client = MockClient((request) async {
        return http.Response(
          jsonEncode(<String, dynamic>{
            'choices': <Map<String, dynamic>>[
              <String, dynamic>{
                'message': <String, dynamic>{
                  'content': 'not valid json',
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

      final service = GptService(
        client: client,
        endpoint: Uri.parse(_proxyEndpoint),
        now: () => DateTime(2026, 5, 10, 12),
      );

      final result = await service.parseSchedule(
        '내일 오전 9시에 대전출발 메모에 주차장 B2 확인',
      );

      expect(result['parse_failed'], isTrue);
      expect(result['start_at'], '2026-05-11T09:00:00.000');
      expect(result['title'], '대전 출발');
      expect(result['location'], '대전');
      expect(result['memo'], '주차장 B2 확인');
    });

    test(
        'fallback parsing preserves later relative-day content after an earlier time cue',
        () async {
      final client = MockClient((request) async {
        return http.Response(
          jsonEncode(<String, dynamic>{
            'choices': <Map<String, dynamic>>[
              <String, dynamic>{
                'message': <String, dynamic>{
                  'content': 'not valid json',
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

      final service = GptService(
        client: client,
        endpoint: Uri.parse(_proxyEndpoint),
        now: () => DateTime(2026, 5, 18, 9),
      );

      final result = await service.parseSchedule(
        '오늘 오후 2시에 내일팀장님 동행방문하시는지 확인전화하기',
      );

      expect(result['parse_failed'], isTrue);
      expect(result['start_at'], '2026-05-18T14:00:00.000');
      expect(result['title'], startsWith('내일'));
      expect(result['title'], contains('동행방문'));
    });

    test('preserves person words in parsed title and people fields', () async {
      final client = MockClient((request) async {
        return http.Response(
          jsonEncode(<String, dynamic>{
            'choices': <Map<String, dynamic>>[
              <String, dynamic>{
                'message': <String, dynamic>{
                  'content': jsonEncode(<String, dynamic>{
                    'title': '원주세브란스 방문',
                    'start_at': '2026-05-20T11:00:00.000',
                    'location': '원주세브란스',
                    'participants': <String>[],
                    'targets': <String>[],
                    'supplies': <String>[],
                    'is_critical': false,
                    'pre_actions': <Map<String, dynamic>>[],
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

      final service = GptService(
        client: client,
        endpoint: Uri.parse(_proxyEndpoint),
        now: () => DateTime(2026, 5, 19, 9),
      );

      final result = await service.parseSchedule(
        '내일 오전 11시 팀장님 원주세브란스방문',
      );

      expect(result['title'], '팀장님 원주세브란스 방문');
      expect(result['participants'], <String>['팀장님']);
      expect(result['targets'], isEmpty);
    });

    test('keeps 경조사 title and rejects time-only location from AI result',
        () async {
      final client = MockClient((request) async {
        return http.Response(
          jsonEncode(<String, dynamic>{
            'choices': <Map<String, dynamic>>[
              <String, dynamic>{
                'message': <String, dynamic>{
                  'content': jsonEncode(<String, dynamic>{
                    'title': '조사 신청 4만원 하기',
                    'start_at': '2026-05-20T09:00:00.000',
                    'location': '오전',
                    'participants': <String>[],
                    'targets': <String>[],
                    'supplies': <String>[],
                    'is_critical': false,
                    'pre_actions': <Map<String, dynamic>>[],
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

      final service = GptService(
        client: client,
        endpoint: Uri.parse(_proxyEndpoint),
        now: () => DateTime(2026, 5, 19, 9),
      );

      final result = await service.parseSchedule(
        '내일 오전에 경조사 신청 4만원 하기',
      );

      expect(result['title'], '경조사 신청 4만원 하기');
      expect(result['location'], isNull);
    });

    test('preserves name-like action target in parsed title and people fields',
        () async {
      final client = MockClient((request) async {
        return http.Response(
          jsonEncode(<String, dynamic>{
            'choices': <Map<String, dynamic>>[
              <String, dynamic>{
                'message': <String, dynamic>{
                  'content': jsonEncode(<String, dynamic>{
                    'title': '강릉아산병원 혼자 올건지 물어보기',
                    'start_at': '2026-05-20T15:00:00.000',
                    'location': '강릉아산병원',
                    'participants': <String>[],
                    'targets': <String>[],
                    'supplies': <String>[],
                    'is_critical': false,
                    'pre_actions': <Map<String, dynamic>>[],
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

      final service = GptService(
        client: client,
        endpoint: Uri.parse(_proxyEndpoint),
        now: () => DateTime(2026, 5, 19, 9),
      );

      final result = await service.parseSchedule(
        '내일 오후3시에 경탁이 전화해서 모래 강릉아산병원 혼자 올건지 물어보기',
      );

      expect(result['title'], contains('경탁이'));
      expect(result['title'], contains('모레'));
      expect(result['targets'], <String>['경탁이']);
      expect(result['participants'], isEmpty);
    });

    test('keeps name and PM title in action-recipient title', () async {
      final client = MockClient((request) async {
        return http.Response(
          jsonEncode(<String, dynamic>{
            'choices': <Map<String, dynamic>>[
              <String, dynamic>{
                'message': <String, dynamic>{
                  'content': jsonEncode(<String, dynamic>{
                    'title': '피엠한테 날짜 괜찮냐고 물어보기',
                    'start_at': '2026-05-20T09:00:00.000',
                    'location': null,
                    'participants': <String>[],
                    'targets': <String>[],
                    'supplies': <String>[],
                    'is_critical': false,
                    'pre_actions': <Map<String, dynamic>>[],
                  }),
                },
              },
            ],
          }),
          200,
          headers: <String, String>{'content-type': 'application/json'},
        );
      });

      final service = GptService(
        client: client,
        endpoint: Uri.parse(_proxyEndpoint),
        now: () => DateTime(2026, 5, 19, 9),
      );

      final result = await service.parseSchedule(
        '김태형pm한테 날짜 괜찮냐고 물어보기',
      );

      expect(result['title'], '김태형 PM한테 날짜 괜찮냐고 물어보기');
    });

    test('fallback parsing treats text after leading time cue as title content',
        () async {
      final client = MockClient((request) async {
        return http.Response(
          jsonEncode(<String, dynamic>{
            'choices': <Map<String, dynamic>>[
              <String, dynamic>{
                'message': <String, dynamic>{
                  'content': 'not valid json',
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

      final service = GptService(
        client: client,
        endpoint: Uri.parse(_proxyEndpoint),
        now: () => DateTime(2026, 5, 18, 9),
      );

      final result = await service.parseSchedule(
        '오늘 4시에 팀장님 내일 오시는지 확인전화하기',
      );

      expect(result['parse_failed'], isTrue);
      expect(result['start_at'], '2026-05-18T16:00:00.000');
      expect(result['title'], '팀장님 내일 오시는지 확인전화하기');
    });

    test(
        'fallback parsing keeps monthly recurrence and keeps location in title',
        () async {
      final client = MockClient((request) async {
        return http.Response(
          jsonEncode(<String, dynamic>{
            'choices': <Map<String, dynamic>>[
              <String, dynamic>{
                'message': <String, dynamic>{
                  'content': 'not valid json',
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

      final service = GptService(
        client: client,
        endpoint: Uri.parse(_proxyEndpoint),
        now: () => DateTime(2026, 5, 10, 12),
      );

      final result = await service.parseSchedule('우리회사에서 매월 월례 조회');

      expect(result['parse_failed'], isTrue);
      expect(result['title'], '우리회사 월례 조회');
      expect(result['location'], '우리회사');
      expect(result['recurrence_rule'], 'FREQ=MONTHLY');
      expect(result['memo'], isNull);
    });

    test(
        '원문에 명시적 반복 표현이 있으면 GPT가 recurrence_rule을 놓쳐도 '
        '로컬 판정으로 보정한다', () async {
      // 실증: "매주 금요일 오후 3시에 태블릿계기반 찍기 일정 반복설정"처럼
      // 반복 키워드("매주")와 실제 일정 내용이 문장에서 멀리 떨어져 있으면
      // GPT가 recurrence_rule을 null로 반환해 반복설정이 안 되는 문제가
      // 있었다. GPT 응답(파싱 성공 경로)이 recurrence_rule을 누락해도,
      // 원문에 "매주"가 명시돼 있으면 로컬 정규식 판정이 우선해야 한다.
      final client = MockClient((request) async {
        return http.Response(
          jsonEncode(<String, dynamic>{
            'choices': <Map<String, dynamic>>[
              <String, dynamic>{
                'message': <String, dynamic>{
                  'content': jsonEncode(<String, dynamic>{
                    'title': '태블릿계기반 찍기',
                    'start_at': '2026-07-10T15:00:00.000',
                    'recurrence_rule': null,
                    'participants': <String>[],
                    'targets': <String>[],
                    'supplies': <String>[],
                    'is_critical': false,
                    'pre_actions': <Map<String, dynamic>>[],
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

      final service = GptService(
        client: client,
        endpoint: Uri.parse(_proxyEndpoint),
        now: () => DateTime(2026, 7, 4, 9),
      );

      final result = await service.parseSchedule(
        '매주 금요일 오후 3시에 태블릿계기반 찍기 일정 반복설정',
      );

      expect(result['recurrence_rule'], 'FREQ=WEEKLY;BYDAY=FR');
    });

    // GPT가 이미 오후(19:40)로 응답한 픽스처다. "무표기 시각은 오후로
    // 기본 해석한다" 정책(P6, _applyAmbiguousMeridiemHourCorrection)이 시(hour)를
    // 보정하는 건 GPT가 리터럴(오전) 시를 그대로 반환했을 때뿐이므로, GPT가
    // 이미 정책과 일치하는 오후 값을 반환한 이 픽스처는 보정 없이 그대로
    // 통과해야 한다.
    test('GPT가 이미 PM으로 응답하면 보정 없이 그대로 통과한다', () async {
      final client = MockClient((request) async {
        return http.Response(
          jsonEncode(<String, dynamic>{
            'choices': <Map<String, dynamic>>[
              <String, dynamic>{
                'message': <String, dynamic>{
                  'content': jsonEncode(<String, dynamic>{
                    'title': '모란역 가기',
                    'start_at': '2026-05-18T19:40:00.000',
                    'end_at': null,
                    'location': '모란역',
                    'memo': null,
                    'supplies': <String>[],
                    'is_critical': false,
                    'pre_actions': <Map<String, dynamic>>[],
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

      final service = GptService(
        client: client,
        endpoint: Uri.parse(_proxyEndpoint),
        now: () => DateTime(2026, 5, 18, 9),
      );

      final result = await service.parseSchedule('7시 40분까지 모란역 가기');

      expect(result['start_at'], '2026-05-18T19:40:00.000');
      expect(result['time_period_ambiguous'], isTrue);
    });

    for (final (utterance, title, startHour, endHour) in [
      ('8시 출근', '출근', 8, 9),
      ('9시 위내시경', '위내시경', 9, 10),
      ('10시부터 2시까지 회의', '회의', 10, 14),
    ]) {
      test('schedule normalization preserves $utterance', () async {
        // banned-ok: Fixed calendar values are parser fixture inputs, not clock-relative behavior.
        final start = DateTime(2026, 5, 18, startHour);
        // banned-ok: Fixed calendar values are parser fixture inputs, not clock-relative behavior.
        final end = DateTime(2026, 5, 18, endHour);
        final client = MockClient((_) async => http.Response(
              jsonEncode({
                'choices': [
                  {
                    'message': {
                      'content': jsonEncode({
                        'title': title,
                        'start_at': start.toIso8601String(),
                        'end_at': end.toIso8601String(),
                      }),
                    },
                  },
                ],
              }),
              200,
              headers: {'content-type': 'application/json'},
            ));
        final service = GptService(
          client: client,
          endpoint: Uri.parse(_proxyEndpoint),
          // banned-ok: Fixed injected clock keeps this parsing contract deterministic.
          now: () => DateTime(2026, 5, 18, 6),
        );
        final result = await service.parseSchedule(utterance);
        expect(DateTime.parse(result['start_at'] as String), start);
        expect(DateTime.parse(result['end_at'] as String), end);
      });
    }

    test('무표기 8시 반은 모델의 오전 판단을 유지하고 분만 보정한다', () async {
      final client = MockClient((request) async {
        return http.Response(
          jsonEncode(<String, dynamic>{
            'choices': <Map<String, dynamic>>[
              <String, dynamic>{
                'message': <String, dynamic>{
                  'content': jsonEncode(<String, dynamic>{
                    'title': '회의',
                    'start_at': '2026-05-18T08:00:00.000',
                    'end_at': null,
                    'location': null,
                    'memo': null,
                    'supplies': <String>[],
                    'is_critical': false,
                    'pre_actions': <Map<String, dynamic>>[],
                  }),
                },
              },
            ],
          }),
          200,
          headers: <String, String>{'content-type': 'application/json'},
        );
      });

      final service = GptService(
        client: client,
        endpoint: Uri.parse(_proxyEndpoint),
        now: () => DateTime(2026, 5, 18, 9), // banned-ok: 이 테스트는 GptService의
        // now 파라미터를 mock 시각으로만 쓰며, ConfirmScreen류 과거차단/클램프
        // 로직을 거치지 않는다(기존 725행 근처 테스트와 동일한 패턴).
      );

      final result = await service.parseSchedule('8시 반에 회의');
      final parsedStartAt = DateTime.parse(result['start_at'] as String);

      expect(parsedStartAt.hour, 8);
      expect(parsedStartAt.minute, 30);
      expect(result['time_period_ambiguous'], isTrue);
    });

    test(
        '오전/오후 미표시 발화 + GPT가 오후(20시)로 판단한 응답이면 시는 '
        'GPT값(20시)을 그대로 유지하고 분만 로컬파싱값(30분)으로 보정한다'
        '(P4, R2 보호)', () async {
      final client = MockClient((request) async {
        return http.Response(
          jsonEncode(<String, dynamic>{
            'choices': <Map<String, dynamic>>[
              <String, dynamic>{
                'message': <String, dynamic>{
                  'content': jsonEncode(<String, dynamic>{
                    'title': '회의',
                    'start_at': '2026-05-18T20:00:00.000',
                    'end_at': null,
                    'location': null,
                    'memo': null,
                    'supplies': <String>[],
                    'is_critical': false,
                    'pre_actions': <Map<String, dynamic>>[],
                  }),
                },
              },
            ],
          }),
          200,
          headers: <String, String>{'content-type': 'application/json'},
        );
      });

      final service = GptService(
        client: client,
        endpoint: Uri.parse(_proxyEndpoint),
        now: () => DateTime(2026, 5, 18, 9), // banned-ok: mock 시각 전용,
        // 클램프/만료 로직 미개입(기존 725행 근처 테스트와 동일 패턴).
      );

      final result = await service.parseSchedule('8시 반에 회의');
      final parsedStartAt = DateTime.parse(result['start_at'] as String);

      expect(parsedStartAt.hour, 20);
      expect(parsedStartAt.minute, 30);
      expect(result['time_period_ambiguous'], isTrue);
    });

    test('한글 수사 반 표현("여덟시 반")도 분 30으로 로컬 보정된다(P5)', () async {
      final client = MockClient((request) async {
        return http.Response(
          jsonEncode(<String, dynamic>{
            'choices': <Map<String, dynamic>>[
              <String, dynamic>{
                'message': <String, dynamic>{
                  'content': jsonEncode(<String, dynamic>{
                    'title': '회의',
                    'start_at': '2026-05-18T08:00:00.000',
                    'end_at': null,
                    'location': null,
                    'memo': null,
                    'supplies': <String>[],
                    'is_critical': false,
                    'pre_actions': <Map<String, dynamic>>[],
                  }),
                },
              },
            ],
          }),
          200,
          headers: <String, String>{'content-type': 'application/json'},
        );
      });

      final service = GptService(
        client: client,
        endpoint: Uri.parse(_proxyEndpoint),
        now: () => DateTime(2026, 5, 18, 9), // banned-ok: mock 시각 전용,
        // 클램프/만료 로직 미개입(기존 725행 근처 테스트와 동일 패턴).
      );

      final result = await service.parseSchedule('여덟시 반에 회의');
      final parsedStartAt = DateTime.parse(result['start_at'] as String);

      expect(parsedStartAt.minute, 30);
    });

    test('only an explicit minute overrides the GPT minute', () async {
      final today = DateTime.now();
      final now = DateTime(today.year, today.month, today.day, 9);
      final modelStart = DateTime(now.year, now.month, now.day, 20, 20);
      final client = MockClient((request) async {
        return http.Response(
          jsonEncode(<String, dynamic>{
            'choices': <Map<String, dynamic>>[
              <String, dynamic>{
                'message': <String, dynamic>{
                  'content': jsonEncode(<String, dynamic>{
                    'title': '회의',
                    'start_at': modelStart.toIso8601String(),
                    'end_at': null,
                    'location': null,
                    'memo': null,
                    'supplies': <String>[],
                    'is_critical': false,
                    'pre_actions': <Map<String, dynamic>>[],
                  }),
                },
              },
            ],
          }),
          200,
          headers: <String, String>{'content-type': 'application/json'},
        );
      });

      final service = GptService(
        client: client,
        endpoint: Uri.parse(_proxyEndpoint),
        now: () => now,
      );

      for (final (input, minute) in [
        ('8시에 회의', 20),
        ('8시 반려동물 진료', 20),
        ('8시 0분에 회의', 0),
        ('8시반이야 회의', 30),
        ('여덟시반인데 회의', 30),
      ]) {
        final result = await service.parseSchedule(input);
        final start = DateTime.parse(result['start_at'] as String);
        expect(
          start,
          DateTime(now.year, now.month, now.day, 20, minute),
          reason: input,
        );
      }
    });

    test(
        '오전/오후가 명시된 발화는 애매함 보정 대상이 아니며 기존 동작이 '
        '유지된다(P6, R2 보호)', () async {
      final client = MockClient((request) async {
        return http.Response(
          jsonEncode(<String, dynamic>{
            'choices': <Map<String, dynamic>>[
              <String, dynamic>{
                'message': <String, dynamic>{
                  'content': jsonEncode(<String, dynamic>{
                    'title': '회의',
                    'start_at': '2026-05-18T20:30:00.000',
                    'end_at': null,
                    'location': null,
                    'memo': null,
                    'supplies': <String>[],
                    'is_critical': false,
                    'pre_actions': <Map<String, dynamic>>[],
                  }),
                },
              },
            ],
          }),
          200,
          headers: <String, String>{'content-type': 'application/json'},
        );
      });

      final service = GptService(
        client: client,
        endpoint: Uri.parse(_proxyEndpoint),
        now: () => DateTime(2026, 5, 18, 9), // banned-ok: mock 시각 전용,
        // 클램프/만료 로직 미개입(기존 725행 근처 테스트와 동일 패턴).
      );

      final result = await service.parseSchedule('오후 8시 반에 회의');

      expect(result['start_at'], '2026-05-18T20:30:00.000');
      expect(result['time_period_ambiguous'], isNot(true));
    });

    test('infers a Korean relative start time when JSON omits start_at',
        () async {
      final client = MockClient((request) async {
        return http.Response(
          jsonEncode(<String, dynamic>{
            'choices': <Map<String, dynamic>>[
              <String, dynamic>{
                'message': <String, dynamic>{
                  'content': 'not valid json',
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

      final service = GptService(
        client: client,
        endpoint: Uri.parse(_proxyEndpoint),
      );

      final result = await service.parseSchedule('내일 오전 11시 공임나라');
      final parsedStartAt = DateTime.parse(result['start_at'] as String);
      final now = DateTime.now();
      final tomorrow =
          DateTime(now.year, now.month, now.day).add(const Duration(days: 1));

      expect(parsedStartAt.year, tomorrow.year);
      expect(parsedStartAt.month, tomorrow.month);
      expect(parsedStartAt.day, tomorrow.day);
      expect(parsedStartAt.hour, 11);
      expect(parsedStartAt.minute, 0);
    });

    test('infers short relative minute offsets from Korean voice text',
        () async {
      final client = MockClient((request) async {
        return http.Response(
          jsonEncode(<String, dynamic>{
            'choices': <Map<String, dynamic>>[
              <String, dynamic>{
                'message': <String, dynamic>{
                  'content': 'not valid json',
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

      final now = DateTime(2026, 5, 6, 23, 0);
      final service = GptService(
        client: client,
        endpoint: Uri.parse(_proxyEndpoint),
        now: () => now,
      );

      final result = await service.parseSchedule('3분 뒤에 누구한테 연락하기');
      final parsedStartAt = DateTime.parse(result['start_at'] as String);

      expect(parsedStartAt, now.add(const Duration(minutes: 3)));
    });

    test('infers relative hour offsets from Korean voice text', () async {
      final client = MockClient((request) async {
        return http.Response(
          jsonEncode(<String, dynamic>{
            'choices': <Map<String, dynamic>>[
              <String, dynamic>{
                'message': <String, dynamic>{
                  'content': jsonEncode(<String, dynamic>{
                    'title': '원주로 출발',
                    'start_at': null,
                    'end_at': null,
                    'supplies': <String>[],
                    'is_critical': false,
                    'pre_actions': <Map<String, dynamic>>[],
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

      final now = DateTime(2026, 5, 7, 9, 30);
      final service = GptService(
        client: client,
        endpoint: Uri.parse(_proxyEndpoint),
        now: () => now,
      );

      final result = await service.parseSchedule('1시간뒤 원주로 출발');
      final parsedStartAt = DateTime.parse(result['start_at'] as String);

      expect(parsedStartAt, now.add(const Duration(hours: 1)));
    });

    test('prioritizes relative weekdays and relative years', () {
      final service = GptService(now: () => DateTime(2026, 12, 15, 9));
      expect(
          service.inferStartAtFromRawText(
              '이번주 목요일에 오후1시에 원주세브란스기독병원에서 김형원교수님 1월9일 심포지엄 모객'),
          DateTime(2026, 12, 17, 13));
      expect(service.inferStartAtFromRawText('내년 1월2일 오후1시에 일정'),
          DateTime(2027, 1, 2, 13));
      expect(service.inferStartAtFromRawText('내년 12월20일 오후1시에 일정'),
          DateTime(2027, 12, 20, 13));
    });

    test('Dec 29 local GPT inference agrees for timed and untimed dates', () {
      final service = GptService(now: () => DateTime(_dec29FixtureYear, 12, 29, 12));
      expect(service.inferStartAtFromRawText('1월3일 무슨 일정'),
          DateTime(_dec29FixtureYear + 1, 1, 3, 9));
      expect(service.inferStartAtFromRawText('1월3일 오후 2시 회의'),
          DateTime(_dec29FixtureYear + 1, 1, 3, 14));
      expect(service.inferStartAtFromRawText('1월3일 오후 2시 무슨 일정 있었어'),
          DateTime(_dec29FixtureYear, 1, 3, 14));
    });

    test('Dec 29 GPT response keeps its hour on the spoken January date',
        () async {
      final client = MockClient((request) async => http.Response(
            jsonEncode({
              'choices': [
                {
                  'message': {
                    'content': jsonEncode({
                      'title': '회의',
                      'start_at': '2026-12-29T20:00:00',
                      'end_at': '2026-12-29T21:00:00',
                    }),
                  },
                },
              ],
            }),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          ));
      final service = GptService(
        client: client,
        endpoint: Uri.parse(_proxyEndpoint),
        now: () => DateTime(_dec29FixtureYear, 12, 29, 12),
      );
      final result = await service.parseSchedule('1월3일 8시 회의 일정으로 저장');
      expect(DateTime.parse(result['start_at'] as String),
          DateTime(_dec29FixtureYear + 1, 1, 3, 20));
      expect(DateTime.parse(result['end_at'] as String),
          DateTime(_dec29FixtureYear + 1, 1, 3, 21));
    });

    test('public local inference handles relative hour offsets', () {
      final now = DateTime(2026, 5, 7, 9, 30);
      final service = GptService(
        endpoint: Uri.parse(_proxyEndpoint),
        now: () => now,
      );

      expect(
        service.inferStartAtFromRawText('1시간뒤 원주로 출발'),
        now.add(const Duration(hours: 1)),
      );
    });

    test('public local inference handles relative month offsets as date hints',
        () {
      final now = DateTime(2026, 5, 18, 14, 20);
      final service = GptService(
        endpoint: Uri.parse(_proxyEndpoint),
        now: () => now,
      );

      expect(
        service.inferStartAtFromRawText('지금으로부터 3달뒤 부터 3개월마다 반복알람'),
        DateTime(2026, 8, 18, 9),
      );
    });

    test('public local inference handles numeric day offsets', () {
      final now = DateTime(2026, 5, 7, 9, 30);
      final service = GptService(
        endpoint: Uri.parse(_proxyEndpoint),
        now: () => now,
      );

      expect(
        service.inferStartAtFromRawText('3일 뒤에 회의'),
        DateTime(2026, 5, 10, 9),
      );
    });

    test('public local inference handles native Korean day-count words', () {
      final now = DateTime(2026, 5, 7, 9, 30);
      final service = GptService(
        endpoint: Uri.parse(_proxyEndpoint),
        now: () => now,
      );

      expect(
        service.inferStartAtFromRawText('사흘 후에 등산'),
        DateTime(2026, 5, 10, 9),
      );
    });

    test('public local inference handles 일주일 뒤 as 7 days later', () {
      final now = DateTime(2026, 5, 7, 9, 30);
      final service = GptService(
        endpoint: Uri.parse(_proxyEndpoint),
        now: () => now,
      );

      expect(
        service.inferStartAtFromRawText('일주일 뒤에 검진'),
        DateTime(2026, 5, 14, 9),
      );
    });

    test('public local inference handles 한달 뒤 as 1 month later', () {
      final now = DateTime(2026, 5, 7, 9, 30);
      final service = GptService(
        endpoint: Uri.parse(_proxyEndpoint),
        now: () => now,
      );

      expect(
        service.inferStartAtFromRawText('한달 뒤에 계약 갱신'),
        DateTime(2026, 6, 7, 9),
      );
    });

    for (final (input, day, hour, minute) in [
      ('밤 12시 회식', 8, 0, 0),
      ('낮 2시', 7, 14, 0),
      ('자정에', 8, 0, 0),
      ('오늘 자정에', 8, 0, 0),
      ('5월 20일 자정에', 21, 0, 0),
      ('정오에', 7, 12, 0),
      ('네 시 사십오 분', 7, 16, 45),
      ('오후 다섯 시 오십 분', 7, 17, 50),
    ]) {
      test('public local inference resolves "$input"', () {
        final now = DateTime(DateTime.now().year + 1, 5, 7, 8);
        final service = GptService(now: () => now);
        expect(service.inferStartAtFromRawText(input),
            DateTime(now.year, now.month, day, hour, minute));
      });
    }

    test('today at 12 tonight uses the next calendar day', () {
      final now = DateTime(DateTime.now().year + 1, 5, 7, 20);
      final service = GptService(now: () => now);
      expect(service.inferStartAtFromRawText('오늘 밤 12시 회식'),
          DateTime(now.year, now.month, 8));
      expect(service.inferStartAtFromRawText('내일 저녁 12시 회식'),
          DateTime(now.year, now.month, 9));
    });

    test('an explicit date still retains the stated clock time', () {
      final today = DateTime.now();
      final now = DateTime(today.year, today.month, today.day, 9);
      final service = GptService(now: () => now);

      expect(service.inferStartAtFromRawText('내일 오후 2시 20분 회의'),
          DateTime(now.year, now.month, now.day + 1, 14, 20));
    });

    test('public local inference handles natural Korean half-hour words', () {
      final now = DateTime(2026, 5, 7, 9, 30);
      final service = GptService(
        endpoint: Uri.parse(_proxyEndpoint),
        now: () => now,
      );

      expect(
        service.inferStartAtFromRawText('내일 열두시반 병원'),
        DateTime(2026, 5, 8, 12, 30),
      );
      expect(
        service.inferStartAtFromRawText('내일 오후 두시 반 미팅'),
        DateTime(2026, 5, 8, 14, 30),
      );
      expect(
        service.inferStartAtFromRawText('내일 저녁 일곱시 삼십분 약속'),
        DateTime(2026, 5, 8, 19, 30),
      );
    });

    test(
        '오전/오후 없는 시각이 이미 지났으면 다음날 같은 시각이 아니라 '
        '오늘 12시간 뒤(반대 오전/오후)를 우선한다', () {
      // 실증: 지금이 오후 7:55(19:55)인데 "8시"라고만 말하면, 다음날 오전
      // 8시(약 12시간 뒤)가 아니라 오늘 오후 8시(약 5분 뒤)로 잡혀야 한다.
      // 오전 8시를 의도했다면 "내일 8시"처럼 날짜를 같이 말했을 것이기 때문.
      final now = DateTime(2026, 5, 7, 19, 55);
      final service = GptService(
        endpoint: Uri.parse(_proxyEndpoint),
        now: () => now,
      );

      expect(
        service.inferStartAtFromRawText('8시'),
        DateTime(2026, 5, 7, 20, 0),
      );
    });

    test('두 후보(오전/오후) 모두 이미 지났으면 다음날로 넘긴다', () {
      // 자정 직전처럼 오늘 오전/오후 후보가 둘 다 지난 경우에만
      // 기존처럼 다음날 같은 시각(오전 해석)으로 넘어간다.
      final now = DateTime(2026, 5, 7, 23, 30);
      final service = GptService(
        endpoint: Uri.parse(_proxyEndpoint),
        now: () => now,
      );

      expect(
        service.inferStartAtFromRawText('8시'),
        DateTime(2026, 5, 8, 8, 0),
      );
    });

    test('keeps a morning event in the morning after the time has passed', () {
      final service = GptService(
        endpoint: Uri.parse(_proxyEndpoint),
        // banned-ok: Fixed injected clock verifies day-boundary inference deterministically.
        now: () => DateTime(2026, 5, 7, 19, 55),
      );
      // banned-ok: Fixed expected dates pin relative-date parsing to the injected fixture clock.
      expect(service.inferStartAtFromRawText('8시 출근'), DateTime(2026, 5, 8, 8));
      expect(
          service.inferStartAtFromRawText('9시 위내시경'),
          // banned-ok: Fixed expected date pins next-day inference to the injected fixture clock.
          DateTime(2026, 5, 8, 9));
    });

    test('distinguishes day tokens from duration products and offsets', () {
      final service = GptService(
        endpoint: Uri.parse(_proxyEndpoint),
        // banned-ok: Fixed injected clock verifies date inference deterministically.
        now: () => DateTime(2026, 5, 7, 9, 30),
      );
      expect(service.inferStartAtFromRawText('1일권 구입'), isNull);
      // banned-ok: Fixed expected dates pin relative-date parsing to the injected fixture clock.
      expect(service.inferStartAtFromRawText('1일 회의'), DateTime(2026, 6, 1, 9));
      // banned-ok: Fixed expected dates pin relative-date parsing to the injected fixture clock.
      expect(
          service.inferStartAtFromRawText('1일에 회의'), DateTime(2026, 6, 1, 9));
      // banned-ok: Fixed expected dates pin relative-date parsing to the injected fixture clock.
      expect(
          service.inferStartAtFromRawText('1일 뒤 회의'), DateTime(2026, 5, 8, 9));
    });

    test('오전/오후를 명시하면 기존처럼 다음날로 넘긴다(반대 해석 우선 안 함)', () {
      final now = DateTime(2026, 5, 7, 19, 55);
      final service = GptService(
        endpoint: Uri.parse(_proxyEndpoint),
        now: () => now,
      );

      expect(
        service.inferStartAtFromRawText('오전 8시'),
        DateTime(2026, 5, 8, 8, 0),
      );
    });

    test(
        'public local inference treats day-only dates as this month or next month',
        () {
      final now = DateTime(2026, 6, 10, 9, 30);
      final service = GptService(
        endpoint: Uri.parse(_proxyEndpoint),
        now: () => now,
      );

      expect(
        service.inferStartAtFromRawText('28일 계룡으로 엄마 만나러 가기'),
        DateTime(2026, 6, 28, 9),
      );
      expect(
        GptService(
          endpoint: Uri.parse(_proxyEndpoint),
          now: () => DateTime(2026, 6, 30, 9, 30),
        ).inferStartAtFromRawText('29일 계룡으로 엄마 만나러 가기'),
        DateTime(2026, 7, 29, 9),
      );
    });

    // ── P8: 로컬 추론(inferStartAtFromRawText) 레벨에서 "무표기 시각은
    // 오후로 기본 해석한다" 정책(P1~P6)이 실제로 적용되는지 검증한다.
    // 각 케이스는 "이미 지났다" 롤오버 분기(967행 근처)에 우연히 걸리지
    // 않도록 now를 신중히 골랐다(각 서브케이스 주석 참고).

    test('local inference defaults 1–6 to afternoon and keeps upcoming 7–11',
        () {
      final now = DateTime(2026, 5, 18, 6, 30); // banned-ok: fixed test clock
      final service = GptService(
        endpoint: Uri.parse(_proxyEndpoint),
        now: () => now,
      );

      expect(
        service.inferStartAtFromRawText('4시에 미팅'),
        DateTime(2026, 5, 18, 16), // banned-ok: 위 주입된 now 기준 결정론적 기대값(P8)
      );

      // '목요일 4시 미팅'처럼 요일 접두 표현도 실제로 날짜가 해석되는지
      // 먼저 확인했다: _extractWeekdayOffset이 "목요일" 포함 여부만으로
      // 매칭하므로 정상적으로 날짜를 반환한다(요일 변형을 건너뛸 필요
      // 없음). 실제 달력에서 오늘이 무슨 요일인지에 기대값이 의존하지
      // 않도록, 기대값도 프로덕션 코드와 동일한 "이번주 이후 가장 가까운
      // 목요일" 규칙으로 직접 계산한다.
      var expectedThursday = DateTime(now.year, now.month, now.day);
      var deltaToThursday = DateTime.thursday - expectedThursday.weekday;
      if (deltaToThursday <= 0) {
        deltaToThursday += 7;
      }
      expectedThursday = expectedThursday.add(Duration(days: deltaToThursday));
      expect(
        service.inferStartAtFromRawText('목요일 4시 미팅'),
        DateTime(
          expectedThursday.year,
          expectedThursday.month,
          expectedThursday.day,
          16,
        ),
      );

      expect(
        service.inferStartAtFromRawText('7시 40분까지 모란역 가기'),
        DateTime(2026, 5, 18, 7, 40), // banned-ok: 위 주입된 now 기준 결정론적 기대값(P8)
      );
    });

    test('P8(ii) 무표기 12시는 정오 예외로 유지되고 자정으로 밀리지 않는다', () {
      final now =
          DateTime(2026, 5, 18, 9, 30); // banned-ok: 결정론적 now 주입값, 실제 시계 아님(P8)
      final service = GptService(
        endpoint: Uri.parse(_proxyEndpoint),
        now: () => now,
      );

      expect(
        service.inferStartAtFromRawText('12시에 점심'),
        DateTime(2026, 5, 18, 12), // banned-ok: 위 주입된 now 기준 결정론적 기대값(P8)
      );
    });

    test('P8(iii) hour 0과 13~23은 이미 명확하므로 그대로 유지된다', () {
      // now를 정확히 자정(00:00)으로 둬서 "0시 정산"의 후보 시각(오늘
      // 00:00)이 now와 같아(엄격한 이전이 아님) 967행 근처의 롤오버 분기가
      // 발동하지 않게 한다. 이 롤오버 자체는 이번 정책 변경과 무관한
      // 기존 동작이다(무표기 시각이 이미 지났으면 다음날로 미룸).
      final now =
          DateTime(2026, 5, 18); // banned-ok: 결정론적 now 주입값, 실제 시계 아님(P8)
      final service = GptService(
        endpoint: Uri.parse(_proxyEndpoint),
        now: () => now,
      );

      expect(
        service.inferStartAtFromRawText('16시 회의'),
        DateTime(2026, 5, 18, 16), // banned-ok: 위 주입된 now 기준 결정론적 기대값(P8)
      );
      expect(
        service.inferStartAtFromRawText('0시 정산'),
        DateTime(2026, 5, 18, 0), // banned-ok: 위 주입된 now 기준 결정론적 기대값(P8)
      );
    });

    test('P8(iv) 명시적 오전/오후/새벽 표기는 이 기본값의 영향을 받지 않는다', () {
      // now를 자정 직후(00:01)로 둬서 08:00/15:00/04:00 후보가 모두 아직
      // 지나지 않게 한다.
      final now =
          DateTime(2026, 5, 18, 0, 1); // banned-ok: 결정론적 now 주입값, 실제 시계 아님(P8)
      final service = GptService(
        endpoint: Uri.parse(_proxyEndpoint),
        now: () => now,
      );

      expect(
        service.inferStartAtFromRawText('오전 8시'),
        DateTime(2026, 5, 18, 8), // banned-ok: 위 주입된 now 기준 결정론적 기대값(P8)
      );
      expect(
        service.inferStartAtFromRawText('오후 3시'),
        DateTime(2026, 5, 18, 15), // banned-ok: 위 주입된 now 기준 결정론적 기대값(P8)
      );
      expect(
        service.inferStartAtFromRawText('새벽 4시'),
        DateTime(2026, 5, 18, 4), // banned-ok: 위 주입된 now 기준 결정론적 기대값(P8)
      );
    });

    test(
        'P8(v) 이미 지난 무표기 1~6시는 다음날 같은(오후) 시각으로 미뤄지며 '
        '오전으로 되돌아가지 않는다', () {
      // now=17:00이면 오늘 16:00(오후로 기본 해석된 "4시" 후보)은 이미
      // 지났으므로 다음날로 미뤄진다. P2 이전 버그였다면 다음날 04:00(오전
      // 해석)이 됐겠지만, 이제는 다음날 16:00(오후 해석 유지)이어야 한다.
      final now =
          DateTime(2026, 5, 18, 17); // banned-ok: 결정론적 now 주입값, 실제 시계 아님(P8)
      final service = GptService(
        endpoint: Uri.parse(_proxyEndpoint),
        now: () => now,
      );

      expect(
        service.inferStartAtFromRawText('4시'),
        DateTime(2026, 5, 19, 16), // banned-ok: 위 주입된 now 기준 결정론적 기대값(P8)
      );
      expect(
        service.inferStartAtFromRawText('4시 회의'),
        DateTime(2026, 5, 19, 16), // banned-ok: 위 주입된 now 기준 결정론적 기대값(P8)
      );
    });

    test('locally infers all-day, multi-day, category, and recurrence hints',
        () async {
      final client = MockClient((request) async {
        return http.Response(
          jsonEncode(<String, dynamic>{
            'choices': <Map<String, dynamic>>[
              <String, dynamic>{
                'message': <String, dynamic>{
                  'content': 'not valid json',
                },
              },
            ],
          }),
          200,
          headers: <String, String>{'content-type': 'application/json'},
        );
      });

      final service = GptService(
        client: client,
        endpoint: Uri.parse(_proxyEndpoint),
        now: () => DateTime(2026, 5, 1, 9),
      );

      final allDay = await service.parseSchedule('5월 10일 하루종일 휴가');
      expect(allDay['is_all_day'], isTrue);
      expect(allDay['is_multi_day'], isFalse);
      expect(allDay['category'], '개인');

      final multiDay = await service.parseSchedule('5월 1일부터 3일까지 제주 여행');
      expect(multiDay['is_multi_day'], isTrue);
      expect(multiDay['is_all_day'], isTrue);

      final health = await service.parseSchedule('병원 진료');
      expect(health['category'], '건강');

      final education = await service.parseSchedule('세미나 참석');
      expect(education['category'], '교육');

      final weekly = await service.parseSchedule('매주 화요일 팀 미팅');
      expect(weekly['recurrence_rule'], 'FREQ=WEEKLY;BYDAY=TU');
      expect(weekly['category'], '업무');

      final weeklyAction =
          await service.parseSchedule('매주 월요일 오전 7시에 태블릿 계기판찍기 반복설정');
      expect(weeklyAction['title'], '태블릿 계기판 찍기');
      expect(weeklyAction['recurrence_rule'], 'FREQ=WEEKLY;BYDAY=MO');

      final monthlyAction = await service.parseSchedule('매월 1일 톨비 작성 반복');
      expect(monthlyAction['title'], '톨비 작성');
      expect(monthlyAction['recurrence_rule'], 'FREQ=MONTHLY;BYMONTHDAY=1');

      final recurringStartService = GptService(
        client: client,
        endpoint: Uri.parse(_proxyEndpoint),
        now: () => DateTime(2026, 5, 10, 9),
      );
      final recurringStart =
          await recurringStartService.parseSchedule('매월 1일 법인카드 정리 반복');
      expect(recurringStart['title'], '법인카드 정리');
      expect(recurringStart['recurrence_rule'], 'FREQ=MONTHLY;BYMONTHDAY=1');
      expect(recurringStart['start_at'], '2026-06-01T09:00:00.000');

      final biWeekly = await service.parseSchedule('격주 금요일 영업 미팅');
      expect(biWeekly['recurrence_rule'], 'FREQ=WEEKLY;INTERVAL=2;BYDAY=FR');

      final monthly = await service.parseSchedule('매월 첫 번째 월요일 월간 보고');
      expect(monthly['recurrence_rule'], 'FREQ=MONTHLY;BYDAY=1MO');
    });

    test('local date range overrides incomplete GPT schedule fields', () async {
      final client = MockClient((request) async {
        return http.Response(
          jsonEncode(<String, dynamic>{
            'choices': <Map<String, dynamic>>[
              <String, dynamic>{
                'message': <String, dynamic>{
                  'content': jsonEncode(<String, dynamic>{
                    'title': '부터 까지 원주집 임대',
                    'start_at': '2026-05-26T09:00:00.000',
                    'end_at': '2026-05-26T10:00:00.000',
                    'is_all_day': false,
                    'is_multi_day': false,
                    'category': '개인',
                    'supplies': <String>[],
                    'pre_actions': <Map<String, dynamic>>[],
                  }),
                },
              },
            ],
          }),
          200,
          headers: <String, String>{'content-type': 'application/json'},
        );
      });

      final service = GptService(
        client: client,
        endpoint: Uri.parse(_proxyEndpoint),
        now: () => DateTime(2026, 5, 23, 12),
      );

      final result = await service.parseSchedule('5월 26일부터 6월 1일까지 원주집 임대');

      expect(result['title'], '원주집 임대');
      expect(result['start_at'], DateTime(2026, 5, 26).toIso8601String());
      expect(
        result['end_at'],
        DateTime(2026, 6, 1, 23, 59, 59).toIso8601String(),
      );
      expect(result['is_all_day'], isTrue);
      expect(result['is_multi_day'], isTrue);
    });

    test('voice transcript year context controls the final saved schedule date',
        () async {
      final client = MockClient((request) async {
        return http.Response(
          jsonEncode(<String, dynamic>{
            'choices': <Map<String, dynamic>>[
              <String, dynamic>{
                'message': <String, dynamic>{
                  'content': jsonEncode(<String, dynamic>{
                    'title': '내년 회의',
                    // Deliberately wrong AI year: the transcript's explicit
                    // relative-year cue must win during final normalization.
                    'start_at': '2026-01-06T09:00:00.000',
                    'end_at': null,
                    'is_all_day': false,
                    'is_multi_day': false,
                    'supplies': <String>[],
                    'pre_actions': <Map<String, dynamic>>[],
                  }),
                },
              },
            ],
          }),
          200,
          headers: <String, String>{'content-type': 'application/json'},
        );
      });
      final service = GptService(
        client: client,
        endpoint: Uri.parse(_proxyEndpoint),
        now: () => DateTime(2026, 12, 7, 9),
      );

      final recognizedTranscript =
          SttService.normalizeVoiceTranscript('내년 1월 6일 회의 일정 추가해줘');
      final cleanedTranscript =
          VoiceTextCleanupService.cleanLocally(recognizedTranscript)
              .cleanedText;
      final savedSchedule = await service.parseSchedule(cleanedTranscript);

      expect(cleanedTranscript, '내년 1월 6일 회의 일정 추가해줘');
      expect(savedSchedule['title'], '회의');
      expect(
          savedSchedule['start_at'], DateTime(2027, 1, 6, 9).toIso8601String());
      expect(savedSchedule['is_all_day'], isTrue);
      expect(savedSchedule['is_multi_day'], isFalse);
    });

    test('drops an AI-only overnight end time for a normal voice schedule',
        () async {
      final client = MockClient((request) async {
        return http.Response(
          jsonEncode(<String, dynamic>{
            'choices': <Map<String, dynamic>>[
              <String, dynamic>{
                'message': <String, dynamic>{
                  'content': jsonEncode(<String, dynamic>{
                    'title': '김민수와 프로젝트 회의',
                    'start_at': '2026-05-08T15:00:00.000',
                    'end_at': '2026-05-09T09:00:00.000',
                    'is_multi_day': true,
                    'supplies': <String>[],
                    'pre_actions': <Map<String, dynamic>>[],
                  }),
                },
              },
            ],
          }),
          200,
          headers: <String, String>{'content-type': 'application/json'},
        );
      });
      final service = GptService(
        client: client,
        endpoint: Uri.parse(_proxyEndpoint),
        now: () =>
            DateTime(2026, 5, 7, 9), // banned-ok: mocked AI reference time.
      );

      final result = await service.parseSchedule('내일 오후 3시 김민수와 프로젝트 회의');

      expect(result['end_at'], isNull);
      expect(result['is_multi_day'], isFalse);
    });

    test('keeps an explicit overnight voice schedule', () async {
      final client = MockClient((request) async {
        return http.Response(
          jsonEncode(<String, dynamic>{
            'choices': <Map<String, dynamic>>[
              <String, dynamic>{
                'message': <String, dynamic>{
                  'content': jsonEncode(<String, dynamic>{
                    'title': '서버 점검',
                    'start_at': '2026-05-07T23:00:00.000',
                    'end_at': '2026-05-08T01:00:00.000',
                    'is_multi_day': true,
                    'supplies': <String>[],
                    'pre_actions': <Map<String, dynamic>>[],
                  }),
                },
              },
            ],
          }),
          200,
          headers: <String, String>{'content-type': 'application/json'},
        );
      });
      final service = GptService(
        client: client,
        endpoint: Uri.parse(_proxyEndpoint),
        now: () =>
            DateTime(2026, 5, 7, 9), // banned-ok: mocked AI reference time.
      );

      final result = await service.parseSchedule('오늘 밤 11시부터 내일 새벽 1시까지 서버 점검');

      expect(result['end_at'], '2026-05-08T01:00:00.000');
      expect(result['is_multi_day'], isTrue);
    });

    test('preserves person name in delivery title and separates hospital place',
        () async {
      final client = MockClient((request) async {
        return http.Response(
          jsonEncode(<String, dynamic>{
            'choices': <Map<String, dynamic>>[
              <String, dynamic>{
                'message': <String, dynamic>{
                  'content': jsonEncode(<String, dynamic>{
                    'title': '리바로 갖다주기',
                    'location': '원주기독 정형외과 김두섭',
                    'start_at': null,
                    'end_at': null,
                    'recurrence_rule': null,
                    'supplies': <String>[],
                    'is_critical': false,
                    'pre_actions': <Map<String, dynamic>>[],
                  }),
                },
              },
            ],
          }),
          200,
          headers: <String, String>{'content-type': 'application/json'},
        );
      });

      final service = GptService(
        client: client,
        endpoint: Uri.parse(_proxyEndpoint),
        now: () => DateTime(2026, 5, 18, 14, 20),
      );

      final result = await service.parseSchedule(
        '지금으로부터 3달뒤 부터 3개월마다 반복알람. 내용은 원주기독 정형외과 김두섭 리바로 갖다주기',
      );

      expect(result['title'], '김두섭 리바로 갖다주기');
      expect(result['location'], '원주기독 정형외과');
      expect(result['start_at'], '2026-08-18T09:00:00.000');
      expect(result['recurrence_rule'], 'FREQ=MONTHLY;INTERVAL=3');
      expect(result['memo'], isNull);
      expect(result['supplies'], <String>['리바로']);
    });

    test('explicit Korean time overrides a wrong model-provided current time',
        () async {
      final now = DateTime(2026, 5, 6, 23, 0);
      final client = MockClient((request) async {
        return http.Response(
          jsonEncode(<String, dynamic>{
            'choices': <Map<String, dynamic>>[
              <String, dynamic>{
                'message': <String, dynamic>{
                  'content': jsonEncode(<String, dynamic>{
                    'title': '정장집 방문',
                    'start_at': now.toIso8601String(),
                    'end_at': null,
                    'supplies': <String>[],
                    'is_critical': false,
                    'pre_actions': <Map<String, dynamic>>[],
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

      final service = GptService(
        client: client,
        endpoint: Uri.parse(_proxyEndpoint),
        now: () => now,
      );

      final result = await service.parseSchedule('내일 오전 10시에 정장집 방문');
      final parsedStartAt = DateTime.parse(result['start_at'] as String);

      expect(parsedStartAt, DateTime(2026, 5, 7, 10, 0));
    });

    test('uses the morning briefing prompt', () async {
      late Map<String, dynamic> body;

      final client = MockClient((request) async {
        body = jsonDecode(request.body) as Map<String, dynamic>;
        return http.Response(
          jsonEncode(<String, dynamic>{
            'choices': <Map<String, dynamic>>[
              <String, dynamic>{
                'message': <String, dynamic>{
                  'content': 'Good morning.',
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

      final service = GptService(
        client: client,
        endpoint: Uri.parse(_proxyEndpoint),
      );

      final briefing = await service.generateMorningBriefing('today schedule');

      expect(briefing, 'Good morning.');
      expect(body['model'], 'gpt-6-luna');
      expect(body['reasoning_effort'], 'none');
      expect(
        (body['messages'] as List).first['content'] as String,
        contains('오늘 일정을 시간순으로, 실제 비서가 말하듯'),
      );
      expect(
        (body['messages'] as List).first['content'] as String,
        contains('중요한 일정입니다.'),
      );
    });

    test('uses the evening briefing prompt', () async {
      late Map<String, dynamic> body;

      final client = MockClient((request) async {
        body = jsonDecode(request.body) as Map<String, dynamic>;
        return http.Response(
          jsonEncode(<String, dynamic>{
            'choices': <Map<String, dynamic>>[
              <String, dynamic>{
                'message': <String, dynamic>{
                  'content': 'Good evening.',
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

      final service = GptService(
        client: client,
        endpoint: Uri.parse(_proxyEndpoint),
      );

      final briefing = await service.generateEveningBriefing('today schedule');

      expect(briefing, 'Good evening.');
      expect(body['model'], 'gpt-6-luna');
      expect(body['reasoning_effort'], 'none');
      expect(
        (body['messages'] as List).first['content'] as String,
        contains('내일 일정을 시간순으로, 실제 비서가 말하듯'),
      );
      expect(
        (body['messages'] as List).first['content'] as String,
        contains('다음 일정은'),
      );
    });

    test('briefing generation exposes OpenAI failure reasons', () async {
      final client = MockClient((request) async {
        return http.Response(
          jsonEncode(<String, dynamic>{
            'error': <String, dynamic>{'message': 'rate limited'},
          }),
          429,
          headers: <String, String>{
            'content-type': 'application/json',
          },
        );
      });

      final service = GptService(
        client: client,
        endpoint: Uri.parse(_proxyEndpoint),
      );

      await expectLater(
        service.generateEveningBriefing('내일 일정 2개'),
        throwsA(
          isA<GptCompletionException>().having(
            (error) => error.reason,
            'reason',
            'http_429',
          ),
        ),
      );
    });

    test('schedule prompt blocks place-only medical and fasting inference',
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
                    'title': '병원',
                    'start_at': null,
                    'end_at': null,
                    'supplies': <String>[],
                    'is_critical': false,
                    'pre_actions': <Map<String, dynamic>>[],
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

      final service = GptService(
        client: client,
        endpoint: Uri.parse(_proxyEndpoint),
      );

      await service.parseSchedule('내일 오전 10시 병원');

      final prompt = (body['messages'] as List).first['content'] as String;
      expect(prompt, contains('Do not infer medical or fasting pre_actions'));
      expect(prompt, contains('"병원", "병원 방문", "병원 미팅", and "병문안"'));
      expect(prompt, contains('Input: "내일 오전 10시 병원" -> pre_actions: []'));
      expect(prompt, contains('"꽃이나 선물 챙기기"'));
      expect(
        prompt,
        contains('Input: "토요일 병원 병문안" -> include "꽃이나 선물 챙기기"'),
      );
      expect(prompt, contains('Input: "내일 법원" or "내일 학교"'));
    });

    // ── P9: 무표기 시각 오후 기본 해석 정책이 실제로 GPT 시스템 프롬프트에
    // 전달되는지만 검증한다(부분/포함 매칭 — 문구를 조금 다듬어도 이 테스트가
    // 쉽게 깨지지 않도록 전체 문자열 완전일치는 쓰지 않는다). GPT가 이
    // 지시를 실제로 얼마나 잘 지키는지는 라이브 호출에서만 확인 가능하므로
    // 단위 테스트로는 검증할 수 없고, 이 테스트는 "지시가 실제로 전송됐는가"
    // 만 보장한다.
    test('schedule prompt transmits the unmarked-hour PM default policy',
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
                    'title': '미팅',
                    'start_at': null,
                    'end_at': null,
                    'supplies': <String>[],
                    'is_critical': false,
                    'pre_actions': <Map<String, dynamic>>[],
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

      final service = GptService(
        client: client,
        endpoint: Uri.parse(_proxyEndpoint),
      );

      await service.parseSchedule('4시에 미팅');

      final prompt = (body['messages'] as List).first['content'] as String;
      expect(prompt, contains('오후'));
      expect(prompt, contains('7–11'));
      expect(prompt, contains('use_strong_alarm'));
      expect(prompt, contains('"4시에 미팅"'));
    });

    test('rate limit blocks GPT API call and returns null', () async {
      var httpCallCount = 0;

      final client = MockClient((request) async {
        httpCallCount++;
        return http.Response(
          jsonEncode(<String, dynamic>{
            'choices': <Map<String, dynamic>>[
              <String, dynamic>{
                'message': <String, dynamic>{
                  'content': jsonEncode(<String, dynamic>{
                    'title': 'test',
                    'start_at': null,
                    'supplies': <String>[],
                    'is_critical': false,
                    'pre_actions': <Map<String, dynamic>>[],
                  }),
                },
              },
            ],
          }),
          200,
          headers: <String, String>{'content-type': 'application/json'},
        );
      });

      // rateLimit=3으로 설정한 가드 생성
      final guard = ApiUsageGuard(
        configs: {
          ApiName.gpt: const ApiRateConfig(windowSeconds: 60, rateLimit: 3),
        },
      );

      final service = GptService(
        client: client,
        endpoint: Uri.parse(_proxyEndpoint),
        usageGuard: guard,
      );

      // 3회 허용 (각 호출이 tryConsume을 통과하고 HTTP 요청 발생)
      for (var i = 0; i < 3; i++) {
        final result = await service.parseSchedule('test $i');
        expect(result['title'], 'test', reason: '${i + 1}번째 호출은 성공');
      }
      expect(httpCallCount, 3, reason: 'HTTP 호출 3회');

      // 4회차는 가드에서 차단 → null 반환 → HTTP 호출 안 됨
      final blockedResult = await service.parseSchedule('test 4');
      expect(blockedResult['parse_failed'], isTrue,
          reason: '가드 차단 시 fallback 반환 (null → fallback)');
      expect(httpCallCount, 3, reason: 'HTTP 호출은 여전히 3회 (4번째는 가드에서 차단)');
    });

    test('rate limit resets after window expires', () async {
      var httpCallCount = 0;
      var fakeNow = DateTime(2026, 6, 28, 10, 0, 0);

      final client = MockClient((request) async {
        httpCallCount++;
        return http.Response(
          jsonEncode(<String, dynamic>{
            'choices': <Map<String, dynamic>>[
              <String, dynamic>{
                'message': <String, dynamic>{
                  'content': jsonEncode(<String, dynamic>{
                    'title': 'success',
                    'start_at': null,
                    'supplies': <String>[],
                    'is_critical': false,
                    'pre_actions': <Map<String, dynamic>>[],
                  }),
                },
              },
            ],
          }),
          200,
          headers: <String, String>{'content-type': 'application/json'},
        );
      });

      // rateLimit=2, windowSeconds=60
      final guard = ApiUsageGuard(
        configs: {
          ApiName.gpt: const ApiRateConfig(windowSeconds: 60, rateLimit: 2),
        },
        now: () => fakeNow,
      );

      final service = GptService(
        client: client,
        endpoint: Uri.parse(_proxyEndpoint),
        usageGuard: guard,
      );

      // T=0: 2회 허용 → HTTP 호출 2회
      await service.parseSchedule('test 1');
      await service.parseSchedule('test 2');
      expect(httpCallCount, 2, reason: 'T=0: 첫 2회 HTTP 호출');

      // T=0: 3회차는 차단 → HTTP 호출 안 됨
      await service.parseSchedule('test 3');
      expect(httpCallCount, 2, reason: 'T=0: 3번째는 가드에서 차단');

      // T=+61초: 윈도우 밖으로 나감 → 다시 허용
      fakeNow = DateTime(2026, 6, 28, 10, 1, 1);
      await service.parseSchedule('test 4');
      expect(httpCallCount, 3, reason: '+61초: 윈도우 경과 후 다시 허용됨 → HTTP 호출 3회');
    });

    // ── 회귀 테스트(HIGH#1, 2026-07-17): location 재검증 fail-closed 폴백 정정 ──
    // 과거엔 GPT validateLocation이 타임아웃/예외를 겪으면 hasLocalPlaceEvidence로
    // "증거 없으면 삭제"했는데, 그 어휘가 상호명/은행/학원/진료과를 커버하지
    // 못해 실제 장소가 삭제됐다. 이제는 타임아웃/예외 시 후보를 그대로
    // 유지한다(1차 결정적 방어를 이미 통과한 값이므로).
    test(
      'validateLocation이 타임아웃돼도 스타벅스 같은 실제 장소는 삭제되지 않는다',
      () async {
        final client = MockClient((request) async {
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          final messages = body['messages'] as List<dynamic>;
          final systemContent =
              (messages.first as Map<String, dynamic>)['content'] as String;
          if (systemContent.contains('location name validator')) {
            // validateLocation 호출: 응답을 오래 지연시켜 타임아웃을 유도한다.
            await Future<void>.delayed(const Duration(milliseconds: 50));
            return http.Response(
              jsonEncode(<String, dynamic>{
                'choices': <Map<String, dynamic>>[
                  <String, dynamic>{
                    'message': <String, dynamic>{'content': '스타벅스'},
                  },
                ],
              }),
              200,
              headers: <String, String>{'content-type': 'application/json'},
            );
          }
          return http.Response(
            jsonEncode(<String, dynamic>{
              'choices': <Map<String, dynamic>>[
                <String, dynamic>{
                  'message': <String, dynamic>{
                    'content': jsonEncode(<String, dynamic>{
                      'title': '스타벅스 회의',
                      'start_at': null,
                      'location': '스타벅스',
                      'participants': <String>[],
                      'targets': <String>[],
                      'supplies': <String>[],
                      'is_critical': false,
                      'pre_actions': <Map<String, dynamic>>[],
                    }),
                  },
                },
              ],
            }),
            200,
            headers: <String, String>{'content-type': 'application/json'},
          );
        });

        final service = GptService(
          client: client,
          endpoint: Uri.parse(_proxyEndpoint),
          locationValidationTimeout: const Duration(milliseconds: 5),
        );

        final result = await service.parseSchedule('스타벅스에서 회의');

        expect(result['location'], '스타벅스');
      },
    );

    test(
      'validateLocation이 네트워크 예외를 던져도 추가정형외과 같은 실제 장소는 삭제되지 않는다',
      () async {
        final client = MockClient((request) async {
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          final messages = body['messages'] as List<dynamic>;
          final systemContent =
              (messages.first as Map<String, dynamic>)['content'] as String;
          if (systemContent.contains('location name validator')) {
            throw Exception('네트워크 오류 시뮬레이션');
          }
          return http.Response(
            jsonEncode(<String, dynamic>{
              'choices': <Map<String, dynamic>>[
                <String, dynamic>{
                  'message': <String, dynamic>{
                    'content': jsonEncode(<String, dynamic>{
                      'title': '추가정형외과 진료',
                      'start_at': null,
                      'location': '추가정형외과',
                      'participants': <String>[],
                      'targets': <String>[],
                      'supplies': <String>[],
                      'is_critical': false,
                      'pre_actions': <Map<String, dynamic>>[],
                    }),
                  },
                },
              ],
            }),
            200,
            headers: <String, String>{'content-type': 'application/json'},
          );
        });

        final service = GptService(
          client: client,
          endpoint: Uri.parse(_proxyEndpoint),
        );

        final result = await service.parseSchedule('추가정형외과에서 진료');

        expect(result['location'], '추가정형외과');
      },
    );

    test(
      '메타/명령 문구 잔재는 GPT 재검증 성패와 무관하게 1차 방어에서 이미 걸러진다',
      () async {
        // "중요한일정" 같은 비장소 문자열은 normalizeScheduleLocation의
        // _isInvalidLocationCandidate(결정적 1차 방어)에서 이미 null이 되므로,
        // rawLocation 자체가 비어 validateLocation 호출이 아예 발생하지
        // 않는다. GPT가 응답을 지연시켜도(타임아웃 유도) 결과는 동일하게 null.
        final client = MockClient((request) async {
          await Future<void>.delayed(const Duration(milliseconds: 50));
          return http.Response(
            jsonEncode(<String, dynamic>{
              'choices': <Map<String, dynamic>>[
                <String, dynamic>{
                  'message': <String, dynamic>{
                    'content': jsonEncode(<String, dynamic>{
                      'title': '태블릿계기판',
                      'start_at': null,
                      'location': '중요한일정',
                      'participants': <String>[],
                      'targets': <String>[],
                      'supplies': <String>[],
                      'is_critical': false,
                      'pre_actions': <Map<String, dynamic>>[],
                    }),
                  },
                },
              ],
            }),
            200,
            headers: <String, String>{'content-type': 'application/json'},
          );
        });

        final service = GptService(
          client: client,
          endpoint: Uri.parse(_proxyEndpoint),
          locationValidationTimeout: const Duration(milliseconds: 5),
        );

        final result = await service.parseSchedule(
          '매주 목요일 오후 3시 태블릿계기판 중요한일정으로 저장',
        );

        expect(result['location'], isNull);
        expect(result['recurrence_rule'], 'FREQ=WEEKLY;BYDAY=TH');
        expect(result['is_critical'], isTrue);
        expect(result['use_strong_alarm'], isFalse);
      },
    );
  });
}
