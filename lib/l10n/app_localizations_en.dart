// ignore: unused_import
import 'package:intl/intl.dart' as intl;
import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for English (`en`).
class AppLocalizationsEn extends AppLocalizations {
  AppLocalizationsEn([String locale = 'en']) : super(locale);

  @override
  String get appName => 'PlanFlow';

  @override
  String get homeTab => 'Home';

  @override
  String get calendarTab => 'Calendar';

  @override
  String get settingsTab => 'Settings';

  @override
  String get loginTitle => 'Log in';

  @override
  String get signUpTitle => 'Sign up';

  @override
  String get passwordResetTitle => 'Find password';

  @override
  String get loginSubtitle =>
      'Log in with email and password, or start with a social account below.';

  @override
  String get signUpSubtitle =>
      'Create an account to keep your schedule data safely separated by user.';

  @override
  String get passwordResetSubtitle =>
      'We will send a password reset link to your registered email.';

  @override
  String get emailLogin => 'Email login';

  @override
  String get simpleLogin => 'Quick login';

  @override
  String get email => 'Email';

  @override
  String get password => 'Password';

  @override
  String get confirmPassword => 'Confirm password';

  @override
  String get name => 'Name';

  @override
  String get loginWithEmail => 'Log in with email';

  @override
  String get signUpWithEmail => 'Sign up with email';

  @override
  String get sendPasswordReset => 'Send password reset email';

  @override
  String get forgotPassword => 'Forgot your password?';

  @override
  String get backToLogin => 'Back to login';

  @override
  String get googleContinue => 'Continue with Google';

  @override
  String get kakaoContinue => 'Continue with Kakao';

  @override
  String get naverContinue => 'Continue with Naver';

  @override
  String get appleContinue => 'Continue with Apple';

  @override
  String get supabaseLoginMissing =>
      'Supabase build settings are required before login.';

  @override
  String get supabaseSocialMissing =>
      'Supabase build settings are required before social login.';

  @override
  String get invalidEmail => 'Please enter a valid email.';

  @override
  String get shortPassword => 'Password must be at least 6 characters.';

  @override
  String get passwordMismatch => 'Password confirmation does not match.';

  @override
  String get loginSessionFailed =>
      'Could not verify the login session. Please try again shortly.';

  @override
  String get signUpEmailSent =>
      'We sent a verification email. If this email is already registered, a new email may not arrive. Please log in with the existing account or use password reset.';

  @override
  String get signUpSessionFailed =>
      'Could not verify the sign-up session. Please try logging in again.';

  @override
  String get passwordResetSent =>
      'We sent a password reset email. Please check your inbox.';

  @override
  String passwordResetCooldown(int seconds) {
    return 'You can send again in ${seconds}s';
  }

  @override
  String get oauthLaunchFailed =>
      'Could not open the login window. Please check your browser settings.';

  @override
  String get authInvalidCredentials => 'Email or password is incorrect.';

  @override
  String get authEmailNotConfirmed =>
      'Email verification is not complete yet. Please check your inbox.';

  @override
  String get authAlreadyRegistered =>
      'This email is already registered. Please log in instead.';

  @override
  String get authGenericError =>
      'Authentication failed. Please check your settings and input.';

  @override
  String get voiceInputTitle => 'Voice input';

  @override
  String get voiceInputIntro => 'Speak or type, then review right away.';

  @override
  String get voiceGuideTitle => 'Try saying this';

  @override
  String get voiceGuideFooter =>
      'Including time, place, and repeat details makes it more accurate.';

  @override
  String get voiceListenIdle =>
      'Tap the button below to speak, or type directly.';

  @override
  String get voiceListenActive =>
      'Listening on-device. You can keep speaking until you tap Done.';

  @override
  String voiceListenRestarted(int count) {
    return 'Voice recognition continued $count times. Previous speech is kept.';
  }

  @override
  String get voiceTranscriptTitle => 'Voice text / direct input';

  @override
  String get voiceInputHint => 'Type here';

  @override
  String get voiceListeningContinue => 'Still listening.';

  @override
  String get voiceCheckRecognized => 'Please review the recognized text.';

  @override
  String get voicePrimaryStart => 'Enter schedule by voice';

  @override
  String get voiceDone => 'Done';

  @override
  String get voiceClearAll => 'Clear all';

  @override
  String get voiceClearAllCompact => 'Clear';

  @override
  String get voiceDeleteLast => 'Delete last word';

  @override
  String get voiceDeleteLastCompact => 'Last';

  @override
  String get voiceManualInput => 'Direct input';

  @override
  String get voiceManualInputCompact => 'Type';

  @override
  String get voiceCancelTooltip => 'Cancel voice input';

  @override
  String get voiceAutoRestarted =>
      'Voice recognition continued automatically. Keep speaking until you tap Done.';

  @override
  String get voiceNoResult =>
      'No voice result was recognized. Continue by typing directly.';

  @override
  String get voiceFailed =>
      'Could not process voice input. Continue by typing directly.';

