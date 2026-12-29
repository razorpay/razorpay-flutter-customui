enum UpiEvent {
  webviewError,
  launch,
  lifecycle,
  activityResult,
  sdkForward,
  recovery,
  cancel,
  callback,
  interrupted,
}

const eventNames = {
  UpiEvent.webviewError: 'flutter.checkout.webview_error',
  UpiEvent.launch: 'flutter.upi.launch',
  UpiEvent.lifecycle: 'flutter.checkout.lifecycle',
  UpiEvent.activityResult: 'flutter.upi.activity_result',
  UpiEvent.sdkForward: 'flutter.upi.sdk_forward',
  UpiEvent.recovery: 'flutter.upi.recovery',
  UpiEvent.cancel: 'flutter.checkout.cancel',
  UpiEvent.callback: 'flutter.checkout.callback',
  UpiEvent.interrupted: 'flutter.checkout.interrupted',
};

typedef Track = void Function(UpiEvent event, String stage,
    {String? paymentId,
    Map fields,
    int? at,
    int? elapsedMs,
    String? eventId,
    int? eventSequence});
