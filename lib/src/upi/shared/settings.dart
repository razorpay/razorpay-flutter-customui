/// Immutable. No refresh can change a payment that has already started.
class UpiSettings {
  final bool enabled;
  final bool appChecks;
  final bool recovery;
  final bool immediate;
  final bool analytics;
  final bool useV2Table;
  final String analyticsKey;
  final String identifier;

  const UpiSettings({
    this.enabled = false,
    this.appChecks = false,
    this.recovery = false,
    this.immediate = false,
    this.analytics = false,
    this.useV2Table = true,
    this.analyticsKey = '',
    this.identifier = '',
  });
}
