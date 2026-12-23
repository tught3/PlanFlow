// ignore: unused_import
import 'package:intl/intl.dart' as intl;
import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for Korean (`ko`).
class AppLocalizationsKo extends AppLocalizations {
  AppLocalizationsKo([String locale = 'ko']) : super(locale);

  @override
  String get appName => 'PlanFlow';

  @override
  String get homeTab => '홈';

  @override
  String get calendarTab => '일정';

  @override
  String get settingsTab => '설정';

  @override
  String get loginTitle => '로그인';

  @override
  String get signUpTitle => '회원가입';

  @override
  String get passwordResetTitle => '비밀번호 찾기';

  @override
  String get loginSubtitle => '이메일과 비밀번호로 먼저 로그인하거나, 아래 소셜 계정으로 바로 시작하세요.';

  @override
  String get signUpSubtitle => '계정을 만들면 일정 데이터가 사용자별로 안전하게 저장됩니다.';

  @override
  String get passwordResetSubtitle => '가입한 이메일로 비밀번호 재설정 링크를 보내드립니다.';

  @override
  String get emailLogin => '이메일 로그인';

  @override
  String get simpleLogin => '간편 로그인';

  @override
  String get email => '이메일';

  @override
  String get password => '비밀번호';

  @override
  String get confirmPassword => '비밀번호 확인';

  @override
  String get name => '이름';

  @override
  String get loginWithEmail => '이메일로 로그인';

  @override
  String get signUpWithEmail => '이메일로 회원가입';

  @override
  String get sendPasswordReset => '비밀번호 재설정 메일 보내기';

  @override
  String get forgotPassword => '비밀번호를 잊으셨나요?';

  @override
  String get backToLogin => '로그인으로 돌아가기';

  @override
  String get googleContinue => 'Google로 계속하기';

  @override
  String get kakaoContinue => '카카오로 계속하기';

  @override
  String get naverContinue => '네이버로 계속하기';

  @override
  String get appleContinue => 'Apple로 계속하기';

  @override
  String get supabaseLoginMissing => 'Supabase 빌드 설정값을 먼저 주입해야 로그인할 수 있습니다.';

  @override
  String get supabaseSocialMissing =>
      'Supabase 빌드 설정값을 주입해야 소셜 로그인을 사용할 수 있습니다.';

  @override
  String get invalidEmail => '올바른 이메일을 입력해 주세요.';

  @override
  String get shortPassword => '비밀번호는 최소 6자 이상이어야 합니다.';

  @override
  String get passwordMismatch => '비밀번호 확인이 일치하지 않습니다.';

  @override
  String get loginSessionFailed => '로그인 세션을 확인하지 못했습니다. 잠시 후 다시 시도해 주세요.';

  @override
  String get signUpEmailSent =>
      '인증 메일을 보냈습니다. 이미 가입된 이메일이라면 새 메일이 오지 않을 수 있어요. 기존 계정으로 로그인하거나 비밀번호 찾기를 이용해 주세요.';

  @override
  String get signUpSessionFailed => '회원가입 세션을 확인하지 못했습니다. 로그인으로 다시 시도해 주세요.';

  @override
  String get passwordResetSent => '비밀번호 재설정 메일을 보냈습니다. 메일함을 확인해 주세요.';

  @override
  String passwordResetCooldown(int seconds) {
    return '$seconds초 후 다시 보낼 수 있어요';
  }

  @override
  String get oauthLaunchFailed => '로그인 창을 열지 못했습니다. 브라우저 설정을 확인해 주세요.';

  @override
  String get authInvalidCredentials => '이메일 또는 비밀번호가 올바르지 않습니다.';

  @override
  String get authEmailNotConfirmed => '이메일 인증이 아직 완료되지 않았습니다. 메일함을 확인해 주세요.';

  @override
  String get authAlreadyRegistered => '이미 가입된 이메일입니다. 로그인으로 진행해 주세요.';

  @override
  String get authGenericError => '인증 처리 중 문제가 발생했습니다. 설정과 입력값을 확인해 주세요.';

  @override
  String get voiceInputTitle => '음성 입력';

  @override
  String get voiceInputIntro => '말하거나 직접 입력한 뒤 바로 확인하세요.';

  @override
  String get voiceGuideTitle => '이렇게 말해보세요';

