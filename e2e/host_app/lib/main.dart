import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:razorpay_flutter_customui/razorpay_flutter_customui.dart';
import 'package:razorpay_flutter_otp_assist/razorpay_flutter_otp_assist.dart';

const key = String.fromEnvironment('RZP_KEY', defaultValue: 'rzp_test_dummy');

void main() => runApp(const MaterialApp(home: Harness()));

/// E2E host: real razorpay_flutter_customui plugin + razorpay_flutter_otp_assist package.
class Harness extends StatefulWidget {
  const Harness({super.key});
  @override
  State<Harness> createState() => _HarnessState();
}

class _HarnessState extends State<Harness> {
  late final Razorpay _rzp = Razorpay()..initilizeSDK(key);
  String _log = '';
  // Card details are typed at run time (never stored). Test keys prefill the Razorpay test card
  // so the automated E2Es keep working; a live key starts empty and needs your own card.
  static final _isLive = key.startsWith('rzp_live_');
  final _number = TextEditingController(text: _isLive ? '' : '4111111111111111');
  final _expiry = TextEditingController(text: _isLive ? '' : '12/30');
  final _cvv = TextEditingController(text: _isLive ? '' : '123');
  final _name = TextEditingController(text: _isLive ? '' : 'Test User');

  @override
  void initState() {
    super.initState();
    // SDK init with the dummy key also reports an error event; only count results of payments we started.
    _rzp.on(Razorpay.EVENT_PAYMENT_SUCCESS, (r) => _result('SUCCESS $r'));
    _rzp.on(Razorpay.EVENT_PAYMENT_ERROR, (r) => _result('ERROR $r'));
  }

  bool _paying = false;

  void _result(String r) {
    if (!_paying) return;
    _paying = false;
    setState(() => _log = 'RESULT $r');
  }

  Future<void> _pay({required bool arm}) async {
    _paying = true;
    setState(() => _log = '');
    if (arm) await RazorpayOtpAssist.startSmsListener();
    _rzp.submit({
      'key': key,
      'amount': 100,
      'currency': 'INR',
      'email': 'test@example.com',
      'contact': '9999999999',
      'method': 'card',
      'card[number]': _number.text.replaceAll(' ', ''),
      'card[cvv]': _cvv.text,
      'card[expiry_month]': _expiry.text.split('/').first.trim(),
      'card[expiry_year]': (_expiry.text.split('/').length > 1 ? _expiry.text.split('/')[1].trim() : ''),
      'card[name]': _name.text,
    });
  }

  /// Opt-in from Dart, then a native page standing in for the bank OTP page (consumed through the
  /// Custom UI plugin's own OtpAssistBridge; see SandboxOtpActivity).
  Future<void> _openSandbox() async {
    await RazorpayOtpAssist.startSmsListener();
    await const MethodChannel('e2e_host/sandbox').invokeMethod<void>('open');
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        body: SafeArea(
          child: ListView(padding: const EdgeInsets.all(8), children: [
            TextField(key: const Key('card_number'), controller: _number, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'Card number')),
            TextField(key: const Key('card_expiry'), controller: _expiry, decoration: const InputDecoration(labelText: 'Expiry MM/YY')),
            TextField(key: const Key('card_cvv'), controller: _cvv, obscureText: true, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'CVV')),
            TextField(key: const Key('card_name'), controller: _name, decoration: const InputDecoration(labelText: 'Name on card')),
            ElevatedButton(key: const Key('pay_armed'), onPressed: () => _pay(arm: true), child: const Text('Pay (armed)')),
            ElevatedButton(key: const Key('pay_plain'), onPressed: () => _pay(arm: false), child: const Text('Pay (not armed)')),
            ElevatedButton(
                key: const Key('open_sandbox'),
                onPressed: _openSandbox,
                child: const Text('Mock bank OTP page (see the OTP fill)')),
            Text(_log, key: const Key('log')),
          ]),
        ),
      );
}
