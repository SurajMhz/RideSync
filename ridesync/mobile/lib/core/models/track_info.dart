// One song: its title, length and where it is stored on this phone.
// sha256 is the file's fingerprint. Two files with the same fingerprint are
// exactly the same file, which is how riders know they have the same song.
// Used by almost every file. The server's copy is TrackDto in protocol.ts.

class TrackInfo {
  const TrackInfo({
    required this.id,
    required this.title,
    required this.artist,
    required this.durationMs,
    required this.sha256,
    required this.fileSizeBytes,
    this.localPath,
  });

  final String id;
  final String title;
  final String artist;
  final int durationMs;
  final String sha256;
  final int fileSizeBytes;

  /// Set by the local library when the file is available on this device.
  final String? localPath;

  factory TrackInfo.fromJson(Map<String, Object?> json) => TrackInfo(
    id: json['id'] as String,
    title: json['title'] as String,
    artist: json['artist'] as String,
    durationMs: json['durationMs'] as int,
    sha256: json['sha256'] as String,
    fileSizeBytes: json['fileSizeBytes'] as int,
  );

  // toJson and fromJson turn a song into text for sending, and back again.
  // localPath is left out: a path on this phone means nothing on another one.
  /// Returns the metadata shared with the room.
  Map<String, Object?> toJson() => {
    'id': id,
    'title': title,
    'artist': artist,
    'durationMs': durationMs,
    'sha256': sha256,
    'fileSizeBytes': fileSizeBytes,
  };
}
