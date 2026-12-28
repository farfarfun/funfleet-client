import 'dart:typed_data';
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

@JS('funfleetCanRecord')
external JSBoolean? get _canRecord;
bool get canRecord => _canRecord?.toDart ?? false;

@JS('funfleetRecord')
external JSPromise<JSUint8Array?> _record(JSFunction ready);
Future<Uint8List?> recordAudio(void Function() ready) async =>
    (await _record(ready.toJS).toDart)?.toDart;

@JS('funfleetStopRecording')
external void stopRecording(bool discard);
