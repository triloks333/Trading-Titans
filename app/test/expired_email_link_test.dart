// What happens when someone opens an expired or already-used email link.
//
// Supabase reports it only as an error on the auth stream
// (`error_code=otp_expired`). In 2.0.9 the Sentry user tracker listened to that
// stream without an error handler, so the error was filed as a fatal crash
// (Sentry TRADING-TITANS-1) and the user saw nothing.

import 'package:flutter_test/flutter_test.dart';
import 'package:mobile/services/auth_service.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

void main() {
  group('isExpiredEmailLinkError', () {
    test('recognises the otp_expired status from the callback', () {
      expect(
        isExpiredEmailLinkError(AuthException('Email link is invalid or has expired',
            statusCode: 'otp_expired', code: 'access_denied')),
        isTrue,
      );
    });

    test('recognises the message when no code is set', () {
      expect(isExpiredEmailLinkError(AuthException('Email link is invalid or has expired')),
          isTrue);
    });

    test('ignores other auth errors and non-auth errors', () {
      expect(isExpiredEmailLinkError(AuthException('Invalid login credentials')), isFalse);
      expect(isExpiredEmailLinkError(Exception('otp_expired')), isFalse);
      expect(isExpiredEmailLinkError(null), isFalse);
    });
  });

  test('mapAuthException gives a plain message for an expired link', () {
    expect(
      mapAuthException(AuthException('Email link is invalid or has expired',
          statusCode: 'otp_expired', code: 'access_denied')),
      kExpiredEmailLinkMessage,
    );
  });
}
