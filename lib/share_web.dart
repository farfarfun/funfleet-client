import 'dart:js_interop';

@JS('funfleetShare')
external JSString? get _shared;

String? sharedText() => _shared?.toDart;

@JS('funfleetTakePairingToken')
external JSString? _take();
String? takePairingToken() => _take()?.toDart;
