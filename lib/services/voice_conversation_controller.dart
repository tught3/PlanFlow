import '../onboarding/real_ui_guide/guide_contract.dart';
import '../onboarding/real_ui_guide/guide_guards.dart';
import '../core/korean_calendar_date.dart';
import '../core/korean_clock_time.dart';
import '../core/local_time.dart';
import '../core/recurrence_expansion.dart';
import '../data/models/event_model.dart';
import 'event_range_utils.dart';
import 'gpt_service.dart';
import 'voice_command_pipeline.dart';
import 'voice_command_router.dart';
import 'voice_date_range_parser.dart';
import 'voice_text_cleanup_service.dart';

typedef VoiceConversationNow = DateTime Function();

enum VoiceConversationAction {
  none,
  showEvents,
  openEditScreen,
  confirmedEdit,
  confirmDelete,
  deleteConfirmed,
  deleteCanceled,
  createEvent,
  confirmConvertToPersonal,
  convertToPersonalConfirmed,
}

class VoiceConversationDeleteAction {
  const VoiceConversationDeleteAction({
    required this.event,
    required this.requestText,
    this.occurrenceDate,
  });

  final EventModel event;
  final String requestText;

  /// 반복 일정 삭제 시 사용자가 지칭한 회차의 local-day
  /// (year/month/day만 비교됨). null이면 시리즈 전체 삭제로 폴백.
  final DateTime? occurrenceDate;
}

class VoiceConversationSession {
  const VoiceConversationSession({
    this.visibleEvents = const <EventModel>[],
    this.selectedEvents = const <EventModel>[],
    this.focusedEvent,
    this.pendingDelete,
    this.pendingConvert,
    this.pendingTitleSearchText,
    this.lastQueryRange,
    this.lastMentionedTitle,
  });

  final List<EventModel> visibleEvents;
  final List<EventModel> selectedEvents;
  final EventModel? focusedEvent;
  final VoiceConversationDeleteAction? pendingDelete;
  final EventModel? pendingConvert;
  final String? pendingTitleSearchText;

  /// 직전 조회 성공 시의 날짜 범위("그 주", "그날" 같은 후속 지시의 폴백).
  final VoiceConversationDateRange? lastQueryRange;

  /// 직전 제목 검색에서 언급된 텍스트(제목 지시 폴백용 컨텍스트).
  final String? lastMentionedTitle;

  VoiceConversationSession copyWith({
    List<EventModel>? visibleEvents,
    List<EventModel>? selectedEvents,
    EventModel? focusedEvent,
    VoiceConversationDeleteAction? pendingDelete,
    EventModel? pendingConvert,
    String? pendingTitleSearchText,
    VoiceConversationDateRange? lastQueryRange,
    String? lastMentionedTitle,
    bool clearPendingAction = false,
    bool clearFocusedEvent = false,
    bool clearPendingTitleSearch = false,
    bool clearPendingConvert = false,
    bool clearLastQueryRange = false,
    bool clearLastMentionedTitle = false,
  }) {
    return VoiceConversationSession(
      visibleEvents: visibleEvents ?? this.visibleEvents,
      selectedEvents: selectedEvents ?? this.selectedEvents,
      focusedEvent:
          clearFocusedEvent ? null : focusedEvent ?? this.focusedEvent,
      pendingDelete:
          clearPendingAction ? null : pendingDelete ?? this.pendingDelete,
      pendingConvert: clearPendingConvert || clearPendingAction
          ? null
          : pendingConvert ?? this.pendingConvert,
      pendingTitleSearchText: clearPendingTitleSearch
          ? null
          : pendingTitleSearchText ?? this.pendingTitleSearchText,
      lastQueryRange:
          clearLastQueryRange ? null : lastQueryRange ?? this.lastQueryRange,
      lastMentionedTitle: clearLastMentionedTitle
          ? null
          : lastMentionedTitle ?? this.lastMentionedTitle,
    );
  }
}

class VoiceConversationResult {
  const VoiceConversationResult({
    required this.action,
    required this.inputText,
    this.queryRange,
    this.visibleEvents = const <EventModel>[],
    this.selectedEvents = const <EventModel>[],
    this.targetEvent,
    this.draftEvent,
    this.locationText,
    this.criticalValue,
    this.pendingDelete,
    this.deleteConfirmed = false,
    this.deleteCanceled = false,
    this.isAvailabilityCheck = false,
    this.requiresEditScreenNavigation = false,
    this.requiresDeleteConfirmation = false,
    this.canAutoApplyDateChange = false,
    this.session = const VoiceConversationSession(),
    String? assistantMessage,
  }) : _assistantMessage = assistantMessage;

  final VoiceConversationAction action;
  final String inputText;
  final VoiceConversationDateRange? queryRange;
  final List<EventModel> visibleEvents;
  final List<EventModel> selectedEvents;
  final EventModel? targetEvent;
  final EventModel? draftEvent;
  final String? locationText;
  final bool? criticalValue;
  final VoiceConversationDeleteAction? pendingDelete;
  final bool deleteConfirmed;
  final bool deleteCanceled;
  final bool isAvailabilityCheck;
  final bool requiresEditScreenNavigation;
  final bool requiresDeleteConfirmation;

  /// Controller-side hint that the change is a date/time [start_at]-only move
  /// for a uniquely-resolved, nonrecurring, non-linked target. UI screens must
  /// independently fail closed for group-shared events because that linkage is
  /// not visible at this layer.
  final bool canAutoApplyDateChange;
  final VoiceConversationSession session;
  final String? _assistantMessage;

  bool get isEmptyAvailability => isAvailabilityCheck && visibleEvents.isEmpty;
  bool get hasMultipleSelectedEvents => selectedEvents.length > 1;
  bool get shouldOpenEdit =>
      action == VoiceConversationAction.openEditScreen &&
      requiresEditScreenNavigation;
  bool get confirmedDelete => deleteConfirmed;
  String get assistantMessage => _assistantMessage ?? _defaultMessage();

  String _defaultMessage() {
    if (action == VoiceConversationAction.none && selectedEvents.length > 1) {
      return '${selectedEvents.length}개의 일정을 선택했어요. 무엇을 바꿀지 이어서 말해 주세요.';
    }
    return switch (action) {
      VoiceConversationAction.showEvents => visibleEvents.isEmpty
          ? (isAvailabilityCheck ? '해당 날짜는 비어 있어요.' : '해당 날짜에 표시할 일정이 없어요.')
          : '${visibleEvents.length}개의 일정을 찾았어요.',
      VoiceConversationAction.openEditScreen =>
        '장소를 수정 화면에 넣어둘게요. 확인 후 저장해 주세요.',
      VoiceConversationAction.confirmedEdit =>
        targetEvent == null ? '변경할 일정을 찾지 못했어요.' : '일정을 변경했어요.',
      VoiceConversationAction.confirmDelete => targetEvent == null
          ? '삭제할 일정을 찾지 못했어요.'
          : '"${targetEvent!.title}" 일정을 삭제할까요? 삭제 확인이 필요해요.',
      VoiceConversationAction.deleteConfirmed => targetEvent == null
          ? '삭제를 진행할게요.'
          : '"${targetEvent!.title}" 일정을 삭제할게요.',
      VoiceConversationAction.deleteCanceled => '삭제를 취소했어요.',
      VoiceConversationAction.createEvent => draftEvent == null
          ? '일정 정보를 파악하지 못했어요.'
          : '일정을 만들어 드릴까요? 확인 후 저장해 주세요.',
      VoiceConversationAction.confirmConvertToPersonal => targetEvent == null
          ? '옮길 일정을 찾지 못했어요.'
          : '"${targetEvent!.title}" 일정을 개인 일정으로 옮길까요? 팀원들 화면에서도 사라져요.',
      VoiceConversationAction.convertToPersonalConfirmed => targetEvent == null
          ? '개인 일정으로 옮길게요.'
          : '"${targetEvent!.title}" 일정을 개인 일정으로 옮길게요.',
      VoiceConversationAction.none =>
        targetEvent == null ? '이해한 일정을 찾지 못했어요.' : '해당 일정을 선택했어요.',
    };
  }
}

class VoiceConversationDateRange {
  const VoiceConversationDateRange({
    required this.start,
    required this.end,
    this.isMultiDay = false,
  });

  final DateTime start;
  final DateTime end;
  final bool isMultiDay;

  bool get isSingleDay => !isMultiDay;
}

class VoiceConversationController {
  const VoiceConversationController({
    Iterable<EventModel> events = const <EventModel>[],
    VoiceConversationNow? now,
    VoiceCommandRouter? router,
    this.guideSnapshot,
  })  : _initialEvents = events,
        _now = now,
        _router = router ?? const VoiceCommandRouter();

  static final Expando<_VoiceConversationState> _states =
      Expando<_VoiceConversationState>('VoiceConversationController');

  final GuideSnapshot? Function()? guideSnapshot;

  /// Rebind after QueryObserved changes the local revision. This exact list
  /// drives both rendered cards and subsequent ordinal interpretation.
  GuideVisibleBinding bindGuideResults(
      GuideSnapshot guide, List<EventModel> results) {
    final binding = GuideResultOrder.bind(guide: guide, results: results);
    _state.visibleEvents = binding.ordered;
    return binding;
  }

  final Iterable<EventModel> _initialEvents;
  final VoiceConversationNow? _now;
  final VoiceCommandRouter _router;

  List<EventModel> get visibleEvents =>
      List<EventModel>.unmodifiable(_state.visibleEvents);
  EventModel? get focusedEvent => _state.focusedEvent;
  VoiceConversationDeleteAction? get pendingDelete => _state.pendingDelete;
  EventModel? get pendingConvert => _state.pendingConvert;

  void dismissDeleteConfirmation(VoiceConversationDeleteAction action) {
    if (identical(_state.pendingDelete, action)) {
      _state.pendingDelete = null;
    }
  }

  void replaceEvents(Iterable<EventModel> events) {
    _state.replaceEvents(events);
  }

  void removeDeletedEvent(String eventId) {
    bool isRemaining(EventModel event) => event.id != eventId;

    _state.events.removeWhere((event) => event.id == eventId);
    _state.visibleEvents =
        _state.visibleEvents.where(isRemaining).toList(growable: false);
    _state.selectedEvents =
        _state.selectedEvents.where(isRemaining).toList(growable: false);
    if (_state.focusedEvent?.id == eventId) _state.focusedEvent = null;
    if (_state.pendingDelete?.event.id == eventId) _state.pendingDelete = null;
    if (_state.pendingConvert?.id == eventId) _state.pendingConvert = null;
  }

  void clearSession() {
    _state
      ..visibleEvents = const <EventModel>[]
      ..selectedEvents = const <EventModel>[]
      ..focusedEvent = null
      ..pendingDelete = null
      ..pendingConvert = null
      ..pendingTitleSearchText = null
      ..lastQueryRange = null
      ..lastMentionedTitle = null;
  }

