import 'dart:js_interop';

@JS('funfleetTakeShare')
external JSString? _shared();

String? takeSharedText() => _shared()?.toDart;

@JS('funfleetTakePairingToken')
external JSString? _take();
String? takePairingToken() => _take()?.toDart;

@JS('funfleetCanNotify')
external bool get canNotify;
@JS('funfleetEnableNotifications')
external JSPromise<JSBoolean> _enable();
Future<bool> enableNotifications() async => (await _enable().toDart).toDart;

@JS('funfleetClearNotifications')
external void clearNotifications();

@JS('funfleetNotify')
external void notifyActivity(int requests, int finished, int blockers);

@JS('funfleetTakeTelegram')
external JSString? _telegram();
String? takeTelegram() => _telegram()?.toDart;

@JS('funfleetPasskeys')
external bool get passkeysSupported;
@JS('funfleetCredential')
external JSPromise<JSString> _credential(bool register, JSString raw);
Future<String> credential(bool register, String raw) async =>
    (await _credential(register, raw.toJS).toDart).toDart;

bool get androidShares => false;

@JS('funfleetBrowserPasskey')
external JSPromise<JSString> _popup(JSString authorization, JSString name);
Future<String> popupCredential(String authorization, String name) async =>
    (await _popup(authorization.toJS, name.toJS).toDart).toDart;

@JS('funfleetCanPush')
external bool get canPush;
@JS('funfleetWebPush')
external JSPromise<JSString> _webPush(JSString action, JSString value);
Future<String> webPush(String action, [String value = '']) async =>
    (await _webPush(action.toJS, value.toJS).toDart).toDart;

@JS('funfleetTelegramThread')
external JSString? _telegramThread();
String? takeTelegramThread() => _telegramThread()?.toDart;
