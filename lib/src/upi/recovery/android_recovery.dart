import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';

import '../router.dart';
import '../shared/bridge.dart';

/// Android can resume before the payment page or even main() has run.
/// Register only the recovery channel, without forcing a Flutter binding
/// (the app may create it in its own zone). Normal checkout uses UpiBridge.
class AndroidRecovery {
  static const _channel = MethodChannel('razorpay_flutter_customui/recovery');
  static bool busy = false;
  static String? _key;
  static UpiResult? _pending;
  static Future<void>? _connection;
  static final _restored = Completer<void>();

  static void registerWith() {
    if (ui.RootIsolateToken.instance == null) return;
    // Registration runs before main. Leave binding creation to the host app.
    _connectWhenRunning();
  }

  static Future<void> _connectWhenRunning() async {
    // Even Timer.run can fire before main on a replacement engine. Flutter
    // installs its frame callbacks only after initializing ServicesBinding.
    for (int delay = 16; _connection == null && delay <= 8192; delay *= 2) {
      if (ui.PlatformDispatcher.instance.onBeginFrame != null) {
        await connect();
        return;
      }
      await Future<void>.delayed(Duration(milliseconds: delay));
    }
  }

  // Wait only for an existing handoff. On a normal startup this finishes
  // immediately and the plugin retains no references to merchant pages.
  static Future<void> connect() => _connection ??= _connect();

  static Future<void> _connect() async {
    try {
      _channel.setMethodCallHandler((call) async {
        if (call.method == 'restore' && call.arguments is Map) {
          await restore(call.arguments);
        }
      });
      final restoring = await UpiBridge.channel.invokeMethod<bool>(
        'recoveryReady',
      );
      if (restoring == true) await _restored.future;
    } catch (_) {
      // A headless or older host can have no channel. Retry at SDK init.
      _connection = null;
    }
  }

  static UpiResult? take(String key, bool successListener, bool errorListener) {
    final result = _pending;
    if (result == null ||
        key != _key ||
        !(result.success ? successListener : errorListener))
      return null;
    _pending = null;
    _key = null;
    return result;
  }

  static void discard() {
    _pending = null;
    _key = null;
  }

  static Future<void> restore(Map session) async {
    final key = session['key_id'];
    final id = session['local_payment_id'];
    if (busy || key is! String || key.isEmpty || id is! String) return;
    busy = true;
    final router = UpiRouter.forPlatform(key, 'android');
    try {
      final result = await router.restore(session);
      if (result != null) {
        _key = key;
        _pending = result;
      } else {
        await router.bridge.update(id, 'dismiss');
      }
    } catch (_) {
      // Unreadable storage must never trigger a second submission.
      await router.bridge.update(id, 'dismiss');
    } finally {
      busy = false;
      if (!_restored.isCompleted) _restored.complete();
    }
  }
}
