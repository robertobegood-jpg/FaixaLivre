import 'dart:io';

import 'package:audio_metadata_reader/audio_metadata_reader.dart' as tags;
import 'package:path/path.dart' as p;

tags.AudioMetadata readLocalMetadata(File file, {required bool getImage}) {
  // The generic MP3 mapping treats TPE2 as the track artist. The public
  // format-specific metadata keeps TPE1 and TPE2 separate.
  final mp3 = p.extension(file.path).toLowerCase() == '.mp3'
      ? tags.readAllMetadata(file, getImage: getImage)
      : null;
  if (mp3 is tags.Mp3Metadata) {
    return tags.AudioMetadata(
        file: file,
        title: mp3.songName,
        artist: cleanTag(mp3.leadPerformer) ?? mp3.originalArtist,
        album: mp3.album,
        albumArtist: mp3.bandOrOrchestra,
        year: DateTime(mp3.originalReleaseYear ?? mp3.year ?? 0),
        discNumber: mp3.discNumber,
        trackNumber: mp3.trackNumber,
        duration: mp3.duration,
      )
      ..pictures = mp3.pictures
      ..performers.addAll(mp3.customMetadata['GUEST ARTIST']?.split('/') ?? []);
  }
  return tags.readMetadata(file, getImage: getImage);
}

/// Guesses from the file name when there are no tags: "01. Artist - Title" → (artist, title).
(String, String) tagsFromFilename(String name) {
  final n = name.replaceFirst(RegExp(r'^\d{1,3}[\s.\-_]+'), '');
  final i = n.indexOf(' - ');
  if (i <= 0) return ('', n.trim());
  return (n.substring(0, i).trim(), n.substring(i + 3).trim());
}

String? cleanTag(String? s) {
  final t = s?.replaceAll('\x00', '').trim();
  return t == null || t.isEmpty ? null : t;
}
