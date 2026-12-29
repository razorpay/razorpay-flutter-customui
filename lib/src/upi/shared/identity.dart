import 'dart:math';

final _random = Random.secure();
const _alphabet =
    '0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz';

String newId() =>
    List.generate(14, (_) => _alphabet[_random.nextInt(62)]).join();
