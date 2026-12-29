import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:record/record.dart';
import 'package:funfleet_client/dictation.dart';

class TestMic implements AudioRecorder {
  final audio = StreamController<Uint8List>();
  bool disposed = false;
  bool started = false;
  @override
  Future<bool> hasPermission({bool request = true}) async => true;
  @override
  Future<Stream<Uint8List>> startStream(RecordConfig config) async {
    started = true;
    expect(config.encoder, AudioEncoder.pcm16bits);
    expect(config.sampleRate, 16000);
    expect(config.numChannels, 1);
    return audio.stream;
  }

  @override
  Future<String?> stop() async {
    audio.add(Uint8List.fromList([1, 2, 3, 4]));
    await audio.close();
    return null;
  }

  @override
  Future<void> dispose() async {
    disposed = true;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  test('recording waits for final bytes and writes mono PCM WAV', () async {
    final mic = TestMic();
    final bytes = (await recordAudio(
      () => stopRecording(false),
      recorder: mic,
    ))!;
    expect(String.fromCharCodes(bytes.take(4)), 'RIFF');
    expect(ByteData.sublistView(bytes).getUint32(40, Endian.little), 4);
    expect(bytes.skip(44), [1, 2, 3, 4]);
    expect(mic.disposed, isTrue);
  });
  test('cancel during permission and during capture discards audio', () async {
    final pending = TestMic();
    final result = recordAudio(() => fail('cancelled'), recorder: pending);
    stopRecording(true);
    expect(await result, isNull);
    expect(pending.started, isFalse);
    expect(pending.disposed, isTrue);
    final active = TestMic();
    expect(
      await recordAudio(() => stopRecording(true), recorder: active),
      isNull,
    );
    expect(active.disposed, isTrue);
  });
}