  VoiceConversationResult handle(
    String input, {
    VoiceConversationSession? session,
    Iterable<EventModel>? events,
  }) {
    final state = session == null
        ? _state
        : _VoiceConversationState.fromSession(session, events ?? _state.events);
    if (events != null && session == null) {
      state.replaceEvents(events);
    }

    final text = _normalizePendingDeleteReply(input, state.pendingDelete);
    final route = _router.route(text);
    final editTargetText = _editTargetText(text, route);
    if (text.isEmpty) {
      return _finish(
        state,
        session,
        VoiceConversationResult(
          action: VoiceConversationAction.none,
          inputText: input,
        ),
      );
    }

    if (route.intent == VoiceCommandRouteIntent.edit &&
        !_isQueryIntent(text, route: route) &&
        hasAmbiguousKoreanClockEditDestination(text)) {
      return _finish(
        state,
        session,
        VoiceConversationResult(
          action: VoiceConversationAction.none,
          inputText: input,
          assistantMessage: '변경할 시각을 하나만 말씀해 주세요.',
        ),
      );
    }

    if (_isModificationIntent(text, route: route) &&
        !_isQueryIntent(text, route: route) &&
        hasInvalidKoreanClockEditDestination(
          text,
          routedChangeText: route.changeText,
          allowImplicit: true,
        )) {
      return _finish(
        state,
        session,
        VoiceConversationResult(
          action: VoiceConversationAction.none,
          inputText: input,
          assistantMessage: '변경할 시각을 다시 말씀해 주세요.',
        ),
      );
    }

    final pendingTitleSearchText = state.pendingTitleSearchText;
    if (pendingTitleSearchText != null) {
      final expansion = _parseTitleSearchExpansion(text);
      if (expansion != null) {
        final expanded = _searchEventsByTitleOrPeople(
          pendingTitleSearchText,
          state,
          windowStart: expansion.includePast
              ? _addMonthsClamped(
                  planflowLocal((_now ?? planflowNow)()),
                  -expansion.months,
                )
              : planflowLocal((_now ?? planflowNow)()),
          windowEnd: expansion.includeFuture
              ? _addMonthsClamped(
                  planflowLocal((_now ?? planflowNow)()),
                  expansion.months,
                ).add(const Duration(days: 1))
              : planflowLocal(
                  (_now ?? planflowNow)(),
                ).add(const Duration(days: 1)),
        );
        if (expanded.inRangeMatches.isNotEmpty) {
          final matched = expanded.inRangeMatches;
          state
            ..visibleEvents = matched
            ..focusedEvent = matched.length == 1 ? matched.first : null
            ..selectedEvents = const <EventModel>[]
            ..pendingDelete = null
            ..pendingConvert = null
            ..pendingTitleSearchText = null;
          return _finish(
            state,
            session,
            VoiceConversationResult(
              action: VoiceConversationAction.showEvents,
              inputText: input,
              visibleEvents: matched,
              selectedEvents: const <EventModel>[],
              targetEvent: state.focusedEvent,
              assistantMessage: '확장한 기간에서 ${matched.length}개의 일정을 찾았어요.',
            ),
          );
        }
        return _finish(
          state,
          session,
          VoiceConversationResult(
            action: VoiceConversationAction.none,
            inputText: input,
            assistantMessage: '그 범위에서는 아직 찾지 못했어요. 더 넓혀볼까요?',
          ),
        );
      }
      if (_isTitleSearchExpansionFollowUp(text)) {
        final hasDirection = _hasExpansionDirection(text);
        final hasMonths = _extractExpansionMonths(text) != null;
        if (!hasDirection) {
          return _finish(
            state,
            session,
            VoiceConversationResult(
              action: VoiceConversationAction.none,
              inputText: input,
              assistantMessage: '과거, 미래, 또는 양쪽 중 어디로 확장할지 말해 주세요.',
            ),
          );
        }
        if (!hasMonths) {
          return _finish(
            state,
            session,
            VoiceConversationResult(
              action: VoiceConversationAction.none,
              inputText: input,
              assistantMessage: '몇 개월까지 넓혀 찾을까요?',
            ),
          );
        }
      }
    }

    final pendingDelete = state.pendingDelete;
    final pendingConvert = state.pendingConvert;
    if (pendingDelete != null || pendingConvert != null) {
      if (_isConfirmationRejection(text)) {
        state
          ..pendingDelete = null
          ..pendingConvert = null
          ..pendingTitleSearchText = null;
        return _finish(
          state,
          session,
          VoiceConversationResult(
            action: pendingDelete == null
                ? VoiceConversationAction.none
                : VoiceConversationAction.deleteCanceled,
            inputText: input,
            targetEvent: pendingDelete?.event,
            pendingDelete: pendingDelete,
            deleteCanceled: pendingDelete != null,
            assistantMessage:
                pendingDelete == null ? '개인 일정으로 옮기지 않을게요.' : null,
          ),
        );
      }

      final replies = pendingDelete == null
          ? _convertConfirmationReplies
          : _deleteConfirmationReplies;
      final ambiguousDeleteReply =
          pendingDelete != null && _isAmbiguousDeleteReply(text);
      if (!ambiguousDeleteReply &&
          _isDifferentConfirmationCommand(text, route, state, replies)) {
        // Treat the utterance as a new command using the existing target
        // resolver. A new deletion request must prompt again.
        state
          ..pendingDelete = null
          ..pendingConvert = null
          ..pendingTitleSearchText = null;
      } else if (!ambiguousDeleteReply && _isConfirmationReply(text, replies)) {
        final confirmed = pendingDelete?.event ?? pendingConvert!;
        state
          ..pendingDelete = null
          ..pendingConvert = null
          ..focusedEvent = confirmed
          ..selectedEvents = const <EventModel>[]
          ..pendingTitleSearchText = null;
        return _finish(
          state,
          session,
          VoiceConversationResult(
            action: pendingDelete == null
                ? VoiceConversationAction.convertToPersonalConfirmed
                : VoiceConversationAction.deleteConfirmed,
            inputText: input,
            targetEvent: confirmed,
            pendingDelete: pendingDelete,
            deleteConfirmed: pendingDelete != null,
          ),
        );
      } else {
        return _finish(
          state,
          session,
          VoiceConversationResult(
            action: VoiceConversationAction.none,
            inputText: input,
            assistantMessage: pendingDelete != null
                ? "삭제할까요? '응' 또는 '아니'로 답해 주세요."
                : "개인 일정으로 옮길까요? '응' 또는 '아니'로 답해 주세요.",
          ),
        );
      }
    }

    if (state.pendingConvert == null &&
        _isConvertToPersonalIntent(text, route: route)) {
      final target = _resolveFollowUpTarget(
        text,
        state,
        route: route,
        editTargetText: editTargetText,
      );
      if (target == null) {
        state.pendingTitleSearchText = null;
        return _finish(
          state,
          session,
          VoiceConversationResult(
            action: VoiceConversationAction.none,
            inputText: input,
            assistantMessage: state.visibleEvents.isEmpty
                ? '먼저 일정을 조회해 주세요.'
                : '옮길 일정을 찾지 못했어요. 몇 번째 일정인지 다시 말해 주세요.',
          ),
        );
      }
      state
        ..pendingConvert = target
        ..pendingDelete = null
        ..focusedEvent = target
        ..selectedEvents = const <EventModel>[]
        ..pendingTitleSearchText = null;
      return _finish(
        state,
        session,
        VoiceConversationResult(
          action: VoiceConversationAction.confirmConvertToPersonal,
          inputText: input,
          targetEvent: target,
        ),
      );
    }

    final multiTargets = _resolveExplicitFollowUpTargets(
      editTargetText ?? text,
      state,
    );
    if (_isModificationIntent(text, route: route) && multiTargets.length > 1) {
      state
        ..visibleEvents = multiTargets
        ..selectedEvents = multiTargets
        ..focusedEvent = null
        ..pendingDelete = null
        ..pendingConvert = null
        ..pendingTitleSearchText = null;
      return _finish(
        state,
        session,
        VoiceConversationResult(
          action: VoiceConversationAction.none,
          inputText: input,
          visibleEvents: multiTargets,
          selectedEvents: multiTargets,
          assistantMessage:
              '${multiTargets.length}개의 일정을 선택했어요. 무엇을 바꿀지 이어서 말해 주세요.',
        ),
      );
    }

    final criticalValue = _criticalValueFromText(text);
    if (criticalValue != null) {
      // 이미 '중요 표시' 의도가 확정됐으므로 route.intent(add 오분류 가능성,
      // 예: '표시'의 '시'가 시간 표현으로 오매칭)와 무관하게 대상을 찾는다.
      final target = _resolveFollowUpTarget(
        text,
        state,
        editTargetText: editTargetText,
      );
      if (target == null) {
        state.pendingTitleSearchText = null;
        return _finish(
          state,
          session,
          VoiceConversationResult(
            action: VoiceConversationAction.none,
            inputText: input,
            assistantMessage: state.visibleEvents.isEmpty
                ? '먼저 일정을 조회해 주세요.'
                : '변경할 일정을 찾지 못했어요. 몇 번째 일정인지 다시 말해 주세요.',
          ),
        );
      }
      state
        ..focusedEvent = target
        ..selectedEvents = const <EventModel>[]
        ..pendingDelete = null
        ..pendingConvert = null;
      state.pendingTitleSearchText = null;
      final criticalChange =
          criticalValue ? 'is_critical_true' : 'is_critical_false';
      final hasAdditionalChanges = _hasMeaningfulRequestedChange(
        route: route,
        excluding: <String>{criticalChange},
      );
      if (hasAdditionalChanges) {
        final locationText = _isLocationIntent(text, route: route)
            ? (route.requestedFieldValues['location'] ?? _extractLocationText(text))
            : null;
        final draftEvent = _draftEventForRequestedChanges(
          target,
          text,
          route: route,
          locationText: locationText,
        );
        return _finish(
          state,
          session,
          VoiceConversationResult(
            action: VoiceConversationAction.openEditScreen,
            inputText: input,
            targetEvent: target,
            draftEvent: draftEvent,
            locationText: locationText,
            criticalValue: criticalValue,
            selectedEvents: <EventModel>[target],
            requiresEditScreenNavigation: true,
            assistantMessage: '"${target.title}" 일정의 변경 내용을 편집 화면에 함께 넣어둘게요.',
          ),
        );
      }
      return _finish(
        state,
        session,
        VoiceConversationResult(
          action: VoiceConversationAction.confirmedEdit,
          inputText: input,
          targetEvent: target,
          criticalValue: criticalValue,
          assistantMessage: strongAlarmCommandPattern.hasMatch(text)
              ? (criticalValue ? '강한 알람으로 설정했어요.' : '강한 알람을 해제했어요.')
              : criticalValue
              ? '"${target.title}" 일정을 중요한 일정으로 표시할게요.'
              : '"${target.title}" 일정을 중요한 일정으로 표시하지 않을게요.',
        ),
      );
    }

    // isLocationIntent이 확정된 흐름은 locationText가 들어가므로 위 critical
    // 분기와 동일한 폴백(openEditScreen)을 사용한다. 명시적 분기 없음.

    if (_isLocationIntent(text, route: route)) {
      final ambiguous =
          _resolveAmbiguousTimeTargets(editTargetText ?? text, state);
      if (ambiguous.length > 1) {
        state
          ..visibleEvents = ambiguous
          ..focusedEvent = null
          ..pendingDelete = null
          ..pendingConvert = null
          ..pendingTitleSearchText = null;
        return _finish(
          state,
          session,
          VoiceConversationResult(
            action: VoiceConversationAction.showEvents,
            inputText: input,
            visibleEvents: ambiguous,
            selectedEvents: const <EventModel>[],
            assistantMessage: '같은 시간대 일정이 여러 개예요. 몇 번째 일정인지 골라서 다시 말해 주세요.',
          ),
        );
      }
      // 이미 '장소 변경' 의도가 확정됐으므로 route.intent와 무관하게 대상을 찾는다.
      final target = _resolveFollowUpTarget(
        text,
        state,
        editTargetText: editTargetText,
      );
      final locationText =
          route.requestedFieldValues['location'] ?? _extractLocationText(text);
      if (target != null && locationText != null) {
        state
          ..focusedEvent = target
          ..selectedEvents = const <EventModel>[];
        state.pendingTitleSearchText = null;
        final hasAdditionalChanges = _hasMeaningfulRequestedChange(
          route: route,
          excluding: const <String>{'location'},
        );
        if (hasAdditionalChanges) {
          final draftEvent = _draftEventForRequestedChanges(
            target,
            text,
            route: route,
            locationText: locationText,
          );
          return _finish(
            state,
            session,
            VoiceConversationResult(
              action: VoiceConversationAction.openEditScreen,
              inputText: input,
              targetEvent: target,
              draftEvent: draftEvent,
              locationText: locationText,
              selectedEvents: <EventModel>[target],
              requiresEditScreenNavigation: true,
              assistantMessage: '"${target.title}" 일정의 변경 내용을 편집 화면에 함께 넣어둘게요.',
            ),
          );
        }
        return _finish(
          state,
          session,
          VoiceConversationResult(
            action: VoiceConversationAction.confirmedEdit,
            inputText: input,
            targetEvent: target,
            locationText: locationText,
            assistantMessage:
                '"${target.title}" 일정의 장소를 "$locationText"(으)로 변경할게요.',
          ),
        );
      }
      if (target == null) {
        state.pendingTitleSearchText = null;
        return _finish(
          state,
          session,
          VoiceConversationResult(
            action: VoiceConversationAction.none,
            inputText: input,
            assistantMessage: state.visibleEvents.isEmpty
                ? '먼저 일정을 조회해 주세요.'
                : '변경할 일정을 찾지 못했어요. 몇 번째 일정인지 다시 말해 주세요.',
          ),
        );
      }
    }

    if (_isDeleteIntent(text, route: route)) {
      final ambiguous = _resolveAmbiguousTimeTargets(text, state);
      if (ambiguous.length > 1) {
        state
          ..visibleEvents = ambiguous
          ..focusedEvent = null
          ..pendingDelete = null
          ..pendingConvert = null
          ..pendingTitleSearchText = null;
        return _finish(
          state,
          session,
          VoiceConversationResult(
            action: VoiceConversationAction.showEvents,
            inputText: input,
            visibleEvents: ambiguous,
            selectedEvents: const <EventModel>[],
            assistantMessage: '같은 시간대 일정이 여러 개예요. 삭제할 일정을 번호로 다시 말해 주세요.',
          ),
        );
      }
      // 이미 '삭제' 의도가 확정됐으므로 route.intent와 무관하게 대상을 찾는다.
      var target = _resolveFollowUpTarget(text, state);
      // 선행 조회 없이 "10월 26일부터 시작하는 단기렌트 일정 삭제해 줘"처럼
      // 날짜·제목을 직접 말한 경우, 그 범위에서 후보를 찾아 바로 확인 단계로
      // 진입한다(후보가 여러 개면 번호 선택을 요청).
      if (target == null) {
        // "그 일정 삭제해 줘"처럼 지시어만 온 경우: 조회 결과가 여러 개면
        // 전체 후보 폴백 대신 번호 선택을 요청한다(수정 의도 분기와 동일 가드).
        if (_isFocusedEventReference(text) &&
            state.focusedEvent == null &&
            state.visibleEvents.length > 1) {
          state.pendingTitleSearchText = null;
          return _finish(
            state,
            session,
            VoiceConversationResult(
              action: VoiceConversationAction.none,
              inputText: input,
              visibleEvents: state.visibleEvents,
              selectedEvents: const <EventModel>[],
              assistantMessage: '여러 일정이 보여요. 몇 번째 일정인지 번호로 말해 주세요.',
            ),
          );
        }
        // 지시어만 있고 포커스 대상이 없으면, 직전에 언급한 제목으로
        // 재검색한다(1개면 바로 확인 단계, 여러 개면 번호 선택 요청).
        final mentionedMatches = _matchesFromLastMentionedTitle(text, state);
        if (mentionedMatches.length == 1) {
          target = mentionedMatches.single;
        } else if (mentionedMatches.length > 1) {
          state
            ..visibleEvents = mentionedMatches
            ..focusedEvent = null
            ..pendingDelete = null
            ..pendingConvert = null
            ..pendingTitleSearchText = null;
          return _finish(
            state,
            session,
            VoiceConversationResult(
              action: VoiceConversationAction.showEvents,
              inputText: input,
              visibleEvents: mentionedMatches,
              selectedEvents: const <EventModel>[],
              assistantMessage:
                  '아까 언급한 제목의 일정이 ${mentionedMatches.length}개 있어요. '
                  '삭제할 일정을 번호로 말해 주세요.',
            ),
          );
        }
        if (target == null) {
          final matched = _eventsMatchingRequestContext(text, state);
          if (matched.length == 1) {
            target = matched.single;
          } else if (matched.length > 1) {
            state
              ..visibleEvents = matched
              ..focusedEvent = null
              ..pendingDelete = null
              ..pendingConvert = null
              ..pendingTitleSearchText = null;
            return _finish(
              state,
              session,
              VoiceConversationResult(
                action: VoiceConversationAction.showEvents,
                inputText: input,
                visibleEvents: matched,
                selectedEvents: const <EventModel>[],
                assistantMessage:
                    '해당 조건의 일정이 ${matched.length}개 있어요. 삭제할 일정을 번호로 말해 주세요.',
              ),
            );
          }
        }
      }
      if (target != null) {
        final pending = VoiceConversationDeleteAction(
          event: target,
          requestText: text,
          occurrenceDate: _resolveOccurrenceDateForDelete(target, text, state),
        );
        state
          ..focusedEvent = target
          ..pendingDelete = pending
          ..pendingConvert = null
          ..selectedEvents = const <EventModel>[]
          ..pendingTitleSearchText = null;
        return _finish(
          state,
          session,
          VoiceConversationResult(
            action: VoiceConversationAction.confirmDelete,
            inputText: input,
            targetEvent: target,
            pendingDelete: pending,
            requiresDeleteConfirmation: true,
          ),
        );
      }
      state.pendingTitleSearchText = null;
    }

    final range =
        _guideSavedDateQuery(text) ?? _parseDateRangeWithContext(text, state);
    if (range == null && _isQueryIntent(text, route: route)) {
      // "그 주", "그날" 같은 맥락 의존 표현인데 참고할 직전 조회가 없으면
      // 엉뚱한 날짜로 해석하지 않고 날짜를 다시 묻는다.
      if (_hasContextualDateReference(text)) {
        state.pendingTitleSearchText = null;
        return _finish(
          state,
          session,
          VoiceConversationResult(
            action: VoiceConversationAction.none,
            inputText: input,
            assistantMessage: '어느 날짜인지 잘 모르겠어요. 조회할 날짜를 말해 주세요.',
          ),
        );
      }
    }
    if (range != null && _isQueryIntent(text, route: route)) {
      final matched = state.events
          .map((event) => _visibleEventInRange(event, range, state.events))
          .whereType<EventModel>()
          .toList(growable: false);
      _sortEvents(matched);
      state
        ..visibleEvents = matched
        ..focusedEvent = matched.length == 1 ? matched.first : null
        ..selectedEvents = const <EventModel>[]
        ..pendingDelete = null
        ..pendingConvert = null
        ..pendingTitleSearchText = null
        ..lastQueryRange = range;
      return _finish(
        state,
        session,
        VoiceConversationResult(
          action: VoiceConversationAction.showEvents,
          inputText: input,
          queryRange: range,
          visibleEvents: matched,
          selectedEvents: const <EventModel>[],
          targetEvent: state.focusedEvent,
          isAvailabilityCheck: _isAvailabilityIntent(text),
        ),
      );
    }

    final followUp = _resolveFollowUpTarget(
      text,
      state,
      route: route,
      editTargetText: editTargetText,
    );
    if (followUp != null) {
      state
        ..focusedEvent = followUp
        ..selectedEvents = const <EventModel>[];
      // 수정 의도(날짜/시간 이동 등 location·critical·delete 외)가 있으면
      // 편집 화면으로 넘겨 GPT 파이프라인이 처리하게 한다.
      if (_isModificationIntent(text, route: route)) {
        final draftEvent = _draftEventForRequestedChanges(
          followUp,
          text,
          route: route,
        );
        state.pendingTitleSearchText = null;
        final autoApply = _isPureDateTimeAutoApply(
          target: followUp,
          state: state,
          route: route,
          draftEvent: draftEvent,
          locationText: null,
          criticalValue: null,
          rawText: input,
        );
        if (autoApply && draftEvent != null && draftEvent.startAt != null) {
          return _finish(
            state,
            session,
            VoiceConversationResult(
              action: VoiceConversationAction.confirmedEdit,
              inputText: input,
              targetEvent: followUp,
              draftEvent: draftEvent,
              selectedEvents: <EventModel>[followUp],
              canAutoApplyDateChange: true,
              assistantMessage: _dateEditAutoApplyMessage(
                followUp,
                planflowLocal(draftEvent.startAt!),
              ),
            ),
          );
        }
        return _finish(
          state,
          session,
          VoiceConversationResult(
            action: VoiceConversationAction.openEditScreen,
            inputText: input,
            targetEvent: followUp,
            draftEvent: draftEvent,
            selectedEvents: <EventModel>[followUp],
            requiresEditScreenNavigation: true,
            assistantMessage: '"${followUp.title}" 일정을 편집 화면에서 바꿔 드릴게요.',
          ),
        );
      }
      state.pendingTitleSearchText = null;
      return _finish(
        state,
        session,
        VoiceConversationResult(
          action: VoiceConversationAction.none,
          inputText: input,
          targetEvent: followUp,
          selectedEvents: <EventModel>[followUp],
        ),
      );
    }

    final duplicateEditTitles = _exactClockEditTitleMatches(
      text,
      state,
      route: route,
      editTargetText: editTargetText,
    );
    if (duplicateEditTitles.length > 1) {
      state
        ..visibleEvents = duplicateEditTitles
        ..selectedEvents = const <EventModel>[]
        ..focusedEvent = null
        ..pendingTitleSearchText = null;
      return _finish(
        state,
        session,
        VoiceConversationResult(
          action: VoiceConversationAction.none,
          inputText: input,
          visibleEvents: duplicateEditTitles,
          selectedEvents: const <EventModel>[],
          assistantMessage: '같은 제목의 일정이 여러 개예요. 몇 번째 일정인지 말해 주세요.',
        ),
      );
    }

    if (_isModificationIntent(text, route: route) &&
        _isFocusedEventReference(editTargetText ?? text) &&
        state.focusedEvent == null &&
        state.visibleEvents.length > 1) {
      state.pendingTitleSearchText = null;
      return _finish(
        state,
        session,
        VoiceConversationResult(
          action: VoiceConversationAction.none,
          inputText: input,
          visibleEvents: state.visibleEvents,
          selectedEvents: const <EventModel>[],
          assistantMessage: '여러 일정이 보여요. 몇 번째 일정인지 말해 주세요.',
        ),
      );
    }

    // 지시어("아까 그 일정", "아까 말한 일정" 등)만 있고 포커스 대상이
    // 없을 때, 직전에 언급한 제목으로 재검색하는 공통 폴백(수정·조회).
    // 남용 방지: 지시어 표현이 있을 때만 폴백한다.
    if (_isFocusedEventReference(editTargetText ?? text) &&
        state.focusedEvent == null &&
        state.visibleEvents.length != 1) {
      final mentionedMatches =
          _matchesFromLastMentionedTitle(editTargetText ?? text, state);
      if (mentionedMatches.length == 1) {
        final mentionedTarget = mentionedMatches.single;
        state
          ..focusedEvent = mentionedTarget
          ..selectedEvents = const <EventModel>[]
          ..pendingTitleSearchText = null;
        if (_isModificationIntent(text, route: route)) {
          final draftEvent = _draftEventForRequestedChanges(
            mentionedTarget,
            text,
            route: route,
          );
          final autoApply = _isPureDateTimeAutoApply(
            target: mentionedTarget,
            state: state,
            route: route,
            draftEvent: draftEvent,
            locationText: null,
            criticalValue: null,
            rawText: input,
          );
          if (autoApply && draftEvent != null && draftEvent.startAt != null) {
            return _finish(
              state,
              session,
              VoiceConversationResult(
                action: VoiceConversationAction.confirmedEdit,
                inputText: input,
                targetEvent: mentionedTarget,
                draftEvent: draftEvent,
                selectedEvents: <EventModel>[mentionedTarget],
                canAutoApplyDateChange: true,
                assistantMessage: _dateEditAutoApplyMessage(
                  mentionedTarget,
                  planflowLocal(draftEvent.startAt!),
                ),
              ),
            );
          }
          return _finish(
            state,
            session,
            VoiceConversationResult(
              action: VoiceConversationAction.openEditScreen,
              inputText: input,
              targetEvent: mentionedTarget,
              draftEvent: draftEvent,
              selectedEvents: <EventModel>[mentionedTarget],
              requiresEditScreenNavigation: true,
              assistantMessage:
                  '"${mentionedTarget.title}" 일정을 편집 화면에서 바꿔 드릴게요.',
            ),
          );
        }
        return _finish(
          state,
          session,
          VoiceConversationResult(
            action: VoiceConversationAction.showEvents,
            inputText: input,
            visibleEvents: <EventModel>[mentionedTarget],
            selectedEvents: const <EventModel>[],
            targetEvent: mentionedTarget,
            assistantMessage: '"${mentionedTarget.title}" 일정이에요.',
          ),
        );
      }
      if (mentionedMatches.length > 1) {
        state
          ..visibleEvents = mentionedMatches
          ..focusedEvent = null
          ..pendingDelete = null
          ..pendingConvert = null
          ..pendingTitleSearchText = null;
        return _finish(
          state,
          session,
          VoiceConversationResult(
            action: VoiceConversationAction.showEvents,
            inputText: input,
            visibleEvents: mentionedMatches,
            selectedEvents: const <EventModel>[],
            assistantMessage: '아까 언급한 제목의 일정이 ${mentionedMatches.length}개 있어요. '
                '몇 번째 일정인지 말해 주세요.',
          ),
        );
      }
    }

    final titleSearch = _searchEventsByTitleOrPeople(text, state, route: route);
    if (titleSearch.inRangeMatches.isNotEmpty) {
      final matched = titleSearch.inRangeMatches;
      // banned-ok: 'Token'은 제목 검색용 단어 토큰이지 시크릿이 아님(오탐)
      final searchTokens = _queryTokensForTitleSearch(text);
      state
        ..visibleEvents = matched
        ..focusedEvent = matched.length == 1 ? matched.first : null
        ..selectedEvents = const <EventModel>[]
        ..pendingDelete = null
        ..pendingConvert = null
        ..pendingTitleSearchText = null
        ..lastQueryRange = null
        ..lastMentionedTitle = searchTokens.isEmpty
            ? state.lastMentionedTitle
            : searchTokens.join(' ');
      return _finish(
        state,
        session,
        VoiceConversationResult(
          action: VoiceConversationAction.showEvents,
          inputText: input,
          visibleEvents: matched,
          selectedEvents: const <EventModel>[],
          targetEvent: state.focusedEvent,
        ),
      );
    }

    if (titleSearch.hasOutOfRangeMatches) {
      state.pendingTitleSearchText = text;
      return _finish(
        state,
        session,
        VoiceConversationResult(
          action: VoiceConversationAction.none,
          inputText: input,
          assistantMessage: '기본 검색 기간에는 없어요. 기간을 넓혀 찾아볼까요?',
        ),
      );
    }

    if (route.intent == VoiceCommandRouteIntent.add ||
        _hasCreateEventKeywords(text)) {
      final draftTitle = route.targetText.trim().isNotEmpty
          ? route.targetText.trim()
          : route.cleanedText.trim();
      final now = planflowLocal((_now ?? planflowNow)());
      final range = VoiceDateRangeParser.parse(text, now: now);
      final startAt = _defaultDraftStartAt(range?.start, now);
      // Date-range parsing uses a half-open [start, end) boundary for
      // single-day queries (e.g. 9월 12일 -> 9/12 00:00..9/13 00:00).
      // That boundary must never become the event's actual end time. Only
      // explicit multi-day input may use the parsed range end for creation.
      final endAt = range?.isMultiDay == true
          ? range!.lastCalendarDay ?? range.end
          : startAt.add(const Duration(hours: 1));
      final draft = EventModel(
        id: '',
        userId: '',
        title: draftTitle.isEmpty ? input : draftTitle,
        startAt: startAt,
        endAt: endAt,
        createdAt: now,
      );
      state.pendingTitleSearchText = null;
      return _finish(
        state,
        session,
        VoiceConversationResult(
          action: VoiceConversationAction.createEvent,
          inputText: input,
          draftEvent: draft,
          assistantMessage: '일정을 만들어 드릴까요? 편집 화면에서 확인 후 저장하세요.',
        ),
      );
    }

    return _finish(
      state,
      session,
      VoiceConversationResult(
        action: VoiceConversationAction.none,
        inputText: input,
        selectedEvents: state.selectedEvents.length > 1
            ? state.selectedEvents
            : const <EventModel>[],
      ),
    );
  }

