import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'transport.dart';

/// A timed-out create must never be replayed, including via HTTP redirect.
class HttpTransport implements Transport {
  @override
  Future<Reply> send(String method, Uri uri,
      {Map<String, String> headers = const {},
      Map<String, dynamic>? body}) async {
    final client = HttpClient();
    try {
      return await _send(client, method, uri, headers, body)
          .timeout(const Duration(seconds: 15));
    } finally {
      client.close(force: true);
    }
  }

  Future<Reply> _send(HttpClient client, String method, Uri uri,
      Map<String, String> headers, Map<String, dynamic>? body) async {
    final request = await client.openUrl(method, uri);
    request.followRedirects = false;
    request.headers.contentType = ContentType.json;
    headers.forEach(request.headers.set);
    if (body != null) request.add(utf8.encode(jsonEncode(body)));
    final response = await request.close();
    // Lumberjack may acknowledge with an empty or plain-text response.
    if (uri.host == 'lumberjack.razorpay.com') {
      await response.drain<void>();
      return Reply(response.statusCode, const {});
    }
    final text = await response.transform(utf8.decoder).join();
    final data = text.isEmpty ? null : jsonDecode(text);
    return Reply(
        response.statusCode, data is Map<String, dynamic> ? data : const {});
  }
}
