import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import '../core/event_metadata.dart';
import '../core/theme.dart';
import '../onboarding/real_ui_guide/guide_bubble_visibility.dart';
import '../onboarding/real_ui_guide/guide_providers.dart';
import 'guided_anchor.dart';
import 'location_resolution_status.dart';
import 'recurrence_selector.dart';
import 'reminder_offset_selector.dart';

enum CalendarDateTarget { start, end }

class CalendarStyleEventEditor extends StatefulWidget {
  const CalendarStyleEventEditor({
    super.key,
    required this.titleController,
    required this.locationController,
    required this.memoController,
    required this.startAt,
    required this.endAt,
    required this.category,
    required this.recurrence,
    required this.reminderOffset,
    required this.isCritical,
    required this.useStrongAlarm,
    required this.onStartChanged,
    required this.onEndChanged,
    required this.onCategoryChanged,
    required this.onRecurrenceChanged,
    required this.onReminderChanged,
    required this.onCriticalChanged,
    required this.onStrongAlarmChanged,
    required this.onLocationPick,
    this.onLocationTextChanged,
    this.titleValidator,
    this.isLookingUpLocation = false,
    this.isSearchingLocation = false,
    this.locationLat,
    this.locationLng,
    this.extraAfterLocation,
    this.extraAfterMemo,
    this.titleHelperText,
    this.locationHelperText,
    this.guideFieldAnchorPrefix,
    this.memoMinLines = 3,
    this.memoMaxLines = 3,
    this.initiallyExpandClassification = false,
    this.initiallyExpandDetails = false,
    this.initiallyExpandAlarm = false,
    this.initiallyExpandCriticalAlarm = false,
  });

  final TextEditingController titleController;
  final TextEditingController locationController;
  final TextEditingController memoController;
  final DateTime startAt;
  final DateTime? endAt;
  final String category;
  final RecurrenceSelection recurrence;
  final Duration? reminderOffset;
  final bool isCritical;
  final bool useStrongAlarm;
  final ValueChanged<DateTime> onStartChanged;
  final ValueChanged<DateTime?> onEndChanged;
  final ValueChanged<String> onCategoryChanged;
  final ValueChanged<RecurrenceSelection> onRecurrenceChanged;
  final ValueChanged<Duration?>? onReminderChanged;
  final ValueChanged<bool> onCriticalChanged;
  final ValueChanged<bool> onStrongAlarmChanged;
  final VoidCallback onLocationPick;
  final ValueChanged<String>? onLocationTextChanged;
  final FormFieldValidator<String>? titleValidator;
  final bool isLookingUpLocation;
  final bool isSearchingLocation;
  final double? locationLat;
  final double? locationLng;
  final Widget? extraAfterLocation;
  final Widget? extraAfterMemo;
  final String? titleHelperText;
  final String? locationHelperText;
  final String? guideFieldAnchorPrefix;
  final int memoMinLines;
  final int memoMaxLines;
  final bool initiallyExpandClassification;
  final bool initiallyExpandDetails;
  final bool initiallyExpandAlarm;
  final bool initiallyExpandCriticalAlarm;

  @override
  State<CalendarStyleEventEditor> createState() =>
      _CalendarStyleEventEditorState();
}

class _CalendarStyleEventEditorState extends State<CalendarStyleEventEditor> {
  final GlobalKey _dateWheelKey = GlobalKey();
  final GlobalKey _classificationSectionKey = GlobalKey();
  final GlobalKey _detailsSectionKey = GlobalKey();
  final GlobalKey _alarmSectionKey = GlobalKey();
  final GlobalKey _criticalAlarmSectionKey = GlobalKey();
  final GlobalKey _criticalCheckboxKey = GlobalKey();
  CalendarDateTarget? _activeTarget;
  late bool _classificationExpanded;
  late bool _detailsExpanded;
  late bool _alarmExpanded;
  late bool _criticalAlarmExpanded;

  // 제목↔장소 양방향 동기화용. 필드에 포커스가 들어올 때 값을 스냅샷해뒀다가
  // 포커스가 빠질 때(편집 완료) 바뀐 부분만 비교해 반대쪽 필드에도 반영한다.
  // 예: 장소를 "전주세브란스"→"원주세브란스"로 고치면 제목의 "전주세브란스"도
  // 자동으로 "원주세브란스"가 된다(반대 방향도 동일, 사용자 지적 2026-07-24).
  final FocusNode _titleFocusNode = FocusNode();
  final FocusNode _locationFocusNode = FocusNode();
  String? _titleTextOnFocus;
  String? _locationTextOnFocus;

  @override
  void initState() {
    super.initState();
    _classificationExpanded = widget.initiallyExpandClassification;
    _detailsExpanded = widget.initiallyExpandDetails;
    _alarmExpanded = widget.initiallyExpandAlarm;
    _criticalAlarmExpanded = widget.initiallyExpandCriticalAlarm;
    _titleFocusNode.addListener(_handleTitleFocusChange);
    _locationFocusNode.addListener(_handleLocationFocusChange);
    // 저장 화면 안내가 뜨면 '중요한 일정' 영역을 펼쳐 실제 토글을 누를 수 있게 한다.
    guideSaveStageActive.addListener(_onGuideSaveStageActiveChanged);
    guideSaveStage.addListener(_onGuideSaveStageChanged);
    guideConfirmReady.addListener(_onGuideSaveStageActiveChanged);
    guideConfirmUserScrolled.addListener(_onGuideSaveStageActiveChanged);
    _onGuideSaveStageActiveChanged();
  }

