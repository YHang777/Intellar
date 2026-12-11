import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:google_fonts/google_fonts.dart';

import '../../../../../core/constants/app_colors.dart';
import '../../../../../core/utils/user_errors.dart';
import '../../data/ar_session_share.dart';
import '../ar_viewer_args.dart';

// Opened from an AR share link (https://…/a/<token> or intellar://open/a/<token>):
// loads the layout and opens AR, which restores it (cloud anchor in the same
// room, a floor tap anywhere else).
class SharedArSessionScreen extends StatefulWidget {
  const SharedArSessionScreen({super.key, required this.token, this.client});

  final String token;
  final ArSessionShareClient? client;

  @override
  State<SharedArSessionScreen> createState() => _SharedArSessionScreenState();
}

class _SharedArSessionScreenState extends State<SharedArSessionScreen> {
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _error = null);
    try {
      final session =
          await (widget.client ?? ArSessionShareClient()).open(widget.token);
      if (!mounted) return;
      if (session == null) {
        setState(() => _error = 'This shared AR layout was not found.');
        return;
      }
      context.replace('/ar-viewer',
          extra: ArViewerArgs(title: session.name, sharedSession: session));
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = userMessage(e,
          fallback: 'Could not open the shared AR layout. Please try again.'));
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Shared AR layout')),
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: _error == null
              ? Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const CircularProgressIndicator(),
                    const SizedBox(height: 16),
                    Text('Opening the AR layout…',
                        style: GoogleFonts.poppins(
                            fontSize: 14, color: AppColors.textSecondary)),
                  ],
                )
              : Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.link_off, size: 40, color: AppColors.textSecondary),
                    const SizedBox(height: 12),
                    Text(_error!,
                        key: const Key('shared-ar-error'),
                        textAlign: TextAlign.center,
                        style: GoogleFonts.poppins(
                            fontSize: 14, color: AppColors.textPrimary)),
                    const SizedBox(height: 16),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        TextButton(
                          onPressed: () => context.go('/home'),
                          child: const Text('Go home'),
                        ),
                        const SizedBox(width: 8),
                        ElevatedButton(
                          onPressed: _load,
                          child: const Text('Try again'),
                        ),
                      ],
                    ),
                  ],
                ),
        ),
      ),
    );
  }
}
