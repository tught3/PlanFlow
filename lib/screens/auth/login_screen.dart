import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import '../../core/constants.dart';
import '../../core/analytics_service.dart';
import '../../core/env.dart';
import '../../core/theme.dart';
import '../../providers/auth_provider.dart';
import '../../services/auth_service.dart';
import '../../services/oauth_callback_handler.dart';
import '../../l10n/app_l10n.dart';

enum _AuthMode {
  login,
  signUp,
  reset,
}

class LoginScreen extends StatefulWidget {
  const LoginScreen({
    super.key,
    AuthService? authService,
  }) : _authService = authService;

  final AuthService? _authService;

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> with WidgetsBindingObserver {
  final _emailController = TextEditingController();
  final _passwordController = TextEditingController();
  final _confirmPasswordController = TextEditingController();
  final _nameController = TextEditingController();
  final _nameFocusNode = FocusNode();
  final _emailFocusNode = FocusNode();
  final _passwordFocusNode = FocusNode();
  final _confirmPasswordFocusNode = FocusNode();
  final _scrollController = ScrollController();
  final _messageKey = GlobalKey();

  // nullable 필드는 null이라는 자연스러운 미초기화값이 있으므로 late를 쓰지
  // 않는다. late + nullable 조합은 초기화 전에 읽으면 LateInitializationError로
  // 크래시하는데(실증: +75 소셜로그인 크래시), null 기본값이면 모든 읽기 지점의
  // null 체크가 그대로 안전하게 동작한다.
  AuthService? _authService;

  _AuthMode _mode = _AuthMode.login;
  bool _isLoading = false;
  int? _activeOAuthAttemptRevision;
  String? _message;
  bool _isError = false;

  // 비밀번호 재설정 메일 재발송 간격. 같은 화면 세션에서는 이메일을 바꿔도
  // 쿨다운을 유지해 메일 연타 발송을 막는다.
  static const Duration _passwordResetCooldown = Duration(seconds: 60);
  Timer? _resetCooldownTimer;
  int _resetCooldownSeconds = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _authService = AppEnv.isSupabaseReady
        ? widget._authService ?? AuthService()
        : widget._authService;
    authProvider.addListener(_onAuthProviderChanged);
    OAuthCallbackHandler.latestUserMessage.addListener(_handleOAuthMessage);
  }