  void _onGuideSaveStageActiveChanged() {
    if (!mounted || !guideSaveStageActive.value || !guideConfirmReady.value) {
      return;
    }
    _advancePastCompletedSwitches();
    if (_criticalAlarmExpanded || !guideConfirmUserScrolled.value) return;
    // 안내가 막 뜬 직후에는 아직 build 중일 수 있으므로 다음 프레임으로 미룬다.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          _criticalAlarmExpanded ||
          !guideSaveStageActive.value ||
          !guideConfirmSpotlightEligible(
              ready: guideConfirmReady.value,
              userScrolled: guideConfirmUserScrolled.value)) {
        return;
      }
      setState(() => _criticalAlarmExpanded = true);
    });
  }

  void _onGuideSaveStageChanged() {
    _advancePastCompletedSwitches();
  }

  bool _stageSyncScheduled = false;

  /// 이미 켜져 있는 스위치는 다시 누르게 하지 않는다. 그대로 누르면
  /// 꺼지면서 안내 단계가 진행되지 않으므로, 완료된 단계는 건너뛴다.
  /// 체크박스/파싱 값 자체는 절대 바꾸지 않는다.
  void _advancePastCompletedSwitches() {
    if (!mounted ||
        !guideSaveStageActive.value ||
        !guideConfirmReady.value ||
        _stageSyncScheduled) {
      return;
    }
    _stageSyncScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _stageSyncScheduled = false;
      if (!mounted || !guideSaveStageActive.value || !guideConfirmReady.value) {
        return;
      }
      var stage = guideSaveStage.value;
      if (stage == GuideSaveStage.important && widget.isCritical) {
        guideSaveStage.value = GuideSaveStage.strong;
        stage = GuideSaveStage.strong;
      }
      if (stage == GuideSaveStage.strong && widget.useStrongAlarm) {
        guideSaveStage.value = GuideSaveStage.save;
      }
    });
  }

  @override
  void dispose() {
    guideSaveStageActive.removeListener(_onGuideSaveStageActiveChanged);
    guideSaveStage.removeListener(_onGuideSaveStageChanged);
    guideConfirmReady.removeListener(_onGuideSaveStageActiveChanged);
    guideConfirmUserScrolled.removeListener(_onGuideSaveStageActiveChanged);
    _titleFocusNode.removeListener(_handleTitleFocusChange);
    _locationFocusNode.removeListener(_handleLocationFocusChange);
    _titleFocusNode.dispose();
    _locationFocusNode.dispose();
    super.dispose();
  }

  void _handleTitleFocusChange() {
    if (_titleFocusNode.hasFocus) {
      _titleTextOnFocus = widget.titleController.text;
      return;
    }
    final oldText = _titleTextOnFocus;
    final newText = widget.titleController.text;
    _titleTextOnFocus = null;
    if (oldText == null || oldText == newText) {
      return;
    }
    final diff = _diffMiddle(oldText, newText);
    if (diff == null) {
      return;
    }
    final location = widget.locationController.text;
    if (!location.contains(diff.$1)) {
      return;
    }
    final updatedLocation = location.replaceFirst(diff.$1, diff.$2);
    if (updatedLocation == location) {
      return;
    }
    widget.locationController.text = updatedLocation;
    widget.onLocationTextChanged?.call(updatedLocation);
  }

  void _handleLocationFocusChange() {
    if (_locationFocusNode.hasFocus) {
      _locationTextOnFocus = widget.locationController.text;
      return;
    }
    final oldText = _locationTextOnFocus;
    final newText = widget.locationController.text;
    _locationTextOnFocus = null;
    if (oldText == null || oldText == newText) {
      return;
    }
    final diff = _diffMiddle(oldText, newText);
    if (diff == null) {
      return;
    }
    final title = widget.titleController.text;
    if (!title.contains(diff.$1)) {
      return;
    }
    final updatedTitle = title.replaceFirst(diff.$1, diff.$2);
    if (updatedTitle == title) {
      return;
    }
    widget.titleController.text = updatedTitle;
  }

  /// oldText → newText로 바뀔 때, 실제로 달라진 가운데 부분만 골라낸다.
  /// 앞뒤로 겹치는 부분을 잘라내고 남는 (바뀌기 전 조각, 바뀐 후 조각)을
  /// 반환한다. 통째로 새로 입력했거나(공통 부분 없음) 순수 삽입/삭제만
  /// 있었으면(바뀌기 전 조각이 비어 있으면) null — 그런 경우 반대쪽 필드에
  /// 뭘 찾아 바꿔야 할지 알 수 없다.
  (String, String)? _diffMiddle(String oldText, String newText) {
    final minLen =
        oldText.length < newText.length ? oldText.length : newText.length;
    var prefixLen = 0;
    while (prefixLen < minLen && oldText[prefixLen] == newText[prefixLen]) {
      prefixLen += 1;
    }
    var suffixLen = 0;
    final maxSuffix = minLen - prefixLen;
    while (suffixLen < maxSuffix &&
        oldText[oldText.length - 1 - suffixLen] ==
            newText[newText.length - 1 - suffixLen]) {
      suffixLen += 1;
    }
    final oldMiddle = oldText.substring(prefixLen, oldText.length - suffixLen);
    final newMiddle = newText.substring(prefixLen, newText.length - suffixLen);
    if (oldMiddle.isEmpty) {
      return null;
    }
    return (oldMiddle, newMiddle);
  }

  @override
  void didUpdateWidget(covariant CalendarStyleEventEditor oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!oldWidget.initiallyExpandClassification &&
        widget.initiallyExpandClassification &&
        !_classificationExpanded) {
      _classificationExpanded = true;
    }
    if (!oldWidget.initiallyExpandDetails &&
        widget.initiallyExpandDetails &&
        !_detailsExpanded) {
      _detailsExpanded = true;
    }
    if (!oldWidget.initiallyExpandAlarm &&
        widget.initiallyExpandAlarm &&
        !_alarmExpanded) {
      _alarmExpanded = true;
    }
    if (!oldWidget.initiallyExpandCriticalAlarm &&
        widget.initiallyExpandCriticalAlarm &&
        !_criticalAlarmExpanded) {
      _criticalAlarmExpanded = true;
    }
  }

  DateTime get _activeValue {
    if (_activeTarget == CalendarDateTarget.end) {
      return widget.endAt ?? widget.startAt.add(const Duration(hours: 1));
    }
    return widget.startAt;
  }

  void _toggleTarget(CalendarDateTarget target) {
    FocusScope.of(context).unfocus();
    setState(() {
      _activeTarget = _activeTarget == target ? null : target;
    });
    if (_activeTarget != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final wheelContext = _dateWheelKey.currentContext;
        if (wheelContext != null) {
          unawaited(Scrollable.ensureVisible(wheelContext,
              duration: const Duration(milliseconds: 250), alignment: 0.1));
        }
      });
    }
  }

  void _applyDateTime(DateTime value) {
    if (_activeTarget == CalendarDateTarget.end) {
      widget.onEndChanged(value);
    } else {
      widget.onStartChanged(value);
    }
  }

  void _pickToday() {
    final now = DateTime.now();
    final current = _activeValue;
    _applyDateTime(
      DateTime(
        now.year,
        now.month,
        now.day,
        current.hour,
        current.minute,
      ),
    );
  }

  void _setExpandableSection({
    required GlobalKey key,
    required bool expanded,
    required VoidCallback apply,
  }) {
    setState(apply);
    if (expanded) {
      unawaited(_scrollToRevealTrailingContent());
    }
  }

  /// 섹션이 펼쳐지거나 하위 옵션(강한 알람 등)이 추가로 나타나 콘텐츠가
  /// 길어질 때, 화면을 맨 아래(일정 저장 버튼)까지 스크롤해 가려지지 않게 한다.
  Future<void> _scrollToRevealTrailingContent() async {
    await Future<void>.delayed(const Duration(milliseconds: 220));
    if (!mounted) {
      return;
    }
    final scrollable = Scrollable.maybeOf(context);
    if (scrollable == null) {
      return;
    }
    final position = scrollable.position;
    await position.animateTo(
      position.maxScrollExtent,
      duration: const Duration(milliseconds: 260),
      curve: Curves.easeOutCubic,
    );
  }

  Widget _guideField(String field, Widget child) {
    final prefix = widget.guideFieldAnchorPrefix;
    if (prefix == null) return child;
    return GuidedAnchor(
      id: '$prefix.$field',
      registry: realUiGuideAnchorRegistry,
      child: child,
    );
  }

  @override
  Widget build(BuildContext context) {
    final categoryColor = PlanFlowEventCategories.colorOf(widget.category);

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: PlanFlowColors.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: PlanFlowColors.primaryFaint, width: 0.5),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _EditorSection(
            icon: Icons.event_note_outlined,
            title: '기본 정보',
            subtitle: '제목과 캘린더만 먼저 확인하세요.',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _CalendarHeader(color: categoryColor),
                const SizedBox(height: 10),
                _guideField(
                    'title',
                    TextFormField(
                      key: const Key('event-editor-title-field'),
                      controller: widget.titleController,
                      focusNode: _titleFocusNode,
                      validator: widget.titleValidator,
                      textInputAction: TextInputAction.done,
                      onFieldSubmitted: (_) => FocusScope.of(context).unfocus(),
                      decoration: InputDecoration(
                        labelText: '제목',
                        helperText: widget.titleHelperText,
                        prefixIcon:
                            Icon(Icons.circle, color: categoryColor, size: 16),
                        suffixIcon: const Icon(Icons.mood_outlined),
                      ),
                    )),
              ],
            ),
          ),
          const SizedBox(height: 10),
          _EditorSection(
            icon: Icons.schedule_outlined,
            title: '날짜 · 시간',
            subtitle: '시작/종료를 누르면 바로 아래에서 조정해요.',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _guideField(
                    'dateTime',
                    _DateRangeSummary(
                      startAt: widget.startAt,
                      endAt: widget.endAt,
                      activeTarget: _activeTarget,
                      onStartTap: () => _toggleTarget(CalendarDateTarget.start),
                      onEndTap: () => _toggleTarget(CalendarDateTarget.end),
                    )),
                AnimatedSwitcher(
                  duration: const Duration(milliseconds: 180),
                  child: _activeTarget == null
                      ? const SizedBox.shrink()
                      : Padding(
                          key: _dateWheelKey,
                          padding: const EdgeInsets.only(top: 12),
                          child: _InlineDateTimeWheel(
                            key: ValueKey(_activeTarget),
                            value: _activeValue,
                            target: _activeTarget!,
                            onChanged: _applyDateTime,
                            onToday: _pickToday,
                          ),
                        ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 10),
          _EditorSection(
            icon: Icons.place_outlined,
            title: '장소',
            subtitle: '비어 있어도 지도 버튼으로 직접 위치를 고를 수 있어요.',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _guideField(
                    'location',
                    TextFormField(
                      key: const Key('event-editor-location-field'),
                      controller: widget.locationController,
                      focusNode: _locationFocusNode,
                      textInputAction: TextInputAction.done,
                      onChanged: widget.onLocationTextChanged,
                      onFieldSubmitted: (_) => FocusScope.of(context).unfocus(),
                      decoration: InputDecoration(
                        labelText: '장소',
                        helperText: widget.locationHelperText,
                        prefixIcon: const Icon(Icons.place_outlined),
                        suffixIcon: ValueListenableBuilder<TextEditingValue>(
                          valueListenable: widget.locationController,
                          builder: (context, value, _) {
                            final hasText = value.text.isNotEmpty;
                            return Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                if (hasText)
                                  IconButton(
                                    tooltip: '장소 지우기',
                                    onPressed: () {
                                      widget.locationController.clear();
                                      widget.onLocationTextChanged?.call('');
                                    },
                                    icon: const Icon(Icons.clear),
                                  )
                                else
                                  const SizedBox.shrink(),
                                IconButton(
                                  tooltip: '지도에서 위치 선택',
                                  onPressed: widget.isLookingUpLocation
                                      ? null
                                      : widget.onLocationPick,
                                  icon: widget.isLookingUpLocation
                                      ? const SizedBox.square(
                                          dimension: 18,
                                          child: CircularProgressIndicator(
                                              strokeWidth: 2),
                                        )
                                      : const Icon(Icons.map_outlined),
                                ),
                              ],
                            );
                          },
                        ),
                      ),
                    )),
                ValueListenableBuilder<TextEditingValue>(
                  valueListenable: widget.locationController,
                  builder: (context, value, _) {
                    final hasLocationText = value.text.trim().isNotEmpty;
                    if (!hasLocationText) {
                      return const SizedBox.shrink();
                    }
                    final isResolved = widget.locationLat != null &&
                        widget.locationLng != null;
                    return Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: LocationResolutionStatus(
                        hasLocationText: hasLocationText,
                        isResolved: isResolved,
                        isSearching: widget.isSearchingLocation,
                        onResolve: widget.isLookingUpLocation
                            ? null
                            : widget.onLocationPick,
                      ),
                    );
                  },
                ),
              ],
            ),
          ),
          const SizedBox(height: 10),
          _EditorSection(
            key: _classificationSectionKey,
            icon: Icons.repeat_rounded,
            title: '반복 설정',
            subtitle: _recurrenceSummary(widget.recurrence),
            collapsible: true,
            expanded: _classificationExpanded,
            onExpansionChanged: (value) => _setExpandableSection(
              key: _classificationSectionKey,
              expanded: value,
              apply: () => _classificationExpanded = value,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                RecurrenceSelector(
                  value: widget.recurrence,
                  onChanged: widget.onRecurrenceChanged,
                ),
              ],
            ),
          ),
          const SizedBox(height: 10),
          _EditorSection(
            key: _detailsSectionKey,
            icon: Icons.notes_outlined,
            title: '설명 · 준비물',
            subtitle: '메모, 준비물, 스마트 준비 알림은 필요할 때만 열어 수정하세요.',
            collapsible: true,
            expanded: _detailsExpanded,
            onExpansionChanged: (value) => _setExpandableSection(
              key: _detailsSectionKey,
              expanded: value,
              apply: () => _detailsExpanded = value,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TextFormField(
                  controller: widget.memoController,
                  textInputAction: TextInputAction.done,
                  onFieldSubmitted: (_) => FocusScope.of(context).unfocus(),
                  decoration: const InputDecoration(
                    labelText: '설명',
                    prefixIcon: Icon(Icons.notes_outlined),
                    alignLabelWithHint: true,
                  ),
                  minLines: widget.memoMinLines,
                  maxLines: widget.memoMaxLines,
                ),
                if (widget.extraAfterMemo != null) ...[
                  const SizedBox(height: 12),
                  widget.extraAfterMemo!,
                ],
                if (widget.extraAfterLocation != null) ...[
                  const SizedBox(height: 12),
                  widget.extraAfterLocation!,
                ],
              ],
            ),
          ),
          if (widget.onReminderChanged case final onChanged?) ...[
            const SizedBox(height: 10),
            _EditorSection(
              key: _alarmSectionKey,
              icon: Icons.notifications_active_outlined,
              title: '알림 옵션',
              subtitle: _alarmSummary(widget.reminderOffset),
              collapsible: true,
              expanded: _alarmExpanded,
              onExpansionChanged: (value) => _setExpandableSection(
                key: _alarmSectionKey,
                expanded: value,
                apply: () => _alarmExpanded = value,
              ),
              child: ReminderOffsetSelector(
                value: widget.reminderOffset,
                onChanged: onChanged,
                subtitle: '기본은 1시간 전입니다. 이 일정만 다르게 바꿀 수 있어요.',
              ),
            ),
          ],
          const SizedBox(height: 10),
          GuidedAnchor(
            id: 'confirm.criticalSection',
            registry: realUiGuideAnchorRegistry,
            child: _EditorSection(
              key: _criticalAlarmSectionKey,
              icon: Icons.priority_high_rounded,
              title: '중요한 일정',
              subtitle: _criticalAlarmSummary(
                  widget.isCritical, widget.useStrongAlarm),
              collapsible: true,
              expanded: _criticalAlarmExpanded,
              onExpansionChanged: (value) => _setExpandableSection(
                key: _criticalAlarmSectionKey,
                expanded: value,
                apply: () => _criticalAlarmExpanded = value,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  GuidedAnchor(
                    id: 'confirm.critical',
                    registry: realUiGuideAnchorRegistry,
                    child: CheckboxListTile(
                      key: _criticalCheckboxKey,
                      tileColor: widget.isCritical
                          ? const Color(0xFFFFE3DD)
                          : PlanFlowColors.surfaceFaint,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10),
                        side: BorderSide(
                          color: widget.isCritical
                              ? const Color(0xFFB42318)
                              : PlanFlowColors.primaryFaint,
                          width: widget.isCritical ? 1.2 : 0.5,
                        ),
                      ),
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 4,
                      ),
                      secondary: Icon(
                        widget.isCritical
                            ? Icons.priority_high_rounded
                            : Icons.flag_outlined,
                        color: widget.isCritical
                            ? const Color(0xFFE53935)
                            : PlanFlowColors.textSecondary,
                      ),
                      controlAffinity: ListTileControlAffinity.leading,
                      checkColor: Colors.white,
                      activeColor: const Color(0xFFE53935),
                      title: const Text('중요한 일정으로 표시'),
                      subtitle: const Text('캘린더에서 굵게 표시됩니다.'),
                      value: widget.isCritical,
                      onChanged: (v) {
                        widget.onCriticalChanged(v ?? false);
                        if (v == true) {
                          // 실제 화면을 누른 순서대로 안내 대상을 바꾼다.
                          if (guideSaveStageActive.value) {
                            guideSaveStage.value = GuideSaveStage.strong;
                          }
                          unawaited(_scrollToRevealTrailingContent());
                        }
                      },
                    ),
                  ),
                  if (widget.isCritical) ...[
                    const SizedBox(height: 8),
                    GuidedAnchor(
                      id: 'confirm.strong',
                      registry: realUiGuideAnchorRegistry,
                      child: SwitchListTile.adaptive(
                        tileColor: widget.useStrongAlarm
                            ? const Color(0xFFFFE3DD)
                            : PlanFlowColors.surfaceFaint,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(10),
                          side: BorderSide(
                            color: widget.useStrongAlarm
                                ? const Color(0xFFB42318)
                                : PlanFlowColors.primaryFaint,
                            width: widget.useStrongAlarm ? 1.2 : 0.5,
                          ),
                        ),
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 4,
                        ),
                        secondary: Icon(
                          widget.useStrongAlarm
                              ? Icons.volume_up_rounded
                              : Icons.volume_off_outlined,
                          color: widget.useStrongAlarm
                              ? const Color(0xFFB42318)
                              : PlanFlowColors.textSecondary,
                        ),
                        title: const Text('강한 알람'),
                        subtitle: const Text(
                          '일정 시작 시 큰 소리·진동·전체화면으로 알립니다. 정확한 알람 권한이 필요합니다.',
                        ),
                        activeThumbColor: const Color(0xFFB42318),
                        activeTrackColor: const Color(0xFFFFC9BE),
                        value: widget.useStrongAlarm,
                        onChanged: (v) {
                          widget.onStrongAlarmChanged(v);
                          if (v && guideSaveStageActive.value) {
                            guideSaveStage.value = GuideSaveStage.save;
                          }
                        },
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _EditorSection extends StatelessWidget {
  const _EditorSection({
    super.key,
    required this.icon,
    required this.title,
    required this.child,
    this.subtitle,
    this.collapsible = false,
    this.expanded = true,
    this.onExpansionChanged,
  });

  final IconData icon;
  final String title;
  final String? subtitle;
  final Widget child;
  final bool collapsible;
  final bool expanded;
  final ValueChanged<bool>? onExpansionChanged;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final body = AnimatedSwitcher(
      duration: const Duration(milliseconds: 160),
      child: expanded
          ? Padding(
              key: const ValueKey('expanded'),
              padding: const EdgeInsets.only(top: 12),
              child: child,
            )
          : const SizedBox.shrink(key: ValueKey('collapsed')),
    );

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: collapsible && !expanded
            ? PlanFlowColors.surface
            : PlanFlowColors.surfaceFaint,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: collapsible && !expanded
              ? PlanFlowColors.primaryFaint
              : PlanFlowColors.primaryLight.withValues(alpha: 0.45),
          width: collapsible && !expanded ? 0.5 : 0.8,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            borderRadius: BorderRadius.circular(10),
            onTap:
                collapsible ? () => onExpansionChanged?.call(!expanded) : null,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Container(
                  width: 32,
                  height: 32,
                  decoration: BoxDecoration(
                    color: PlanFlowColors.primaryFaint,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Icon(icon, size: 18, color: PlanFlowColors.primary),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        style: theme.textTheme.titleSmall?.copyWith(
                          color: PlanFlowColors.primary,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      if (subtitle != null) ...[
                        const SizedBox(height: 2),
                        Text(
                          subtitle!,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: PlanFlowColors.textSecondary,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                if (collapsible)
                  Icon(
                    expanded
                        ? Icons.keyboard_arrow_up_rounded
                        : Icons.keyboard_arrow_down_rounded,
                    color: PlanFlowColors.textSecondary,
                  ),
              ],
            ),
          ),
          body,
        ],
      ),
    );
  }
}

