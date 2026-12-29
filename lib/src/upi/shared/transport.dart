const pluginVersion = '1.6.1-beta.1';

class Reply {
  final int status;
  final Map<String, dynamic> body;

  const Reply(this.status, this.body);
}

abstract class Transport {
  Future<Reply> send(String method, Uri uri,
      {Map<String, String> headers = const {}, Map<String, dynamic>? body});
}

abstract class Store {
  Future<String?> read(String key);
  Future<bool> write(String key, String? value);
}
