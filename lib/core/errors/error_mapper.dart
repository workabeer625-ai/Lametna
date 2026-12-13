import 'dart:io';

import 'package:supabase_flutter/supabase_flutter.dart';

import 'app_exception.dart';

/// يحوّل أخطاء Postgres/Supabase إلى رسائل عربية/إنجليزية واضحة.
///
/// أكواد الأخطاء تُرفع من دوال قاعدة البيانات بصيغة `raise exception 'CODE'`.
class ErrorMapper {
  const ErrorMapper._();

  static const Map<String, List<String>> _messages = <String, List<String>>{
    'GAME_PAUSED': [
      'المباراة متوقفة مؤقتًا. انتظر استئنافها.',
      'The match is paused. Wait for it to resume.',
    ],
    'SESSION_NOT_RUNNING': [
      'المباراة ليست جارية الآن.',
      'The match is not running.',
    ],
    'TARGET_NOT_MEMBER': [
      'الهدف غير متاح للتصويت.',
      'That target is not available for voting.',
    ],
    'ROUND_NOT_FOUND': ['تعذر العثور على الجولة.', 'Round not found.'],
    'NOT_IN_GAME': [
      'لست مشاركًا في هذه المباراة.',
      'You are not participating in this match.',
    ],
    'NOT_NIGHT': [
      'هذا الإجراء متاح ليلًا فقط.',
      'This action is only available at night.',
    ],
    'AUTH_REQUIRED': ['يجب تسجيل الدخول أولًا.', 'You need to sign in first.'],
    'USER_BANNED': ['حسابك محظور من استخدام الغرف.', 'Your account is banned.'],
    'GAME_NOT_FOUND': ['اللعبة غير متاحة.', 'Game not available.'],
    'TOO_MANY_ROOMS': [
      'لديك غرفتان مفتوحتان بالفعل. أغلق واحدة أولًا.',
      'You already host 2 open rooms. Close one first.',
    ],
    'ROOM_NOT_FOUND': ['لا توجد غرفة بهذا الرمز.', 'No room with this code.'],
    'ROOM_CLOSED': ['هذه الغرفة مغلقة.', 'This room is closed.'],
    'ROOM_FULL': ['الغرفة ممتلئة.', 'The room is full.'],
    'ROOM_BANNED': [
      'أنت محظور من هذه الغرفة.',
      'You are banned from this room.',
    ],
    'WRONG_PASSWORD': ['كلمة مرور الغرفة غير صحيحة.', 'Wrong room password.'],
    'GAME_IN_PROGRESS': [
      'المباراة بدأت — يمكنك الدخول كمتفرج.',
      'The match already started — you can join as a spectator.',
    ],
    'NOT_HOST': ['هذا الإجراء للمضيف فقط.', 'Host only action.'],
    'NOT_A_MEMBER': ['لست عضوًا في هذه الغرفة.', 'You are not in this room.'],
    'NOT_ENOUGH_PLAYERS': [
      'عدد اللاعبين غير كافٍ لبدء المباراة.',
      'Not enough players to start.',
    ],
    'PLAYERS_NOT_READY': [
      'بعض اللاعبين غير جاهزين.',
      'Some players are not ready.',
    ],
    'ALREADY_STARTED': ['المباراة بدأت بالفعل.', 'The match already started.'],
    'ALREADY_SUBMITTED': ['لقد أرسلت إجابتك بالفعل.', 'You already submitted.'],
    'TIME_OVER': ['انتهى الوقت.', 'Time is over.'],
    'ROUND_CLOSED': ['انتهت الجولة.', 'The round is over.'],
    'NOT_ALIVE': ['لا يمكنك اللعب بعد خروجك.', 'You are out of this match.'],
    'DEAD_CANNOT_VOTE': [
      'اللاعب الخارج لا يصوّت.',
      'Eliminated players cannot vote.',
    ],
    'DEAD_CANNOT_ACT': [
      'اللاعب الخارج لا ينفذ أفعالًا.',
      'Eliminated players cannot act.',
    ],
    'DEAD_CANNOT_SPEAK': [
      'اللاعب الخارج لا يكتب في الدردشة العامة.',
      'Eliminated players cannot use public chat.',
    ],
    'CANNOT_VOTE_SELF': [
      'لا يمكنك التصويت على نفسك.',
      'You cannot vote for yourself.',
    ],
    'ACTION_NOT_ALLOWED': [
      'هذا الفعل غير مسموح لدورك.',
      'Your role cannot do that.',
    ],
    'ACTION_ALREADY_SUBMITTED': [
      'نفذت فعلك لهذه الليلة.',
      'You already acted tonight.',
    ],
    'TARGET_NOT_ALIVE': ['الهدف غير موجود في اللعبة.', 'Target is not alive.'],
    'RATE_LIMITED': [
      'أرسلت رسائل كثيرة. انتظر قليلًا.',
      'Too many messages. Slow down.',
    ],
    'MUTED': ['تم كتمك في هذه الغرفة.', 'You are muted in this room.'],
    'BLOCKED_CONTENT': [
      'الرسالة تحتوي على كلمات ممنوعة.',
      'Message contains banned words.',
    ],
    'LINKS_NOT_ALLOWED': [
      'الروابط ممنوعة في الدردشة.',
      'Links are not allowed.',
    ],
    'BAD_LENGTH': ['طول النص غير مناسب.', 'Invalid text length.'],
    'ANSWER_TOO_LONG': ['الإجابة طويلة جدًا.', 'Answer is too long.'],
    'NO_CONTENT_FOR_GAME': [
      'لا يوجد محتوى كافٍ لهذه اللعبة بعد.',
      'Not enough content for this game yet.',
    ],
    'FORBIDDEN': ['ليس لديك صلاحية.', 'You are not allowed to do that.'],
  };