String _recurrenceSummary(RecurrenceSelection value) {
  if (value.isNone) {
    return '반복 안 함';
  }
  return switch (value.frequency) {
    'daily' => '매일 반복',
    'weekly' => '매주 반복',
    'monthly' => '매월 반복',
    'yearly' => '매년 반복',
    _ => '반복 안 함',
  };
}

String _alarmSummary(Duration? offset) {
  final minutes = offset?.inMinutes;
  return switch (minutes) {
    null => '알림 없음',
    0 => '정시 알림',
    10 => '10분 전',
    30 => '30분 전',
    60 => '1시간 전',
    120 => '2시간 전',
    _ when minutes % 60 == 0 => '${minutes ~/ 60}시간 전',
    _ => '$minutes분 전',
  };
}

String _criticalAlarmSummary(bool isCritical, bool useStrongAlarm) {
  if (!isCritical) return '꺼짐';
  if (useStrongAlarm) return '중요 표시 켜짐 · 강한 알람 켜짐';
  return '중요 표시 켜짐';
}

class _CalendarHeader extends StatelessWidget {
  const _CalendarHeader({required this.color});

  final Color color;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Container(
          width: 10,
          height: 10,
          decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            '[기본] 내 캘린더',
            style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  color: PlanFlowColors.textSecondary,
                  fontWeight: FontWeight.w700,
                ),
          ),
        ),
        const Icon(Icons.expand_more, color: PlanFlowColors.textSecondary),
      ],
    );
  }
}

