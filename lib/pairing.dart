({String origin, String code})? pairingLink(String raw) {
  if (raw.length > 8192) return null;
  try {
    final link = Uri.parse(raw.trim());
    if (link.userInfo.isNotEmpty || link.host.isEmpty) return null;
    final companion =
        (link.scheme == 'hapicompanion' || link.scheme == 'funfleet') &&
        link.host == 'bind' &&
        !link.hasPort &&
        link.path.isEmpty;
    if (!companion && link.scheme != 'https') return null;
    final native = link.scheme == 'funfleet';
    if (native && (link.hasFragment || link.queryParametersAll.length != 2))
      return null;
    final fragment = Uri(query: link.fragment).queryParametersAll;
    final fields = fragment.containsKey('token') || fragment.containsKey('code')
        ? fragment
        : link.queryParametersAll;
    final names = fields['hub'];
    final secrets = fields[companion ? 'code' : 'token'];
    if (names == null ||
        names.length != 1 ||
        secrets == null ||
        secrets.length != 1 ||
        fields.containsKey(companion ? 'token' : 'code'))
      return null;
    final hub = Uri.parse(names.single);
    final code = secrets.single;
    if (native && !isPairingCode(code)) return null;
    if (hub.scheme != 'https' ||
        hub.host.isEmpty ||
        hub.userInfo.isNotEmpty ||
        hub.hasQuery ||
        hub.hasFragment ||
        (hub.path.isNotEmpty && hub.path != '/') ||
        code.trim() != code ||
        code.isEmpty ||
        code.contains(RegExp(r'[\x00-\x1f\x7f]')))
      return null;
    return (origin: hub.origin, code: code);
  } on FormatException {
    return null;
  }
}

bool isPairingCode(String input) => RegExp(
  r'^ffpair1\.[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}\.[a-zA-Z0-9_-]{43}$',
).hasMatch(input);
