/// Credentials come only from the native CustomUI settings cache.
class UpiSettings {
  final bool analytics;
  final bool immediate;
  final bool useV2Table;
  final String analyticsKey;
  final String identifier;

  const UpiSettings({
    this.analytics = false,
    this.immediate = false,
    this.useV2Table = false,
    this.analyticsKey = '',
    this.identifier = '',
  });

  factory UpiSettings.fromNative(Map fields) {
    final key = fields['key'];
    final identifier = fields['sdk_identifier'];
    if (fields['isLumberjackEnabled'] == false ||
        key is! String ||
        key.trim().isEmpty ||
        identifier is! String ||
        identifier.trim().isEmpty) {
      return const UpiSettings();
    }
    return UpiSettings(
        analytics: true,
        immediate: true,
        analyticsKey: key,
        identifier: identifier);
  }
}
