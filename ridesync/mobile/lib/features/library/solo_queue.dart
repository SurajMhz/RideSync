// The playlist for listening alone: play order, shuffle and repeat.
// LibraryController drives it and plays the result. Group rides never use it;
// their queue lives in RideSnapshot and is shared between phones.
import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

enum SoloRepeat { off, all, one }

class SoloQueue {
  SoloQueue(
    Iterable<String> ids, {
    String? current,
    bool shuffle = false,
    this.repeat = SoloRepeat.all,
  }) : _picked = ids.toSet().toList() {
    _order = [..._picked];
    this.current = _picked.contains(current) ? current : _picked.firstOrNull;
    this.shuffle = shuffle;
  }

  final List<String> _picked;
  late List<String> _order;
  bool _shuffle = false;
  SoloRepeat repeat;
  String? current;

  int get length => _order.length;
  int get position => current == null ? 0 : _order.indexOf(current!) + 1;
  bool contains(String id) => _picked.contains(id);
  bool hasSameSongs(Iterable<String> ids) {
    final other = ids.toSet();
    return other.length == length && other.every(contains);
  }

  bool get shuffle => _shuffle;
  set shuffle(bool value) {
    _shuffle = value;
    _order = [..._picked];
    if (!value || current == null) return;
    // The song already playing stays first, so shuffling never cuts it off.
    _order
      ..remove(current)
      ..shuffle()
      ..insert(0, current!);
  }

  /// Moves on and returns false at the end of a playlist that doesn't repeat.
  /// "Repeat one" applies when a song finishes, not when the rider skips it.
  bool next({bool finished = false}) {
    if (_order.isEmpty) return false;
    if (finished && repeat == SoloRepeat.one) return true;
    if (position == length && repeat == SoloRepeat.off) return false;
    current = _order[position % length];
    return true;
  }

  void previous() {
    if (position > 1) {
      current = _order[position - 2];
    } else if (repeat != SoloRepeat.off && _order.isNotEmpty) {
      current = _order.last;
    }
  }

  void restart() => current = _order.firstOrNull;

  /// Drops songs that were removed from the library.
  void keepOnly(Set<String> ids) {
    if (_picked.every(ids.contains)) return;
    final after = current == null ? <String>[] : _order.skip(position - 1);
    final next = after.where(ids.contains).firstOrNull;
    _picked.retainWhere(ids.contains);
    _order.retainWhere(ids.contains);
    current = next ?? _order.firstOrNull;
  }
}

typedef SoloState = ({SoloQueue queue, int positionMs});

/// Remembers the last solo playlist in one small file, so a ride can continue
/// after the app was closed. Losing it only means starting from the first song.
class SoloMemory {
  Future<void> _writes = Future<void>.value();

  Future<File> _file() async =>
      File('${(await getApplicationSupportDirectory()).path}/solo.json');

  Future<SoloState?> load() async {
    try {
      final json = jsonDecode(await (await _file()).readAsString()) as Map;
      return (
        queue: SoloQueue(
          (json['songs'] as List).cast<String>(),
          current: json['current'] as String?,
          shuffle: json['shuffle'] as bool,
          repeat: SoloRepeat.values.byName(json['repeat'] as String),
        ),
        positionMs: json['positionMs'] as int,
      );
    } on Object {
      return null;
    }
  }

  Future<void> save(SoloQueue queue, int positionMs) {
    final json = jsonEncode({
      'songs': queue._picked,
      'current': queue.current,
      'shuffle': queue.shuffle,
      'repeat': queue.repeat.name,
      'positionMs': positionMs,
    });
    return _writes = _writes.then((_) async {
      try {
        final file = await _file();
        // Rename last, so closing the app mid-write keeps the older copy.
        final draft = await File('${file.path}.new').writeAsString(json);
        await draft.rename(file.path);
      } on Object {
        // Playback matters more than remembering it.
      }
    });
  }
}
