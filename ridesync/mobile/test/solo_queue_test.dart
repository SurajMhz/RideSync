// Checks lib/features/library: solo songs follow each other without touching
// the phone, and nothing solo happens while a group ride owns the player.
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart' show ProcessingState;
import 'package:ridesync/core/audio/audio_engine.dart';
import 'package:ridesync/core/audio/just_audio_engine.dart';
import 'package:ridesync/core/models/playback_command.dart';
import 'package:ridesync/core/models/track_info.dart';
import 'package:ridesync/features/library/library_controller.dart';
import 'package:ridesync/features/library/solo_queue.dart';
import 'package:ridesync/features/library/track_repository.dart';

TrackInfo _song(String id) => TrackInfo(
  id: id,
  title: id,
  artist: '',
  durationMs: 1000,
  sha256: id,
  fileSizeBytes: 1,
  localPath: id,
);

class _Repository implements TrackRepository {
  List<String> songs = ['a', 'b', 'c'];

  @override
  Future<({List<TrackInfo> tracks, List<String> damaged})>
  inspectLibrary() async =>
      (tracks: songs.map(_song).toList(), damaged: const <String>[]);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Engine implements JustAudioEngine {
  final _changes = StreamController<AudioPlayerState>.broadcast();
  final unreadable = <String>{};
  bool _playing = false;
  int position = 0;

  @override
  TrackInfo? currentTrack;
  @override
  bool completed = false;
  @override
  bool blocked = false;
  @override
  bool get finishedPlaying => completed && _playing;
  @override
  ProcessingState get processingState =>
      completed ? ProcessingState.completed : ProcessingState.ready;
  @override
  Stream<AudioPlayerState> get playbackChanges => _changes.stream;
  @override
  AudioPlayerState get currentState => AudioPlayerState(
    trackId: currentTrack?.id,
    positionMs: position,
    isPlaying: _playing && !completed,
    isBuffering: false,
  );

  @override
  Future<void> load(TrackInfo track) async {
    _playing = completed = false;
    if (unreadable.contains(track.id)) throw StateError('unreadable');
    currentTrack = track;
    position = 0;
  }

  @override
  Future<void> playNow(int positionMs) async {
    position = positionMs;
    completed = false;
    _playing = true;
  }

  @override
  Future<void> pause() async => _playing = false;
  @override
  Future<void> seekTo(int positionMs) async => position = positionMs;
  @override
  Future<void> clear() async {
    currentTrack = null;
    _playing = completed = false;
  }

  Future<void> finishSong() async {
    completed = true;
    // The real player reports the end of a song more than once.
    for (var i = 0; i < 3; i++) {
      _changes.add(currentState);
    }
    await pumpEventQueue();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Memory extends SoloMemory {
  SoloState? saved;

  @override
  Future<SoloState?> load() async => saved;
  @override
  Future<void> save(SoloQueue queue, int positionMs) async =>
      saved = (queue: queue, positionMs: positionMs);
}

void main() {
  late _Repository repository;
  late _Engine engine;
  late _Memory memory;
  late LibraryController library;

  setUp(() async {
    repository = _Repository();
    engine = _Engine();
    memory = _Memory();
    library = LibraryController(repository, engine, memory);
    addTearDown(library.dispose);
    await library.refresh();
    await library.prepareSolo(library.tracks);
  });

  Future<void> play() => library.submitLocalPlaybackAction(PlaybackAction.play);
  Future<void> next() => library.submitLocalPlaybackAction(PlaybackAction.next);
  String? song() => engine.currentTrack?.id;

  test('picking songs never starts them', () {
    expect(song(), null);
    expect(engine._playing, false);
  });

  test('songs follow each other and start over', () async {
    await play();
    final heard = <String?>[song()];
    for (var i = 0; i < 3; i++) {
      await engine.finishSong();
      heard.add(song());
    }
    expect(heard, ['a', 'b', 'c', 'a']);
    expect(engine.currentState.isPlaying, true);
  });

  test('without repeat the last song ends the music', () async {
    library.setRepeat(SoloRepeat.off);
    await library.playTrack('c');
    await engine.finishSong();
    expect(engine.currentState.isPlaying, false);
    expect(song(), 'a', reason: 'ready to start over');
  });

  test('repeat one replays, but skipping still moves on', () async {
    library.setRepeat(SoloRepeat.one);
    await play();
    await engine.finishSong();
    expect(song(), 'a');
    expect(engine.currentState.isPlaying, true);
    await next();
    expect(song(), 'b');
  });

  test('an unreadable song is skipped', () async {
    engine.unreadable.add('b');
    await play();
    await engine.finishSong();
    expect(song(), 'c');
    expect(engine.currentState.isPlaying, true);
  });

  test('previous restarts a song, then goes back', () async {
    await library.playTrack('b');
    engine.position = 5000;
    await library.previous();
    expect((song(), engine.position), ('b', 0));
    await library.previous();
    expect(song(), 'a');
  });

  test('a group ride is left alone', () async {
    await play();
    library.groupActive = true;
    await engine.finishSong();
    await library.previous();
    await library.prepareSolo([_song('c')]);
    expect(song(), 'a');
    expect(library.solo.length, 3);
  });

  test('a reopened app continues at the same place', () async {
    memory.saved = (
      queue: SoloQueue(['gone', 'b', 'c'], current: 'b'),
      positionMs: 400,
    );
    final reopened = LibraryController(repository, engine, memory);
    addTearDown(reopened.dispose);
    await reopened.refresh();
    await reopened.restoreSolo();
    expect(reopened.canContinueSolo, true);
    expect(reopened.solo.length, 2);
    expect(engine._playing, false, reason: 'music never starts by itself');
    await reopened.submitLocalPlaybackAction(PlaybackAction.play);
    expect((song(), engine.position), ('b', 400));
  });

  test('removing the current song moves to the one after it', () async {
    await library.playTrack('b');
    repository.songs = ['a', 'c'];
    await library.refresh();
    expect(library.solo.current, 'c');
  });

  test('shuffle keeps the current song and every other song', () {
    final queue = SoloQueue(['a', 'b', 'c', 'd'], current: 'c', shuffle: true);
    expect(queue.position, 1);
    final heard = {queue.current};
    while (heard.length < 4) {
      queue.next();
      expect(heard.add(queue.current), true, reason: 'no repeats');
    }
    queue.shuffle = false;
    expect(queue.position, ['a', 'b', 'c', 'd'].indexOf(queue.current!) + 1);
  });
}
