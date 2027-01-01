// The music files on this phone. It copies a chosen song into the app's private
// folder and gives it a fingerprint (SHA-256). Each song has its own folder:
// tracks/<fingerprint>/audio.mp3 and track.json (title, length and so on).
// Used by LibraryController, RideController, TrackTransferService and
// LocalTrackAvailability.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart'
    show MethodChannel, PlatformException, rootBundle;
import 'package:just_audio/just_audio.dart';
import 'package:path_provider/path_provider.dart';

import '../../core/models/track_info.dart';

/// Songs added in one go, plus the names of files that could not be added.
typedef ImportResult = ({List<TrackInfo> tracks, List<String> failed});

class TrackRepository {
  const TrackRepository();

  static const _extensions = ['mp3', 'aac', 'm4a'];
  static const _libraryFormats = [..._extensions, 'wav'];
  static const _sessions = {
    'first-light': 'First Light',
    'switchbacks': 'Switchbacks',
    'blue-hour': 'Blue Hour',
  };
  static Future<void>? _firstOpen;
  static final _trackId = RegExp(r'^[0-9a-f]{64}$');
  static final _libraryStaging = RegExp(r'^\.(import|delete)-[a-zA-Z0-9]{6}$');
  static final _receiveStaging = RegExp(r'^\.ridesync-receive-[a-zA-Z0-9]{6}$');
  static final _preparedRoots = <(String, RegExp), Future<void>>{};
  static final _changes = StreamController<void>.broadcast(sync: true);

  Stream<void> get changes => _changes.stream;

  Future<Directory> createReceiveStaging(Directory destination) async {
    final root = await _recoverStaging(destination, _receiveStaging);
    return root.createTemp('.ridesync-receive-');
  }