  @override
  void dispose() {
    _resetCooldownTimer?.cancel();
    _resetCooldownTimer = null;
    WidgetsBinding.instance.removeObserver(this);
    authProvider.removeListener(_onAuthProviderChanged);
    OAuthCallbackHandler.latestUserMessage.removeListener(_handleOAuthMessage);
    _emailController.dispose();
    _passwordController.dispose();
    _confirmPasswordController.dispose();
    _nameController.dispose();
    _scrollController.dispose();
    _nameFocusNode.dispose();
    _emailFocusNode.dispose();
    _passwordFocusNode.dispose();
    _confirmPasswordFocusNode.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && _isLoading) {
      unawaited(_resolvePendingOAuthOnResume());
    }
  }

  void _onAuthProviderChanged() {
    if (!mounted) return;
    // Supabase 초기화가 완료되면 _authService를 지연 초기화
    if (AppEnv.isSupabaseReady && _authService == null) {
      _authService = widget._authService ?? AuthService();
    }
    setState(() {});
  }

  void _handleOAuthMessage() {
    final message = OAuthCallbackHandler.latestUserMessage.value;
    final messageRevision = OAuthCallbackHandler.latestUserMessageRevision;
    if (message != null &&
        _activeOAuthAttemptRevision != null &&
        messageRevision != _activeOAuthAttemptRevision) {
      return;
    }
    if (authProvider.isSignedIn) {
      OAuthCallbackHandler.clearLatestUserMessage();
      if (mounted) {
        setState(() {
          _isLoading = false;
          _activeOAuthAttemptRevision = null;
          _message = null;
        });
      }
      return;
    }
    if (message != null && message.trim().isNotEmpty) {
      if (mounted) {
        setState(() {
          _isLoading = false;
          _activeOAuthAttemptRevision = null;
        });
      }
      _setMessage(message);
    }
  }

  bool get _isResetCooldownActive => _resetCooldownSeconds > 0;

  void _startResetCooldown() {
    _resetCooldownTimer?.cancel();
    _resetCooldownTimer = null;
    setState(() {
      _resetCooldownSeconds = _passwordResetCooldown.inSeconds;
    });
    _resetCooldownTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted) {
        timer.cancel();
        return;
      }
      if (_resetCooldownSeconds <= 1) {
        timer.cancel();
        _resetCooldownTimer = null;
        setState(() {
          _resetCooldownSeconds = 0;
        });
        return;
      }
      setState(() {
        _resetCooldownSeconds -= 1;
      });
    });
  }

  Future<void> _submit() async {
    final l10n = appL10n(context);
    if (_mode == _AuthMode.reset && _isResetCooldownActive) {
      return;
    }
    final authService = _authService;
    FocusScope.of(context).unfocus();
    if (!AppEnv.isSupabaseReady || authService == null) {
      _setMessage(l10n.supabaseLoginMissing);
      return;
    }

    final validationMessage = _validate();
    if (validationMessage != null) {
      _setMessage(validationMessage);
      return;
    }

    setState(() {
      _isLoading = true;
      _message = null;
    });

    var keepLoadingForNavigation = false;
    try {
      if (_mode == _AuthMode.login) {
        await authService.signInWithEmail(
          email: _emailController.text,
          password: _passwordController.text,
        );
        final signedIn = await authProvider.syncCurrentSession();
        if (mounted && signedIn) {
          keepLoadingForNavigation = true;
          unawaited(AnalyticsService.logLogin(method: 'email'));
        } else if (mounted) {
          _setMessage(l10n.loginSessionFailed);
        }
      } else if (_mode == _AuthMode.signUp) {
        OAuthCallbackHandler.markPendingEmailConfirmation();
        final response = await authService.signUpWithEmail(
          email: _emailController.text,
          password: _passwordController.text,
          name: _nameController.text,
        );
        if (response.session == null) {
          _setMessage(
            l10n.signUpEmailSent,
            isError: false,
          );
          _setMode(_AuthMode.login, keepMessage: true);
        } else if (mounted) {
          OAuthCallbackHandler.clearPendingCallback();
          final signedIn = await authProvider.syncCurrentSession();
          if (mounted && signedIn) {
            keepLoadingForNavigation = true;
            unawaited(AnalyticsService.logSignUp(method: 'email'));
          } else if (mounted) {
            _setMessage(l10n.signUpSessionFailed);
          }
        }
      } else {
        await authService.sendPasswordResetEmail(_emailController.text);
        if (mounted) {
          _startResetCooldown();
        }
        _setMessage(
          l10n.passwordResetSent,
          isError: false,
        );
      }
    } catch (error) {
      if (_mode == _AuthMode.signUp) {
        OAuthCallbackHandler.clearPendingCallback();
      }
      _setMessage(_friendlyAuthMessage(error));
    } finally {
      if (mounted && !keepLoadingForNavigation) {
        setState(() {
          _isLoading = false;
        });
      }
    }
  }

  Future<void> _socialLogin(PlanFlowOAuthProvider provider) async {
    final l10n = appL10n(context);
    final authService = _authService;
    if (!AppEnv.isSupabaseReady || authService == null) {
      _setMessage(l10n.supabaseSocialMissing);
      return;
    }

    setState(() {
      _isLoading = true;
      _message = null;
    });

    var keepLoadingForCallback = false;
    final attemptRevision = OAuthCallbackHandler.markPendingLogin(provider);
    _activeOAuthAttemptRevision = attemptRevision;
    try {
      final launched = await authService.signInWithOAuth(provider);
      if (!launched) {
        OAuthCallbackHandler.clearPendingLogin(attemptRevision);
        if (_activeOAuthAttemptRevision == attemptRevision) {
          _setMessage(l10n.oauthLaunchFailed);
        }
      } else {
        keepLoadingForCallback = true;
      }
    } on AppleSignInCanceledException {
      // iOS 네이티브 Apple 로그인에서 사용자가 시트를 닫은 경우.
      // 실패가 아니므로 안내 문구 없이 조용히 로딩만 해제한다.
      OAuthCallbackHandler.clearPendingLogin(attemptRevision);
    } catch (error) {
      OAuthCallbackHandler.clearPendingLogin(attemptRevision);
      if (_activeOAuthAttemptRevision == attemptRevision) {
        _setMessage(_friendlyAuthMessage(error));
      }
    } finally {
      if (mounted &&
          !keepLoadingForCallback &&
          _activeOAuthAttemptRevision == attemptRevision) {
        setState(() {
          _activeOAuthAttemptRevision = null;
          _isLoading = false;
        });
      }
    }
  }

  Future<void> _resolvePendingOAuthOnResume() async {
    final attemptRevision = _activeOAuthAttemptRevision;
    if (attemptRevision == null ||
        OAuthCallbackHandler.pendingLoginRevision != attemptRevision) {
      return;
    }
    // Provider account choosers/browser tabs return to the app on cancellation.
    // A short settling window allows a successful deep-link/session event to win
    // without leaving the login screen blocked for several seconds.
    await Future<void>.delayed(const Duration(milliseconds: 900));
    if (!mounted ||
        !_isLoading ||
        _activeOAuthAttemptRevision != attemptRevision ||
        OAuthCallbackHandler.pendingLoginRevision != attemptRevision) {
      return;
    }
    if (OAuthCallbackHandler.latestUserMessage.value != null) {
      return;
    }

    final signedIn = await authProvider.syncCurrentSession();
    if (!mounted ||
        !_isLoading ||
        _activeOAuthAttemptRevision != attemptRevision ||
        OAuthCallbackHandler.pendingLoginRevision != attemptRevision) {
      return;
    }
    if (signedIn) {
      setState(() {
        _isLoading = false;
        _activeOAuthAttemptRevision = null;
      });
      return;
    }

    final method = switch (OAuthCallbackHandler.pendingLoginMethod) {
      'naver' => '네이버',
      'kakao' => '카카오',
      'google' => 'Google',
      'apple' => 'Apple',
      _ => '소셜',
    };
    OAuthCallbackHandler.clearPendingLogin(attemptRevision);
    _activeOAuthAttemptRevision = null;
    _setMessage(
      '$method 인증이 완료되지 않았어요. 브라우저에서 PlanFlow로 돌아오기 허용을 확인한 뒤 다시 시도해 주세요.',
    );
    setState(() {
      _isLoading = false;
    });
  }

  void _cancelPendingOAuthLogin() {
    final attemptRevision = _activeOAuthAttemptRevision;
    if (attemptRevision == null) return;
    OAuthCallbackHandler.clearPendingLogin(attemptRevision);
    setState(() {
      _activeOAuthAttemptRevision = null;
      _isLoading = false;
      _message = '로그인이 취소되었습니다. 다른 로그인 방법을 선택할 수 있어요.';
      _isError = false;
    });
  }

  String? _validate() {
    final email = _emailController.text.trim();
    final password = _passwordController.text;

    if (email.isEmpty || !email.contains('@')) {
      return appL10n(context).invalidEmail;
    }
    if (_mode == _AuthMode.reset) {
      return null;
    }
    if (password.length < 6) {
      return appL10n(context).shortPassword;
    }
    if (_mode == _AuthMode.signUp &&
        password != _confirmPasswordController.text) {
      return appL10n(context).passwordMismatch;
    }
    return null;
  }

  void _setMode(_AuthMode mode, {bool keepMessage = false}) {
    setState(() {
      _mode = mode;
      if (!keepMessage) {
        _message = null;
      }
      _isError = false;
    });
  }

  void _setMessage(String message, {bool isError = true}) {
    if (!mounted) {
      return;
    }
    setState(() {
      _message = message;
      _isError = isError;
    });
    _ensureMessageVisible();
  }

  void _ensureMessageVisible() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final messageContext = _messageKey.currentContext;
      if (!mounted || messageContext == null) {
        return;
      }
      Scrollable.ensureVisible(
        messageContext,
        duration: const Duration(milliseconds: 260),
        curve: Curves.easeOutCubic,
        alignment: 0.08,
        alignmentPolicy: ScrollPositionAlignmentPolicy.explicit,
      );
    });
  }

  String _friendlyAuthMessage(Object error) {
    final message = error.toString();
    if (message.contains('Invalid login credentials')) {
      return appL10n(context).authInvalidCredentials;
    }
    if (message.contains('Email not confirmed')) {
      return appL10n(context).authEmailNotConfirmed;
    }
    if (message.contains('User already registered')) {
      return appL10n(context).authAlreadyRegistered;
    }
    return appL10n(context).authGenericError;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = appL10n(context);
    final title = switch (_mode) {
      _AuthMode.login => l10n.loginTitle,
      _AuthMode.signUp => l10n.signUpTitle,
      _AuthMode.reset => l10n.passwordResetTitle,
    };
    final subtitle = switch (_mode) {
      _AuthMode.login => l10n.loginSubtitle,
      _AuthMode.signUp => l10n.signUpSubtitle,
      _AuthMode.reset => l10n.passwordResetSubtitle,
    };

    return PopScope(
      canPop: _mode != _AuthMode.reset,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _mode == _AuthMode.reset) {
          _setMode(_AuthMode.login);
        }
      },
      child: Scaffold(
        backgroundColor: PlanFlowColors.background,
        body: SafeArea(
          child: ListView(
            controller: _scrollController,
            padding: const EdgeInsets.all(AppConstants.defaultPadding),
            children: [
              if (_mode == _AuthMode.reset) ...[
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton.icon(
                    key: const ValueKey('password-reset-back-to-login'),
                    onPressed:
                        _isLoading ? null : () => _setMode(_AuthMode.login),
                    icon: const Icon(Icons.arrow_back_ios_new, size: 16),
                    label: const Text('로그인으로 돌아가기'),
                  ),
                ),
              ],
              const SizedBox(height: 10),
              const Center(
                child: Text(
                  'PlanFlow',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 34,
                    fontWeight: FontWeight.w900,
                    color: PlanFlowColors.primaryMid,
                    letterSpacing: -1.2,
                  ),
                ),
              ),
              const SizedBox(height: 10),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
                decoration: BoxDecoration(
                  color: PlanFlowColors.primaryMid,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    Text(
                      title,
                      textAlign: TextAlign.center,
                      style: theme.textTheme.headlineSmall?.copyWith(
                        color: Colors.white,
                        fontWeight: FontWeight.w700,
                        fontSize: 22,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      subtitle,
                      textAlign: TextAlign.center,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: Colors.white.withValues(alpha: 0.82),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              // Supabase 초기화가 실패했으면 일반 안내 대신 실제 실패 원인을
              // 표시한다(초기화 실패는 세션 해석 완료 여부와 무관하게 즉시 알림).
              if (AppEnv.isSupabaseInitializationFailed)
                _MessageBox(
                  message: AppEnv.supabaseInitializationErrorMessage ??
                      '로그인 서비스를 초기화하지 못했습니다. 잠시 후 다시 시도해 주세요.',
                  isError: true,
                )
              else if (authProvider.hasResolvedInitialSession &&
                  !AppEnv.isSupabaseReady)
                _MessageBox(
                  message: l10n.supabaseLoginMissing,
                  isError: true,
                ),
              if (_message != null) ...[
                _MessageBox(
                  key: _messageKey,
                  message: _message!,
                  isError: _isError,
                ),
                const SizedBox(height: 10),
              ],
              if (_isLoading && _activeOAuthAttemptRevision != null)
                Align(
                  alignment: Alignment.center,
                  child: TextButton.icon(
                    key: const ValueKey('cancel-social-login'),
                    onPressed: _cancelPendingOAuthLogin,
                    icon: const Icon(Icons.close),
                    label: const Text('로그인 취소'),
                  ),
                ),
              _EmailLoginCard(
                mode: _mode,
                isLoading: _isLoading,
                resetCooldownSeconds: _resetCooldownSeconds,
                emailController: _emailController,
                passwordController: _passwordController,
                confirmPasswordController: _confirmPasswordController,
                nameController: _nameController,
                nameFocusNode: _nameFocusNode,
                emailFocusNode: _emailFocusNode,
                passwordFocusNode: _passwordFocusNode,
                confirmPasswordFocusNode: _confirmPasswordFocusNode,
                onModeChanged: _setMode,
                onSubmit: _submit,
              ),
              if (_mode != _AuthMode.reset) ...[
                const SizedBox(height: 12),
                _SocialLoginCard(
                  isLoading: _isLoading,
                  onGoogle: () => _socialLogin(PlanFlowOAuthProvider.google),
                  onKakao: () => _socialLogin(PlanFlowOAuthProvider.kakao),
                  onNaver: () => _socialLogin(PlanFlowOAuthProvider.naver),
                  showApple: defaultTargetPlatform == TargetPlatform.iOS,
                  onApple: () => _socialLogin(PlanFlowOAuthProvider.apple),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _EmailLoginCard extends StatelessWidget {
  const _EmailLoginCard({
    required this.mode,
    required this.isLoading,
    required this.resetCooldownSeconds,
    required this.emailController,
    required this.passwordController,
    required this.confirmPasswordController,
    required this.nameController,
    required this.nameFocusNode,
    required this.emailFocusNode,
    required this.passwordFocusNode,
    required this.confirmPasswordFocusNode,
    required this.onModeChanged,
    required this.onSubmit,
  });

  final _AuthMode mode;
  final bool isLoading;
  final int resetCooldownSeconds;
  final TextEditingController emailController;
  final TextEditingController passwordController;
  final TextEditingController confirmPasswordController;
  final TextEditingController nameController;
  final FocusNode nameFocusNode;
  final FocusNode emailFocusNode;
  final FocusNode passwordFocusNode;
  final FocusNode confirmPasswordFocusNode;
  final ValueChanged<_AuthMode> onModeChanged;
  final VoidCallback onSubmit;

  @override
  Widget build(BuildContext context) {
    final title = switch (mode) {
      _AuthMode.login => appL10n(context).emailLogin,
      _AuthMode.signUp => appL10n(context).signUpWithEmail,
      _AuthMode.reset => appL10n(context).sendPasswordReset,
    };
    final buttonLabel = switch (mode) {
      _AuthMode.login => appL10n(context).loginWithEmail,
      _AuthMode.signUp => appL10n(context).signUpWithEmail,
      _AuthMode.reset => appL10n(context).sendPasswordReset,
    };
    final resetCooldownActive =
        mode == _AuthMode.reset && resetCooldownSeconds > 0;

    return Card(
      color: PlanFlowColors.surface,
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(10),
        side: const BorderSide(
          color: PlanFlowColors.primaryFaint,
          width: 0.5,
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              title,
              style: Theme.of(context).textTheme.titleMedium?.copyWith(
                    color: PlanFlowColors.primary,
                    fontWeight: FontWeight.w700,
                  ),
            ),
            const SizedBox(height: 10),
            SegmentedButton<_AuthMode>(
              segments: [
                ButtonSegment(
                  value: _AuthMode.login,
                  label: Text(appL10n(context).loginTitle),
                  icon: const Icon(Icons.login),
                ),
                ButtonSegment(
                  value: _AuthMode.signUp,
                  label: Text(appL10n(context).signUpTitle),
                  icon: const Icon(Icons.person_add_alt_1),
                ),
              ],
              selected: <_AuthMode>{
                mode == _AuthMode.reset ? _AuthMode.login : mode,
              },
              onSelectionChanged: isLoading
                  ? null
                  : (selected) => onModeChanged(selected.first),
            ),
            const SizedBox(height: 12),
            if (mode == _AuthMode.signUp) ...[
              TextField(
                controller: nameController,
                focusNode: nameFocusNode,
                decoration: InputDecoration(
                  labelText: appL10n(context).name,
                  border: const OutlineInputBorder(),
                ),
                textInputAction: TextInputAction.next,
                scrollPadding: const EdgeInsets.only(bottom: 180),
                onSubmitted: (_) =>
                    FocusScope.of(context).requestFocus(emailFocusNode),
              ),
              const SizedBox(height: 10),
            ],
            TextField(
              controller: emailController,
              focusNode: emailFocusNode,
              decoration: InputDecoration(
                labelText: appL10n(context).email,
                border: const OutlineInputBorder(),
              ),
              keyboardType: TextInputType.emailAddress,
              autofillHints: const [AutofillHints.email],
              textInputAction: TextInputAction.next,
              scrollPadding: const EdgeInsets.only(bottom: 180),
              onSubmitted: (_) {
                if (mode == _AuthMode.reset) {
                  onSubmit();
                  return;
                }
                FocusScope.of(context).requestFocus(passwordFocusNode);
              },
            ),
            if (mode != _AuthMode.reset) ...[
              const SizedBox(height: 10),
              TextField(
                controller: passwordController,
                focusNode: passwordFocusNode,
                decoration: InputDecoration(
                  labelText: appL10n(context).password,
                  border: const OutlineInputBorder(),
                ),
                obscureText: true,
                autofillHints: const [AutofillHints.password],
                textInputAction: mode == _AuthMode.signUp
                    ? TextInputAction.next
                    : TextInputAction.done,
                scrollPadding: const EdgeInsets.only(bottom: 180),
                onSubmitted: (_) {
                  if (mode == _AuthMode.signUp) {
                    FocusScope.of(context)
                        .requestFocus(confirmPasswordFocusNode);
                  } else {
                    onSubmit();
                  }
                },
              ),
            ],
            if (mode == _AuthMode.signUp) ...[
              const SizedBox(height: 10),
              TextField(
                controller: confirmPasswordController,
                focusNode: confirmPasswordFocusNode,
                decoration: InputDecoration(
                  labelText: appL10n(context).confirmPassword,
                  border: const OutlineInputBorder(),
                ),
                obscureText: true,
                textInputAction: TextInputAction.done,
                scrollPadding: const EdgeInsets.only(bottom: 180),
                onSubmitted: (_) => onSubmit(),
              ),
            ],
            const SizedBox(height: 14),
            FilledButton.icon(
              key: const ValueKey('auth-submit-button'),
              onPressed: isLoading || resetCooldownActive ? null : onSubmit,
              icon: isLoading
                  ? const SizedBox.square(
                      dimension: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : Icon(
                      resetCooldownActive
                          ? Icons.timer_outlined
                          : mode == _AuthMode.reset
                              ? Icons.mark_email_read_outlined
                              : Icons.lock_open_outlined,
                    ),
              label: Text(buttonLabel),
            ),
            if (resetCooldownActive) ...[
              const SizedBox(height: 6),
              Text(
                appL10n(context).passwordResetCooldown(resetCooldownSeconds),
                key: const ValueKey('password-reset-cooldown'),
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: PlanFlowColors.primaryMid,
                      fontWeight: FontWeight.w600,
                    ),
              ),
            ],
            const SizedBox(height: 6),
            TextButton(
              onPressed: isLoading
                  ? null
                  : () => onModeChanged(
                        mode == _AuthMode.reset
                            ? _AuthMode.login
                            : _AuthMode.reset,
                      ),
              child: Text(
                mode == _AuthMode.reset
                    ? appL10n(context).backToLogin
                    : appL10n(context).forgotPassword,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _MessageBox extends StatelessWidget {
  const _MessageBox({
    super.key,
    required this.message,
    required this.isError,
  });

  final String message;
  final bool isError;

  @override
  Widget build(BuildContext context) {
    final color = isError ? Colors.red.shade700 : PlanFlowColors.primaryMid;
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: color.withValues(alpha: 0.25)),
      ),
      child: Row(
        children: [
          Icon(
            isError ? Icons.error_outline : Icons.check_circle_outline,
            color: color,
          ),
          const SizedBox(width: 10),
          Expanded(child: Text(message)),
        ],
      ),
    );
  }
}

class _SocialLoginCard extends StatelessWidget {
  const _SocialLoginCard({
    required this.isLoading,
    required this.onGoogle,
    required this.onKakao,
    required this.onNaver,
    required this.showApple,
    required this.onApple,
  });

  final bool isLoading;
  final VoidCallback onGoogle;
  final VoidCallback onKakao;
  final VoidCallback onNaver;
  final bool showApple;
  final VoidCallback onApple;

  @override
  Widget build(BuildContext context) {
    return Card(
      color: PlanFlowColors.surface,
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(10),
        side: const BorderSide(
          color: PlanFlowColors.primaryFaint,
          width: 0.5,
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              appL10n(context).simpleLogin,
              style: Theme.of(context).textTheme.titleMedium?.copyWith(
                    color: PlanFlowColors.primary,
                    fontWeight: FontWeight.w700,
                  ),
            ),
            const SizedBox(height: 12),
            _BrandLoginButton(
              label: appL10n(context).googleContinue,
              mark: 'G',
              backgroundColor: Colors.white,
              foregroundColor: const Color(0xFF202124),
              borderColor: const Color(0xFFDADCE0),
              onPressed: isLoading ? null : onGoogle,
            ),
            const SizedBox(height: 8),
            _BrandLoginButton(
              label: appL10n(context).kakaoContinue,
              mark: 'TALK',
              backgroundColor: const Color(0xFFFEE500),
              foregroundColor: const Color(0xFF191919),
              borderColor: const Color(0xFFFEE500),
              onPressed: isLoading ? null : onKakao,
            ),
            const SizedBox(height: 6),
            _BrandLoginButton(
              label: appL10n(context).naverContinue,
              mark: 'N',
              backgroundColor: const Color(0xFF03C75A),
              foregroundColor: Colors.white,
              borderColor: const Color(0xFF03C75A),
              onPressed: isLoading ? null : onNaver,
            ),
            if (showApple) ...[
              const SizedBox(height: 8),
              _BrandLoginButton(
                label: appL10n(context).appleContinue,
                mark: '',
                backgroundColor: Colors.black,
                foregroundColor: Colors.white,
                borderColor: Colors.black,
                onPressed: isLoading ? null : onApple,
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _BrandLoginButton extends StatelessWidget {
  const _BrandLoginButton({
    required this.label,
    required this.mark,
    required this.backgroundColor,
    required this.foregroundColor,
    required this.borderColor,
    required this.onPressed,
  });

  final String label;
  final String mark;
  final Color backgroundColor;
  final Color foregroundColor;
  final Color borderColor;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final disabled = onPressed == null;
    return SizedBox(
      height: 44,
      child: OutlinedButton(
        onPressed: onPressed,
        style: OutlinedButton.styleFrom(
          backgroundColor: disabled
              ? backgroundColor.withValues(alpha: 0.45)
              : backgroundColor,
          foregroundColor: disabled
              ? foregroundColor.withValues(alpha: 0.45)
              : foregroundColor,
          side: BorderSide(
            color: disabled ? borderColor.withValues(alpha: 0.35) : borderColor,
          ),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
          textStyle: const TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w700,
          ),
        ),
        child: Stack(
          alignment: Alignment.center,
          children: [
            Align(
              alignment: Alignment.centerLeft,
              child: _BrandMark(
                mark: mark,
                color: foregroundColor,
                isGoogle: mark == 'G',
              ),
            ),
            Text(label),
          ],
        ),
      ),
    );
  }
}

class _BrandMark extends StatelessWidget {
  const _BrandMark({
    required this.mark,
    required this.color,
    required this.isGoogle,
  });

  final String mark;
  final Color color;
  final bool isGoogle;

  @override
  Widget build(BuildContext context) {
    if (isGoogle) {
      return const Text(
        'G',
        style: TextStyle(
          color: Color(0xFF4285F4),
          fontSize: 20,
          fontWeight: FontWeight.w800,
        ),
      );
    }

    return Text(
      mark,
      style: TextStyle(
        color: color,
        fontSize: mark.length > 1 ? 11 : 20,
        fontWeight: FontWeight.w900,
        letterSpacing: mark.length > 1 ? -0.4 : 0,
      ),
    );
  }
}
