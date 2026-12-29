import 'korean_clock_time.dart';

const koreanCalendarYearPattern = r'(?:내년|작년|올해|금년|지난해|\d{4}\s*년)';

final koreanMonthDayPattern = RegExp(
  r'(?<![가-힣a-zA-Z0-9])(?:지난\s*)?'
  '(?:(?<year>$koreanCalendarYearPattern)\\s*)?'
  r'(?<month>\d{1,2})\s*월\s*(?<day>\d{1,2})\s*일'
  '(?:(?:은|는|이|가|도)(?![가-힣])|$koreanCalendarDateEnd|'
  r'(?=(?:에)?(?:무슨|뭐|일정|스케줄|약속)))',
);

final _pastDateCue = RegExp(
  r'(?<![가-힣])지난\s*\d{1,2}\s*월|'
  r'(?:있었|없었|뭐였|였었|였어|였나|였는지|였지|했었|했어|했나|했는지|했지)'
  r'(?:어요|나요|는지|죠|지|나|어|요)?\s*[?.!]?\s*$',
);

bool hasKoreanPastDateCue(String text) => _pastDateCue.hasMatch(text);

DateTime? resolveKoreanMonthDay(RegExpMatch? match, DateTime reference) {
  if (match == null) return null;
  return resolveKoreanCalendarDate(
    reference: reference,
    yearText: match.namedGroup('year'),
    month: int.parse(match.namedGroup('month')!),
    day: int.parse(match.namedGroup('day')!),
    keepPast: hasKoreanPastDateCue(match.input),
  );
}

DateTime? resolveKoreanCalendarDate({
  required DateTime reference,
  required int day,
  int? month,
  String? yearText,
  bool keepPast = false,
  DateTime? rangeStart,
}) {
  final anchor = rangeStart ?? reference;
  final specifiedYear = switch (yearText) {
    '내년' => reference.year + 1,
    '작년' || '지난해' => reference.year - 1,
    '올해' || '금년' => reference.year,
    final String value => int.tryParse(value.replaceFirst(RegExp(r'\s*년$'), '')),
    null => null,
  };
  var year = specifiedYear ?? anchor.year;
  var resolvedMonth = month ?? anchor.month;
  final beforeAnchor = resolvedMonth < anchor.month ||
      (resolvedMonth == anchor.month && day < anchor.day);
  if (specifiedYear == null && beforeAnchor) {
    if (rangeStart != null && month == null) {
      if (++resolvedMonth == 13) {
        resolvedMonth = 1;
        year++;
      }
    } else if (rangeStart != null || (month != null && !keepPast)) {
      year++;
    }
  }
  final date = DateTime(year, resolvedMonth, day);
  return date.year == year && date.month == resolvedMonth && date.day == day
      ? date
      : null;
}
