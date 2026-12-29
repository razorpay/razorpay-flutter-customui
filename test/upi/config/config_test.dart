import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:razorpay_flutter_customui/src/upi/config/config.dart';

const target = {'key_id': 'rzp_test_cinema'};
const config = UpiConfig('rzp_test_cinema');

Map<String, dynamic> flags() => {
      'enabled': true,
      'app_checks': true,
      'recovery': true,
      'immediate': true,
      'targets': [target],
      'analytics': <String, dynamic>{'enabled': true},
    };

String snapshot(Map<String, dynamic> flags,
        {String identifier = 'example', bool analytics = true}) =>
    jsonEncode({
      'flutter_upi': flags,
      'analytics': {
        'lumberjack': {
          'isLumberjackEnabled': analytics,
          'key': 'test-upload',
          'sdk_identifier': identifier,
          'use_v2_table': false,
        }
      }
    });

void main() {
  test('native cache absent or unreadable keeps the existing checkout', () {
    for (final value in [
      null,
      '',
      '{',
      'null',
      '[]',
      '{}',
      '{"flutter_upi":1}'
    ]) {
      expect(config.parse(value).enabled, isFalse);
    }
  });

  test('each tenant supplies its own analytics and requires only an exact key',
      () {
    for (final source in ['customui_android', 'customui_ios']) {
      final raw = snapshot(flags(), identifier: source);
      final result = config.parse(raw);
      expect(result.enabled && result.analytics, isTrue);
      expect(result.analyticsKey, 'test-upload');
      expect(result.identifier, source);
      for (final key in [
        '',
        '*',
        'rzp_test_Cinema',
        'rzp_test_other',
        'rzp_test_cinema_extra'
      ]) {
        final other = UpiConfig(key).parse(raw);
        expect(other.enabled || other.analytics, isFalse);
      }
    }
  });

  test('cache replacement or deletion only affects new submissions', () {
    final first = config.parse(snapshot(flags()));
    final off = config.parse(snapshot({...flags(), 'enabled': false}));
    expect(off.enabled, isFalse);
    expect(config.parse(null).enabled, isFalse);
    expect(first.enabled, isTrue);
  });

  test('only explicit Flutter false switches tables', () {
    final settings = flags();
    settings['analytics']['use_v2_table'] = false;
    final started = config.parse(snapshot(settings));
    expect(started.useV2Table, isFalse);
    expect(started.enabled && started.analytics, isTrue);
    for (final value in [true, 'false', null]) {
      settings['analytics']['use_v2_table'] = value;
      expect(config.parse(snapshot(settings)).useV2Table, isTrue);
    }
    expect(started.useV2Table, isFalse);
  });

  test('native analytics disable leaves the payment route enabled', () {
    final result = config.parse(snapshot(flags(), analytics: false));
    expect(result.enabled, isTrue);
    expect(result.analytics, isFalse);
    expect(result.analyticsKey, isEmpty);
  });

  test('disabled flags remain independent', () {
    for (final name in ['app_checks', 'recovery', 'immediate']) {
      final settings = config.parse(snapshot({...flags(), name: false}));
      expect(settings.enabled && settings.analytics, isTrue);
      expect(settings.appChecks, name != 'app_checks');
      expect(settings.recovery, name != 'recovery');
      expect(settings.immediate, name != 'immediate');
    }
  });

  test('analytics needs a valid destination only when enabled', () {
    expect(config.parse(jsonEncode({'flutter_upi': flags()})).enabled, isFalse);
    expect(
        config
            .parse(jsonEncode({
              'flutter_upi': {
                ...flags(),
                'analytics': {'enabled': false}
              }
            }))
            .enabled,
        isTrue);
  });

  test('missing fields, wildcards, legacy scopes and wrong keys stay off', () {
    for (final invalid in [
      <String, dynamic>{},
      {...flags(), 'enabled': 'true'},
      {...flags(), 'app_checks': null},
      {...flags(), 'analytics': {}},
      {...flags(), 'targets': []},
      {
        ...flags(),
        'targets': [null, {}, 'rzp_test_cinema']
      },
      for (final entry in [
        {'key_id': '*'},
        {'key_id': 'other'},
        {...target, 'platform': 'ios'},
        {...target, 'package_name': 'test.cinema'},
        {...target, 'platform': 'android', 'package_name': 'test.cinema'}
      ])
        {
          ...flags(),
          'targets': [entry]
        },
    ]) {
      expect(config.parse(snapshot(invalid)).enabled, isFalse);
    }
  });
}
