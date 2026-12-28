import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:funfleet_client/attachments.dart';
import 'package:funfleet_client/chunk_upload.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  test(
    'chunk boundaries, confirmation and cleanup stay bound to one session',
    () async {
      final base = Uri.parse('https://fixture.example/api/sessions/thread/');
      for (final failure in ['none', 'chunk', 'submit']) {
        final calls = <String>[];
        final client = MockClient((request) async {
          expect(request.headers['Authorization'], 'Bearer test');
          expect(request.url.toString(), startsWith(base.toString()));
          final route = request.url.toString().substring(
            base.toString().length,
          );
          calls.add(route);
          http.Response ok(Map data) =>
              http.Response(jsonEncode({'success': true, ...data}), 200);
          switch (route) {
            case 'uploads':
              expect(jsonDecode(request.body)['size'], 5);
              return ok({'uploadId': 'test', 'chunkSize': 3});
            case 'uploads/test/chunk?index=0':
              expect(request.bodyBytes, utf8.encode('hel'));
              return ok({'receivedBytes': failure == 'chunk' ? 2 : 3});
            case 'uploads/test/chunk?index=1':
              expect(request.bodyBytes, utf8.encode('lo'));
              return ok({'receivedBytes': 5});
            case 'uploads/test/finalize':
              return ok({'path': 'upload:completed'});
            case 'upload/delete':
              expect(jsonDecode(request.body)['path'], 'upload:completed');
              return ok({});
            case 'uploads/test/abort':
              return ok({});
            default:
              fail(route);
          }
        });
        const data = 'aGVsbG8=';
        expect(attachmentSize(data), 5);
        final sent = withStagedFiles(
          client,
          base,
          {'Authorization': 'Bearer test'},
          [
            {'name': 'file.txt', 'mime': 'text/plain', 'data': data},
          ],
          () => true,
          (items) async {
            expect(items.single['path'], 'upload:completed');
            if (failure == 'submit') throw const FormatException();
          },
        );
        if (failure == 'none') {
          await sent;
          expect(calls.last, 'uploads/test/finalize');
        } else {
          await expectLater(sent, throwsFormatException);
          expect(
            calls.last,
            failure == 'chunk' ? 'uploads/test/abort' : 'upload/delete',
          );
        }
      }
    },
  );
}
