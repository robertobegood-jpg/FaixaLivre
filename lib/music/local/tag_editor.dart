import 'dart:io';
import 'dart:isolate';

import 'package:audio_metadata_reader/audio_metadata_reader.dart' as tags;
import 'package:path/path.dart' as p;

import 'metadata.dart';
import 'wave_tags.dart';

typedef TrackTags = ({String title, String artist, String album});
typedef TagChanges = ({String? title, String? artist, String? album});

bool supportsTagEditing(String path) => const {
  '.mp3',
  '.flac',
  '.m4a',
  '.wav',
  '.ape',
}.contains(p.extension(path).toLowerCase());

class TagFile {
  const TagFile(
    this.path,
    this.values,
    this.modified,
    this.size, {
    this.durationMs = 0,
  });

  final String path;
  final TrackTags values;
  final DateTime modified;
  final int size;
  final int durationMs;
}

typedef OnlineLyrics = ({String text, bool synced});
typedef LyricEdit = ({TagFile file, OnlineLyrics lyrics});

typedef TagEdit = ({TagFile file, TagChanges changes});

Future<({List<TagFile> files, List<String> failed})> readTagFiles(
  List<String> paths,
) => Isolate.run(() {
  final files = <TagFile>[];
  final failed = <String>[];
  for (final path in paths.toSet()) {
    try {
      final stat = _audioStat(path);
      final tags = readLocalMetadata(File(path), getImage: false);
      final current = _audioStat(path);
      if (stat.modified != current.modified || stat.size != current.size) {
        throw StateError('File changed while reading tags');
      }
      files.add(
        TagFile(
          path,
          (
            title: tags.title ?? '',
            artist: tags.artist ?? '',
            album: tags.album ?? '',
          ),
          stat.modified,
          stat.size,
          durationMs: tags.duration?.inMilliseconds ?? 0,
        ),
      );
    } catch (_) {
      failed.add(path);
    }
  }
  return (files: files, failed: failed);
});

TagChanges suggestTags(TagFile file) {
  final (artist, title) = tagsFromFilename(
    p.basenameWithoutExtension(file.path),
  );
  return (
    title: file.values.title.trim().isEmpty && title.isNotEmpty ? title : null,
    artist: file.values.artist.trim().isEmpty && artist.isNotEmpty
        ? artist
        : null,
    album: null,
  );
}

TagEdit? planTagEdit(TagFile file, TagChanges requested) {
  final changes = (
    title: requested.title == file.values.title ? null : requested.title,
    artist: requested.artist == file.values.artist ? null : requested.artist,
    album: requested.album == file.values.album ? null : requested.album,
  );
  if (changes.title == null &&
      changes.artist == null &&
      changes.album == null) {
    return null;
  }
  return (file: file, changes: changes);
}

Future<({int saved, Set<String> paths, List<String> failed})> writeTagEdits(
  List<TagEdit> edits,
) => Isolate.run(() {
  final saved = <String>{};
  final failed = <String>[];
  for (final (:file, :changes) in edits) {
    try {
      if (!supportsTagEditing(file.path)) {
        throw StateError('File format is read only');
      }
      final stat = _audioStat(file.path);
      if (stat.modified != file.modified || stat.size != file.size) {
        throw StateError('File changed after preview');
      }
      _writeVerified(file, changes);
      saved.add(file.path);
    } catch (_) {
      failed.add(file.path);
    }
  }
  return (saved: saved.length, paths: saved, failed: failed);
});

FileStat _audioStat(String path) {
  if (FileSystemEntity.typeSync(path, followLinks: false) !=
      FileSystemEntityType.file) {
    throw FileSystemException('Unsupported or missing audio file', path);
  }
  return FileStat.statSync(path);
}

void _writeVerified(TagFile original, TagChanges changes) {
  final file = File(original.path);
  // Keep the library writer's temporary filename inside a directory we own.
  final staging = file.parent.createTempSync('.ypm-tags-');
  final copy = File(p.join(staging.path, p.basename(file.path)));
  try {
    if (p.extension(file.path).toLowerCase() == '.wav') {
      writeWaveTags(file, copy, {
        'INAM': changes.title,
        'IART': changes.artist,
        'IPRD': changes.album,
      });
    } else {
      file.copySync(copy.path);
      final metadata = tags.readAllMetadata(copy);
      if (changes.title case final value?) metadata.setTitle(value);
      if (changes.artist case final value?) metadata.setArtist(value);
      if (changes.album case final value?) metadata.setAlbum(value);
      if (metadata is tags.Mp3Metadata) {
        tags.Id3v4Writer().write(copy, metadata);
      } else {
        tags.replaceMetadata(copy, metadata);
      }
    }
    final actual = readLocalMetadata(copy, getImage: false);
    if ((actual.title ?? '') != (changes.title ?? original.values.title) ||
        (actual.artist ?? '') != (changes.artist ?? original.values.artist) ||
        (actual.album ?? '') != (changes.album ?? original.values.album)) {
      throw StateError('The format did not retain the requested tags');
    }
    final current = _audioStat(file.path);
    if (current.modified != original.modified ||
        current.size != original.size) {
      throw StateError('File changed during the tag write');
    }
    copy.renameSync(file.path);
  } finally {
    if (copy.existsSync()) copy.deleteSync();
    staging.deleteSync();
  }
}

Future<({Set<String> paths, List<String> failed})> writeLyricEdits(
  List<LyricEdit> edits,
) => Isolate.run(() {
  final saved = <String>{};
  final failed = <String>[];
  for (final (:file, :lyrics) in edits) {
    try {
      final current = _audioStat(file.path);
      if (current.modified != file.modified || current.size != file.size) {
        throw StateError('Audio file changed after preview');
      }
      final stem = p.withoutExtension(file.path);
      final extension = lyrics.synced ? '.lrc' : '.lyrics.txt';
      final name = p.basename(stem).toLowerCase();
      final blocked = {'$name.lrc', '$name$extension'};
      final directory = Directory(p.dirname(stem));
      if (directory
          .listSync(followLinks: false)
          .any(
            (entry) => blocked.contains(p.basename(entry.path).toLowerCase()),
          )) {
        throw const FileSystemException('A lyric file already exists');
      }
      final sidecar = File('$stem$extension')..createSync(exclusive: true);
      try {
        sidecar.writeAsStringSync(lyrics.text, flush: true);
      } catch (_) {
        sidecar.deleteSync();
        rethrow;
      }
      saved.add(file.path);
    } catch (_) {
      failed.add(file.path);
    }
  }
  return (paths: saved, failed: failed);
});
