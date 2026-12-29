enum UpiEvent {
  submit,
  creationOutcome,
  launchRequest,
  launchOutcome,
  lifecycle,
  returnSignal,
  pollingOutcome,
  confirmedCancel,
  merchantCallback,
}

typedef Track = void Function(UpiEvent event,
    {String? paymentId, String? reason, int? pollCount, String? source});