  /// One unusable file does not stop the others from being added.
  Future<ImportResult> importFiles() async {
    final picked = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: _extensions,
    );
    final result = (tracks: <TrackInfo>[], failed: <String>[]);
    for (final file in picked) {
      try {
        result.tracks.add(await _importPicked(file));
      } on FormatException catch (error) {
        result.failed.add('${file.name}: ${error.message}');
      } on Exception {
        result.failed.add('${file.name}: This file could not be added.');
      }
    }
    return result;
  }

  Future<TrackInfo> _importPicked(PlatformFile picked) {
    final extension = picked.extension?.toLowerCase();
    if (extension == null || !_extensions.contains(extension)) {
      throw const FormatException('Choose an MP3, AAC, or M4A audio file.');
    }

    final path = picked.path;
    if (path == null) {
      throw const FormatException('Choose an unprotected MP3 or AAC file.');
    }
    return _import(
      path,
      extension,
      picked.name.substring(0, picked.name.lastIndexOf('.')),
    );
  }

  /// Keep received data out of the library until validation and the exact
  /// advertised digest and byte count have all been checked.
  Future<TrackInfo> importReceivedFile(
    File file, {
    required String extension,
    required TrackInfo expected,
    required bool Function() isActive,
  }) {
    if (!_libraryFormats.contains(extension) ||
        !_trackId.hasMatch(expected.sha256) ||
        expected.fileSizeBytes <= 0) {
      throw const FormatException('Invalid offered audio metadata.');
    }
    return _import(
      file.path,
      extension,
      expected.title,
      expected: expected,
      isActive: isActive,
    );
  }

  // Adds one song. The work happens in a temporary folder. Only when everything is
  // right is the folder renamed to its final name, so a half-copied song can never
  // appear in the library.
  Future<TrackInfo> _import(
    String path,
    String extension,
    String title, {
    TrackInfo? expected,
    bool Function()? isActive,
    ByteData? bundled,
  }) async {
    if (bundled == null) await _validateAudio(path, extension);
    final root = await _libraryDirectory();
    final staging = await root.createTemp('.import-');
    try {
      final audio = File('${staging.path}/audio.$extension');
      if (bundled == null) {
        await File(path).copy(audio.path);
      } else {
        await audio.writeAsBytes(Uint8List.sublistView(bundled), flush: true);
      }
      await _validateAudio(audio.path, extension);

      final id = (await sha256.bind(audio.openRead()).first).toString();
      final size = await audio.length();
      if (expected != null &&
          (id != expected.sha256 || size != expected.fileSizeBytes)) {
        throw const FormatException('The file does not match the offer.');
      }
      if (isActive?.call() == false) throw StateError('Transfer cancelled');
      final destination = Directory('${root.path}/$id');
      final existing = await _findDuplicate(destination, id);
      if (isActive?.call() == false) throw StateError('Transfer cancelled');
      if (existing != null) return existing;

      final duration = bundled == null
          ? await _durationMs(audio.path)
          : (bundled.lengthInBytes - 44) ~/ 48;

      final track = TrackInfo(
        id: id,
        title: title.isEmpty ? 'Untitled track' : title,
        artist:
            expected?.artist ?? (bundled == null ? '' : 'RideSync Sessions'),
        durationMs: duration,
        sha256: id,
        fileSizeBytes: size,
        localPath: '${destination.path}/audio.$extension',
      );
      await File('${staging.path}/track.json').writeAsString(
        jsonEncode({...track.toJson(), 'extension': extension}),
        flush: true,
      );

      // A single rename publishes both the audio and its metadata.
      // Check cancellation and commit in one turn of the main isolate.
      if (isActive?.call() == false) throw StateError('Transfer cancelled');
      try {
        staging.renameSync(destination.path);
      } on FileSystemException {
        final duplicate = await _findDuplicate(destination, id);
        if (isActive?.call() == false) throw StateError('Transfer cancelled');
        if (duplicate != null) return duplicate;
        rethrow;
      }
      _changes.add(null);
      return track;
    } finally {
      if (await staging.exists()) await staging.delete(recursive: true);
    }
  }

  Future<int> _durationMs(String path) async {
    final probe = AudioPlayer(
      handleInterruptions: false,
      handleAudioSessionActivation: false,
      androidApplyAudioAttributes: false,
    );
    try {
      return (await probe.setFilePath(path))?.inMilliseconds ?? 0;
    } on PlayerException {
      throw const FormatException('This audio file could not be opened.');
    } finally {
      await probe.dispose();
    }
  }

  Future<List<TrackInfo>> synchronizedQueue(List<TrackInfo> selected) async {
    final queue = <TrackInfo>[];
    for (final track in selected) {
      if (track.durationMs > 0) {
        queue.add(track);
        continue;
      }
      final path = track.localPath;
      final duration = path == null ? 0 : await _durationMs(path);
      if (duration <= 0) {
        throw StateError(
          '“${track.title}” has no known duration. Deselect it for this ride. You can still play it locally.',
        );
      }
      queue.add(
        TrackInfo(
          id: track.id,
          title: track.title,
          artist: track.artist,
          durationMs: duration,
          sha256: track.sha256,
          fileSizeBytes: track.fileSizeBytes,
          localPath: path,
        ),
      );
    }
    return queue;
  }

  Future<TrackInfo?> _findDuplicate(Directory directory, String id) async {
    final track = await _readTrack(directory, id);
    if (track != null && await _matchesDigest(track, id)) return track;
    if (await FileSystemEntity.type(directory.path, followLinks: false) !=
        FileSystemEntityType.notFound) {
      throw const FormatException(
        'The local copy is damaged. Remove it and import the file again.',
      );
    }
    return null;
  }

  Future<bool> _matchesDigest(TrackInfo track, String id) async =>
      (await sha256.bind(File(track.localPath!).openRead()).first).toString() ==
      id;

  // Reads the files again and returns the fingerprints that are really correct.
  Future<Set<String>> verifiedHashes(
    Iterable<TrackInfo> queue, {
    void Function()? onReadFailure,
  }) async {
    final candidates = {for (final track in queue) track.sha256};
    final result = <String>{};
    final root = await _libraryDirectory();
    for (final id in candidates.where(_trackId.hasMatch)) {
      try {
        final track = await _readTrack(Directory('${root.path}/$id'), id);
        if (track != null && await _matchesDigest(track, id)) {
          result.add(id);
        }
      } on PathNotFoundException {
        // The track was removed between its metadata read and digest scan.
      } on FileSystemException {
        // An unreadable later item must not suppress all healthy matches.
        onReadFailure?.call();
      }
    }
    return result;
  }

  Future<List<TrackInfo>> listTracks() async => (await inspectLibrary()).tracks;

  // Seed an empty library once. The marker survives removal of any or all
  // songs, so deleting an included track is a lasting choice.
  Future<void> _includeSessions(Directory root) async {
    final marker = File('${root.path}/.sessions-v1');
    if (await marker.exists()) return;
    if (await root.list(followLinks: false).isEmpty) {
      for (final entry in _sessions.entries) {
        final asset = 'assets/sessions/${entry.key}.wav';
        final data = await rootBundle.load(asset);
        await _import(asset, 'wav', entry.value, bundled: data);
      }
    }
    await marker.create();
  }

  Future<({List<TrackInfo> tracks, List<String> damaged})>
  inspectLibrary() async {
    final root = await _libraryDirectory();
    try {
      await (_firstOpen ??= _includeSessions(root));
    } on Exception {
      // Bundled music is optional. A missing asset or insufficient storage
      // must not prevent the rider from opening their existing library.
      _firstOpen = null;
    }
    final damaged = <String>[];
    final tracks = <TrackInfo>[];
    await for (final entry in root.list(followLinks: false)) {
      final id = entry.uri.pathSegments.where((part) => part.isNotEmpty).last;
      if (entry is! Directory || !_trackId.hasMatch(id)) continue;
      try {
        final track = await _readTrack(entry, id);
        if (track != null) {
          tracks.add(track);
        } else {
          damaged.add(id);
        }
      } on FileSystemException {
        damaged.add(id);
      }
    }
    tracks.sort((a, b) {
      final byTitle = a.title.toLowerCase().compareTo(b.title.toLowerCase());
      return byTitle == 0 ? a.id.compareTo(b.id) : byTitle;
    });
    return (
      tracks: List<TrackInfo>.unmodifiable(tracks),
      damaged: List<String>.unmodifiable(damaged),
    );
  }

  Future<void> deleteTrack(String id) async {
    if (!_trackId.hasMatch(id)) throw ArgumentError.value(id, 'id');
    final root = await _libraryDirectory();
    final track = Directory('${root.path}/$id');
    final kind = await FileSystemEntity.type(track.path, followLinks: false);
    if (kind == FileSystemEntityType.notFound) return;
    if (kind != FileSystemEntityType.directory) {
      throw StateError('Only a RideSync library copy can be removed.');
    }

    final staging = await root.createTemp('.delete-');
    try {
      try {
        track.renameSync('${staging.path}/track');
        _changes.add(null);
      } on FileSystemException {
        if (await track.exists()) rethrow;
      }
    } finally {
      await staging.delete(recursive: true);
    }
  }

  Future<Directory> _libraryDirectory() async {
    final support = await getApplicationSupportDirectory();
    final root = await Directory('${support.path}/tracks')
        .create(recursive: true);
    if (await FileSystemEntity.type(root.path, followLinks: false) !=
        FileSystemEntityType.directory) {
      throw StateError('The private RideSync library could not be opened.');
    }
    if (Platform.isIOS) {
      try {
        await const MethodChannel('com.ridesync/library')
            .invokeMethod<void>('excludeTracksFromBackup');
      } on PlatformException {
        throw StateError(
          'Could not exclude the local library from backup. Retry while parked.',
        );
      }
    }
    // The cache is the default receive destination. Custom destinations use
    // the same recovery before their first receive in this process.
    final cache = await getTemporaryDirectory();
    await _recoverStaging(cache, _receiveStaging);
    return _recoverStaging(root, _libraryStaging);
  }

  Future<Directory> _recoverStaging(Directory directory, RegExp pattern) async {
    final root = Directory(await directory.resolveSymbolicLinks());
    final key = (root.path, pattern);
    // Every stage creator waits for the shared first-use sweep. A later
    // operation in this isolate cannot sweep stages already in use.
    final recovery = _preparedRoots.putIfAbsent(key, () async {
      await for (final entry in root.list(followLinks: false)) {
        if (entry is Directory &&
            pattern.hasMatch(
              entry.uri.pathSegments.where((part) => part.isNotEmpty).last,
            )) {
          await entry.delete(recursive: true);
        }
      }
    });
    try {
      await recovery;
    } catch (_) {
      if (identical(_preparedRoots[key], recovery)) _preparedRoots.remove(key);
      rethrow;
    }
    return root;
  }

  // Reads one song's folder. Returns null if anything in it is missing or wrong.
  Future<TrackInfo?> _readTrack(Directory directory, String id) async {
    try {
      final metadata = File('${directory.path}/track.json');
      if (await FileSystemEntity.type(directory.path, followLinks: false) !=
              FileSystemEntityType.directory ||
          await FileSystemEntity.type(metadata.path, followLinks: false) !=
              FileSystemEntityType.file) {
        return null;
      }
      final json =
          jsonDecode(await metadata.readAsString()) as Map<String, Object?>;
      final extension = json['extension'];
      if (json['id'] != id ||
          json['sha256'] != id ||
          !_libraryFormats.contains(extension)) {
        return null;
      }

      final track = TrackInfo.fromJson(json);
      final audio = File('${directory.path}/audio.$extension');
      if (track.fileSizeBytes <= 0 ||
          await FileSystemEntity.type(audio.path, followLinks: false) !=
              FileSystemEntityType.file ||
          await audio.length() != track.fileSizeBytes) {
        return null;
      }
      return TrackInfo(
        id: track.id,
        title: track.title,
        artist: track.artist,
        durationMs: track.durationMs,
        sha256: track.sha256,
        fileSizeBytes: track.fileSizeBytes,
        localPath: audio.path,
      );
    } on PathNotFoundException {
      return null;
    } on FormatException {
      return null;
    } on TypeError {
      return null;
    }
  }
}

