import 'dart:typed_data';

bool get canDictate => false;
void startDictation(void Function(String, String, bool) callback) {}
void stopDictation() {}
void cancelDictation() {}

bool get canRecord => false;
Future<Uint8List?> recordAudio(void Function() ready) async => null;
void stopRecording(bool discard) {}
