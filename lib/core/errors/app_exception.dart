/// أخطاء التطبيق مع رسائل مترجمة ومفهومة للمستخدم.
class AppException implements Exception {
  const AppException(
    this.code, {
    this.messageAr,
    this.messageEn,
    this.cause,
    this.causeCode,
    this.statusCode,
  });

  final String code;
  final String? messageAr;
  final String? messageEn;
  final Object? cause;

  /// Safe, optional SDK/SQL codes for the debugger; never a raw message or URL.
  final String? causeCode;
  final String? statusCode;

  static final RegExp _safeType = RegExp(r'^[A-Za-z_][A-Za-z0-9_]{0,39}$');
  static final RegExp _safeCode = RegExp(
    r'^(?:[A-Z0-9]{5}|PGRST[0-9]{3}|[1-5][0-9]{2})$',
    caseSensitive: false,
  );
  static final RegExp _safeStatus = RegExp(r'^[1-5][0-9]{2}$');

  String localized(String locale) =>
      (locale == 'en' ? messageEn ?? messageAr : messageAr ?? messageEn) ??
      code;

  @override
  String toString() {
    final List<String> parts = <String>[code];
    final String? type = cause?.runtimeType.toString();
    if (type != null && _safeType.hasMatch(type)) parts.add(type);
    final String? safeCauseCode = causeCode;
    if (safeCauseCode != null && _safeCode.hasMatch(safeCauseCode)) {
      parts.add('code=$safeCauseCode');
    }
    final String? safeStatus = statusCode;
    if (safeStatus != null && _safeStatus.hasMatch(safeStatus)) {
      parts.add('status=$safeStatus');
    }
    return 'AppException(${parts.join(', ')})';
  }
}

class NetworkException extends AppException {
  const NetworkException([Object? cause])
    : super(
        'NETWORK_ERROR',
        messageAr: 'لا يوجد اتصال بالإنترنت. تحقق من الشبكة وحاول مجددًا.',
        messageEn: 'No internet connection. Check your network and try again.',
        cause: cause,
      );
}