// The rest of this file looks inside a file to see if it is really playable audio.
// A wrong name ending, a copy-protected song or a damaged file is refused.
// An Isolate does this work beside the app, so the screen does not freeze.
Future<void> _validateAudio(String path, String extension) async {
  if (!await Isolate.run(() => _hasSupportedAudio(path, extension))) {
    throw const FormatException('Choose an unprotected MP3 or AAC file.');
  }
}

bool _hasSupportedAudio(String path, String extension) {
  final file = File(path).openSync();
  try {
    // The bundled recordings and their consented copies use canonical mono
    // PCM16 at 24 kHz. Reject other containers or extra chunks on this path.
    if (extension == 'wav') {
      final bytes = file.readSync(44);
      if (bytes.length != 44) return false;
      final header = ByteData.sublistView(bytes);
      final length = file.lengthSync();
      return length > 44 &&
          length.isEven &&
          header.getUint32(0) == 0x52494646 &&
          header.getUint32(4, Endian.little) == length - 8 &&
          header.getUint32(8) == 0x57415645 &&
          header.getUint32(12) == 0x666d7420 &&
          header.getUint32(16, Endian.little) == 16 &&
          header.getUint16(20, Endian.little) == 1 &&
          header.getUint16(22, Endian.little) == 1 &&
          header.getUint32(24, Endian.little) == 24000 &&
          header.getUint32(28, Endian.little) == 48000 &&
          header.getUint16(32, Endian.little) == 2 &&
          header.getUint16(34, Endian.little) == 16 &&
          header.getUint32(36) == 0x64617461 &&
          header.getUint32(40, Endian.little) == length - 44;
    }
    if (extension == 'm4a') return _Mp4Audio(file).hasClearAac();

    var header = file.readSync(10);
    while (header.length == 10 &&
        String.fromCharCodes(header.take(3)) == 'ID3') {
      final tagSize = header
          .skip(6)
          .fold(0, (size, byte) => (size << 7) | (byte & 0x7f));
      final footerSize = header[3] == 4 && (header[5] & 0x10) != 0 ? 10 : 0;
      file.setPositionSync(file.positionSync() + tagSize + footerSize);
      header = file.readSync(10);
    }
    if (header.length < 4) return false;
    if (extension == 'aac') {
      final hasAdifHeader = String.fromCharCodes(header.take(4)) == 'ADIF';
      final hasAdtsHeader =
          header[0] == 0xff &&
          (header[1] & 0xf6) == 0xf0 &&
          ((header[2] >> 2) & 0x0f) < 13;
      return hasAdifHeader || hasAdtsHeader;
    }
    return header[0] == 0xff &&
        (header[1] & 0xe6) == 0xe2 &&
        (header[1] & 0x18) != 0x08 &&
        (header[2] >> 4) != 0x0f &&
        (header[2] & 0x0c) != 0x0c;
  } finally {
    file.closeSync();
  }
}

