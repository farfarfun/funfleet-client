import 'api.dart';

/// The Hub's cursor counts filtered events as well as visible messages.
class RoomHistory {
  RoomHistory(this.generation);
  final int generation;
  final Map<String, Json> byId = {};
  int? cursor;
  bool more = false;
  List<Json> get latest =>
      byId.values.toList()
        ..sort((a, b) => (b['seq'] as int).compareTo(a['seq']));

  void verify(Json data) {
    if (data['generation'] != generation) {
      clear();
      throw const TeamError(403);
    }
  }

  void clear() {
    byId.clear();
    more = false;
    cursor = null;
  }

  void merge(Json message) {
    final id = idOf(message);
    final old = byId[id];
    if (old == null || (message['version'] as int) > (old['version'] as int)) {
      byId[id] = message;
    }
  }

  void snapshot(Json data, {bool older = false}) {
    verify(data);
    if (!older) {
      clear();
      cursor = data['seq'] as int;
    }
    more = data['more'] == true;
    for (final item in rows(data['messages'])) {
      merge(item);
    }
  }

  bool advance(Json page) {
    verify(page);
    if (page['reset'] == true) return false;
    final next = page['next'] as int;
    if (next < cursor! || next == cursor && page['more'] == true) return false;
    for (final event in rows(page['events'])) {
      final message = event['message'];
      if (message is Json &&
          (event['kind'] == 'message' || byId.containsKey(idOf(message)))) {
        merge(message);
      }
    }
    cursor = next;
    return true;
  }
}
