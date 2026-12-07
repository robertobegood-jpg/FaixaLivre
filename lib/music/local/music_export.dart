import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import 'metadata.dart';

typedef ExportTrack = ({
  String path,
  String artist,
  String album,
  String albumArtist,
  int disc,
  bool multiDisc,
});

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
}) => Isolate.run(() async {
  final destinationPath = p.normalize(destination);
  final root = p.basename(destinationPath).toLowerCase() == 'music'
      ? Directory(destinationPath)
      : _exportFolder(destinationPath, 'Music');
  final resolved = <String, ({String artist, String album, int disc})>{};
  final multiDiscAlbums = <(String, String)>{};
  final copied = <String, String>{};
  final failed = <String>{};
  for (final track in tracks) {
    if (resolved.containsKey(track.path) || failed.contains(track.path)) {
      continue;
    }
    try {
      final source = File(track.path);
      if (FileSystemEntity.typeSync(track.path, followLinks: false) !=
          FileSystemEntityType.file) {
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
      var artistName = cleanTag(track.artist);
      var albumArtist = cleanTag(track.albumArtist);
      var albumName = cleanTag(track.album);
      var disc = track.disc;
      var multiDisc = track.multiDisc;
      if (albumArtist == null || albumName == null || disc <= 0 || !multiDisc) {
        try {
          final metadata = readLocalMetadata(source, getImage: false);
          artistName ??= cleanTag(metadata.artist);
          albumArtist ??= cleanTag(metadata.albumArtist);
          albumName ??= cleanTag(metadata.album);
          if (disc <= 0) disc = metadata.discNumber ?? 0;
          multiDisc = multiDisc || (metadata.totalDisc ?? 0) > 1;
        } catch (_) {
          // Files with unreadable tags can still be exported.
        }
      }
      final artist = _component(
        albumArtist ??
            artistName ??
            tagsFromFilename(p.basenameWithoutExtension(track.path)).$1,
        unknownArtist,
      );
      final album = _component(albumName ?? '', unknownAlbum);
      if (multiDisc || disc > 1) multiDiscAlbums.add((artist, album));
      resolved[track.path] = (artist: artist, album: album, disc: disc);
    } catch (_) {
      failed.add(track.path);
    }
  }

  final relative = <String>[];
  for (final track in tracks) {
    if (copied[track.path] case final entry?) {
      relative.add(entry);
      continue;
    }
    if (failed.contains(track.path)) continue;
    final info = resolved[track.path]!;
    try {
      final artist = _exportFolder(root.path, info.artist);
      final discFolder =
          info.disc > 0 && multiDiscAlbums.contains((info.artist, info.album))
          ? '${info.album} (Disc ${info.disc})'
          : info.album;
      final album = _exportFolder(artist.path, discFolder);
      final source = File(track.path);
      final target = File(p.join(album.path, p.basename(source.path)));
      if (!p.equals(source.absolute.path, target.absolute.path)) {
        try {
          target.createSync(exclusive: true);
          try {
            await source.copy(target.path);
          } catch (_) {
            target.deleteSync();
            rethrow;
          }
        } on PathExistsException {
          final existing = FileSystemEntity.typeSync(
            target.path,
            followLinks: false,
          );
          if (existing != FileSystemEntityType.file ||
              source.lengthSync() != target.lengthSync() ||
              await sha256.bind(source.openRead()).first !=
                  await sha256.bind(target.openRead()).first) {
            throw FileSystemException(
              'A different file has the same name',
              target.path,
            );
          }
        }
      }
      final entry = p.split(p.relative(target.path, from: root.path)).join('/');
      copied[track.path] = entry;
      relative.add(entry);
    } catch (_) {
      failed.add(track.path);
    }
  }

  if (relative.isNotEmpty) {
    final content = '#EXTM3U\n${relative.join('\n')}\n';
    final stem = _component(name, fallback);
    for (var index = 1; ; index++) {
      final suffix = index == 1 ? '' : ' ($index)';
      final list = File(p.join(root.path, '$stem$suffix.m3u8'));
      try {
        list.createSync(exclusive: true);
        list.writeAsStringSync(content, flush: true);
        break;
      } on PathExistsException {
        if (FileSystemEntity.typeSync(list.path, followLinks: false) ==
                FileSystemEntityType.file &&
            list.lengthSync() == utf8.encode(content).length &&
            _matchesPlaylist(list, content)) {
          break;
        }
      }
    }
  }
  return (directory: root.path, copied: copied.length, failed: failed.toList());
});

bool _matchesPlaylist(File file, String content) {
  try {
    return file.readAsStringSync() == content;
  } on FormatException {
    return false;
  }
}

Directory _exportFolder(String parent, String name) {
  final folder = Directory(p.join(parent, name));
  final type = FileSystemEntity.typeSync(folder.path, followLinks: false);
  if (type == FileSystemEntityType.notFound) {
    folder.createSync();
  } else if (type != FileSystemEntityType.directory) {
    throw FileSystemException('Destination is not a directory', folder.path);
  }
  return folder;
}

String _component(String input, String fallback) {
  String safe(String text) {
    final cleaned = text
        .replaceAll(RegExp(r'[<>:"/\\|?*\x00-\x1f]'), '_')
        .trim()
        .replaceAll(RegExp(r'[. ]+$'), '');
    if (cleaned.isEmpty || cleaned == '.' || cleaned == '..') return '';
    if (RegExp(
      r'^(?:CON|PRN|AUX|NUL|COM[0-9¹²³]|LPT[0-9¹²³])(?:\.|$)',
      caseSensitive: false,
    ).hasMatch(cleaned)) {
      return '_$cleaned';
    }
    return cleaned;
  }

  final cleaned = safe(input);
  if (cleaned.isNotEmpty) return cleaned;
  final alternative = safe(fallback);
  return alternative.isEmpty ? '_' : alternative;
}
