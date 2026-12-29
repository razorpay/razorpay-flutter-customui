import 'transport.dart';

/// Web uses the existing plugin route.
class HttpTransport implements Transport {
  @override
  Future<Reply> send(String method, Uri uri,
      {Map<String, String> headers = const {}, Map<String, dynamic>? body}) {
    throw UnsupportedError('UPI Intent requires a mobile platform');
  }
}