  static const _createEventKeywords = [
    '만들어',
    '만들어줘',
    '추가해',
    '추가해줘',
    '등록해',
    '등록해줘',
    '새 일정',
    '일정 만들어',
    '일정 추가',
    '일정 등록',
    '일정 만들',
    '일정 새로',
  ];

  bool _hasCreateEventKeywords(String text) {
    final lower = text.replaceAll(' ', '');
    return _createEventKeywords.any(
      (kw) => lower.contains(kw.replaceAll(' ', '')),
    );
  }

  _VoiceConversationState get _state {
    final existing = _states[this];
    if (existing != null) {
      return existing;
    }
    final created = _VoiceConversationState.fromEvents(_initialEvents);
    _states[this] = created;
    return created;
  }

  VoiceConversationResult _finish(
    _VoiceConversationState state,
    VoiceConversationSession? externalSession,
    VoiceConversationResult result,
  ) {
    final guide = guideSnapshot?.call();
    final visible = guide != null &&
            guide.isInProgress &&
            result.action == VoiceConversationAction.showEvents
        ? GuideResultOrder.bind(guide: guide, results: result.visibleEvents)
            .ordered
        : result.visibleEvents;
    if (result.action == VoiceConversationAction.showEvents) {
      state.visibleEvents = visible;
    }
    final nextSession = state.toSession();
    if (externalSession == null) {
      _states[this] = state;
    }
    return VoiceConversationResult(
      action: result.action,
      inputText: result.inputText,
      queryRange: result.queryRange,
      visibleEvents: visible,
      selectedEvents: result.selectedEvents,
      targetEvent: result.targetEvent,
      draftEvent: result.draftEvent,
      locationText: result.locationText,
      criticalValue: result.criticalValue,
      pendingDelete: result.pendingDelete,
      deleteConfirmed: result.deleteConfirmed,
      deleteCanceled: result.deleteCanceled,
      isAvailabilityCheck: result.isAvailabilityCheck,
      requiresEditScreenNavigation: result.requiresEditScreenNavigation,
      requiresDeleteConfirmation: result.requiresDeleteConfirmation,
      canAutoApplyDateChange: result.canAutoApplyDateChange,
      session: nextSession,
      assistantMessage: result._assistantMessage,
    );
  }