  static AppException map(Object error) {
    if (error is AppException) return error;
    if (error is SocketException) {
      return _isDnsFailure(error.toString())
          ? _dnsError(error)
          : NetworkException(error);
    }

    if (error is AuthException) {
      final String m = error.message.toLowerCase();
      // GoTrue wraps transport failures (and their URL) in this exception.
      if (_isDnsFailure(m)) return _dnsError(error);
      if (error is AuthRetryableFetchException && error.statusCode != null) {
        return _serverError(error, statusCode: error.statusCode);
      }
      if (_isTransportFailure(m)) return NetworkException(error);
      if (error is AuthRetryableFetchException) return _serverError(error);
      if (m.contains('invalid login')) {
        return const AppException(
          'INVALID_CREDENTIALS',
          messageAr: 'البريد أو كلمة المرور غير صحيحة.',
          messageEn: 'Invalid email or password.',
        );
      }
      if (m.contains('already registered') || m.contains('user already')) {
        return const AppException(
          'EMAIL_TAKEN',
          messageAr: 'هذا البريد مسجل بالفعل.',
          messageEn: 'This email is already registered.',
        );
      }
      // الدخول كضيف يتطلب تفعيل Anonymous sign-ins في لوحة Supabase.
      if (m.contains('anonymous')) {
        return const AppException(
          'ANON_DISABLED',
          messageAr:
              'الدخول كضيف غير مفعّل حاليًا. '
              'أنشئ حسابًا بالبريد الإلكتروني، أو فعّل «Anonymous sign-ins» '
              'من لوحة Supabase.',
          messageEn:
              'Guest sign-in is disabled. Create an account with your '
              'email, or enable "Anonymous sign-ins" in the Supabase dashboard.',
        );
      }
      if (m.contains('email not confirmed') || m.contains('not confirmed')) {
        return const AppException(
          'EMAIL_NOT_CONFIRMED',
          messageAr:
              'فعّل بريدك الإلكتروني أولًا من رسالة التأكيد المرسلة إليك.',
          messageEn: 'Confirm your email first using the link we sent you.',
        );
      }
      if (m.contains('signups not allowed') ||
          m.contains('signup is disabled')) {
        return const AppException(
          'SIGNUP_DISABLED',
          messageAr: 'إنشاء الحسابات معطّل حاليًا من إعدادات الخادم.',
          messageEn: 'Sign-ups are currently disabled on the server.',
        );
      }
      if (m.contains('rate limit') || m.contains('too many requests')) {
        return const AppException(
          'AUTH_RATE_LIMITED',
          messageAr:
              'محاولات كثيرة خلال وقت قصير. انتظر دقيقة ثم أعد المحاولة.',
          messageEn: 'Too many attempts. Wait a minute and try again.',
        );
      }
      return AppException(
        'AUTH_ERROR',
        messageAr: 'تعذر إتمام العملية: ${error.message}',
        messageEn: error.message,
        cause: error,
        causeCode: error.code,
        statusCode: error.statusCode,
      );
    }

    if (error is PostgrestException) {
      if (_isSchemaMissing(error)) {
        return AppException(
          'SCHEMA_MISSING',
          messageAr:
              'قاعدة بيانات التطبيق غير مهيأة أو غير محدثة. تأكد من تطبيق ترحيلات Supabase ثم أعد المحاولة.',
          messageEn:
              'The app database is not initialized or is out of date. Apply the Supabase migrations and try again.',
          cause: error,
          causeCode: error.code,
        );
      }
      final String code = _extractCode(error.message);
      final List<String>? known = _messages[code];
      if (known != null) {
        return AppException(
          code,
          messageAr: known[0],
          messageEn: known[1],
          cause: error,
        );
      }
      if (error.code == '23505') {
        return const AppException(
          'DUPLICATE',
          messageAr: 'هذه القيمة مستخدمة بالفعل.',
          messageEn: 'This value already exists.',
        );
      }
      if (error.code == '42501' ||
          error.message.contains('row-level security')) {
        return const AppException(
          'FORBIDDEN',
          messageAr: 'ليس لديك صلاحية لهذا الإجراء.',
          messageEn: 'You are not allowed.',
        );
      }
      return AppException(
        'SERVER_ERROR',
        messageAr: 'حدث خطأ في الخادم. حاول مرة أخرى.',
        messageEn: 'Server error. Please try again.',
        cause: error,
        causeCode: error.code,
      );
    }

    final String description = error.toString();
    final String code = _extractCode(description);
    final List<String>? known = _messages[code];
    if (known != null) {
      return AppException(
        code,
        messageAr: known[0],
        messageEn: known[1],
        cause: error,
      );
    }
    if (_isDnsFailure(description)) return _dnsError(error);
    if (_isTransportFailure(description)) return NetworkException(error);

    return AppException(
      'UNKNOWN',
      messageAr: 'حدث خطأ غير متوقع.',
      messageEn: 'Unexpected error.',
      cause: error,
    );
  }