class _DateRangeSummary extends StatelessWidget {
  const _DateRangeSummary({
    required this.startAt,
    required this.endAt,
    required this.activeTarget,
    required this.onStartTap,
    required this.onEndTap,
  });

  final DateTime startAt;
  final DateTime? endAt;
  final CalendarDateTarget? activeTarget;
  final VoidCallback onStartTap;
  final VoidCallback onEndTap;

  @override
  Widget build(BuildContext context) {
    final effectiveEnd = endAt ?? startAt.add(const Duration(hours: 1));
    return Row(
      children: [
        Expanded(
          child: _DateSummaryButton(
            label: '시작',
            value: startAt,
            selected: activeTarget == CalendarDateTarget.start,
            onTap: onStartTap,
          ),
        ),
        const Padding(
          padding: EdgeInsets.symmetric(horizontal: 8),
          child: Icon(Icons.chevron_right, color: PlanFlowColors.textSecondary),
        ),
        Expanded(
          child: _DateSummaryButton(
            label: '종료',
            value: effectiveEnd,
            selected: activeTarget == CalendarDateTarget.end,
            onTap: onEndTap,
          ),
        ),
      ],
    );
  }
}

class _DateSummaryButton extends StatelessWidget {
  const _DateSummaryButton({
    required this.label,
    required this.value,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final DateTime value;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final date = _shortDate(value);
    final time = _timeLabel(value);
    return InkWell(
      borderRadius: BorderRadius.circular(10),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
        decoration: BoxDecoration(
          color: selected
              ? PlanFlowColors.primaryFaint
              : PlanFlowColors.surfaceFaint,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: selected
                ? PlanFlowColors.primaryMid
                : PlanFlowColors.primaryFaint,
            width: selected ? 1.2 : 0.5,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              label,
              style: Theme.of(context).textTheme.labelSmall?.copyWith(
                    color: PlanFlowColors.textSecondary,
                  ),
            ),
            const SizedBox(height: 3),
            Text(
              date,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: selected
                        ? PlanFlowColors.primary
                        : PlanFlowColors.textSecondary,
                    fontWeight: FontWeight.w700,
                  ),
            ),
            Text(
              time,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.titleMedium?.copyWith(
                    color: selected
                        ? PlanFlowColors.primaryMid
                        : PlanFlowColors.textPrimary,
                    fontWeight: FontWeight.w900,
                  ),
            ),
          ],
        ),
      ),
    );
  }
}