  @override
  String get voiceGuideFooter => '시간, 장소, 반복 표현을 같이 말하면 더 정확해요.';

  @override
  String get voiceListenIdle => '아래 버튼을 눌러 음성으로 말하거나, 직접 입력해 주세요.';

  @override
  String get voiceListenActive => '온디바이스 음성으로 듣는 중입니다. 완료를 누를 때까지 계속 말할 수 있어요.';

  @override
  String voiceListenRestarted(int count) {
    return '음성 인식이 $count번 이어졌어요. 이전 말은 유지됩니다.';
  }

  @override
  String get voiceTranscriptTitle => '음성 원문 / 직접 입력';

  @override
  String get voiceInputHint => '입력해주세요';

  @override
  String get voiceListeningContinue => '계속 듣는 중입니다.';

  @override
  String get voiceCheckRecognized => '인식된 내용을 확인해 주세요.';

  @override
  String get voicePrimaryStart => '음성으로 일정 입력하기';

  @override
  String get voiceDone => '완료';

  @override
  String get voiceClearAll => '전체 지우기';

  @override
  String get voiceClearAllCompact => '전체삭제';

  @override
  String get voiceDeleteLast => '마지막 단어 삭제';

  @override
  String get voiceDeleteLastCompact => '마지막삭제';

  @override
  String get voiceManualInput => '직접 입력';

  @override
  String get voiceManualInputCompact => '직접입력';

  @override
  String get voiceCancelTooltip => '음성 입력 취소';

  @override
  String get voiceAutoRestarted => '음성 인식이 자동으로 이어졌어요. 완료를 누를 때까지 계속 말해 주세요.';

  @override
  String get voiceNoResult => '음성 인식 결과를 확인하지 못했어요. 직접 입력으로 이어가 주세요.';

  @override
  String get voiceFailed => '음성 인식을 처리하지 못했어요. 직접 입력으로 이어가 주세요.';

  @override
  String get voiceCancelled => '음성 입력을 취소했어요. 다시 시작할 수 있습니다.';

  @override
  String get voiceClearedEmpty => '입력 내용이 비었어요.';

  @override
  String get voiceDeletedLast => '마지막 단어를 지웠어요.';

  @override
  String get voiceClearedAll => '전체 입력을 지웠어요.';

  @override
  String get settingsTitle => '설정';

  @override
  String get resetDefaultsTooltip => '기본값으로 되돌리기';

  @override
  String get regionSettingsTitle => '국가/시간';

  @override
  String get regionSettingsSubtitle => '일정 시간대와 앱 언어 기준을 정합니다.';

  @override
  String get countryLabel => '국가';

  @override
  String get calendarSyncTitle => '캘린더 연동';

  @override
  String get backupRestoreTitle => '백업 및 복원';

  @override
  String get korea => '대한민국';

  @override
  String get unitedStates => '미국';

  @override
  String get japan => '일본';

  @override
  String get unitedKingdom => '영국';

  @override
  String get germany => '독일';

  @override
  String get france => '프랑스';

  @override
  String get australia => '호주';

  @override
  String get eventCreateTitle => '일정 만들기';

  @override
  String get eventEditTitle => '일정 편집';

  @override
  String get save => '저장';

  @override
  String get saving => '저장 중...';

  @override
  String get cancel => '취소';

  @override
  String get apply => '적용';

  @override
  String get titleField => '제목';

  @override
  String get locationField => '장소';

  @override
  String get memoField => '메모';

  @override
  String get suppliesField => '준비물';

  @override
  String get dateTimePickerTitle => '날짜와 시간 선택';

  @override
  String get hourLabel => '시';

  @override
  String get minuteLabel => '분';

  @override
  String get groupEventReportSheetTitle => '일정 신고';

  @override
  String get groupEventReportSheetSubtitle => '공유된 일정에 문제가 있으면 운영자에게 신고해 주세요.';

  @override
  String get reportReasonInappropriate => '부적절한 콘텐츠';

  @override
  String get reportReasonSpam => '스팸/광고';

  @override
  String get reportReasonHarassment => '괴롭힘 또는 피해 유발';

  @override
  String get reportReasonOther => '기타';

  @override
  String get groupEventReportDetailLabel => '상세 내용(선택)';

  @override
  String get groupEventReportDetailHint => '어떤 문제가 있는지 적어 주세요. (최대 500자)';