  @override
  String get voiceCancelled =>
      'Voice input was cancelled. You can start again.';

  @override
  String get voiceClearedEmpty => 'Input was cleared.';

  @override
  String get voiceDeletedLast => 'Deleted the last word.';

  @override
  String get voiceClearedAll =>
      'Cleared all input. Speak again or type directly.';

  @override
  String get settingsTitle => 'Settings';

  @override
  String get resetDefaultsTooltip => 'Reset to defaults';

  @override
  String get regionSettingsTitle => 'Country / Time';

  @override
  String get regionSettingsSubtitle =>
      'Choose the schedule time zone and app language.';

  @override
  String get countryLabel => 'Country';

  @override
  String get calendarSyncTitle => 'Calendar sync';

  @override
  String get backupRestoreTitle => 'Backup and restore';

  @override
  String get korea => 'South Korea';

  @override
  String get unitedStates => 'United States';

  @override
  String get japan => 'Japan';

  @override
  String get unitedKingdom => 'United Kingdom';

  @override
  String get germany => 'Germany';

  @override
  String get france => 'France';

  @override
  String get australia => 'Australia';

  @override
  String get eventCreateTitle => 'Create event';

  @override
  String get eventEditTitle => 'Edit event';

  @override
  String get save => 'Save';

  @override
  String get saving => 'Saving...';

  @override
  String get cancel => 'Cancel';

  @override
  String get apply => 'Apply';

  @override
  String get titleField => 'Title';

  @override
  String get locationField => 'Location';

  @override
  String get memoField => 'Memo';

  @override
  String get suppliesField => 'Supplies';

  @override
  String get dateTimePickerTitle => 'Choose date and time';

  @override
  String get hourLabel => 'Hour';

  @override
  String get minuteLabel => 'Minute';

  @override
  String get groupEventReportSheetTitle => 'Report event';

  @override
  String get groupEventReportSheetSubtitle =>
      'Report a problem with this shared event to the operators.';

  @override
  String get reportReasonInappropriate => 'Inappropriate content';

  @override
  String get reportReasonSpam => 'Spam/Ads';

  @override
  String get reportReasonHarassment => 'Harassment or harm';

  @override
  String get reportReasonOther => 'Other';

  @override
  String get groupEventReportDetailLabel => 'Details (optional)';

  @override
  String get groupEventReportDetailHint =>
      'Describe the problem. (max 500 characters)';

  @override
  String get groupEventReportSubmit => 'Report';

  @override
  String get groupEventReportSubmitting => 'Reporting...';

  @override
  String get groupEventReportSuccess => 'Your report has been submitted.';

  @override
  String get groupEventReportAlreadyReported => 'Already reported';

  @override
  String get groupEventReportFailed =>
      'Could not submit the report. Please try again later.';

  @override
  String get groupEventReportActionTooltip => 'Report event';

  @override
  String get groupEventReportPolicyLink => 'Report policy & terms';

  @override
  String get termsGateTitle => 'Terms of Service';

  @override
  String get termsGateBody =>
      'Schedules shared to a group are visible to all invited members. Please agree to the Terms of Service to continue.';

  @override
  String get termsGateViewTerms => 'View Terms of Service';

  @override
  String get termsGateAccept => 'Agree and continue';

  @override
  String get termsGateLater => 'Later';

  @override
  String get appUpdateAvailableTitle => 'Update available';

  @override
  String get appUpdateAvailableMessage =>
      'A new version is available. Would you like to update from the App Store?';

  @override
  String get appUpdateLater => 'Later';

  @override
  String get appUpdateNow => 'Update';

  @override
  String get appUpdateStoreOpenFailed =>
      'Could not open the App Store. Please try again later.';

  @override
  String get featureTourSkip => 'Skip';

  @override
  String get featureTourRestart => 'Restart';

  @override
  String get featureTourBack => 'Back';

  @override
  String get featureTourNext => 'Next';

  @override
  String get featureTourFinish => 'Finish';

  @override
  String featureTourStep(int current) {
    return 'Step $current of 3';
  }

  @override
  String get featureTourSample => 'Practice sample · no real schedule';

  @override
  String get featureTourCreateTitle => 'Create a practice schedule';

  @override
  String get featureTourCreateHint => 'Enter a title and confirm to continue.';

  @override
  String get featureTourTitleLabel => 'Schedule title';

  @override
  String get featureTourCreateAction => 'Create practice schedule';

  @override
  String get featureTourTitleRequired => 'Enter a sample title to continue.';

  @override
  String get featureTourEditTitle => 'Change the sample time';

  @override
  String get featureTourEditHint =>
      'Choose a time or move it forward by 30 minutes.';

  @override
  String get featureTourChooseTime => 'Choose time';

  @override
  String get featureTourAddThirty => 'Add 30 minutes';

  @override
  String get featureTourConfirmTime => 'Confirm sample time';

  @override
  String get featureTourPreviewTitle => 'Reminder preview';

  @override
  String get featureTourPreviewHint =>
      'Examples only. No alarms will be created.';

