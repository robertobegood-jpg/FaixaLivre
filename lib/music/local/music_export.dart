import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:path/path.dart' as p;

import 'metadata.dart';

typedef ExportTrack = ({String path, String artist, String album});

typedef ExportResult = ({String directory, int copied, List<String> failed});

Future<List<String>> readExportPlaylist(String path) => Isolate.run(() {
  final source = File(path);
  final bytes = source.readAsBytesSync();
  String contents;
  try {
    contents = utf8.decode(bytes);
  } on FormatException {
    contents = latin1.decode(bytes);
  }
  return [
    for (final row in const LineSplitter().convert(contents))
      ?_playlistPath(row.trim(), source.parent.path),
  ];
});

String? _playlistPath(String line, String parent) {
  if (line.isEmpty || line.startsWith('#')) return null;
  if (p.isAbsolute(line)) return p.normalize(line);
  final uri = Uri.tryParse(line);
  if (uri != null && uri.hasScheme) {
    return uri.scheme == 'file' && (uri.host.isEmpty || uri.host == 'localhost')
        ? p.normalize(uri.toFilePath())
        : null;
  }
  return p.normalize(p.absolute(parent, line));
}

Future<ExportResult> exportLocalMusic(
  String destination,
  String name,
  List<ExportTrack> tracks, {
  required String fallback,
  required String unknownArtist,
  required String unknownAlbum,
}) => Isolate.run(() {
  final root = Directory(destination)
      .createTempSync('${_component(name, fallback)} - ');
  final relative = <String>[];
  final copied = <String, String>{};
  final failed = <String>[];
  for (final track in tracks) {
    try {
      if (copied[track.path] case final target?) {
        relative.add(target);
        continue;
      }
      final source = File(track.path);
      if (FileSystemEntity.typeSync(track.path) != FileSystemEntityType.file) {
        throw const FileSystemException('Missing audio file');
      }
      final ext = p.extension(track.path).toLowerCase();
      if (!const {
        '.mp3',
        '.flac',
        '.m4a',
        '.mp4',
        '.aac',
        '.ogg',
        '.opus',
        '.wav',
        '.aif',
        '.aiff',
        '.aifc',
        '.ape',
        '.wma',
        '.alac',
        '.wv',
      }.contains(ext)) {
        throw const FileSystemException('Unsupported audio format');
      }
      var artistName = track.artist;
      var albumName = track.album;
      if (artistName.isEmpty || albumName.isEmpty) {
        try {
          final metadata = readLocalMetadata(source, getImage: false);
          if (artistName.isEmpty) artistName = metadata.artist ?? '';
          if (albumName.isEmpty) albumName = metadata.album ?? '';
        } catch (_) {
          // Valid files with unreadable metadata can still be exported.
        }
      }
      if (artistName.isEmpty) {
        artistName = tagsFromFilename(p.basenameWithoutExtension(track.path))
            .$1;
      }
      final artist = _component(artistName, unknownArtist);
      final album = _component(albumName, unknownAlbum);
      final dir = Directory(p.join(root.path, artist, album))
        ..createSync(recursive: true);
      final stem = _component(p.basenameWithoutExtension(track.path), fallback);
      File? target;
      for (var index = 1; target == null; index++) {
        final suffix = index == 1 ? '' : ' ($index)';
        final candidate = File(p.join(dir.path, '$stem$suffix$ext'));
        try {
          candidate.createSync(exclusive: true);
          target = candidate;
        } on PathExistsException {
          continue;
        }
      }
      try {
        source.copySync(target.path);
      } catch (_) {
        target.deleteSync();
        rethrow;
      }
      final entry = p.split(p.relative(target.path, from: root.path)).join('/');
      copied[track.path] = entry;
      relative.add(entry);
    } catch (_) {
      failed.add(track.path);
    }
  }
  if (relative.isNotEmpty) {
    final list = File(p.join(root.path, '${_component(name, fallback)}.m3u8'))
      ..createSync(exclusive: true);
    list.writeAsStringSync('#EXTM3U\n${relative.join('\n')}\n', flush: true);
  }
  return (directory: root.path, copied: copied.length, failed: failed);
});

String _component(String input, String fallback) {
  String safe(String text) {
    final cleaned = text
        .replaceAll(RegExp(r'[<>:"/\\|?*\x00-\x1f]'), '_')
        .trim()
        .replaceAll(RegExp(r'[. ]+$'), '');
    if (cleaned.isEmpty || cleaned == '.' || cleaned == '..') return '';
    final capped = String.fromCharCodes(cleaned.runes.take(40))
        .replaceAll(RegExp(r'[. ]+$'), '');
    if (RegExp(
      r'^(?:CON|PRN|AUX|NUL|COM[0-9¹²³]|LPT[0-9¹²³])(?:\.|$)',
      caseSensitive: false,
    ).hasMatch(capped)) {
      return '_$capped';
    }
    return capped;
  }

  final cleaned = safe(input);
  if (cleaned.isNotEmpty) return cleaned;
  final alternative = safe(fallback);
  return alternative.isEmpty ? '_' : alternative;
}