  VoiceConversationDateRange? _guideSavedDateQuery(String text) {
    final guide = guideSnapshot?.call();
    final savedDate = guide?.savedLocalDate;
    if (guide == null ||
        guide.run != GuideRun.active ||
        guide.sessionId == null ||
        guide.createdEventId?.isNotEmpty != true ||
        savedDate == null ||
        (guide.step != GuideStep.queryMic &&
            guide.step != GuideStep.querySpeech &&
            guide.step != GuideStep.queryResults)) {
      return null;
    }
    // The guide names the saved month/day without a year. Keep that exact
    // prompt bound to the saved day, including when tomorrow is next year.
    final match =
        RegExp(r'^(\d{1,2})월(\d{1,2})일일정보여줘[.!?]?$').firstMatch(_compact(text));
    final date = savedDate.isUtc ? planflowLocal(savedDate) : savedDate;
    if (match == null ||
        int.parse(match.group(1)!) != date.month ||
        int.parse(match.group(2)!) != date.day) {
      return null;
    }
    return VoiceConversationDateRange(
      start: DateTime(date.year, date.month, date.day),
      end: DateTime(date.year, date.month, date.day + 1),
    );
  }

  VoiceConversationDateRange? _parseDateRange(String text) {
    final parsed = VoiceDateRangeParser.parse(
      text,
      now: (_now ?? planflowNow)(),
    );
    if (parsed == null) {
      return null;
    }
    return VoiceConversationDateRange(
      start: parsed.start,
      end: parsed.end,
      isMultiDay: parsed.isMultiDay,
    );
  }

  /// 날짜 파서는 stateless를 유지하고, 맥락 폴백만 컨트롤러에서 한다:
  /// 직전 조회 범위([_VoiceConversationState.lastQueryRange])가 있을 때
  /// "그 주"/"같은 주"는 그 범위 전체를, "그날"/"당일"은 그 범위가 단일일일
  /// 때만 그 하루를 가리킨다. 명시적 날짜가 있으면 항상 파서가 우선한다.
  ///
  /// 추가로 "그다음주"는 stateless 파서가 항상 오늘+2주로 고정해버려서
  /// (P1 버그) "그다음주"를 반복 발화해도 같은 주로 멈춘다. 직전 조회 범위가
  /// 7일짜리 주 범위일 때는 그 다음 주로 정채어서 "다음주"→"그다음주"→
  /// "그다음주" 가 매번 +7일씩 전진하도록 한다. 텍스트에 명시적 날짜(예:
  /// "3월 5일 그다음주")가 끼면 standalone "그다음주" 파싱 결과와 어긋나므로
  /// 그때는 명시적 날짜가 우선한다(원래 파서 결과를 그대로 반환).
  VoiceConversationDateRange? _parseDateRangeWithContext(
    String text,
    _VoiceConversationState state,
  ) {
    final compact = _compact(text);
    final direct = _parseDateRange(text);
    if (direct != null) {
      if (compact.contains('그다음주')) {
        final stateless = _parseDateRange('그다음주');
        final hasExplicitDate = stateless == null ||
            direct.start != stateless.start ||
            direct.end != stateless.end ||
            direct.isMultiDay != stateless.isMultiDay;
        if (!hasExplicitDate) {
          final context = state.lastQueryRange;
          if (context != null &&
              context.isMultiDay &&
              _isSevenDayWeekRange(context)) {
            return VoiceConversationDateRange(
              start: DateTime(
                context.start.year,
                context.start.month,
                context.start.day + 7,
              ),
              end: DateTime(
                context.end.year,
                context.end.month,
                context.end.day + 7,
              ),
              isMultiDay: true,
            );
          }
        }
      }
      return direct;
    }
    final context = state.lastQueryRange;
    if (context == null) {
      return null;
    }
    // '그다음주'는 파서가 "2주 뒤"로 이미 처리하므로('그주'와 부분일치하지
    // 않음) 여기 정규식에 걸리지 않는다.
    if (compact.contains('그주') || compact.contains('같은주')) {
      return context;
    }
    if ((compact.contains('그날') || compact.contains('당일')) &&
        context.isSingleDay) {
      return context;
    }
    return null;
  }

  /// 7일짜리 주간 범위인지(예: 다음주 7/6~7/13) 판정한다. _parseDateRangeWithContext의
  /// "그다음주" 체이닝 가드에 사용한다 — 7일 단일이 아닌 단일일/멀티데이 범위를
  /// 체이닝에 쓰면 잘못된 만큼 이동한다.
  bool _isSevenDayWeekRange(VoiceConversationDateRange range) {
    return range.end.difference(range.start).inDays == 7;
  }

  /// "그 주", "그날", "당일", "같은 주"처럼 직전 조회 맥락 없이는 해석할 수
  /// 없는 날짜 표현인지 판별한다(가이드 응답용).
  bool _hasContextualDateReference(String text) {
    final compact = _compact(text);
    return compact.contains('그주') ||
        compact.contains('같은주') ||
        compact.contains('그날') ||
        compact.contains('당일');
  }

  DateTime _defaultDraftStartAt(DateTime? candidate, DateTime now) {
    final date = candidate ?? now;
    if (candidate == null ||
        (candidate.hour == 0 &&
            candidate.minute == 0 &&
            candidate.second == 0 &&
            candidate.millisecond == 0 &&
            candidate.microsecond == 0)) {
      return DateTime(date.year, date.month, date.day, 9);
    }
    return candidate;
  }

  /// 조회 범위(P4)에 대해 이벤트가 "보여져야 하는" 실제 [EventModel]을
  /// 반환한다(보이지 않으면 null).
  ///
  /// 반복일정(`recurrenceRule`이 있는 이벤트)은 anchor(`startAt`) 하나만
  /// 보고 판정하면 안 된다 — anchor가 범위보다 과거여도 반복 회차가 범위
  /// 안에 있을 수 있다(원 버그). [lib/core/recurrence_expansion.dart]의
  /// `expandRecurringEvent`로 회차를 전개해 범위 안에 매칭되는 **실제
  /// occurrence**(anchor 복사본이 아니라 매칭된 회차의 startAt/endAt을
  /// 가진 EventModel)를 반환한다.
  ///
  /// (정정, HIGH 리뷰 반영) 과거에는 여기서 anchor 객체를 그대로 반환했으나,
  /// 그 결과 AI대화 카드가 사용자가 조회한 날짜가 아니라 anchor의 원래
  /// 날짜를 표시하고, 후속 편집 시 `_inferRequestedStartLocal`이 anchor
  /// 날짜를 기준으로 시간만 바꾸는 오류가 있었다. occurrence 복사본도
  /// anchor와 동일한 `id`를 공유하므로(`_copyEventWithTime` 참고),
  /// occurrence를 반환해도 이후 편집/삭제(`_draftEventForRequestedChanges`,
  /// `pendingDelete` 등)는 여전히 같은 `id`(=반복 시리즈 전체)를 타겟팅한다
  /// — 이 동작(순번 편집이 시리즈 전체를 가리킴)은 이 fix 이전부터 있던
  /// 설계이며 occurrence 단위 override 메커니즘이 없는 한 바뀌지 않는다.
  EventModel? _visibleEventInRange(
    EventModel event,
    VoiceConversationDateRange range,
    List<EventModel> allEvents,
  ) {
    final rule = event.recurrenceRule;
    if (rule != null && rule.trim().isNotEmpty) {
      return _matchingRecurringOccurrence(event, range, allEvents);
    }
    return _eventIntersectsRange(event, range) ? event : null;
  }

  /// [event](반복 규칙이 있는 anchor)가 [range] 안에 실제로 표시 가능한
  /// 회차가 있으면 그 회차(occurrence)를 반환한다(없으면 null). 회차 전개는
  /// 이 컨트롤러의 기존 `_eventIntersectsRange`(timestamp 기반) 판정을
  /// 그대로 주입해 쓴다(유틸 기본 판정으로 대체하지 않는다 — P4 지시사항).
  ///
  /// [allEvents]에 해당 anchor의 override(단일 회차 예외, `parentEventId`
  /// + `overriddenOccurrenceDate`)가 있으면 (P5) 유틸의
  /// `hideOverriddenRecurringOccurrences`로 그 회차를 결과에서 숨긴다 —
  /// `calendar_screen.dart`와 동일한 동작. 여러 회차가 범위 안에 매칭되면
  /// (override로 숨겨지지 않은) 첫 회차를 반환한다.
  /// 반복 일정 삭제 발화에서 사용자가 지칭한 회차의 local-day를 추론한다.
  ///
  /// 발화에서 날짜 범위를 파싱해(`_parseDateRange`) [target]의 반복 회차를
  /// `expandRecurringEvent`로 전개한 뒤, 범위와 매칭되는 첫 회차의 startAt
  /// local-day를 반환한다. 반복 일정이 아니거나(range 없음/매칭 회차 없음)
  /// 추론에 실패하면 null — UI는 이 경우 시리즈 전체 삭제로 폴백한다.
  DateTime? _resolveOccurrenceDateForDelete(
    EventModel target,
    String text,
    _VoiceConversationState state,
  ) {
    final rule = target.recurrenceRule;
    if (rule == null || rule.trim().isEmpty) {
      return null;
    }
    final range = _parseDateRangeWithContext(text, state);
    if (range == null) {
      return null;
    }
    final occurrences = expandRecurringEvent(
      event: target,
      rangeStart: range.start,
      rangeEnd: range.end,
      includeOccurrence: (occurrence, rangeStart, rangeEnd) =>
          _eventIntersectsRange(occurrence, range),
    );
    if (occurrences.isEmpty) {
      return null;
    }
    final startAt = occurrences.first.startAt;
    if (startAt == null) {
      return null;
    }
    return DateTime(startAt.year, startAt.month, startAt.day);
  }

  EventModel? _matchingRecurringOccurrence(
    EventModel event,
    VoiceConversationDateRange range,
    List<EventModel> allEvents,
  ) {
    final occurrences = expandRecurringEvent(
      event: event,
      rangeStart: range.start,
      rangeEnd: range.end,
      includeOccurrence: (occurrence, rangeStart, rangeEnd) =>
          _eventIntersectsRange(occurrence, range),
    );
    if (occurrences.isEmpty) {
      return null;
    }

    final overridesForEvent = allEvents
        .where(
          (candidate) =>
              candidate.parentEventId == event.id &&
              candidate.overriddenOccurrenceDate != null,
        )
        .toList(growable: false);
    if (overridesForEvent.isEmpty) {
      return occurrences.first;
    }

    final visible = hideOverriddenRecurringOccurrences(<EventModel>[
      ...occurrences,
      ...overridesForEvent,
    ]);
    for (final occurrence in occurrences) {
      if (visible.contains(occurrence)) {
        return occurrence;
      }
    }
    return null;
  }

  bool _eventIntersectsRange(
    EventModel event,
    VoiceConversationDateRange range,
  ) {
    final startAt = event.startAt;
    if (startAt == null) {
      return false;
    }
    final localStart = planflowLocal(startAt);
    final localEnd =
        event.endAt == null ? localStart : planflowLocal(event.endAt!);
    if (localEnd.isAtSameMomentAs(localStart)) {
      return !localStart.isBefore(range.start) &&
          localStart.isBefore(range.end);
    }
    return localStart.isBefore(range.end) && localEnd.isAfter(range.start);
  }

  bool _isQueryIntent(String text, {VoiceCommandRouteResult? route}) {
    final resolvedRoute = route ?? _router.route(text);
    return resolvedRoute.intent == VoiceCommandRouteIntent.query ||
        _isAvailabilityIntent(text) ||
        (text.contains('일정') &&
            (text.contains('보여') ||
                text.contains('알려') ||
                text.contains('확인') ||
                text.contains('조회') ||
                text.contains('찾아')));
  }

  bool _isAvailabilityIntent(String text) {
    return text.contains('비어') ||
        text.contains('비었') ||
        text.contains('없어') ||
        text.contains('있어?');
  }

  bool _isConvertToPersonalIntent(
    String text, {
    VoiceCommandRouteResult? route,
  }) {
    final resolvedRoute = route ?? _router.route(text);
    if (resolvedRoute.requestedChanges.contains('convert_to_personal')) {
      return true;
    }
    return RegExp(
      r'(개인\s*일정|내\s*일정)\s*(?:으로|로)\s*(?:바꿔|변경|옮겨|전환|돌려|이동)',
    ).hasMatch(text);
  }

  bool _isLocationIntent(String text, {VoiceCommandRouteResult? route}) {
    final resolvedRoute = route ?? _router.route(text);
    return resolvedRoute.requestedChanges.contains('location') ||
        (text.contains('장소') || text.contains('위치')) &&
            (text.contains('추가') ||
                text.contains('변경') ||
                text.contains('수정') ||
                text.contains('바꿔') ||
                text.contains('고쳐') ||
                text.contains('설정') ||
                text.contains('넣어'));
  }

  bool? _criticalValueFromText(String text) {
    if (_isCriticalFalseCommand(text)) {
      return false;
    }
    if (_isCriticalTrueCommand(text)) {
      return true;
    }
    return null;
  }

  bool _isCriticalFalseCommand(String text) {
    return isVoiceAlarmOffCommand(text);
  }

  bool _isCriticalTrueCommand(String text) {
    return strongAlarmCommandPattern.hasMatch(text) || RegExp(
      r'(중요하게\s*표시|'
      r'중요한\s*일정|중요\s*일정|중요\s*표시|'
      r'중요한\s*알림|중요\s*알림|중요한\s*알람|중요\s*알람|긴급|급한|critical)',
    ).hasMatch(text);
  }

