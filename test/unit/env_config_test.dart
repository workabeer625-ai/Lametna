import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lametna/core/network/env.dart';

const String defineArg = '--dart-define-from-file=env.json';

Map<String, dynamic> readJson(String path) =>
    jsonDecode(File(path).readAsStringSync()) as Map<String, dynamic>;

void main() {
  test('VS Code Debug and default Flutter runs load env.json', () {
    final Map<String, dynamic> launch = readJson('.vscode/launch.json');
    final List<dynamic> configs = launch['configurations'] as List<dynamic>;
    final Map<String, dynamic> config = configs.single as Map<String, dynamic>;

    expect(config['type'], 'dart');
    expect(config['request'], 'launch');
    expect(config['program'], 'lib/main.dart');
    expect(config['cwd'], r'${workspaceFolder}');
    expect(config['templateFor'], 'lib/main.dart');
    expect(config['toolArgs'], contains(defineArg));

    final Map<String, dynamic> settings = readJson('.vscode/settings.json');
    expect(settings['dart.flutterRunAdditionalArgs'], contains(defineArg));
  });

  test('the example provides only public keys and an invalid placeholder', () {
    final Map<String, dynamic> example = readJson('env.example.json');

    expect(example['SUPABASE_URL'], startsWith('https://'));
    expect(example['SUPABASE_ANON_KEY'], isA<String>());
    expect(
      (example['SUPABASE_ANON_KEY'] as String).length,
      lessThanOrEqualTo(20),
    );
    expect(example.containsKey('SUPABASE_SERVICE_ROLE_KEY'), isFalse);
    expect(example['APP_ENV'], 'dev');
  });

  test('the missing configuration message points to VS Code Debug', () {
    expect(Env.missingConfigMessage, contains('env.example.json'));
    expect(Env.missingConfigMessage, contains('env.json'));
    expect(Env.missingConfigMessage, contains('Debug'));
    expect(Env.missingConfigMessage, isNot(contains('flutter run')));
  });
}