  @override
  String get groupEventReportSubmit => '신고하기';

  @override
  String get groupEventReportSubmitting => '신고 중...';

  @override
  String get groupEventReportSuccess => '신고가 접수되었어요.';

  @override
  String get groupEventReportAlreadyReported => '이미 신고 접수됨';

  @override
  String get groupEventReportFailed => '신고를 보내지 못했어요. 잠시 후 다시 시도해 주세요.';

  @override
  String get groupEventReportActionTooltip => '일정 신고';

  @override
  String get groupEventReportPolicyLink => '신고 정책 및 이용약관';

  @override
  String get termsGateTitle => '이용약관 동의';

  @override
  String get termsGateBody =>
      '그룹에 공유된 일정은 초대된 멤버 모두에게 표시됩니다. 계속하려면 이용약관에 동의해 주세요.';

  @override
  String get termsGateViewTerms => '이용약관 보기';

  @override
  String get termsGateAccept => '동의하고 계속하기';

  @override
  String get termsGateLater => '나중에';

  @override
  String get appUpdateAvailableTitle => '업데이트 가능';

  @override
  String get appUpdateAvailableMessage =>
      '새 버전이 출시되었습니다. App Store에서 업데이트하시겠어요?';

  @override
  String get appUpdateLater => '나중에';

  @override
  String get appUpdateNow => '업데이트';

  @override
  String get appUpdateStoreOpenFailed => 'App Store를 열지 못했습니다. 나중에 다시 시도해 주세요.';

  @override
  String get featureTourSkip => '건너뛰기';

  @override
  String get featureTourRestart => '다시 시작';

  @override
  String get featureTourBack => '이전';

  @override
  String get featureTourNext => '다음';

  @override
  String get featureTourFinish => '완료';

  @override
  String featureTourStep(int current) {
    return '3단계 중 $current단계';
  }

  @override
  String get featureTourSample => '연습용 예시 · 실제 일정이 아닙니다';

  @override
  String get featureTourCreateTitle => '연습 일정 만들기';

  @override
  String get featureTourCreateHint => '제목을 입력하고 확인하면 다음 단계로 넘어갑니다.';

  @override
  String get featureTourTitleLabel => '일정 제목';

  @override
  String get featureTourCreateAction => '연습 일정 만들기';

  @override
  String get featureTourTitleRequired => '계속하려면 예시 제목을 입력하세요.';

  @override
  String get featureTourEditTitle => '예시 시간 바꾸기';

  @override
  String get featureTourEditHint => '시간을 고르거나 30분 뒤로 옮겨 보세요.';

  @override
  String get featureTourChooseTime => '시간 선택';

  @override
  String get featureTourAddThirty => '30분 뒤로';

  @override
  String get featureTourConfirmTime => '예시 시간 확인';

  @override
  String get featureTourPreviewTitle => '알림 미리보기';

  @override
  String get featureTourPreviewHint => '예시일 뿐이며 알람이 설정되지 않습니다.';

  @override
  String get featureTourPrep => '준비 알림 · 15분 전';

  @override
  String get featureTourDeparture => '출발 알림 · 이동 20분 + 여유 10분';

  @override
  String get featureTourSampleTime => '예시 일정 시간';

  @override
  String get featureTourDateLabel => '예시 날짜';

  @override
  String get featureTourRestarted => '연습을 다시 시작했어요';

  @override
  String get featureTourChooseDate => '날짜 선택';

  @override
  String get featureTourSaveFailed => '완료 표시를 저장하지 못했어요. 다시 시도해 주세요.';

  @override
  String get featureTourSaveRetry => '다시 시도';

  @override
  String voiceTourStep(Object current) {
    return '4단계 중 $current단계';
  }

  @override
  String get voiceTourPhaseCreateTitle => '말로 일정 등록하기';

  @override
  String get voiceTourPhaseCreateHint =>
      '마이크를 누르고 예시 문장을 말해 보세요. 인식된 일정은 저장을 누르기 전까지 반영되지 않아요.';

  @override
  String get voiceTourExampleCreate => '예시: 내일 오전 9시에 강남역에서 팀장님과 면담';

  @override
  String get voiceTourPhaseQueryTitle => '말로 일정 물어보기';

