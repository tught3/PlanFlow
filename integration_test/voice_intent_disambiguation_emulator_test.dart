import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:integration_test/integration_test.dart';
import 'package:planflow/core/constants.dart';
import 'package:planflow/screens/voice/voice_input_screen.dart';
import 'package:planflow/services/voice_conversation_ad_gate.dart';

const _settleTimeout = Duration(seconds: 10);
const _manualSubmitKey = ValueKey('voice-input-confirm-current-text-button');

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() {
    VoiceConversationAdGate.instance.delegateForTest = null;
  });

  Future<GoRouter> createRouter() async => GoRouter(
        initialLocation: AppRoutes.voice,
        routes: [
          GoRoute(
            path: AppRoutes.voice,
            builder: (context, state) =>
                const VoiceInputScreen(autoStartOverride: false),
          ),
          GoRoute(
            path: AppRoutes.confirm,
            builder: (context, state) => Scaffold(
              body: Text(
                'confirm:${(state.extra as Map<String, dynamic>)['raw_text']}',
                textDirection: TextDirection.ltr,
              ),
            ),
          ),
          GoRoute(
            path: AppRoutes.voiceAction,
            builder: (context, state) => Scaffold(
              body: Text(
                'voice-action:${(state.extra as Map<String, dynamic>)['action']}',
                textDirection: TextDirection.ltr,
              ),
            ),
          ),
        ],
      );

  Future<void> pumpVoice(WidgetTester tester, GoRouter router) async {
    await tester.pumpWidget(MaterialApp.router(routerConfig: router));
    await tester.pumpAndSettle(
      const Duration(milliseconds: 100),
      EnginePhase.sendSemanticsUpdate,
      _settleTimeout,
    );
  }

  Future<void> submitText(WidgetTester tester, String text) async {
    await tester.enterText(find.byType(TextField).first, text);
    await tester.pumpAndSettle(
      const Duration(milliseconds: 100),
      EnginePhase.sendSemanticsUpdate,
      _settleTimeout,
    );
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pumpAndSettle(
      const Duration(milliseconds: 100),
      EnginePhase.sendSemanticsUpdate,
      _settleTimeout,
    );
    await tester.ensureVisible(find.byKey(_manualSubmitKey));
    await tester.pumpAndSettle(
      const Duration(milliseconds: 100),
      EnginePhase.sendSemanticsUpdate,
      _settleTimeout,
    );
    final submitButtonRect = tester.getRect(find.byKey(_manualSubmitKey));
    await tester.tapAt(
      Offset(submitButtonRect.center.dx, submitButtonRect.top + 8),
    );
    await tester.pumpAndSettle(
      const Duration(milliseconds: 100),
      EnginePhase.sendSemanticsUpdate,
      _settleTimeout,
    );
  }

  testWidgets('애매한 문장은 선택 시트를 다시 열 수 있다', (tester) async {
    final router = await createRouter();
    addTearDown(router.dispose);
    await pumpVoice(tester, router);

    await submitText(tester, '내일 추가원 변경하기');
    expect(find.text('어떤 뜻인가요?'), findsOneWidget);
    expect(find.text('기존 일정 수정'), findsOneWidget);
    expect(find.text('새 일정으로 추가'), findsOneWidget);
    expect(find.text('직접 편집'), findsOneWidget);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle(
      const Duration(milliseconds: 100),
      EnginePhase.sendSemanticsUpdate,
      _settleTimeout,
    );
    expect(find.text('어떤 뜻인가요?'), findsNothing);

    await submitText(tester, '내일 추가원 변경하기');
    expect(find.text('어떤 뜻인가요?'), findsOneWidget);
    expect(find.text('기존 일정 수정'), findsOneWidget);
    expect(find.text('새 일정으로 추가'), findsOneWidget);
    expect(find.text('직접 편집'), findsOneWidget);
  });

  testWidgets('애매한 문장에서 새 일정 추가를 선택하면 확인 화면으로 이동한다',
      (tester) async {
    final router = await createRouter();
    addTearDown(router.dispose);
    await pumpVoice(tester, router);

    await submitText(tester, '내일 추가원 변경하기');
    expect(find.text('어떤 뜻인가요?'), findsOneWidget);
    await tester.tap(find.text('새 일정으로 추가'));
    await tester.pumpAndSettle(
      const Duration(milliseconds: 100),
      EnginePhase.sendSemanticsUpdate,
      _settleTimeout,
    );

    expect(find.textContaining('confirm:'), findsOneWidget);
  });

  testWidgets('명확한 수정 문장은 voice action edit으로 직행한다',
      (tester) async {
    final router = await createRouter();
    addTearDown(router.dispose);
    await pumpVoice(tester, router);

    await submitText(tester, '내일 3시로 변경해줘');

    expect(find.text('어떤 뜻인가요?'), findsNothing);
    expect(find.text('voice-action:edit'), findsOneWidget);
  });

  testWidgets('추가 의도가 명확한 문장은 확인 화면으로 직행한다',
      (tester) async {
    final router = await createRouter();
    addTearDown(router.dispose);
    await pumpVoice(tester, router);

    await submitText(tester, '내일 추가원 변경하기 추가해줘');

    expect(find.text('어떤 뜻인가요?'), findsNothing);
    expect(find.textContaining('confirm:'), findsOneWidget);
  });
}