  // "10월 26일부터 시작하는 단기렌트 일정 삭제해 줘"처럼 명령 안에 날짜·제목이
  // 함께 들어온 경우, 선행 조회 없이 후보 좁히기에 쓴다.
  List<EventModel> _eventsMatchingRequestContext(
    String text,
    _VoiceConversationState state,
  ) {
    final range = _parseDateRangeWithContext(text, state);
    if (range != null) {
      // 삭제 발화에서 직접 날짜를 말했다면 그 범위가 이후 맥락의 기준이 된다.
      state.lastQueryRange = range;
    }
    var candidates = state.events
        .map(
          (event) => range == null
              ? event
              : _visibleEventInRange(event, range, state.events),
        )
        .whereType<EventModel>()
        .toList(growable: false);
    if (candidates.isEmpty) {
      return const <EventModel>[];
    }
    final keyword = _extractTitleKeyword(text);
    if (keyword != null) {
      final byTitle = candidates
          .where((event) => event.title.contains(keyword))
          .toList(growable: false);
      if (byTitle.isNotEmpty) {
        candidates = byTitle;
      }
    }
    _sortEvents(candidates);
    return candidates;
  }

  String? _extractTitleKeyword(String text) {
    var cleaned = text.replaceAll(RegExp(r'\s+'), ' ');
    cleaned = cleaned.replaceAll(
      RegExp(
          r'(?:(\d{4})\s*년\s*)?(\d{1,2})\s*월\s*(\d{1,2})\s*일?\s*(부터|까지|에서)?'),
      ' ',
    );
    const stopWords = <String>[
      '삭제', '지워', '없애', '취소', '해줘', '해 줘', '주세요',
      '일정', '시작하는', '시작한', '다시', '먼저', '보여', '줘', '모두', '전부',
      '그리고', '그담', '그다음',
      // 맥락 지시어: 직전 조회 범위를 가리키는 표현은 키워드가 아니다.
      '그 주에서', '그주에서', '그 주에', '그주에',
      '같은 주', '같은주', '그 주', '그주', '그 주간', '그주간',
      '그 날', '그날', '당일', '아까', '방금',
    ];
    for (final word in stopWords) {
      cleaned = cleaned.replaceAll(word, ' ');
    }
    cleaned = cleaned.trim();
    // 키워드 끝에 붙은 조사·보조사 제거("단기렌트만" → "단기렌트").
    while (cleaned.isNotEmpty) {
      final stripped = cleaned.replaceAll(RegExp(r'(만|에서|에)$'), '').trim();
      if (stripped == cleaned) {
        break;
      }
      cleaned = stripped;
    }
    return cleaned.length >= 2 ? cleaned : null;
  }

  bool _isDeleteIntent(String text, {VoiceCommandRouteResult? route}) {
    final resolvedRoute = route ?? _router.route(text);
    return resolvedRoute.intent == VoiceCommandRouteIntent.delete ||
        text.contains('삭제') ||
        text.contains('지워') ||
        text.contains('취소') ||
        text.contains('없애');
  }

  static const _affirmativeReplies = {
    '응',
    '어',
    '네',
    '예',
    '그래',
    '그래요',
    '맞아',
    '맞아요',
    '좋아',
    '좋아요',
    '확인',
    '오케이',
    '응그래',
    '네맞아요',
  };

  static const _deleteConfirmationReplies = {
    '삭제해',
    '삭제해줘',
    '삭제해주세요',
    '지워',
    '지워줘',
    '지워주세요',
    '없애',
    '없애줘',
    '없애주세요',
  };

  static const _convertConfirmationReplies = {
    '옮겨줘',
    '옮겨주세요',
    '바꿔줘',
    '바꿔주세요',
    '개인일정으로해줘',
    '개인일정으로해주세요',
    '개인일정으로옮겨줘',
    '개인일정으로바꿔줘',
  };

  static final _confirmationSeparators = RegExp(r'[\s\p{P}]+', unicode: true);
  static final _confirmationRejection = RegExp(
    r'아니|아냐|말고|하지마|지마(?:요|세요|줘|주세요)?$|지말아|'
    r'취소|그만|됐어|싫|보류|놔둬|냅둬|괜찮아',
  );
  static final _confirmationNegation = RegExp(
    r'(?:^| )안(?:$| |지워|지우|삭제|해|옮겨|옮기|바꿔|바꾸|없애|전환)',
  );

  bool _isConfirmationRejection(String text) =>
      _confirmationRejection.hasMatch(
        text.replaceAll(_confirmationSeparators, ''),
      ) ||
      _confirmationNegation.hasMatch(
        text.replaceAll(_confirmationSeparators, ' ').trim(),
      );

  bool _isAmbiguousDeleteReply(String text) {
    final reply = text.replaceAll(_confirmationSeparators, '');
    return reply == '어' ||
        reply == '어음' ||
        ((text.contains('?') || text.contains('？')) &&
            _isConfirmationReply(text, _deleteConfirmationReplies));
  }

  bool _isConfirmationReply(String text, Set<String> actionReplies) {
    final reply = text.replaceAll(_confirmationSeparators, '');
    return _affirmativeReplies.contains(reply) ||
        actionReplies.contains(reply) ||
        _affirmativeReplies.any(
          (affirmative) => actionReplies.any(
            (action) => reply == '$affirmative$action',
          ),
        );
  }

  bool _isDifferentConfirmationCommand(
    String text,
    VoiceCommandRouteResult route,
    _VoiceConversationState state,
    Set<String> actionReplies,
  ) {
    if (_parseOrdinalIndex(text) != null ||
        _parseDateRangeWithContext(text, state) != null ||
        _parseTimeReference(text) != null) {
      return true;
    }
    // The general router also sees bare replies like "옮겨줘" as edits.
    if (_isConfirmationReply(text, actionReplies)) return false;

    // Resolving with a query default distinguishes explicit creation from
    // the add fallback used for unrecognized utterances.
    final isExplicitAdd = route.intent == VoiceCommandRouteIntent.add &&
        _router.resolveIntent(
              route.cleanedText,
              context: VoiceTextCleanupContext.query,
            ) ==
            VoiceCommandRouteIntent.add;
    return _isQueryIntent(text, route: route) ||
        _isModificationIntent(text, route: route) ||
        _isDeleteIntent(text, route: route) ||
        isExplicitAdd ||
        _hasCreateEventKeywords(text) ||
        _resolveFollowUpTarget(
              text,
              state,
              route: route,
              editTargetText: _editTargetText(text, route),
            ) !=
            null;
  }

  /// A submitted transcript can start with the previous delete request.
  /// Strip that prefix only when the remaining reply explicitly confirms it.
  String normalizePendingDeleteReply(String text) =>
      _normalizePendingDeleteReply(text, pendingDelete);

  String _normalizePendingDeleteReply(
    String text,
    VoiceConversationDeleteAction? pending,
  ) {
    final trimmed = text.trim();
    final pendingRequest = pending?.requestText;
    if (pendingRequest == null ||
        _isConfirmationRejection(trimmed) ||
        _isConfirmationReply(trimmed, _deleteConfirmationReplies)) {
      return trimmed;
    }

    final prefix = _compact(pendingRequest);
    if (prefix.isEmpty || !_compact(trimmed).startsWith(prefix)) return trimmed;
    var end = 0;
    var matched = 0;
    while (matched < prefix.length) {
      if (trimmed[end++].trim().isNotEmpty) matched++;
    }
    final suffix = trimmed.substring(end);
    final reply = suffix.trim();
    return suffix.startsWith(_confirmationSeparators) &&
            !_isAmbiguousDeleteReply(reply) &&
            _isConfirmationReply(reply, _deleteConfirmationReplies)
        ? reply
        : trimmed;
  }

  String? _editTargetText(String text, VoiceCommandRouteResult route) {
    if (route.intent != VoiceCommandRouteIntent.edit) return null;
    if (_isConvertToPersonalIntent(text, route: route) ||
        _isLocationIntent(text, route: route) ||
        route.requestedChanges.length != 1 ||
        !route.requestedChanges.contains('start_at')) {
      return null;
    }
    if (koreanClockTimeParts(text).length == 1 &&
        route.changeText.trim().isEmpty &&
        koreanClockEditDestinationText(text, allowImplicit: true) == null) {
      // An unsplit clock may be the destination; never use it as a target.
      return '';
    }
    return koreanClockEditTargetText(
      text,
      routedTargetText:
          route.changeText.trim().isEmpty ? null : route.targetText,
    );
  }

  List<EventModel> _exactClockEditTitleMatches(
    String text,
    _VoiceConversationState state, {
    VoiceCommandRouteResult? route,
    String? editTargetText,
  }) {
    if (route?.intent != VoiceCommandRouteIntent.edit ||
        editTargetText == null) {
      return const <EventModel>[];
    }
    // Calling without the router fallback verifies a clock destination was
    // actually removed, rather than merely receiving a routed target string.
    final extracted = koreanClockEditTargetText(text);
    if (extracted == text || extracted != editTargetText) {
      return const <EventModel>[];
    }
    return state.visibleEvents
        .where((event) => _matchesSourceTitle(extracted, event.title))
        .toList(growable: false);
  }

  bool _matchesSourceTitle(String source, String title) {
    final normalized = source.trim().replaceAll(RegExp(r'\s+'), ' ');
    final name = title.trim().replaceAll(RegExp(r'\s+'), ' ');
    if (name.isEmpty) return false;
    return RegExp(
      r'^(?:(?:오늘|내일|모레|글피)\s*)?'
      r'(?:(?:오전|오후|아침|낮|점심|저녁|밤|새벽)?\s*\d{1,2}\s*시(?:\s*\d{1,2}\s*분)?\s*)?'
      '${RegExp.escape(name)}'
      r'(?:을|를|은|는|이|가)?\s*$',
    ).hasMatch(normalized);
  }

  EventModel? _resolveFollowUpTarget(
    String text,
    _VoiceConversationState state, {
    VoiceCommandRouteResult? route,
    String? editTargetText,
  }) {
    final target = _resolveFollowUpTargetUnchecked(
      text,
      state,
      route: route,
      editTargetText: editTargetText,
    );
    if (target == null ||
        editTargetText == null ||
        route == null ||
        utteranceHasExplicitEndOrDurationCue(text)) {
      return target;
    }
    return _sourceMatchesAutoEditTarget(text, route, target, state)
        ? target
        : null;
  }

  bool _sourceMatchesAutoEditTarget(
    String text,
    VoiceCommandRouteResult route,
    EventModel target,
    _VoiceConversationState state,
  ) {
    final normalizedText = text.trim().replaceAll(RegExp(r'\s+'), ' ');
    final clockDestination = koreanClockEditDestinationText(
      normalizedText,
      allowImplicit: true,
    );
    String? sourceText;
    if (clockDestination != null) {
      sourceText = normalizedText.substring(
        0,
        normalizedText.length - clockDestination.length,
      );
    } else {
      final change = route.changeText.trim().replaceAll(RegExp(r'\s+'), ' ');
      final changeOffset = normalizedText.lastIndexOf(change);
      final reference = target.startAt == null
          ? planflowLocal((_now ?? planflowNow)())
          : planflowLocal(target.startAt!);
      if (change.isNotEmpty &&
          changeOffset > 0 &&
          (koreanClockTimeParts(change).length == 1 ||
              (koreanClockTimeParts(change).isEmpty &&
                  (_parseDateRange(change) != null ||
                      koreanExplicitRelativeDayOffset(change) != null ||
                      koreanRelativeWeekMonthDate(change, reference) !=
                          null)))) {
        sourceText = normalizedText.substring(0, changeOffset);
      }
    }
    if (sourceText == null) {
      // Do not guess which clock describes the target when splitting failed.
      return koreanClockTimeParts(normalizedText).isEmpty &&
          !koreanMidnightDisplayPattern.hasMatch(normalizedText);
    }
    // Like 밤 12시, this display reference does not prove the source day
    // for an automatic edit. Lookup and deletion still recognize it.
    if (koreanMidnightDisplayPattern.hasMatch(sourceText)) return false;
    final start = target.startAt;
    final sourceRange = _parseDateRangeWithContext(sourceText, state);
    if (sourceRange != null &&
        (start == null ||
            planflowLocal(start).isBefore(sourceRange.start) ||
            !planflowLocal(start).isBefore(sourceRange.end))) {
      return false;
    }
    // Reject a short title embedded within a longer spoken title;
    // incomplete STT of a longer candidate remains eligible for matching.
    final title = target.title.trim();
    if (!title.contains(RegExp(r'\s+')) &&
        !_isFocusedEventReference(sourceText) &&
        _parseOrdinalIndex(sourceText) == null) {
      final spoken = sourceText
          .trim()
          .replaceFirst(RegExp(r'^(?:오늘|내일|모레|글피)\s*'), '')
          .replaceFirst(
              RegExp(
                  r'^(?:오전|오후|아침|낮|점심|저녁|밤|새벽)?\s*\d{1,2}\s*시(?:\s*\d{1,2}\s*분)?\s*'),
              '')
          .replaceFirst(RegExp(r'(?:을|를|은|는|이|가)\s*$'), '')
          .trim();
      final spokenTitle = spoken.replaceFirst(RegExp(r'\s+(?:일정|약속|스케줄)$'), '');
      if (spoken != title &&
          spokenTitle != title &&
          spokenTitle.contains(title) &&
          title.isNotEmpty) {
        return false;
      }
    }
    final sourceClocks = koreanClockTimeParts(sourceText).toList();
    if (sourceClocks.isEmpty) return true;
    if (sourceClocks.length != 1 || start == null) return false;
    final localStart = planflowLocal(start);
    final sourceClock = _inferLastTimeCandidate(
      sourceText,
      originalHour: localStart.hour,
    );
    // Midnight at the end of a day is ambiguous without rollover resolution.
    if (sourceClock == null ||
        sourceClock.isEndOfDay ||
        sourceClock.hour != localStart.hour ||
        sourceClock.minute != localStart.minute) {
      return false;
    }
    return true;
  }

