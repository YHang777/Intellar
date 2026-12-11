import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:google_fonts/google_fonts.dart';
import '../../../../../core/constants/app_colors.dart';
import '../../../../../core/utils/user_errors.dart';
import '../../../../../core/utils/validators.dart';
import '../../../../shared/widgets/app_feedback.dart';
import '../../data/models/app_user.dart';
import '../providers/auth_providers.dart';

class LoginScreen extends ConsumerStatefulWidget {
  const LoginScreen({super.key});
  @override
  ConsumerState<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends ConsumerState<LoginScreen>
    with SingleTickerProviderStateMixin {
  final _formKey = GlobalKey<FormState>();
  final _emailCtrl = TextEditingController();
  final _pwdCtrl = TextEditingController();
  bool _obscure = true;
  bool _submitting = false;

  late final AnimationController _entranceController;
  late final Animation<double> _fadeAnimation;
  late final Animation<Offset> _slideAnimation;

  @override
  void initState() {
    super.initState();
    _entranceController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 600),
    );
    _fadeAnimation = Tween<double>(begin: 0.0, end: 1.0).animate(
      CurvedAnimation(parent: _entranceController, curve: Curves.easeOut),
    );
    _slideAnimation = Tween<Offset>(
      begin: const Offset(0, 0.15),
      end: Offset.zero,
    ).animate(
      CurvedAnimation(parent: _entranceController, curve: Curves.easeOutCubic),
    );
    _entranceController.forward();
  }

  @override
  void dispose() {
    _entranceController.dispose();
    _emailCtrl.dispose();
    _pwdCtrl.dispose();
    super.dispose();
  }

  Future<void> _login() async {
    if (_submitting) return;
    final form = _formKey.currentState;
    if (form == null || !form.validate()) {
      _showError('Please check the highlighted fields');
      return;
    }
    setState(() => _submitting = true);
    try {
      await ref.read(authStateProvider.notifier).login(
            _emailCtrl.text.trim(),
            _pwdCtrl.text,
          );
    } catch (e) {
      if (!mounted) return;
      _showError(userMessage(e, fallback: 'Could not sign in. Please try again.'));
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  Future<void> _continueAsGuest() async {
    if (_submitting) return;
    setState(() => _submitting = true);
    try {
      await ref.read(authStateProvider.notifier).continueAsGuest();
    } catch (e) {
      if (!mounted) return;
      _showError(userMessage(e,
          fallback: 'Could not start guest browsing. Please try again.'));
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  void _showError(String message) {
    if (!mounted) return;
    showAppSnackbar(context, message, isError: true);
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(authStateProvider);
    final loading = state is AsyncLoading<AppUser?> || _submitting;
    final isGuest = ref.watch(currentUserProvider)?.isGuest ?? false;

    ref.listen<AsyncValue<AppUser?>>(authStateProvider, (prev, next) {
      // This screen may sit ON TOP of the app (opened from a guest prompt),
      // where the router's "signed in → leave sign-in" rule never sees it.
      // So move on explicitly: after a real sign-in, or when the user just
      // became a guest. The router still routes /home to two-step,
      // onboarding or the seller dashboard as needed.
      final was = prev?.valueOrNull;
      final now = next.valueOrNull;
      if (now != null && (!now.isGuest || was?.uid != now.uid)) {
        // A guest who signed in from a prompt goes back to what they were
        // doing (their unsaved design is still there); anyone else starts
        // from home.
        if (isGuest && !now.isGuest && now.isHomeowner && context.canPop()) {
          context.pop();
        } else {
          context.go('/home');
        }
      }
      next.whenOrNull(error: (e, _) {
        showAppSnackbar(
          context,
          userMessage(e, fallback: 'Could not sign in. Please try again.'),
          isError: true,
        );
      });
    });

    return Scaffold(
      body: Container(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Color(0xFFF0F7F0), AppColors.background, AppColors.surface],
          ),
        ),
        child: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.symmetric(horizontal: 28),
              child: Column(
                children: [
                  const SizedBox(height: 48),
                  Container(
                    width: 76,
                    height: 76,
                    decoration: BoxDecoration(
                      gradient: const LinearGradient(
                        colors: [AppColors.primary, AppColors.primaryLight],
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                      ),
                      borderRadius: BorderRadius.circular(22),
                      boxShadow: [
                        BoxShadow(
                          color: AppColors.primary.withValues(alpha: 0.3),
                          blurRadius: 16,
                          offset: const Offset(0, 6),
                        ),
                      ],
                    ),
                    child: const Icon(Icons.home_work_rounded,
                        size: 38, color: AppColors.textOnDark),
                  ),
                  const SizedBox(height: 24),
                  Text('Intellar',
                      style: GoogleFonts.poppins(
                          fontSize: 22,
                          fontWeight: FontWeight.bold,
                          color: AppColors.textPrimary)),
                  const SizedBox(height: 6),
                  Text('AI & AR Interior Design',
                      style: GoogleFonts.poppins(
                          fontSize: 14, color: AppColors.textSecondary)),
                  const SizedBox(height: 40),
                  FadeTransition(
                    opacity: _fadeAnimation,
                    child: SlideTransition(
                      position: _slideAnimation,
                      child: Container(
                        padding: const EdgeInsets.all(24),
                        decoration: BoxDecoration(
                          color: AppColors.surface,
                          borderRadius: BorderRadius.circular(16),
                          boxShadow: [
                            BoxShadow(
                              color: Colors.black.withValues(alpha: 0.06),
                              blurRadius: 24,
                              offset: const Offset(0, 8),
                            ),
                          ],
                        ),
                        child: Form(
                          key: _formKey,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Text('Welcome back',
                                  style: GoogleFonts.poppins(
                                      fontSize: 22,
                                      fontWeight: FontWeight.bold,
                                      color: AppColors.textPrimary)),
                              const SizedBox(height: 6),
                              Text('Sign in to continue',
                                  style: GoogleFonts.poppins(
                                      fontSize: 14,
                                      color: AppColors.textSecondary)),
                              const SizedBox(height: 28),
                              TextFormField(
                                controller: _emailCtrl,
                                keyboardType: TextInputType.emailAddress,
                                textInputAction: TextInputAction.next,
                                validator: Validators.email,
                                decoration: const InputDecoration(
                                  labelText: 'Email',
                                  prefixIcon: Icon(Icons.email_outlined),
                                ),
                              ),
                              const SizedBox(height: 16),
                              TextFormField(
                                controller: _pwdCtrl,
                                obscureText: _obscure,
                                textInputAction: TextInputAction.done,
                                validator: (v) => Validators.required(v, 'Password'),
                                onFieldSubmitted: (_) => _login(),
                                decoration: InputDecoration(
                                  labelText: 'Password',
                                  prefixIcon: const Icon(Icons.lock_outlined),
                                  suffixIcon: IconButton(
                                    icon: Icon(_obscure
                                        ? Icons.visibility_off_outlined
                                        : Icons.visibility_outlined),
                                    onPressed: () =>
                                        setState(() => _obscure = !_obscure),
                                  ),
                                ),
                              ),
                              const SizedBox(height: 8),
                              Align(
                                alignment: Alignment.centerRight,
                                child: TextButton(
                                  onPressed: () =>
                                      context.push('/forgot-password'),
                                  child: Text('Forgot password?',
                                      style: GoogleFonts.poppins(
                                          color: AppColors.accent,
                                          fontWeight: FontWeight.w500,
                                          fontSize: 13)),
                                ),
                              ),
                              const SizedBox(height: 16),
                              ConstrainedBox(
                                constraints: const BoxConstraints(minHeight: 52),
                                child: ElevatedButton(
                                  onPressed: loading ? null : _login,
                                  style: ElevatedButton.styleFrom(
                                    backgroundColor: AppColors.accent,
                                    foregroundColor: Colors.white,
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(12),
                                    ),
                                    elevation: 2,
                                    shadowColor:
                                        AppColors.accent.withValues(alpha: 0.4),
                                  ),
                                  child: loading
                                      ? const SizedBox(
                                          width: 22,
                                          height: 22,
                                          child: CircularProgressIndicator(
                                              strokeWidth: 2.5,
                                              color: Colors.white))
                                      : Text('Sign In',
                                          style: GoogleFonts.poppins(
                                              fontSize: 16,
                                              fontWeight: FontWeight.w600)),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 24),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Flexible(
                        child: Text("Don't have an account?",
                            style: GoogleFonts.poppins(
                                fontSize: 14,
                                color: AppColors.textSecondary)),
                      ),
                      TextButton(
                        onPressed: () => context.push('/register'),
                        child: Text('Sign Up',
                            style: GoogleFonts.poppins(
                                color: AppColors.accent,
                                fontWeight: FontWeight.w700,
                                fontSize: 14)),
                      ),
                    ],
                  ),
                  TextButton.icon(
                    key: const Key('continue-as-guest'),
                    onPressed: loading
                        ? null
                        : (isGuest
                            // Already exploring: just go back to it.
                            ? () => context.canPop()
                                ? context.pop()
                                : context.go('/home')
                            : _continueAsGuest),
                    icon: Icon(Icons.explore_outlined,
                        size: 18, color: AppColors.textSecondary),
                    label: Text(isGuest ? 'Back to exploring' : 'Explore as a guest',
                        style: GoogleFonts.poppins(
                            color: AppColors.textSecondary,
                            fontWeight: FontWeight.w600,
                            fontSize: 14)),
                  ),
                  const SizedBox(height: 24),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