  static bool _isDnsFailure(String message) {
    final String m = message.toLowerCase();
    return m.contains('failed host lookup') ||
        m.contains('no address associated with hostname') ||
        m.contains('name or service not known') ||
        m.contains('temporary failure in name resolution') ||
        m.contains('nodename nor servname') ||
        m.contains('getaddrinfo enotfound') ||
        m.contains('getaddrinfo eai_again') ||
        m.contains('host not found') ||
        m.contains('hostname not found') ||
        m.contains('dns lookup failed') ||
        m.contains('تعذر إيجاد المضيف') ||
        m.contains('تعذر ايجاد المضيف') ||
        m.contains('تعذر العثور على المضيف') ||
        m.contains('تعذر حل اسم المضيف');
  }

  static bool _isSchemaMissing(PostgrestException error) {
    final String code = (error.code ?? '').toUpperCase();
    if (const <String>{
      '42P01',
      '42703',
      '42883',
      'PGRST202',
      'PGRST204',
      'PGRST205',
    }.contains(code)) {
      return true;
    }
    final String m = error.message.toLowerCase();
    return m.contains('could not find the table') ||
        m.contains('could not find the function') ||
        (m.contains('could not find') && m.contains('column')) ||
        (m.contains('does not exist') &&
            (m.contains('relation') ||
                m.contains('column') ||
                m.contains('function')));
  }

  static bool _isTransportFailure(String message) {
    final String m = message.toLowerCase();
    return m.contains('clientexception') ||
        m.contains('socketexception') ||
        m.contains('failed to fetch') ||
        m.contains('networkerror') ||
        m.contains('network error') ||
        m.contains('network is unreachable') ||
        m.contains('connection refused') ||
        m.contains('connection reset') ||
        m.contains('connection timed out') ||
        m.contains('software caused connection abort');
  }

  static AppException _dnsError(Object error) => AppException(
    'DNS_ERROR',
    messageAr:
        'تعذر العثور على خادم لمّتنا (DNS). تحقق من اتصال الإنترنت وحاول مجددًا.',
    messageEn:
        'Could not resolve the Lametna server (DNS). Check your internet connection and try again.',
    cause: error,
  );

  static AppException _serverError(Object error, {String? statusCode}) =>
      AppException(
        'SERVER_ERROR',
        messageAr: 'تعذر الاتصال بالخادم. حاول مرة أخرى لاحقًا.',
        messageEn: 'Could not connect to the server. Please try again later.',
        cause: error,
        statusCode: statusCode,
      );

  /// أكواد الأخطاء تصل مثل: `SOME_CODE` أو مغلفة برسالة Postgres.
  static String _extractCode(String message) {
    final RegExpMatch? m = RegExp(
      r'\b([A-Z][A-Z0-9_]{3,})\b',
    ).firstMatch(message);
    return m?.group(1) ?? message;
  }
}