  EventModel? _resolveFollowUpTargetUnchecked(
    String text,
    _VoiceConversationState state, {
    VoiceCommandRouteResult? route,
    String? editTargetText,
  }) {
    final targetText = editTargetText ?? text;
    if (state.selectedEvents.length > 1) {
      final selectedOrdinal = _parseOrdinalIndex(targetText);
      if (selectedOrdinal != null &&
          selectedOrdinal >= 0 &&
          selectedOrdinal < state.selectedEvents.length) {
        return state.selectedEvents[selectedOrdinal];
      }
      if (_isFocusedEventReference(targetText)) {
        return state.focusedEvent;
      }
    }

    final ordinalIndex = _parseOrdinalIndex(targetText);
    if (ordinalIndex != null) {
      final pool = state.visibleEvents.isNotEmpty
          ? state.visibleEvents
          : (List<EventModel>.from(state.events)
            ..sort(
              (a, b) => (a.startAt ?? DateTime.now()).compareTo(
                b.startAt ?? DateTime.now(),
              ),
            ));
      if (ordinalIndex >= 0 && ordinalIndex < pool.length) {
        return pool[ordinalIndex];
      }
    }

    if (_isFocusedEventReference(targetText)) {
      if (state.focusedEvent != null) {
        return state.focusedEvent;
      }
      return state.visibleEvents.length == 1 ? state.visibleEvents.first : null;
    }

    // 새 일정 생성 의도가 명확하면(route.intent == add) 시간 매칭조차
    // 기존 일정 오인 편집으로 이어질 수 있다(예: "오늘 오후2시에 ~ 일정
    // 생성해줘"가 우연히 같은 시각의 기존 일정과 매칭). 명확한 생성 의도에서는
    // 이 추론을 건너뛴다.
    if (route?.intent == VoiceCommandRouteIntent.add) {
      return null;
    }

    final fullTitleMatches = _exactClockEditTitleMatches(
      text,
      state,
      route: route,
      editTargetText: editTargetText,
    );
    if (fullTitleMatches.length == 1) return fullTitleMatches.single;
    if (fullTitleMatches.length > 1) return null;

    // 조회 결과 안에서 사용자가 일정 제목 전체를 말했으면 한 단어 제목도
    // 안전하게 선택한다. 같은 제목이 둘 이상이면 자동 수정하지 않는다.
    final compactInput = _compact(targetText);
    final exactTitleMatches = state.visibleEvents.where((event) {
      final title = _compact(event.title);
      return title.isNotEmpty &&
          !event.title.trim().contains(RegExp(r'\s+')) &&
          compactInput.contains(title);
    }).toList(growable: false);
    if (exactTitleMatches.length == 1) {
      return exactTitleMatches.single;
    }

    // 수정 명령은 제목/참석자 토큰으로도 기존 일정을 찾는다. 다만 한 단어
    // 부분 일치로 임의 수정하는 회귀를 막기 위해, 두 토큰 이상이 단 하나의
    // 일정에 일치할 때만 대상 추론을 허용한다.
    if (_isModificationIntent(text, route: route)) {
      final routedTarget = route?.targetText.trim();
      final queryTokens = _queryTokensForTitleSearch(
        editTargetText ??
            (routedTarget == null || routedTarget.isEmpty
                ? text
                : routedTarget),
      );
      if (queryTokens.length >= 2) {
        final pool =
            state.visibleEvents.isNotEmpty ? state.visibleEvents : state.events;
        final matches = pool
            .where((event) => _eventMatchesTitleOrPeople(event, queryTokens))
            .toList(growable: false);
        if (matches.length == 1) {
          return matches.single;
        }
      }
    }

    // 제목 부분일치 추론은 쓰지 않는다. 기존 일정 변경은 사용자가 명시적으로
    // "몇 시 일정을 이걸로 바꿔줘"처럼 시간을 짚어 말하거나(아래 시간 매칭),
    // 조회 후 "몇 번째 일정"처럼 순번으로 지정하는 방식으로만 이뤄져야 한다.
    // 실증: "모란역으로 가기 일정생성해줘"의 "가기"가 과거 조회 결과에 남아있던
    // 제목 "가기" 일정과 부분일치해, 관련 없는 그 일정을 임의로 편집해버렸다.
    // After title matching fails, a time can identify a date/time edit
    // only when the source has no unmatched title.
    if (editTargetText != null && !isGenericKoreanClockEditSource(targetText)) {
      return null;
    }
    final time = _parseTimeReference(targetText);
    if (time != null) {
      final matches = _matchVisibleEventsByTime(time, state.visibleEvents);
      if (matches.length == 1) {
        return matches.single;
      }
    }

    return null;
  }

  /// 지시어("아까 그 일정", "그거" 등)만 말했는데 포커스 대상이 없을 때,
  /// 직전에 언급된 제목([_VoiceConversationState.lastMentionedTitle])으로
  /// 이벤트 제목을 재검색한다. 남용 방지를 위해 지시어 표현이 있을 때만
  /// 폴백하며, 대상이 이미 확정되는 경로(포커스 존재 · 후보 1개)는
  /// 건드리지 않고 빈 목록을 반환한다.
  List<EventModel> _matchesFromLastMentionedTitle(
    String text,
    _VoiceConversationState state,
  ) {
    if (!_isFocusedEventReference(text)) {
      return const <EventModel>[];
    }
    if (state.focusedEvent != null || state.visibleEvents.length == 1) {
      return const <EventModel>[];
    }
    final mentioned = state.lastMentionedTitle?.trim();
    if (mentioned == null || mentioned.isEmpty) {
      return const <EventModel>[];
    }
    // banned-ok: 'Token'은 제목 검색용 단어 토큰이지 시크릿이 아님(오탐)
    final tokens = _queryTokensForTitleSearch(mentioned);
    if (tokens.isEmpty) {
      return const <EventModel>[];
    }
    final result = state.events
        .where((event) => _eventMatchesTitleOrPeople(event, tokens))
        .toList(growable: false);
    return result;
  }

  _VoiceConversationTitleSearch _searchEventsByTitleOrPeople(
    String text,
    _VoiceConversationState state, {
    VoiceCommandRouteResult? route,
    DateTime? windowStart,
    DateTime? windowEnd,
  }) {
    if (!_isQueryIntent(text, route: route)) {
      return const _VoiceConversationTitleSearch();
    }
    final queryTokens = _queryTokensForTitleSearch(text);
    if (queryTokens.isEmpty) {
      return const _VoiceConversationTitleSearch();
    }

    final localNow = planflowLocal((_now ?? planflowNow)());
    final resolvedWindowStart = windowStart ?? _addMonthsClamped(localNow, -1);
    final resolvedWindowEnd = windowEnd ??
        _addMonthsClamped(localNow, 1).add(const Duration(days: 1));

    final allMatches = state.events
        .where((event) => _eventMatchesTitleOrPeople(event, queryTokens))
        .toList(growable: false);
    final inRange = allMatches.where((event) {
      final startAt = event.startAt;
      if (startAt == null) {
        return false;
      }
      final localStart = planflowLocal(startAt);
      return !localStart.isBefore(resolvedWindowStart) &&
          localStart.isBefore(resolvedWindowEnd);
    }).toList(growable: false);
    _sortEvents(inRange);
    return _VoiceConversationTitleSearch(
      inRangeMatches: inRange,
      hasOutOfRangeMatches: allMatches.length > inRange.length,
    );
  }

  List<String> _queryTokensForTitleSearch(String text) {
    return text
        .replaceAll(RegExp(r'\d+\s*(?:번째|번\s*째|번)'), ' ')
        .replaceAll(
          RegExp(
            r'(일정|스케줄|시작\s*시간|시간|시각)(?:을|를|은|는|이|가)?|'
            r'(찾아|검색|보여|보여줘|알려|확인|조회|해줘|줘|있어|있나|있니|전체|전부|다|모두)',
          ),
          ' ',
        )
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim()
        .split(RegExp(r'\s+'))
        .map(_normalizeTitleSearchToken)
        .where((token) => !_isDateReferenceToken(token))
        .where((token) => token.length >= 2)
        .toList(growable: false);
  }

  String _normalizeTitleSearchToken(String token) {
    var value = _compact(token);
    value = value.replaceAll(RegExp(r'(이라고|라고|이라는|라는|이란|란)$'), '');
    value = value.replaceAll(RegExp(r'라$'), '');
    return value;
  }

  bool _isTitleSearchExpansionFollowUp(String text) {
    final normalized = _compact(text);
    return normalized.contains('과거') ||
        normalized.contains('미래') ||
        normalized.contains('이전') ||
        normalized.contains('다음') ||
        normalized.contains('앞으로') ||
        normalized.contains('뒤로') ||
        normalized.contains('양쪽') ||
        normalized.contains('둘다') ||
        normalized.contains('둘다') ||
        normalized.contains('개월') ||
        normalized.contains('달') ||
        normalized.contains('넓혀') ||
        normalized.contains('확장');
  }

  bool _hasExpansionDirection(String text) {
    final normalized = _compact(text);
    return normalized.contains('과거') ||
        normalized.contains('미래') ||
        normalized.contains('이전') ||
        normalized.contains('다음') ||
        normalized.contains('앞으로') ||
        normalized.contains('뒤로') ||
        normalized.contains('양쪽') ||
        normalized.contains('둘다');
  }

  int? _extractExpansionMonths(String text) {
    final normalized = _compact(text);
    final match = RegExp(r'(\d{1,2})\s*(?:개월|달)').firstMatch(normalized);
    if (match == null) {
      return null;
    }
    final months = int.tryParse(match.group(1)!);
    if (months == null || months <= 0) {
      return null;
    }
    return months;
  }

  _VoiceConversationTitleSearchExpansion? _parseTitleSearchExpansion(
    String text,
  ) {
    final normalized = _compact(text);
    final months = _extractExpansionMonths(normalized);
    if (months == null) {
      return null;
    }
    var includePast = false;
    var includeFuture = false;
    if (normalized.contains('과거') ||
        normalized.contains('이전') ||
        normalized.contains('뒤로')) {
      includePast = true;
    }
    if (normalized.contains('미래') ||
        normalized.contains('다음') ||
        normalized.contains('앞으로')) {
      includeFuture = true;
    }
    if (normalized.contains('양쪽') ||
        normalized.contains('둘다') ||
        normalized.contains('둘다') ||
        normalized.contains('전후')) {
      includePast = true;
      includeFuture = true;
    }
    if (!includePast && !includeFuture) {
      return null;
    }
    return _VoiceConversationTitleSearchExpansion(
      includePast: includePast,
      includeFuture: includeFuture,
      months: months,
    );
  }

  bool _eventMatchesTitleOrPeople(EventModel event, List<String> queryTokens) {
    final haystack = <String>[
      event.title,
      ...event.participants,
      ...event.targets,
    ].map(_compact).join(' ');
    return queryTokens.every(haystack.contains);
  }

  bool _isDateReferenceToken(String token) {
    return token == '오늘' ||
        token == '내일' ||
        token == '모레' ||
        token == '어제' ||
        RegExp(r'^\d{1,2}월\d{1,2}일$').hasMatch(token) ||
        RegExp(r'^\d{1,2}일$').hasMatch(token);
  }

  List<EventModel> _resolveExplicitFollowUpTargets(
    String text,
    _VoiceConversationState state,
  ) {
    final ordinalIndices = _parseExplicitOrdinalIndices(text);
    if (ordinalIndices.length <= 1) {
      return const <EventModel>[];
    }
    final selected = <EventModel>[];
    final seen = <String>{};
    for (final ordinalIndex in ordinalIndices) {
      if (ordinalIndex < 0 || ordinalIndex >= state.visibleEvents.length) {
        continue;
      }
      final event = state.visibleEvents[ordinalIndex];
      if (seen.add(event.id)) {
        selected.add(event);
      }
    }
    return selected.length > 1 ? selected : const <EventModel>[];
  }

  bool _isModificationIntent(String text, {VoiceCommandRouteResult? route}) {
    final resolvedRoute = route ?? _router.route(text);
    return resolvedRoute.intent == VoiceCommandRouteIntent.edit ||
        resolvedRoute.requestedChanges.isNotEmpty ||
        text.contains('바꿔') ||
        text.contains('변경') ||
        text.contains('수정') ||
        text.contains('고쳐') ||
        text.contains('맞춰') ||
        text.contains('조정') ||
        text.contains('옮겨');
  }

  /// [VoiceCommandPipeline]은 "바꿔줘" 같은 변경 동사를 시간 변경의
  /// 후보로도 분류한다. 실제 시각/날짜 단서 없이 장소만 바꾸는 발화까지
  /// 복합 편집으로 승격하지 않도록, start_at은 구체적인 시간 이동 단서가
  /// 있을 때만 추가 변경으로 간주한다.
  bool _hasMeaningfulRequestedChange({
    required VoiceCommandRouteResult route,
    required Set<String> excluding,
  }) {
    return route.requestedChanges.any((change) {
      if (excluding.contains(change)) {
        return false;
      }
      if (change == 'start_at') {
        final changeText = route.changeText.trim();
        return changeText.isNotEmpty &&
            (_hasExplicitDateOrTimeCue(changeText) ||
                _hasRelativeDateShiftCue(changeText));
      }
      return true;
    });
  }