typedef _Mp4Box = ({String type, int payload, int end});
typedef _MpegDescriptor = ({int payload, int end});

class _Mp4Audio {
  _Mp4Audio(this._file);

  final RandomAccessFile _file;

  static const _ancillarySamples = {
    'text',
    'tx3g',
    'wvtt',
    'stpp',
    'c608',
    'c708',
    'mett',
    'metx',
    'urim',
  };
  static const _protectionBoxes = {'sinf', 'schm', 'tenc', 'pssh'};
  static const _aacObjectTypes = {1, 2, 3, 4, 6, 17, 19, 20, 23, 39, 42};
  static const _invalid = FormatException(
    'This M4A has an invalid audio container.',
  );

  bool hasClearAac() {
    final movie = _boxes(
      0,
      _file.lengthSync(),
    ).where((box) => box.type == 'moov' || box.type == 'pssh').singleOrNull;
    if (movie == null || movie.type != 'moov') return false;

    var hasAudio = false;
    for (final track in _boxes(movie.payload, movie.end)) {
      if (_protectionBoxes.contains(track.type)) return false;
      if (track.type != 'trak') continue;
      final media = _findBox(track, ['mdia']);
      if (media == null) return false;
      final handler = _findBox(media, ['hdlr']);
      final descriptions = _findBox(media, ['minf', 'stbl', 'stsd']);
      if (handler == null ||
          descriptions == null ||
          handler.end - handler.payload < 12 ||
          descriptions.end - descriptions.payload < 8) {
        return false;
      }

      final isAudio =
          String.fromCharCodes(_read(handler.payload + 8, 4)) == 'soun';
      final expectedCount = ByteData.sublistView(
        _read(descriptions.payload + 4, 4),
      ).getUint32(0);
      var count = 0;
      for (final entry in _boxes(descriptions.payload + 8, descriptions.end)) {
        if (isAudio
            ? !_isClearAac(entry)
            : !_ancillarySamples.contains(entry.type)) {
          return false;
        }
        count++;
      }
      if (count == 0 || count != expectedCount) return false;
      hasAudio |= isAudio;
    }
    return hasAudio;
  }