class _InlineDateTimeWheel extends StatefulWidget {
  const _InlineDateTimeWheel({
    super.key,
    required this.value,
    required this.target,
    required this.onChanged,
    required this.onToday,
  });

  final DateTime value;
  final CalendarDateTarget target;
  final ValueChanged<DateTime> onChanged;
  final VoidCallback onToday;

  @override
  State<_InlineDateTimeWheel> createState() => _InlineDateTimeWheelState();
}

class _InlineDateTimeWheelState extends State<_InlineDateTimeWheel> {
  static const _itemExtent = 36.0;

  late int _year;
  late int _month;
  late int _day;
  late int _hour24;
  late int _minute;

  List<int> get _years {
    final now = DateTime.now();
    return List<int>.generate(11, (index) => now.year - 5 + index);
  }

  List<int> get _minutes => List<int>.generate(12, (index) => index * 5);
  List<int> get _hours12 => List<int>.generate(12, (index) => index + 1);

  @override
  void initState() {
    super.initState();
    _readValue(widget.value);
  }

  @override
  void didUpdateWidget(covariant _InlineDateTimeWheel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.value != widget.value || oldWidget.target != widget.target) {
      _readValue(widget.value);
    }
  }

  void _readValue(DateTime value) {
    _year = value.year;
    _month = value.month;
    _day = value.day;
    _hour24 = value.hour;
    _minute = _nearestFive(value.minute);
  }

  void _emit() {
    widget.onChanged(_currentDateTime);
  }

  DateTime get _currentDateTime =>
      DateTime(_year, _month, _day, _hour24, _minute);

  void _setDateTime(DateTime value) {
    _year = value.year;
    _month = value.month;
    _day = value.day;
    _hour24 = value.hour;
    _minute = value.minute;
  }

  DateTime _dateTimeWithClampedDay({
    required int year,
    required int month,
  }) {
    final maxDay = DateUtils.getDaysInMonth(year, month);
    final day = _day > maxDay ? maxDay : _day;
    return DateTime(year, month, day, _hour24, _minute);
  }

  void _set(void Function() update) {
    setState(update);
    _emit();
  }

  int _circularDelta(int oldIndex, int newIndex, int length) {
    final rawDelta = newIndex - oldIndex;
    final threshold = length ~/ 2;
    if (rawDelta.abs() <= threshold) {
      return rawDelta;
    }

    return rawDelta > 0 ? rawDelta - length : rawDelta + length;
  }

  void _onYearChanged(int value) {
    final yearDelta = value - _year;
    _set(() {
      _setDateTime(
        _dateTimeWithClampedDay(year: _year + yearDelta, month: _month),
      );
    });
  }

  void _onMonthChanged(int value) {
    if (value == _month) {
      return;
    }
    final delta = _circularDelta(_month - 1, value - 1, 12);
    _set(() {
      final target = DateTime(_year, _month + delta, 1);
      _setDateTime(
        _dateTimeWithClampedDay(year: target.year, month: target.month),
      );
    });
  }

  void _onDayChanged(int value) {
    if (value == _day) {
      return;
    }
    final maxDay = DateUtils.getDaysInMonth(_year, _month);
    final delta = _circularDelta(_day - 1, value - 1, maxDay);
    _set(() {
      _setDateTime(_currentDateTime.add(Duration(days: delta)));
    });
  }

  void _onPeriodChanged(int value) {
    if (value == _period) {
      return;
    }
    final localHour12 = _hour24 % 12;
    _set(() {
      _hour24 = value == 0 ? localHour12 : localHour12 + 12;
    });
  }

  void _onHourChanged(int value) {
    if (value == _hour12) {
      return;
    }
    final oldIndex = _hour12 - 1;
    final newIndex = value - 1;
    final delta = _circularDelta(oldIndex, newIndex, _hours12.length);
    _set(() {
      _setDateTime(_currentDateTime.add(Duration(hours: delta)));
    });
  }

  void _onMinuteChanged(int value) {
    if (value == _minute) {
      return;
    }
    final oldIndex = _minutes.indexOf(_minute);
    final newIndex = _minutes.indexOf(value);
    final delta = _circularDelta(oldIndex, newIndex, _minutes.length);
    final deltaMinute = delta * 5;
    _set(() {
      _setDateTime(_currentDateTime.add(Duration(minutes: deltaMinute)));
    });
  }

  @override
  Widget build(BuildContext context) {
    final title = widget.target == CalendarDateTarget.start ? '시작' : '종료';
    final maxDay = DateUtils.getDaysInMonth(_year, _month);
    final days = List<int>.generate(maxDay, (index) => index + 1);
    final selectedDate = DateTime(_year, _month, _day.clamp(1, maxDay));

    return Container(
      padding: const EdgeInsets.fromLTRB(10, 10, 10, 12),
      decoration: BoxDecoration(
        color: PlanFlowColors.surfaceFaint,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: PlanFlowColors.primaryFaint, width: 0.5),
      ),
      child: Column(
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  '$title 시간 조정',
                  style: Theme.of(context).textTheme.titleSmall?.copyWith(
                        color: PlanFlowColors.primary,
                        fontWeight: FontWeight.w800,
                      ),
                ),
              ),
              TextButton(
                onPressed: widget.onToday,
                child: const Text('오늘'),
              ),
            ],
          ),
          SizedBox(
            height: 176,
            child: Stack(
              alignment: Alignment.center,
              children: [
                Container(
                  height: _itemExtent,
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(8),
                  ),
                ),
                Row(
                  children: [
                    Expanded(
                      child: _Wheel<int>(
                        key: ValueKey('${widget.target.name}-year-wheel'),
                        values: _years,
                        selected: _year,
                        labelBuilder: (value) => '$value',
                        itemExtent: _itemExtent,
                        onChanged: _onYearChanged,
                      ),
                    ),
                    Expanded(
                      child: _Wheel<int>(
                        key: ValueKey('${widget.target.name}-month-wheel'),
                        values: List<int>.generate(12, (index) => index + 1),
                        selected: _month,
                        labelBuilder: (value) => '$value월',
                        itemExtent: _itemExtent,
                        looping: true,
                        onChanged: _onMonthChanged,
                      ),
                    ),
                    Expanded(
                      child: _Wheel<int>(
                        key: ValueKey('${widget.target.name}-day-wheel'),
                        values: days,
                        selected: _day.clamp(1, maxDay),
                        labelBuilder: (value) =>
                            '$value일 ${_weekday(DateTime(_year, _month, value))}',
                        itemExtent: _itemExtent,
                        looping: true,
                        onChanged: _onDayChanged,
                      ),
                    ),
                    Expanded(
                      child: _Wheel<int>(
                        key: ValueKey('${widget.target.name}-period-wheel'),
                        values: const [0, 1],
                        selected: _period,
                        labelBuilder: (value) => value == 0 ? '오전' : '오후',
                        itemExtent: _itemExtent,
                        looping: true,
                        onChanged: _onPeriodChanged,
                      ),
                    ),
                    Expanded(
                      child: _Wheel<int>(
                        key: ValueKey('${widget.target.name}-hour-wheel'),
                        values: List<int>.generate(12, (index) => index + 1),
                        selected: _hour12,
                        labelBuilder: (value) => '$value',
                        itemExtent: _itemExtent,
                        looping: true,
                        onChanged: _onHourChanged,
                      ),
                    ),
                    Expanded(
                      child: _Wheel<int>(
                        key: ValueKey('${widget.target.name}-minute-wheel'),
                        values: _minutes,
                        selected: _minute,
                        labelBuilder: (value) =>
                            value.toString().padLeft(2, '0'),
                        itemExtent: _itemExtent,
                        looping: true,
                        onChanged: _onMinuteChanged,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 6),
          Align(
            alignment: Alignment.centerRight,
            child: Text(
              '${_shortDate(selectedDate)} ${_timeLabel(DateTime(_year, _month, _day.clamp(1, maxDay), _hour24, _minute))}',
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: PlanFlowColors.textSecondary,
                    fontWeight: FontWeight.w700,
                  ),
            ),
          ),
        ],
      ),
    );
  }

  int get _period {
    return _hour24 < 12 ? 0 : 1;
  }

  int get _hour12 {
    final normalized = _hour24 % 12;
    return normalized == 0 ? 12 : normalized;
  }
}