  EventModel? _draftEventForRequestedStart(
    EventModel event,
    String text, {
    VoiceCommandRouteResult? route,
  }) {
    final resolvedRoute = route ?? _router.route(text);
    // "매주 금요일마다 반복으로 바꿔줘"처럼 반복설정 변경 의도가 감지되면,
    // 신규 생성 경로(GptService().parseSchedule)와 동일한 결정적 로컬 파서로
    // RRULE을 계산해둔다. 시간 변경이 없어도(반복만 바뀌는 경우) 이 draft가
    // 만들어져야 하므로 아래 게이트/분기 각각에 반영한다.
    final requestsRecurrenceChange = resolvedRoute.requestedChanges.contains(
      'recurrence_rule',
    );
    final requestedRecurrenceRule = requestsRecurrenceChange
        ? GptService().localRecurrenceRuleFromRawText(text)
        : null;

    if (!resolvedRoute.requestedChanges.contains('start_at') &&
        !_hasRelativeDateShiftCue(text) &&
        !_hasExplicitDateOrTimeCue(text) &&
        requestedRecurrenceRule == null) {
      return null;
    }

    final requestedStartLocal = _inferRequestedStartLocal(
      event,
      text,
      route: resolvedRoute,
    );
    if (requestedStartLocal != null) {
      // draft은 원본 일정의 모든 메타데이터(useStrongAlarm, overriddenOccurrenceDate,
      // deletedOccurrenceDates, groupEventId 등)를 보존해야 한다. 필드를 수동으로
      // 나열하면 신규 필드 추가 시 누락 회귀가 생기므로 copyWith로만 파생한다.
      return event.copyWith(
        startAt: planflowLocalDateTimeToUtc(requestedStartLocal),
        endAt: planflowLocalDateTimeToUtc(
          requestedStartLocal.add(const Duration(hours: 1)),
        ),
        recurrenceRule: requestedRecurrenceRule ?? event.recurrenceRule,
      );
    }

    final shiftDays = _relativeDateShiftDays(text);
    if (shiftDays == null || event.startAt == null) {
      // 시간 이동 없이 반복설정만 바뀌는 경우("매주 금요일마다 반복으로
      // 바꿔줘"): 시작 시각은 그대로 두고 recurrenceRule만 교체한 draft를
      // 만든다.
      if (requestedRecurrenceRule != null) {
        return event.copyWith(recurrenceRule: requestedRecurrenceRule);
      }
      return null;
    }

    final shiftedStart = planflowLocal(
      event.startAt!,
    ).add(Duration(days: shiftDays));
    // 날짜 단독 이동도 시작 단독 변경과 같은 규칙을 적용한다. 원본 종료를 일
    // 단위로 끌고 가면 오래된 1박2일 종료가 재현되므로, 새 시작 기준 1시간
    // 기본 길이로 재계산한다.
    final shiftedEnd = shiftedStart.add(const Duration(hours: 1));

    // 위 분기와 동일하게 copyWith로 파생해 메타데이터 플래그를 모두 보존한다.
    return event.copyWith(
      startAt: planflowLocalDateTimeToUtc(shiftedStart),
      endAt: planflowLocalDateTimeToUtc(shiftedEnd),
      recurrenceRule: requestedRecurrenceRule ?? event.recurrenceRule,
    );
  }

  EventModel? _draftEventForRequestedChanges(
    EventModel event,
    String text, {
    VoiceCommandRouteResult? route,
    String? locationText,
  }) {
    final resolvedRoute = route ?? _router.route(text);
    if (hasAmbiguousKoreanClockEditDestination(text) ||
        hasInvalidKoreanClockEditDestination(
          text,
          routedChangeText: resolvedRoute.changeText,
          allowImplicit: true,
        )) {
      return null;
    }
    var draft = _draftEventForRequestedStart(event, text, route: resolvedRoute);
    var hasChange = draft != null;
    draft ??= event;

    final requestedLocation =
        (locationText ?? resolvedRoute.requestedFieldValues['location'])?.trim();
    if (resolvedRoute.requestedChanges.contains('location') &&
        requestedLocation != null &&
        requestedLocation.isNotEmpty) {
      draft = draft.copyWith(
        location: requestedLocation,
        clearLocationLat: true,
        clearLocationLng: true,
      );
      hasChange = true;
    }
    final requestedTitle = resolvedRoute.requestedFieldValues['title'];
    if (requestedTitle != null && requestedTitle.isNotEmpty) {
      draft = draft.copyWith(title: requestedTitle);
      hasChange = true;
    }

    final criticalValue = _criticalValueFromText(text);
    if (criticalValue != null) {
      draft = strongAlarmCommandPattern.hasMatch(text)
          ? draft.copyWith(
              isCritical: criticalValue ? true : draft.isCritical,
              useStrongAlarm: criticalValue,
            )
          : draft.copyWith(isCritical: criticalValue);
      hasChange = true;
    }
    return hasChange ? draft : null;
  }

  /// Returns true when the requested edit is a pure date/time [start_at]
  /// change for a uniquely-resolved, nonrecurring target that has no
  /// known external-calendar link at this layer. Group-shared linkage is
  /// not visible to the controller; UI must independently fail closed.
  bool _isPureDateTimeAutoApply({
    required EventModel target,
    required _VoiceConversationState state,
    required VoiceCommandRouteResult route,
    required EventModel? draftEvent,
    required String? locationText,
    required bool? criticalValue,
    String? rawText,
  }) {
    if (locationText != null) return false;
    if (rawText != null &&
        !_sourceMatchesAutoEditTarget(rawText, route, target, state)) {
      return false;
    }
    // 발화에 종료/구간/기간/종일/N박 의도가 있으면 시작 단독 자동 저장에서 제외한다.
    if (utteranceHasExplicitEndOrDurationCue(rawText)) return false;
    if (criticalValue != null) return false;
    final changes = route.requestedChanges;
    if (changes.length != 1 || !changes.contains('start_at')) return false;
    final rule = target.recurrenceRule;
    if (rule != null && rule.trim().isNotEmpty) return false;
    final externalId = target.externalId;
    final externalCalendarId = target.externalCalendarId;
    if (externalId != null && externalId.isNotEmpty) return false;
    if (externalCalendarId != null && externalCalendarId.isNotEmpty) {
      return false;
    }
    if (draftEvent == null) return false;
    final newStart = draftEvent.startAt;
    final oldStart = target.startAt;
    if (newStart == null || oldStart == null) return false;
    final newLocal = planflowLocal(newStart);
    final oldLocal = planflowLocal(oldStart);
    if (newLocal.year == oldLocal.year &&
        newLocal.month == oldLocal.month &&
        newLocal.day == oldLocal.day &&
        newLocal.hour == oldLocal.hour &&
        newLocal.minute == oldLocal.minute) {
      return false;
    }
    return true;
  }

  /// Builds the user-facing assistant message for the confirmed date edit.
  /// [oldStart] is the original local start; [newStart] is the draft's local
  /// start. Both must be non-null when called from the auto-apply path.
  String _dateEditAutoApplyMessage(EventModel target, DateTime newStart) {
    final local = planflowLocal(newStart);
    final weekday = switch (local.weekday) {
      DateTime.monday => '월',
      DateTime.tuesday => '화',
      DateTime.wednesday => '수',
      DateTime.thursday => '목',
      DateTime.friday => '금',
      DateTime.saturday => '토',
      _ => '일',
    };
    return '"${target.title}" 일정을 '
        '${local.year}년 ${local.month}월 ${local.day}일 ($weekday) '
        '${local.hour}시${local.minute == 0 ? '' : ' ${local.minute}분'}로 변경할게요.';
  }

  DateTime? _inferRequestedStartLocal(
    EventModel event,
    String text, {
    VoiceCommandRouteResult? route,
  }) {
    if (route?.intent == VoiceCommandRouteIntent.edit &&
        hasAmbiguousKoreanClockEditDestination(text)) {
      return null;
    }
    final changeText = route?.changeText.trim();
    final sourceText =
        changeText == null || changeText.isEmpty ? text : changeText;
    final originalStartLocal =
        event.startAt == null ? planflowNow() : planflowLocal(event.startAt!);
    final currentLocalNow = planflowLocal((_now ?? planflowNow)());
    var timeCandidate = _inferLastTimeCandidate(
      sourceText,
      originalHour: originalStartLocal.hour,
    );
    var dateSourceText = sourceText;
    if (route?.intent == VoiceCommandRouteIntent.edit) {
      // A routed fragment can omit the period or date of the destination.
      final destination = koreanClockEditDestinationText(text);
      if (destination != null) {
        timeCandidate = _inferLastTimeCandidate(
          destination,
          originalHour: originalStartLocal.hour,
        );
        if (timeCandidate != null &&
            (hasKoreanCalendarDateCue(destination) ||
                koreanExplicitRelativeDayOffset(destination) != null ||
                koreanRelativeWeekMonthDate(destination, originalStartLocal) !=
                    null)) {
          dateSourceText = destination;
        }
      }
    }
    final rollsToNextDay = timeCandidate?.isEndOfDay ?? false;
    final parsingReferenceLocal = _hasExplicitCalendarDateCue(dateSourceText) ||
            (rollsToNextDay && hasKoreanCalendarDateCue(dateSourceText))
        ? currentLocalNow
        : originalStartLocal;
    final relativeDays = koreanExplicitRelativeDayOffset(dateSourceText);
    final longRelativeDate =
        koreanRelativeWeekMonthDate(dateSourceText, originalStartLocal);
    final dateCandidate = relativeDays == null && longRelativeDate == null
        ? _inferLastDateCandidate(
            dateSourceText,
            parsingReferenceLocal,
            dateOnly: rollsToNextDay,
          )
        : relativeDays == null
            ? longRelativeDate
            : originalStartLocal.add(
                Duration(days: relativeDays),
              );
    if (dateCandidate == null && timeCandidate == null) {
      return null;
    }

    // A time-only edit stays on the existing event's day. Midnight rolls
    // forward from that day or from the explicitly requested calendar date.
    final baseDate = dateCandidate ?? originalStartLocal;
    return DateTime(
      baseDate.year,
      baseDate.month,
      baseDate.day + (rollsToNextDay ? 1 : 0),
      timeCandidate?.hour ?? originalStartLocal.hour,
      timeCandidate?.minute ?? originalStartLocal.minute,
    );
  }

  bool _hasExplicitCalendarDateCue(String text) {
    final normalized = _compact(text);
    return RegExp(
          r'(?:\d{4}\s*년\s*)?\d{1,2}\s*월\s*\d{1,2}\s*일',
        ).hasMatch(normalized) ||
        RegExp(r'(?<!\d)\d{1,2}\s*일(?!\s*(?:뒤|후|전|앞))(?:로|에|부터|까지)?')
            .hasMatch(normalized);
  }

  DateTime? _inferLastDateCandidate(
    String text,
    DateTime referenceLocal, {
    bool dateOnly = false,
  }) {
    final dateMatches = RegExp(
      r'((?:그\s*)?다음\s*날(?:로|에|으로)?|(?:하루|이틀|삼일|\d+\s*일)\s*(?:뒤|후)(?:로|에|으로)?|(?:하루|이틀|삼일|\d+\s*일)\s*(?:전|앞)(?:으로|로|에)?|(?:이번|다음|다다음)\s*주\s*)?[월화수목금토일]요일|오늘|내일\s*모레|내일|모레|글피|'
      '(?:(?:지난|$koreanCalendarYearPattern)\\s*)?'
      r'\d{1,2}\s*월\s*\d{1,2}\s*일|(?<!\d)\d{1,2}\s*일(?:로|에|부터|까지)?|매월\s*(?:첫\s*번째|첫째|두\s*번째|둘째|세\s*번째|셋째|네\s*번째|넷째|마지막)\s*[월화수목금토일]\s*요일|매월\s*\d{1,2}\s*일',
    ).allMatches(text).toList(growable: false);
    if (dateMatches.isEmpty) {
      return null;
    }
    final match = dateMatches.last;
    final snippet = text.substring(
      match.start,
      // The caller separately applies the day offset for midnight.
      dateOnly ? match.end : (match.end + 20).clamp(0, text.length),
    );
    return GptService(
      now: () => referenceLocal,
    ).inferStartAtFromRawText(snippet);
  }

  KoreanClockTime? _inferLastTimeCandidate(
    String text, {
    required int originalHour,
  }) {
    final parts = koreanClockTimeParts(text).lastOrNull;
    if (parts == null) return null;

    final hour = parts.hour;
    final keepMorning = parts.period == null &&
        originalHour < 12 &&
        hour != null &&
        hour >= 7 &&
        hour <= 11;
    return resolveKoreanClockTime(
      period: parts.period,
      hour: hour,
      minute: parts.minute,
      unmarkedPmDefault: !keepMorning,
    );
  }

  bool _hasRelativeDateShiftCue(String text) {
    final normalized = _compact(text);
    return RegExp(r'(?:그)?다음날(?:로|에|으로)?').hasMatch(normalized) ||
        RegExp(r'(?:하루|이틀|삼일|\d+일)(?:뒤|후)(?:로|에|으로)?').hasMatch(normalized) ||
        RegExp(r'(?:하루|이틀|삼일|\d+일)(?:전|앞)(?:으로|로|에)?').hasMatch(normalized) ||
        normalized.contains('미뤄') ||
        normalized.contains('밀어') ||
        normalized.contains('연기') ||
        normalized.contains('앞당겨') ||
        normalized.contains('당겨');
  }

  bool _hasExplicitDateOrTimeCue(String text) {
    return RegExp(
          r'(?:\d{4}\s*년\s*)?\d{1,2}\s*월\s*\d{1,2}\s*일',
        ).hasMatch(text) ||
        RegExp(r'(?<!\d)\d{1,2}\s*일(?:로|에|부터|까지)?').hasMatch(text) ||
        koreanClockTimeParts(text).isNotEmpty;
  }

  int? _relativeDateShiftDays(String text) {
    final normalized = _compact(text);
    if (normalized.isEmpty) {
      return null;
    }

    // Relative week moves are anchored to the selected event occurrence.
    // Check before generic '미뤄/연기' one-day fallback.
    if (RegExp(r'(?:그)?다다음주').hasMatch(normalized)) {
      return 14;
    }
    if (RegExp(r'(?:그)?다음주').hasMatch(normalized)) {
      return 7;
    }

    final explicitForward = RegExp(
      r'(\d+)일(?:뒤|후)(?:로|에|으로)?',
    ).firstMatch(normalized);
    if (explicitForward != null) {
      return int.tryParse(explicitForward.group(1) ?? '');
    }

    final explicitBackward = RegExp(
      r'(\d+)일(?:전|앞)(?:으로|로|에)?',
    ).firstMatch(normalized);
    if (explicitBackward != null) {
      final parsed = int.tryParse(explicitBackward.group(1) ?? '');
      return parsed == null ? null : -parsed;
    }

    if (RegExp(r'(?:그)?다음날(?:로|에|으로)?').hasMatch(normalized) ||
        RegExp(r'하루(?:뒤|후)(?:로|에|으로)?').hasMatch(normalized) ||
        normalized.contains('미뤄') ||
        normalized.contains('밀어') ||
        normalized.contains('연기')) {
      return 1;
    }

    if (RegExp(r'(?:하루|이틀|삼일)(?:전|앞)(?:으로|로|에)?').hasMatch(normalized) ||
        normalized.contains('앞당겨') ||
        normalized.contains('당겨')) {
      return -1;
    }

    final directionOnlyDays = RegExp(
      r'(?:하루|이틀|삼일|\d+일)(?:뒤|후)',
    ).firstMatch(normalized);
    if (directionOnlyDays != null) {
      final textValue = directionOnlyDays.group(0) ?? '';
      if (textValue.contains('이틀')) {
        return 2;
      }
      if (textValue.contains('삼일')) {
        return 3;
      }
      final numberMatch = RegExp(r'(\d+)일').firstMatch(textValue);
      if (numberMatch != null) {
        return int.tryParse(numberMatch.group(1) ?? '');
      }
      return 1;
    }

    return null;
  }

