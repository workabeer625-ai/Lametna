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
    expect(mapped.toString(), contains('AuthRetryableFetchException'));
    expect(mapped.toString(), contains('status=503'));
    expect(mapped.toString(), isNot(contains('upstream')));
    expect(mapped.cause, same(error));
  });

  test('missing schema is distinguished from an unknown server error', () {
    const PostgrestException error = PostgrestException(
      message: 'Could not find the table public.profiles in the schema cache',
      code: 'PGRST205',
      details: 'private database detail',
      hint: 'private hint',
    );

    final AppException mapped = ErrorMapper.map(error);

    expect(mapped.code, 'SCHEMA_MISSING');
    expect(mapped.localized('ar'), contains('Supabase'));
    expect(mapped.localized('en'), contains('migrations'));
    expect(mapped.toString(), contains('PostgrestException'));
    expect(mapped.toString(), contains('code=PGRST205'));
    expect(mapped.toString(), isNot(contains('private')));
    expect(mapped.toString(), isNot(contains('profiles')));
    expect(mapped.cause, same(error));
  });

  test('schema message is recognized when no SQL code is available', () {
    const PostgrestException error = PostgrestException(
      message: 'relation public.profiles does not exist',
    );

    expect(ErrorMapper.map(error).code, 'SCHEMA_MISSING');
  });

  test('a missing column is recognized even when only HTTP 400 is supplied', () {
    const PostgrestException error = PostgrestException(
      message:
          "Could not find the 'next_round_at' column of 'rounds' in the schema cache",
      code: '400',
    );

    final AppException mapped = ErrorMapper.map(error);

    expect(mapped.code, 'SCHEMA_MISSING');
    expect(
      mapped.toString(),
      'AppException(SCHEMA_MISSING, PostgrestException, code=400)',
    );
    expect(mapped.toString(), isNot(contains('next_round_at')));
  });

  test('PostgREST column and RPC schema codes are recognized', () {
    for (final String code in <String>['PGRST204', 'PGRST202']) {
      final PostgrestException error = PostgrestException(
        message: 'private database message',
        code: code,
      );

      final AppException mapped = ErrorMapper.map(error);

      expect(mapped.code, 'SCHEMA_MISSING');
      expect(mapped.toString(), contains('code=$code'));
      expect(mapped.toString(), isNot(contains('private')));
    }
  });

  test('unknown database errors expose only a safe SQL code', () {
    const PostgrestException error = PostgrestException(
      message: 'private database message',
      code: 'XX000',
      details: 'private details',
    );

    final AppException mapped = ErrorMapper.map(error);

    expect(mapped.code, 'SERVER_ERROR');
    expect(mapped.toString(), contains('code=XX000'));
    expect(mapped.toString(), isNot(contains('private')));
  });

  test('debug descriptions reject arbitrary tokens that may be secrets', () {
    const AppException error = AppException(
      'SERVER_ERROR',
      causeCode: 'private_token_123456',
      statusCode: 'private-status',
    );

    expect(error.toString(), 'AppException(SERVER_ERROR)');
  });

  test('auth API errors still use their specific messages', () {
    const AuthApiException error = AuthApiException(
      'Invalid login credentials',
      statusCode: '400',
    );

    expect(ErrorMapper.map(error).code, 'INVALID_CREDENTIALS');
  });
}