  bool _isClearAac(_Mp4Box entry) {
    if (entry.type != 'mp4a' || entry.end - entry.payload < 28) return false;
    // The QuickTime audio sample entry can include a versioned header and a wave box.
    final version = ByteData.sublistView(_read(entry.payload + 8, 2))
        .getUint16(0);
    final headerSize = switch (version) {
      0 => 28,
      1 => 44,
      2 => 64,
      _ => null,
    };
    if (headerSize == null || entry.end - entry.payload < headerSize) {
      return false;
    }

    final configuration =
        _audioSampleBoxes(entry.payload + headerSize, entry.end)
            .where(
              (box) =>
                  box.type == 'esds' || _protectionBoxes.contains(box.type),
            )
            .singleOrNull;
    return configuration != null &&
        configuration.type == 'esds' &&
        _hasAacDecoderConfig(configuration);
  }

  Iterable<_Mp4Box> _audioSampleBoxes(int start, int end) sync* {
    for (final box in _boxes(start, end)) {
      if (box.type == 'wave') {
        yield* _boxes(box.payload, box.end);
      } else {
        yield box;
      }
    }
  }

  bool _hasAacDecoderConfig(_Mp4Box esds) {
    // esds is a FullBox containing ES_Descriptor, then DecoderConfigDescriptor.
    final stream = _descriptor(0x03, esds.payload + 4, esds.end);
    if (stream.end - stream.payload < 3) return false;
    final flags = _read(stream.payload + 2, 1).single;
    // A URL denotes an external elementary stream.
    if ((flags & 0x40) != 0) return false;
    final offset =
        stream.payload +
        3 +
        ((flags & 0x80) == 0 ? 0 : 2) +
        ((flags & 0x20) == 0 ? 0 : 2);
    final decoder = _descriptor(0x04, offset, stream.end);
    const decoderHeaderSize = 13;
    if (decoder.end - decoder.payload < decoderHeaderSize) return false;
    final format = _read(decoder.payload, 2);
    if ((format[1] >> 2) != 5) return false; // MPEG-4 AudioStream
    if (format[0] >= 0x66 && format[0] <= 0x68) {
      return true; // MPEG-2 AAC profiles
    }
    if (format[0] != 0x40) return false;

    // ObjectTypeIndication 0x40 covers other MPEG-4 audio codecs too.
    final config = _descriptor(
      0x05,
      decoder.payload + decoderHeaderSize,
      decoder.end,
    );
    final length = config.end - config.payload;
    if (length < 2) return false;
    return _isAacSpecificConfig(
      _read(config.payload, length < 10 ? length : 10),
    );
  }

