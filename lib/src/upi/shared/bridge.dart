import 'package:flutter/services.dart';

import 'transport.dart';

class UpiBridge implements Store {
  static const channel = MethodChannel('razorpay_flutter_customui/upi');

  void listen(void Function(String id, String kind)? receiver) {
    channel.setMethodCallHandler(
      receiver == null
          ? null
          : (call) async {
              final args = call.arguments;
              if (call.method == 'signal' &&
                  args is Map &&
                  args['local_payment_id'] is String &&
                  args['kind'] is String) {
                receiver(args['local_payment_id'], args['kind']);
              }
            },
    );
  }

  Future<String?> settings() => channel
      .invokeMethod<String>('settings', const <String, dynamic>{})
      .timeout(const Duration(seconds: 1));

  Future<Map<String, dynamic>> context(String app) async {
    final values = await channel.invokeMapMethod<String, dynamic>(
        'context', {'app': app}).timeout(const Duration(seconds: 2));
    return values ?? {};
  }

  @override
  Future<String?> read(String key) => channel.invokeMethod<String>(
      'read', {'key': key}).timeout(const Duration(seconds: 2));

  @override
  Future<bool> write(String key, String? value) async =>
      await channel.invokeMethod<bool>('write',
          {'key': key, 'value': value}).timeout(const Duration(seconds: 2)) ==
      true;

  Future<bool> show(String id, bool recovery,
          {bool displayLogo = true}) async =>
      await channel.invokeMethod<bool>('show', {
        'local_payment_id': id,
        'recovery': recovery,
        'display_logo': displayLogo,
      }).timeout(const Duration(seconds: 3)) ==
      true;

  Future<bool> open(
    String id,
    String app,
    String url,
    bool checks, {
    Map<String, dynamic>? session,
  }) async =>
      await channel.invokeMethod<bool>('open', {
        'local_payment_id': id,
        'app': app,
        'intent_url': url,
        'app_checks': checks,
        if (session != null) 'session': session,
      }).timeout(const Duration(seconds: 10)) ==
      true;

  Future<void> update(String id, String method) async {
    try {
      await channel.invokeMethod<void>(
          method, {'local_payment_id': id}).timeout(const Duration(seconds: 2));
    } catch (_) {
      // A detached screen cannot change a backend result.
    }
  }
}