  @override
  String get featureTourPrep => 'Preparation reminder · 15 minutes earlier';

  @override
  String get featureTourDeparture =>
      'Leave reminder · travel 20 min + 10 min buffer';

  @override
  String get featureTourSampleTime => 'Sample schedule time';

  @override
  String get featureTourDateLabel => 'Sample date';

  @override
  String get featureTourRestarted => 'Practice restarted';

  @override
  String get featureTourChooseDate => 'Choose date';

  @override
  String get featureTourSaveFailed =>
      'Could not save your completion mark. Please try again.';

  @override
  String get featureTourSaveRetry => 'Retry';

  @override
  String voiceTourStep(Object current) {
    return 'Step $current of 4';
  }

  @override
  String get voiceTourPhaseCreateTitle => 'Create a schedule by voice';

  @override
  String get voiceTourPhaseCreateHint =>
      'Tap the mic and say the example sentence. Nothing is saved until you press Save.';

  @override
  String get voiceTourExampleCreate => 'Example: 내일 오전 9시에 강남역에서 팀장님과 면담';

  @override
  String get voiceTourPhaseQueryTitle => 'Ask for your schedule by voice';

  @override
  String get voiceTourPhaseQueryHint =>
      'Ask about the schedule you just saved.';

  @override
  String get voiceTourExampleQuery => 'Example: 내일 일정 보여줘';

  @override
  String get voiceTourPhaseEditTitle => 'Change a time by voice';

  @override
  String get voiceTourPhaseEditHint =>
      'Move the first listed schedule\'s time. It stays unchanged until you save.';

  @override
  String get voiceTourExampleEdit => 'Example: 첫 번째 일정 오후 1시로 미뤄줘';

  @override
  String get voiceTourPhaseDetailTitle => 'Check the saved schedule';

  @override
  String get voiceTourPhaseDetailHint =>
      'Open the edited schedule and see what was actually stored.';

  @override
  String get voiceTourMicStart => 'Speak with the mic';

  @override
  String get voiceTourMicStop => 'Finish speaking';

  @override
  String get voiceTourCancelMic => 'Cancel';

  @override
  String get voiceTourPreparing => 'Preparing. Please wait a moment.';

  @override
  String get voiceTourListening => 'Listening';

  @override
  String get voiceTourTranscriptHint => 'Recognized speech appears here';

  @override
  String get voiceTourCreatePreviewTitle => 'Recognized schedule';

  @override
  String get voiceTourPreviewTitleLabel => 'Title';

  @override
  String get voiceTourPreviewDate => 'Date';

  @override
  String get voiceTourPreviewTime => 'Time';

  @override
  String get voiceTourPreviewLocation => 'Location';

  @override
  String get voiceTourPreviewLocationEmpty => 'None';

  @override
  String get voiceTourPreviewNote => 'Not saved yet. Press Save to apply it.';

  @override
  String get voiceTourSaveCreate => 'Save this schedule';

  @override
  String get voiceTourResultsTitle => 'Saved schedules';

  @override
  String get voiceTourResultsEmpty => 'No matching schedules.';

  @override
  String get voiceTourEditPreviewTitle => 'Time change preview';

  @override
  String get voiceTourEditPreviewFrom => 'Current time';

  @override
  String get voiceTourEditPreviewTo => 'New time';

  @override
  String get voiceTourEditPreviewNote =>
      'The current time stays until you save.';

  @override
  String get voiceTourSaveEdit => 'Save the change';

  @override
  String get voiceTourOpenUpdated => 'Open the saved schedule';

  @override
  String get voiceTourDetailSavedTitle => 'Saved schedule';

  @override
  String get voiceTourDetailEventTime => 'Schedule time';

  @override
  String get voiceTourDetailDeparture => 'Departure time';

  @override
  String get voiceTourDetailPreparation => 'Preparation time';

  @override
  String get voiceTourExampleNote =>
      'Example values only. No real route ETA, real calendar entry, or notification is created. (Travel 20 + buffer 10, prep 15 minutes before)';

  @override
  String get voiceTourFinishLocked =>
      'Open the saved schedule to unlock Finish.';

  @override
  String get voiceTourErrorPermission =>
      'Microphone permission is needed. Allow it and try again.';

  @override
  String get voiceTourErrorLocale =>
      'Voice practice is not available in this language.';

  @override
  String get voiceTourErrorSilence =>
      'No speech was recognized. Please try again.';

  @override
  String get voiceTourErrorUnavailable =>
      'Voice input is unavailable right now. Try again shortly, or practice by typing.';

  @override
  String get voiceTourUnsupported =>
      'Could not understand that sentence. Please include a date and a time like the example.';

  @override
  String get voiceTourTextMode => 'Practice by typing';

  @override
  String get voiceTourTextLabel => 'Typed input (not voice)';

  @override
  String get voiceTourTextHint =>
      'Type the example sentence. It is processed exactly like voice.';

  @override
  String get voiceTourTextSubmit => 'Submit';
}
