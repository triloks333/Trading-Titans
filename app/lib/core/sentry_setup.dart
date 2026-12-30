import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:sentry_flutter/sentry_flutter.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../services/firebase_service.dart';

/// Where crash reports go. Same pattern as `supabase_config.dart`: a build can
/// override it with `--dart-define=SENTRY_DSN=...`, and `--dart-define=SENTRY_DSN=`
/// (empty) turns Sentry off. A DSN only lets an app send events to the project;
/// it cannot read anything, and it ships inside every APK anyway.
const String sentryDsn = String.fromEnvironment(
  'SENTRY_DSN',
  defaultValue:
      'https://4a8fed71e0a33dbc0c149aaa100d5ac0@o4512592137093120.ingest.us.sentry.io/4512609712799744',
);

/// Share of sessions whose screen loads and network calls are traced.
/// Errors are always sent in full; only performance data is sampled.
const double sentryTracesSampleRate = 0.2;

/// True when a DSN is configured, so Sentry should start.
bool sentryEnabled(String dsn) => dsn.trim().isNotEmpty;

/// The tag events are filed under, so debug runs never mix with real users.
String sentryEnvironment({bool release = kReleaseMode}) =>
    release ? 'production' : 'debug';

/// Applies the app's Sentry settings. Kept separate from [startWithSentry] so
/// the settings can be tested without starting the SDK.
void configureSentryOptions(
  SentryFlutterOptions options, {
  String dsn = sentryDsn,
}) {
  options.dsn = dsn;
  options.environment = sentryEnvironment();
  options.tracesSampleRate = sentryTracesSampleRate;
  // Structured logs, linked to the error and trace they came from.
  options.enableLogs = true;
  // No emails, IP addresses or request bodies. The signed-in user is attached
  // by id only (see [trackSignedInUser]).
  options.sendDefaultPii = false;
  options.attachScreenshot = false;
  options.beforeSend = sentryBeforeSend;
}

/// Files dropped connections and other passing network failures as warnings,
/// not fatal crashes, the same split Crashlytics already makes. An offline
/// tablet refreshing its sign-in in the background filed one evening of such
/// "crashes" (Sentry TRADING-TITANS-4 and -6); the app kept running each time.
SentryEvent? sentryBeforeSend(SentryEvent event, Hint hint) {
  final error = event.throwable;
  if (error != null && FirebaseService.isTransientNetworkError(error)) {
    event.level = SentryLevel.warning;
    event.tags = {...?event.tags, 'transient_network': 'yes'};
  }
  return event;
}

/// Starts Sentry, then runs the app inside it. When no DSN is set it just runs
/// the app, so a build without Sentry behaves exactly as before.
///
/// Must run after `FirebaseService.initialize()`: Sentry keeps the
/// `FlutterError.onError` and `PlatformDispatcher.onError` handlers already
/// installed (Crashlytics) and calls them after its own, so both keep getting
/// every crash.
Future<void> startWithSentry(
  AppRunner appRunner, {
  String dsn = sentryDsn,
}) async {
  if (!sentryEnabled(dsn)) {
    await appRunner();
    return;
  }
  await SentryFlutter.init(
    (options) => configureSentryOptions(options, dsn: dsn),
    appRunner: () async {
      trackSignedInUser();
      await appRunner();
    },
  );
}

/// Tags reports with the Supabase user id (never the email), the same id
/// Crashlytics already records as its `user_id` key.
@visibleForTesting
void trackSignedInUser() {
  try {
    final auth = Supabase.instance.client.auth;
    _setUser(auth.currentUser?.id);
    auth.onAuthStateChange.listen(
      (data) => _setUser(data.session?.user.id),
      // The auth stream also carries errors, such as an expired email link.
      // AuthService handles those; without this they escaped as uncaught
      // errors and were filed as fatal crashes.
      onError: (Object _) {},
    );
  } catch (_) {
    // Supabase not ready: reports still go out, just without a user id.
  }
}

void _setUser(String? id) {
  // configureScope returns FutureOr; wrap it so unawaited gets a Future.
  unawaited(
    Future<void>.sync(
      () => Sentry.configureScope(
        (scope) => scope.setUser(id == null ? null : SentryUser(id: id)),
      ),
    ),
  );
}
