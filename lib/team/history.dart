import 'api.dart';

/// A dialog may still hold copied text while its chat updates in the background.
/// Keep only the identifiers and revisions of the messages it currently shows.
class MessageReview {
  MessageReview(Iterable<Json> messages) {
    watch(messages);
  }

  final _versions = <String, int>{};

  void watch(Iterable<Json> messages) {
    _versions.clear();
    for (final message in messages) {
      _versions[idOf(message)] = message['version'];
    }
  }

  bool current(RoomHistory history) => _versions.entries.every((entry) {
    final item = history.byId[entry.key];
    return item != null &&
        item['withdrawn'] != true &&
        item['version'] == entry.value;
  });
}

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
