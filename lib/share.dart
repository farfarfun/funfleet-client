import 'dart:io' show Platform;

bool get androidShares => Platform.isAndroid;
String? takeSharedText() => null;

String? takePairingToken() => null;

bool get canNotify => false;
Future<bool> enableNotifications() async => false;
void clearNotifications() {}
void notifyActivity(int requests, int finished, int blockers) {}
String? takeTelegram() => null;
bool get passkeysSupported => false;
Future<String> credential(bool register, String raw) =>
    throw UnsupportedError('Web only');
Future<String> popupCredential(String authorization, String name) =>
    throw UnsupportedError('Web only');
bool get canPush => false;
Future<String> webPush(String action, [String value = '']) =>
    throw UnsupportedError('Web only');

String? takeTelegramThread() => null;
