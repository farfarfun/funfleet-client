import 'dart:js_interop';

@JS('funfleetShare')
external JSString? get _shared;

String? sharedText() => _shared?.toDart;

@JS('funfleetTakePairingToken')
external JSString? _take();
String? takePairingToken() => _take()?.toDart;

@JS('funfleetCanNotify')
external bool get canNotify;
@JS('funfleetEnableNotifications')
external JSPromise<JSBoolean> _enable();
Future<bool> enableNotifications() async => (await _enable().toDart).toDart;

@JS('funfleetNotify')
external void notifyActivity(int requests, int finished);

@JS('funfleetTakeTelegram')
external JSString? _telegram();
String? takeTelegram() => _telegram()?.toDart;