  bool _isAacSpecificConfig(Uint8List bytes) {
    var bit = 0;
    int readBits(int count) {
      if (bit + count > bytes.length * 8) throw _invalid;
      var result = 0;
      for (var offset = 0; offset < count; offset++, bit++) {
        result = (result << 1) | ((bytes[bit ~/ 8] >> (7 - bit % 8)) & 1);
      }
      return result;
    }

    int objectType() {
      final type = readBits(5);
      return type == 31 ? 32 + readBits(6) : type;
    }

    bool readFrequency() {
      final index = readBits(4);
      return index == 15 ? readBits(24) > 0 : index < 13;
    }

    var type = objectType();
    if (!readFrequency()) return false;
    readBits(4); // channelConfiguration
    if (type == 5 || type == 29) {
      // Explicit HE-AAC and HE-AAC v2.
      if (!readFrequency()) return false;
      type = objectType();
    }
    return _aacObjectTypes.contains(type);
  }

  _MpegDescriptor _descriptor(int tag, int offset, int parentEnd) {
    if (offset < 0 ||
        parentEnd - offset < 2 ||
        _read(offset, 1).single != tag) {
      throw _invalid;
    }
    offset++;
    var length = 0;
    // Descriptor lengths encode seven bits per byte, using at most four bytes.
    for (var count = 0; count < 4 && offset < parentEnd; count++) {
      final byte = _read(offset++, 1).single;
      length = (length << 7) | (byte & 0x7f);
      if ((byte & 0x80) != 0) continue;
      if (length > parentEnd - offset) throw _invalid;
      return (payload: offset, end: offset + length);
    }
    throw _invalid;
  }

  _Mp4Box? _findBox(_Mp4Box parent, List<String> path) {
    for (final type in path) {
      final match = _boxes(
        parent.payload,
        parent.end,
      ).where((box) => box.type == type).singleOrNull;
      if (match == null) return null;
      parent = match;
    }
    return parent;
  }

  Iterable<_Mp4Box> _boxes(int start, int end) sync* {
    for (var offset = start; offset < end;) {
      if (end - offset < 8) throw _invalid;
      final header = _read(offset, 8);
      final type = String.fromCharCodes(header.skip(4));
      var size = ByteData.sublistView(header).getUint32(0);
      var headerSize = 8;
      if (size == 1 && end - offset >= 16) {
        size = ByteData.sublistView(_read(offset + 8, 8)).getUint64(0);
        headerSize = 16;
      } else if (size == 0) {
        size = end - offset;
      }
      if (size < headerSize || size > end - offset) throw _invalid;

      yield (type: type, payload: offset + headerSize, end: offset + size);
      offset += size;
    }
  }

  Uint8List _read(int offset, int length) {
    _file.setPositionSync(offset);
    final bytes = _file.readSync(length);
    if (bytes.length != length) throw _invalid;
    return bytes;
  }
}
