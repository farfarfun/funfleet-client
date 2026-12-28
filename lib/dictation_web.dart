import 'dart:js_interop';

@JS('funfleetCanDictate')
external JSBoolean? get _available;
bool get canDictate => _available?.toDart ?? false;

@JS('funfleetStartDictation')
external void _start(JSFunction callback);
void startDictation(void Function(String, String, bool) callback) =>
    _start(callback.toJS);

@JS('funfleetStopDictation')
external void stopDictation();

@JS('funfleetCancelDictation')
external void cancelDictation();
