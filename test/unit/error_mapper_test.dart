import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lametna/core/errors/app_exception.dart';
import 'package:lametna/core/errors/error_mapper.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

void main() {
  test('wrapped DNS failure does not expose the URL or raw exception', () {
    final AuthRetryableFetchException error = AuthRetryableFetchException(
      message:
          'ClientException with SocketException: Failed host lookup: '
          'example.invalid (OS Error: No address associated with hostname, '
          'errno = 7), uri=https://example.invalid/auth/v1/signup',
    );

    final AppException mapped = ErrorMapper.map(error);

    expect(mapped.code, 'DNS_ERROR');
    expect(mapped.localized('ar'), contains('DNS'));
    expect(mapped.localized('en'), contains('DNS'));
    expect(mapped.localized('ar'), isNot(contains('example.invalid')));
    expect(mapped.localized('en'), isNot(contains('ClientException')));
    expect(mapped.cause, same(error));
  });

  test('direct and localized DNS failures use the same message', () {
    const SocketException direct = SocketException(
      'Failed host lookup: example.invalid',
      osError: OSError('No address associated with hostname', 7),
    );
    const SocketException osError = SocketException(
      'Connection failed',
      osError: OSError('No address associated with hostname', 7),
    );
    final AuthRetryableFetchException localized = AuthRetryableFetchException(
      message: 'ClientException with SocketException: تعذر إيجاد المضيف',
    );

    expect(ErrorMapper.map(direct).code, 'DNS_ERROR');
    expect(ErrorMapper.map(osError).code, 'DNS_ERROR');
    expect(ErrorMapper.map(localized).code, 'DNS_ERROR');
  });

  test('other wrapped transport failures are mapped to network errors', () {
    final AuthRetryableFetchException error = AuthRetryableFetchException(
      message: 'ClientException: Connection refused',
    );

    expect(ErrorMapper.map(error), isA<NetworkException>());
  });

  test('retryable HTTP 5xx errors are not presented as DNS failures', () {
    final AuthRetryableFetchException error = AuthRetryableFetchException(
      message: 'upstream unavailable',
      statusCode: '503',
    );

    final AppException mapped = ErrorMapper.map(error);

    expect(mapped.code, 'SERVER_ERROR');
    expect(mapped.localized('ar'), isNot(contains('upstream')));
    expect(mapped.cause, same(error));
  });

  test('auth API errors still use their specific messages', () {
    const AuthApiException error = AuthApiException(
      'Invalid login credentials',
      statusCode: '400',
    );

    expect(ErrorMapper.map(error).code, 'INVALID_CREDENTIALS');
  });
}
