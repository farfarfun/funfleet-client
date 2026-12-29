import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:record/record.dart';

bool get canDictate => false;
void startDictation(void Function(String, String, bool) callback) {}
void stopDictation() {}
void cancelDictation() {}

bool get canRecord => Platform.isAndroid || Platform.isIOS;
Completer<void>? _stop;
bool _discard = false;

void stopRecording(bool discard) {
  final pending = _stop;
  if (pending == null) return;
  _discard |= discard;
  if (!pending.isCompleted) pending.complete();
}

Future<Uint8List?> recordAudio(
  void Function() ready, {
  AudioRecorder? recorder,
}) async {
  if (_stop != null) return null;
  final mic = recorder ?? AudioRecorder();
  final stop = _stop = Completer<void>();
  _discard = false;
  StreamSubscription<Uint8List>? subscription;
  Timer? timer;
  try {
    if (!await mic.hasPermission() || stop.isCompleted) return null;
    final stream = await mic.startStream(
      const RecordConfig(
        encoder: AudioEncoder.pcm16bits,
        sampleRate: 16000,
        numChannels: 1,
      ),
    );
    final pcm = BytesBuilder();
    final done = Completer<void>();
    subscription = stream.listen(
      (bytes) {
        if (pcm.length + bytes.length > 16000 * 2 * 61) {
          stopRecording(true);
        } else if (!_discard) {
          pcm.add(bytes);
        }
      },
      onDone: () {
        done.complete();
        if (!stop.isCompleted) stopRecording(true);
      },
      onError: (Object error) => stopRecording(true),
    );
    timer = Timer(const Duration(seconds: 60), () => stopRecording(false));
    if (!stop.isCompleted) ready();
    await stop.future;
    await mic.stop();
    await done.future.timeout(const Duration(seconds: 3));
    if (_discard || pcm.isEmpty || pcm.length.isOdd) return null;
    final wav = Uint8List(44 + pcm.length);
    final header = ByteData.sublistView(wav);
    wav.setAll(0, 'RIFF'.codeUnits);
    header.setUint32(4, 36 + pcm.length, Endian.little);
    wav.setAll(8, 'WAVEfmt '.codeUnits);
    header.setUint32(16, 16, Endian.little);
    header.setUint16(20, 1, Endian.little);
    header.setUint16(22, 1, Endian.little);
    header.setUint32(24, 16000, Endian.little);
    header.setUint32(28, 32000, Endian.little);
    header.setUint16(32, 2, Endian.little);
    header.setUint16(34, 16, Endian.little);
    wav.setAll(36, 'data'.codeUnits);
    header.setUint32(40, pcm.length, Endian.little);
    wav.setAll(44, pcm.takeBytes());
    return wav;
  } finally {
    timer?.cancel();
    try {
      await subscription?.cancel();
    } finally {
      try {
        await mic.dispose();
      } finally {
        _stop = null;
      }
    }
  }
}
