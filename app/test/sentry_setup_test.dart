import 'package:flutter_test/flutter_test.dart';
import 'package:sentry_flutter/sentry_flutter.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:mobile/core/sentry_setup.dart';

void main() {
  group('sentryEnabled', () {
    test('is off for an empty or blank DSN', () {
      expect(sentryEnabled(''), isFalse);
      expect(sentryEnabled('   '), isFalse);
    });

    test('is on for the built-in DSN', () {
      expect(sentryEnabled(sentryDsn), isTrue);
    });
  });

  test('environment separates debug runs from real users', () {
    expect(sentryEnvironment(release: true), 'production');
    expect(sentryEnvironment(release: false), 'debug');
  });

  test('options send errors, traces and logs but no personal data', () {
    final options = SentryFlutterOptions();
    configureSentryOptions(options, dsn: 'https://key@o1.ingest.sentry.io/1');

    expect(options.dsn, 'https://key@o1.ingest.sentry.io/1');
    expect(options.tracesSampleRate, sentryTracesSampleRate);
    expect(options.enableLogs, isTrue);
    expect(options.sendDefaultPii, isFalse);
    expect(options.attachScreenshot, isFalse);
  });

  group('beforeSend', () {
    test('an offline sign-in refresh is a warning, not a crash', () {
      final event = SentryEvent(
        level: SentryLevel.fatal,
        throwable: AuthRetryableFetchException(
          message:
              'ClientException with SocketException: Software caused connection abort (OS Error: Software caused connection abort, errno = 103)',
        ),
      );
      final sent = sentryBeforeSend(event, Hint())!;
      expect(sent.level, SentryLevel.warning);
      expect(sent.tags?['transient_network'], 'yes');
    });

    test('a real bug stays fatal', () {
      final event = SentryEvent(
        level: SentryLevel.fatal,
        throwable: TypeError(),
      );
      final sent = sentryBeforeSend(event, Hint())!;
      expect(sent.level, SentryLevel.fatal);
      expect(sent.tags?['transient_network'], isNull);
    });
  });

  test('options keep the network filter', () {
    final options = SentryFlutterOptions();
    configureSentryOptions(options, dsn: 'https://key@o1.ingest.sentry.io/1');
    expect(options.beforeSend, isNotNull);
  });

  test('without a DSN the app still runs, and Sentry stays off', () async {
    var ran = false;
    await startWithSentry(() => ran = true, dsn: '');
    expect(ran, isTrue);
    expect(Sentry.isEnabled, isFalse);
  });
}
