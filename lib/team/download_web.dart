import 'dart:async';
import 'dart:js_interop';

import 'package:file_selector/file_selector.dart';

@JS('URL.revokeObjectURL')
external void _revokeObjectURL(JSString url);

void releaseDownload(XFile file) {
  final url = file.path;
  if (!url.startsWith('blob:')) return;
  // Allow the browser to acquire the blob after the download click. The
  // downloaded file remains intact, but this page cannot reuse its link.
  Timer(const Duration(seconds: 1), () => _revokeObjectURL(url.toJS));
}