  List<int> _parseExplicitOrdinalIndices(String text) {
    final matches = <_OrdinalTokenMatch>[];
    final numericPattern = RegExp(r'(\d+)\s*(?:번째|번\s*째|번)');
    for (final match in numericPattern.allMatches(text)) {
      final value = int.tryParse(match.group(1) ?? '');
      if (value == null) {
        continue;
      }
      matches.add(_OrdinalTokenMatch(match.start, value - 1));
    }

    const words = <String, int>{
      '첫': 1,
      '첫째': 1,
      '두': 2,
      '둘': 2,
      '둘째': 2,
      '세': 3,
      '셋': 3,
      '셋째': 3,
      '네': 4,
      '넷': 4,
      '넷째': 4,
      '다섯': 5,
      '여섯': 6,
      '일곱': 7,
      '여덟': 8,
      '아홉': 9,
      '열': 10,
    };
    for (final entry in words.entries) {
      final pattern = RegExp('${entry.key}\\s*(?:번째|째|번)');
      for (final match in pattern.allMatches(text)) {
        matches.add(_OrdinalTokenMatch(match.start, entry.value - 1));
      }
    }

    matches.sort((left, right) => left.position.compareTo(right.position));
    final indices = <int>[];
    final seen = <int>{};
    for (final match in matches) {
      if (seen.add(match.ordinalIndex)) {
        indices.add(match.ordinalIndex);
      }
    }
    return indices;
  }

  List<EventModel> _resolveAmbiguousTimeTargets(
    String text,
    _VoiceConversationState state,
  ) {
    if (_parseOrdinalIndex(text) != null || _isFocusedEventReference(text)) {
      return const <EventModel>[];
    }
    final time = _parseTimeReference(text);
    if (time == null) {
      return const <EventModel>[];
    }
    final matches = _matchVisibleEventsByTime(time, state.visibleEvents);
    return matches.length > 1 ? matches : const <EventModel>[];
  }

  int? _parseOrdinalIndex(String text) {
    final numeric = RegExp(r'(\d+)\s*(?:번째|번\s*째|번)').firstMatch(text);
    if (numeric != null) {
      final value = int.tryParse(numeric.group(1)!);
      return value == null ? null : value - 1;
    }

    const words = <String, int>{
      '첫': 1,
      '첫째': 1,
      '두': 2,
      '둘': 2,
      '둘째': 2,
      '세': 3,
      '셋': 3,
      '셋째': 3,
      '네': 4,
      '넷': 4,
      '넷째': 4,
      '다섯': 5,
      '여섯': 6,
      '일곱': 7,
      '여덟': 8,
      '아홉': 9,
      '열': 10,
    };
    for (final entry in words.entries) {
      final pattern = RegExp('${entry.key}\\s*(?:번째|째|번)');
      if (pattern.hasMatch(text)) {
        return entry.value - 1;
      }
    }
    return null;
  }

  _TimeReference? _parseTimeReference(String text) {
    // A displayed 24:00 can refer to an existing midnight schedule.
    final referenceText = text.replaceAll(koreanMidnightDisplayPattern, '자정 ');
    final parts = koreanClockTimeParts(referenceText).firstOrNull;
    if (parts == null) {
      return null;
    }
    final time = resolveKoreanClockTime(
      period: parts.period,
      hour: parts.hour,
      minute: parts.minute,
      unmarkedPmDefault: false,
    );
    if (time == null) {
      return null;
    }
    // Keep both candidates for unmarked references such as "3시 일정".
    final unmarkedPm = parts.period == null
        ? resolveKoreanClockTime(
            period: null,
            hour: parts.hour,
            minute: parts.minute,
            unmarkedPmDefault: true,
          )
        : null;
    return _TimeReference(
      time.hour,
      alternateHour: unmarkedPm?.hour,
      midnightMinute: time.isEndOfDay ? time.minute : null,
    );
  }

  List<EventModel> _matchVisibleEventsByTime(
    _TimeReference time,
    List<EventModel> visibleEvents,
  ) {
    final matches = <EventModel>[];
    for (final event in visibleEvents) {
      final startAt = event.startAt;
      if (startAt == null) {
        continue;
      }
      final local = planflowLocal(startAt);
      if ((local.hour == time.hour || local.hour == time.alternateHour) &&
          (time.midnightMinute == null ||
              local.minute == time.midnightMinute)) {
        matches.add(event);
      }
    }
    return matches;
  }

  bool _isFocusedEventReference(String text) {
    if (text.contains('그 일정') ||
        text.contains('이 일정') ||
        text.contains('방금 일정') ||
        text.contains('그거') ||
        text.contains('이거') ||
        text.contains('방금 거') ||
        text.contains('방금거')) {
      return true;
    }
    final compact = _compact(text);
    return compact.contains('아까말한') ||
        compact.contains('아까그') ||
        compact.contains('아까본') ||
        compact.contains('방금본') ||
        compact.contains('방금목록');
  }

  String? _extractLocationText(String text) {
    final fieldFirst = extractVoiceLocationField(text);
    if (fieldFirst != null) return fieldFirst;
    var cleaned = text.split(RegExp(r'(?:해\s*주고|바꾸고)\s*')).last;
    cleaned = cleaned.replaceFirst(
      RegExp(r'^\s*\d+\s*(?:번째|번\s*째|번)\s*(?:일정)?(?:에|으로|을|를)?\s*'),
      ' ',
    );
    cleaned = cleaned.replaceFirst(
      RegExp(
        r'^\s*(첫|두|둘|세|셋|네|넷|다섯|여섯|일곱|여덟|아홉|열)\s*(?:번째|째|번)\s*(?:일정)?(?:에|으로|을|를)?\s*',
      ),
      ' ',
    );
    cleaned = cleaned.replaceAll(
      RegExp(r'\d+\s*(?:번째|번\s*째|번)\s*일정(?:에|으로|을|를)?'),
      ' ',
    );
    cleaned = cleaned.replaceAll(
      RegExp(
        r'(첫|두|둘|세|셋|네|넷|다섯|여섯|일곱|여덟|아홉|열)\s*(?:번째|째|번)\s*일정(?:에|으로|을|를)?',
      ),
      ' ',
    );
    cleaned = cleaned.replaceAll(RegExp(r'(그|방금)\s*일정(?:에|으로|을|를)?'), ' ');
    cleaned = cleaned.replaceAll(
      RegExp(r'(오전|오후|아침|저녁|밤)?\s*\d{1,2}\s*시\s*일정(?:에|으로|을|를)?'),
      ' ',
    );
    cleaned = cleaned.replaceAll(
      RegExp(r'(장소|위치|주소)(를|을|은|는|에|로|으로)?\s*(추가|변경|바꿔|넣어|수정|고쳐|설정|등록|입력).*'),
      ' ',
    );
    cleaned = cleaned.replaceAll(RegExp(r'(장소|위치|주소)(를|을|은|는|에)?'), ' ');
    cleaned = cleaned.replaceAll(
      RegExp(r'(추가|변경|바꿔|넣어|수정|고쳐|설정|등록|입력)(해줘|줘|해)?'),
      ' ',
    );
    cleaned = cleaned.replaceAll(RegExp(r'\s+'), ' ').trim();
    cleaned = cleaned.replaceFirst(RegExp(r'^(을|를|은|는)\s*'), '');
    cleaned = cleaned.replaceFirst(RegExp(r'^(으로|로|에)\s*'), '');
    cleaned = stripVoiceLocationParticle(cleaned);
    return cleaned.isEmpty ? null : cleaned;
  }

  String _compact(String text) => text.replaceAll(RegExp(r'\s+'), '');

  static void _sortEvents(List<EventModel> events) {
    events.sort((left, right) {
      final leftStart = left.startAt ?? DateTime.fromMillisecondsSinceEpoch(0);
      final rightStart =
          right.startAt ?? DateTime.fromMillisecondsSinceEpoch(0);
      final byStart = leftStart.compareTo(rightStart);
      if (byStart != 0) {
        return byStart;
      }
      return left.id.compareTo(right.id);
    });
  }

  DateTime _addMonthsClamped(DateTime value, int months) {
    final targetMonthIndex = value.month + months;
    final targetYear = value.year + ((targetMonthIndex - 1) ~/ 12);
    final targetMonth = ((targetMonthIndex - 1) % 12) + 1;
    final day = value.day.clamp(1, _lastDayOfMonth(targetYear, targetMonth));
    return DateTime(
      targetYear,
      targetMonth,
      day,
      value.hour,
      value.minute,
      value.second,
      value.millisecond,
      value.microsecond,
    );
  }

  int _lastDayOfMonth(int year, int month) {
    return DateTime(year, month + 1, 0).day;
  }
}

class _VoiceConversationTitleSearch {
  const _VoiceConversationTitleSearch({
    this.inRangeMatches = const <EventModel>[],
    this.hasOutOfRangeMatches = false,
  });

  final List<EventModel> inRangeMatches;
  final bool hasOutOfRangeMatches;
}

class _VoiceConversationTitleSearchExpansion {
  const _VoiceConversationTitleSearchExpansion({
    required this.includePast,
    required this.includeFuture,
    required this.months,
  });

  final bool includePast;
  final bool includeFuture;
  final int months;
}

class _VoiceConversationState {
  _VoiceConversationState({
    required Iterable<EventModel> events,
    this.visibleEvents = const <EventModel>[],
    this.selectedEvents = const <EventModel>[],
    this.focusedEvent,
    this.pendingDelete,
    this.pendingConvert,
    this.pendingTitleSearchText,
    this.lastQueryRange,
    this.lastMentionedTitle,
  }) : events = List<EventModel>.of(events) {
    VoiceConversationController._sortEvents(this.events);
  }

  factory _VoiceConversationState.fromEvents(Iterable<EventModel> events) {
    return _VoiceConversationState(events: events);
  }

  factory _VoiceConversationState.fromSession(
    VoiceConversationSession session,
    Iterable<EventModel> events,
  ) {
    return _VoiceConversationState(
      events: events,
      visibleEvents: session.visibleEvents,
      selectedEvents: session.selectedEvents,
      focusedEvent: session.focusedEvent,
      pendingDelete: session.pendingDelete,
      pendingConvert: session.pendingConvert,
      pendingTitleSearchText: session.pendingTitleSearchText,
      lastQueryRange: session.lastQueryRange,
      lastMentionedTitle: session.lastMentionedTitle,
    );
  }

  final List<EventModel> events;
  List<EventModel> visibleEvents;
  List<EventModel> selectedEvents;
  EventModel? focusedEvent;
  VoiceConversationDeleteAction? pendingDelete;
  EventModel? pendingConvert;
  String? pendingTitleSearchText;
  VoiceConversationDateRange? lastQueryRange;
  String? lastMentionedTitle;

  void replaceEvents(Iterable<EventModel> nextEvents) {
    events
      ..clear()
      ..addAll(nextEvents);
    VoiceConversationController._sortEvents(events);
    _refreshFocusedEventAfterReplace();
  }

  /// After a write-back replaces the events list, the previously-focused
  /// event reference may still point at the stale instance whose [startAt]
  /// reflects the pre-save value. A subsequent relative edit ("다음주로
  /// 더 옮겨줘") would then compute the shift from the old date and undo
  /// the just-saved move. Refresh the focused reference for nonrecurring
  /// targets (empty RRULE) by matching the same id to the latest event
  /// object. Recurring expanded occurrences are left untouched so a
  /// concrete occurrence instant is not replaced with the series anchor.
  /// If the focused event id is missing entirely, clear the reference to
  /// avoid any stale edit landing on a deleted row.
  void _refreshFocusedEventAfterReplace() {
    final current = focusedEvent;
    if (current == null) {
      return;
    }
    final rule = current.recurrenceRule;
    final hasRecurrence = rule != null && rule.trim().isNotEmpty;
    if (hasRecurrence) {
      return;
    }
    EventModel? refreshed;
    for (final candidate in events) {
      if (candidate.id == current.id) {
        refreshed = candidate;
        break;
      }
    }
    if (refreshed != null) {
      focusedEvent = refreshed;
    } else {
      // Signaled: focused id missing from new list — drop it so the next
      // edit cannot target a deleted or renamed row.
      focusedEvent = null;
    }
  }

  VoiceConversationSession toSession() {
    return VoiceConversationSession(
      visibleEvents: List<EventModel>.unmodifiable(visibleEvents),
      selectedEvents: List<EventModel>.unmodifiable(selectedEvents),
      focusedEvent: focusedEvent,
      pendingDelete: pendingDelete,
      pendingConvert: pendingConvert,
      pendingTitleSearchText: pendingTitleSearchText,
      lastQueryRange: lastQueryRange,
      lastMentionedTitle: lastMentionedTitle,
    );
  }
}

class _OrdinalTokenMatch {
  const _OrdinalTokenMatch(this.position, this.ordinalIndex);

  final int position;
  final int ordinalIndex;
}

class _TimeReference {
  const _TimeReference(this.hour, {this.alternateHour, this.midnightMinute});

  final int hour;
  final int? alternateHour;
  final int? midnightMinute;
}
