import 'dart:convert';

import '../shared/settings.dart';

/// Each submission takes a fresh snapshot of the native SDK's cached settings.
class UpiConfig {
  final String _key;
  const UpiConfig(this._key);

  UpiSettings parse(String? raw) {
    if (raw == null || !_valid(_key)) return const UpiSettings();
    try {
      final cached = jsonDecode(raw);
      if (cached is Map) {
        return _parse(cached['flutter_upi'], cached['analytics']) ??
            const UpiSettings();
      }
    } on FormatException {
      // A corrupt native response must not prevent checkout.
    }
    return const UpiSettings();
  }

  static bool _valid(dynamic field) =>
      field is String && field.trim().isNotEmpty && !field.contains('*');

  UpiSettings? _parse(dynamic value, [dynamic tenantAnalytics]) {
    if (value is! Map ||
        value['enabled'] is! bool ||
        value['app_checks'] is! bool ||
        value['recovery'] is! bool ||
        value['immediate'] is! bool) return null;
    final targets = value['targets'];
    // A key covers every app using it on both platforms. Reject legacy
    // app-scoped entries rather than silently broadening an old rollout.
    if (targets is! List ||
        !targets.any(
          (entry) =>
              entry is Map && entry.length == 1 && entry['key_id'] == _key,
        )) return null;
    final analytics = value['analytics'];
    if (analytics is! Map || analytics['enabled'] is! bool) return null;
    // Resolve analytics only after matching the merchant key.
    final lumberjack =
        tenantAnalytics is Map ? tenantAnalytics['lumberjack'] : null;
    final bool enabled = analytics['enabled'] &&
        (lumberjack is! Map || lumberjack['isLumberjackEnabled'] != false);
    final inherit = !analytics.containsKey('key') &&
        !analytics.containsKey('identifier') &&
        lumberjack is Map;
    final key = inherit ? lumberjack['key'] : analytics['key'];
    final identifier =
        inherit ? lumberjack['sdk_identifier'] : analytics['identifier'];
    if (enabled && (!_valid(key) || !_valid(identifier))) return null;
    return UpiSettings(
      enabled: value['enabled'],
      appChecks: value['app_checks'],
      recovery: value['recovery'],
      immediate: value['immediate'],
      analytics: enabled,
      // Only the Flutter override can redirect this traffic. Existing configs
      // and the native tenant's own table preference leave Flutter on V2.
      useV2Table: analytics['use_v2_table'] != false,
      analyticsKey: enabled ? key : '',
      identifier: enabled ? identifier : '',
    );
  }
}
