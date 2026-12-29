import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('UPI loader is a bundled, offline page with no payment actions',
      () async {
    final page = await rootBundle.loadString('assets/upi_loader.html');
    expect(page, contains("default-src 'none'"));
    expect(page, contains("form-action 'none'"));
    expect(page, contains('data:image/png;base64,{{logo}}'));
    final logo = await rootBundle.load('assets/upi_loader.png');
    expect(logo.getUint32(0), 0x89504e47);
    expect(page, contains('Processing Payment'));
    expect(page, contains('Please wait while we fetch your transaction details'));
    expect(page, contains('animation: spin 20s'));
    expect(page, isNot(contains('{{status}}')));
    expect(page, isNot(contains('Checking payment status')));
    expect(page, contains('{{branding}}'));
    expect(
      page,
      isNot(matches(RegExp(
        r'<(form|input|script|iframe|a)\b|\bonload\s*=|https?:|\.submit\(',
        caseSensitive: false,
      ))),
    );
  });
}