  @override
  String get voiceTourPhaseQueryHint => '방금 저장한 일정을 말로 물어봐 보세요.';

  @override
  String get voiceTourExampleQuery => '예시: 내일 일정 보여줘';

  @override
  String get voiceTourPhaseEditTitle => '말로 시간 바꾸기';

  @override
  String get voiceTourPhaseEditHint =>
      '조회된 목록의 첫 번째 일정 시간을 바꿔 보세요. 저장 전까지는 바뀌지 않아요.';

  @override
  String get voiceTourExampleEdit => '예시: 첫 번째 일정 오후 1시로 미뤄줘';

  @override
  String get voiceTourPhaseDetailTitle => '저장된 일정 확인하기';

  @override
  String get voiceTourPhaseDetailHint => '시간을 바꾼 뒤 저장된 일정을 열어 그대로 확인해 보세요.';

  @override
  String get voiceTourMicStart => '마이크로 말하기';

  @override
  String get voiceTourMicStop => '말 끝내기';

  @override
  String get voiceTourCancelMic => '취소';

  @override
  String get voiceTourPreparing => '준비 중이에요. 잠시만 기다려 주세요.';

  @override
  String get voiceTourListening => '듣고 있어요';

  @override
  String get voiceTourTranscriptHint => '인식된 문장이 여기에 보여요';

  @override
  String get voiceTourCreatePreviewTitle => '인식된 일정';

  @override
  String get voiceTourPreviewTitleLabel => '제목';

  @override
  String get voiceTourPreviewDate => '날짜';

  @override
  String get voiceTourPreviewTime => '시간';

  @override
  String get voiceTourPreviewLocation => '장소';

  @override
  String get voiceTourPreviewLocationEmpty => '없음';

  @override
  String get voiceTourPreviewNote => '아직 저장되지 않았어요. 저장을 눌러야 반영됩니다.';

  @override
  String get voiceTourSaveCreate => '이 일정 저장';

  @override
  String get voiceTourResultsTitle => '저장된 일정';

  @override
  String get voiceTourResultsEmpty => '조회된 일정이 없어요.';

  @override
  String get voiceTourEditPreviewTitle => '시간 변경 미리보기';

  @override
  String get voiceTourEditPreviewFrom => '기존 시간';

  @override
  String get voiceTourEditPreviewTo => '새 시간';

  @override
  String get voiceTourEditPreviewNote => '저장 전까지 기존 시간이 유지됩니다.';

  @override
  String get voiceTourSaveEdit => '변경 저장';

  @override
  String get voiceTourOpenUpdated => '저장된 일정 열어 보기';

  @override
  String get voiceTourDetailSavedTitle => '저장된 일정';

  @override
  String get voiceTourDetailEventTime => '일정 시간';

  @override
  String get voiceTourDetailDeparture => '출발 시간';

  @override
  String get voiceTourDetailPreparation => '준비 시간';

  @override
  String get voiceTourExampleNote =>
      '예시 값이에요. 실제 경로 계산·실제 일정·알림이 만들어지지 않아요. (이동 20분 + 여유 10분, 준비 15분 전)';

  @override
  String get voiceTourFinishLocked => '저장된 일정을 열어 확인하면 완료할 수 있어요.';

  @override
  String get voiceTourErrorPermission => '마이크 권한이 필요해요. 권한을 허용한 뒤 다시 시도해 주세요.';

  @override
  String get voiceTourErrorLocale => '현재 언어는 음성 입력으로 연습할 수 없어요.';

  @override
  String get voiceTourErrorSilence => '음성이 인식되지 않았어요. 다시 말해 보세요.';

  @override
  String get voiceTourErrorUnavailable =>
      '지금 음성 입력을 사용할 수 없어요. 잠시 후 다시 시도하거나 직접 입력으로 연습해 보세요.';

  @override
  String get voiceTourUnsupported => '문장을 이해하지 못했어요. 예시처럼 날짜와 시간을 함께 말해 주세요.';

  @override
  String get voiceTourTextMode => '직접 입력으로 연습';

  @override
  String get voiceTourTextLabel => '직접 입력 (음성 아님)';

  @override
  String get voiceTourTextHint => '예시 문장을 직접 입력하세요. 음성과 같은 방식으로 처리됩니다.';

  @override
  String get voiceTourTextSubmit => '입력 완료';
}