class _Wheel<T> extends StatefulWidget {
  const _Wheel({
    required this.values,
    required this.selected,
    required this.labelBuilder,
    required this.itemExtent,
    required this.onChanged,
    this.looping = false,
    super.key,
  });

  final List<T> values;
  final T selected;
  final String Function(T value) labelBuilder;
  final double itemExtent;
  final ValueChanged<T> onChanged;
  final bool looping;

  @override
  State<_Wheel<T>> createState() => _WheelState<T>();
}

class _WheelState<T> extends State<_Wheel<T>> {
  late FixedExtentScrollController _controller;

  @override
  void initState() {
    super.initState();
    _controller = FixedExtentScrollController(
      initialItem: widget.values
          .indexOf(widget.selected)
          .clamp(0, widget.values.length - 1),
    );
  }

  @override
  void didUpdateWidget(covariant _Wheel<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.selected == widget.selected || !_controller.hasClients) {
      return;
    }
    final length = widget.values.length;
    final flatIndex =
        widget.values.indexOf(widget.selected).clamp(0, length - 1);
    if (!widget.looping) {
      // 순환하지 않는 휠(연도 등)은 절대 인덱스가 곧 실제 위치이므로 그대로.
      if (_controller.selectedItem != flatIndex) {
        _controller.animateToItem(
          flatIndex,
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeInOut,
        );
      }
      return;
    }
    // 순환 휠(looping: true)은 CupertinoPicker가 실제 스크롤 위치를
    // 0~length-1로 접지 않고 무한히 증가/감소하는 절대 인덱스로 유지한다.
    // 그런데 이전 코드는 목표 위치를 항상 접힌 flatIndex(0~length-1)로만
    // animateToItem 했다 — 실제 절대 위치가 예를 들어 47이었다면(47%12=11),
    // flatIndex=0으로 애니메이션할 때 거리 47칸을 전부 훑고 지나가
    // "한 바퀴 드르륵 도는" 것처럼 보였다(사용자 지적, 2026-07-24).
    // 실제 절대 위치를 기준으로 최단 순환 거리만큼만 이동시킨다.
    final currentAbsolute = _controller.selectedItem;
    final currentFlatIndex = currentAbsolute % length;
    var delta = flatIndex - currentFlatIndex;
    final half = length ~/ 2;
    if (delta > half) {
      delta -= length;
    } else if (delta < -half) {
      delta += length;
    }
    if (delta == 0) {
      return;
    }
    _controller.animateToItem(
      currentAbsolute + delta,
      duration: const Duration(milliseconds: 200),
      curve: Curves.easeInOut,
    );
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return CupertinoPicker(
      scrollController: _controller,
      itemExtent: widget.itemExtent,
      magnification: 1.05,
      squeeze: 1.08,
      useMagnifier: true,
      selectionOverlay: const SizedBox.shrink(),
      looping: widget.looping,
      onSelectedItemChanged: (index) => widget.onChanged(widget.values[index]),
      children: widget.values
          .map(
            (value) => Center(
              child: Text(
                widget.labelBuilder(value),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                      fontWeight: value == widget.selected
                          ? FontWeight.w900
                          : FontWeight.w600,
                      color: value == widget.selected
                          ? PlanFlowColors.primary
                          : PlanFlowColors.textSecondary,
                    ),
              ),
            ),
          )
          .toList(growable: false),
    );
  }
}

String _shortDate(DateTime value) {
  return '${value.year % 100}. ${value.month}. ${value.day}.(${_weekday(value)})';
}

String _weekday(DateTime value) {
  const labels = <int, String>{
    DateTime.monday: '월',
    DateTime.tuesday: '화',
    DateTime.wednesday: '수',
    DateTime.thursday: '목',
    DateTime.friday: '금',
    DateTime.saturday: '토',
    DateTime.sunday: '일',
  };
  return labels[value.weekday] ?? '';
}

String _timeLabel(DateTime value) {
  final period = value.hour < 12 ? '오전' : '오후';
  final hour = value.hour % 12 == 0 ? 12 : value.hour % 12;
  final minute = value.minute.toString().padLeft(2, '0');
  return '$period $hour:$minute';
}

int _nearestFive(int minute) {
  final rounded = ((minute / 5).round() * 5).clamp(0, 55);
  return rounded.toInt();
}
