import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import '../core/theme.dart';
import '../services/churn_telemetry_service.dart';
import 'report_issue_sheet.dart';

/// A consistent "couldn't load" view: a friendly icon, plain-English message,
/// and a Retry button. Used wherever a data load can fail, so every error
/// looks the same and is always recoverable.
///
/// Scroll-friendly (works inside RefreshIndicator and fills available height
/// while staying centered).
/// True when [error] looks like the phone has no internet (DNS failure,
/// refused or dropped connection, timeout), so the screen can say so plainly.
bool isOfflineError(Object? error) {
  if (error == null) return false;
  final text = error.toString().toLowerCase();
  return const [
    'socketexception',
    'failed host lookup',
    'network is unreachable',
    'connection refused',
    'connection reset',
    'connection closed',
    'connection failed',
    'timeoutexception',
    'clientexception',
    'no address associated',
  ].any(text.contains);
}

class ErrorState extends StatelessWidget {
  final String message;
  final VoidCallback? onRetry;

  /// The error that caused this view. When it looks like no internet, the
  /// view says "You're offline" instead of the general message.
  final Object? error;

  /// Names the screen in a problem report opened from here.
  final String? screen;

  const ErrorState({
    super.key,
    this.message = "Something went wrong while loading this.",
    this.onRetry,
    this.error,
    this.screen,
  });

  @override
  Widget build(BuildContext context) {
    final offline = isOfflineError(error);
    ChurnTelemetryService.instance.recordStateView(offline ? 'offline_view' : 'error_view');
    return LayoutBuilder(
      builder: (context, constraints) {
        final minHeight =
            constraints.maxHeight.isFinite ? constraints.maxHeight : 320.0;
        return SingleChildScrollView(
          physics: const AlwaysScrollableScrollPhysics(),
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: minHeight),
            child: Center(
              child: Padding(
                padding: const EdgeInsets.all(AppSpacing.xl),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 88,
                      height: 88,
                      decoration: BoxDecoration(
                        color: AppColors.bearLight,
                        shape: BoxShape.circle,
                      ),
                      child: Icon(offline ? Icons.wifi_off_rounded : Icons.cloud_off_rounded,
                          size: 40, color: AppColors.bear),
                    ),
                    const SizedBox(height: AppSpacing.lg),
                    Text(
                      offline ? "You're offline" : "Couldn't load",
                      textAlign: TextAlign.center,
                      style: GoogleFonts.ibmPlexSans(
                        fontSize: 17,
                        fontWeight: FontWeight.w700,
                        color: AppColors.ink,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      offline ? 'Check your internet connection, then tap Retry.' : message,
                      textAlign: TextAlign.center,
                      style: GoogleFonts.ibmPlexSans(
                        fontSize: 13,
                        height: 1.45,
                        color: AppColors.ink4,
                      ),
                    ),
                    if (onRetry != null) ...[
                      const SizedBox(height: AppSpacing.lg),
                      ElevatedButton.icon(
                        onPressed: onRetry == null
                            ? null
                            : () {
                                ChurnTelemetryService.instance.recordStateAction('error_retry');
                                onRetry!();
                              },
                        icon: const Icon(Icons.refresh_rounded, size: 18),
                        label: Text(
                          'Retry',
                          style: GoogleFonts.ibmPlexSans(fontWeight: FontWeight.w700),
                        ),
                        style: ElevatedButton.styleFrom(
                          backgroundColor: AppColors.imperialGold,
                          foregroundColor: AppColors.pureWhite,
                          elevation: 0,
                          padding: const EdgeInsets.symmetric(
                              horizontal: 24, vertical: 13),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(AppRadius.md),
                          ),
                        ),
                      ),
                    ],
                    if (!offline) ...[
                      const SizedBox(height: AppSpacing.sm),
                      TextButton(
                        key: const Key('error_report_problem'),
                        onPressed: () {
                          ChurnTelemetryService.instance.recordStateAction('error_report_problem');
                          showReportIssueSheet(context, screen: screen);
                        },
                        child: Text(
                          'Report a problem',
                          style: GoogleFonts.ibmPlexSans(fontWeight: FontWeight.w600, color: AppColors.ink3),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
