import 'package:flutter/material.dart';

/// Shows an 8-second snackbar whose optional button opens [destination].
///
/// The navigator is read now, while [context] is still valid. The snackbar
/// can outlive the screen that showed it (rotation, tab switch, sign-out),
/// and reading that screen's context when the button is tapped crashed the
/// app (Sentry TRADING-TITANS-2).
void showReactionSnackBar(
  BuildContext context, {
  required String text,
  String? actionLabel,
  WidgetBuilder? destination,
}) {
  final navigator = Navigator.of(context);
  ScaffoldMessenger.of(context).showSnackBar(
    SnackBar(
      content: Text(text),
      duration: const Duration(seconds: 8),
      action: actionLabel == null || destination == null
          ? null
          : SnackBarAction(
              label: actionLabel,
              onPressed: () {
                if (!navigator.mounted) return;
                navigator.push(MaterialPageRoute(builder: destination));
              },
            ),
    ),
  );
}
