import 'dart:io';
import 'dart:isolate';

import 'package:audio_metadata_reader/audio_metadata_reader.dart' as tags;
import 'package:path/path.dart' as p;

import 'metadata.dart';
import 'native_tags.dart';
import 'wave_tags.dart';

typedef TrackTags = ({String title, String artist, String album});
typedef TagChanges = ({String? title, String? artist, String? album});

enum AudioTagField {
  title('TITLE'),
  artist('ARTIST'),
  album('ALBUM'),
  albumArtist('ALBUMARTIST'),
  genre('GENRE'),
  date('DATE'),
  track('TRACKNUMBER'),
  disc('DISCNUMBER'),
  composer('COMPOSER'),
  comment('COMMENT'),
  bpm('BPM'),
  isrc('ISRC');

  const AudioTagField(this.key);
  final String key;
}

const _basicFields = [
  AudioTagField.title,
  AudioTagField.artist,
  AudioTagField.album,
];

List<AudioTagField> editableTagFields(String path) {
  final ext = p.extension(path).toLowerCase();
  if (NativeTags.instance != null &&
      const {
        '.mp3',
        '.flac',
        '.m4a',
        '.mp4',
        '.wav',
        '.ape',
        '.ogg',
        '.opus',
        '.aif',
        '.aiff',
        '.wv',
        '.wma',
        '.alac',
      }.contains(ext)) {
    return AudioTagField.values;
  }
  return const {'.mp3', '.flac', '.m4a', '.wav', '.ape'}.contains(ext)
      ? _basicFields
      : const [];
}

bool supportsTagEditing(String path) => editableTagFields(path).isNotEmpty;

class TagFile {
  const TagFile(
    this.path,
    this.values,
    this.modified,
    this.size, {
    this.durationMs = 0,
    this.fields = const {},
  });

  final String path;
  final TrackTags values;
  final Map<AudioTagField, String> fields;

  String valueOf(AudioTagField field) => switch (field) {
    AudioTagField.title => values.title,
    AudioTagField.artist => values.artist,
    AudioTagField.album => values.album,
    _ => fields[field] ?? '',
  };
  final DateTime modified;
  final int size;
  final int durationMs;
}

typedef OnlineLyrics = ({String text, bool synced});
typedef LyricEdit = ({TagFile file, OnlineLyrics lyrics});

typedef TagEdit = ({TagFile file, Map<AudioTagField, String> changes});

Future<({List<TagFile> files, List<String> failed})> readTagFiles(
  List<String> paths,
) => Isolate.run(() {
  final files = <TagFile>[];
  final failed = <String>[];
  for (final path in paths.toSet()) {
    try {
      final stat = _audioStat(path);
      final supported = editableTagFields(path);
      tags.AudioMetadata? metadata;
      try {
        metadata = readLocalMetadata(File(path), getImage: false);
      } catch (_) {
        if (supported.length <= _basicFields.length) rethrow;
      }
      final native = supported.length > _basicFields.length
          ? NativeTags.instance!.read(path, supported.map((field) => field.key))
          : const <String, List<String>>{};
      String value(AudioTagField field, [String? fallback]) =>
          native[field.key]?.firstOrNull ?? fallback ?? '';
      final current = _audioStat(path);
      if (stat.modified != current.modified || stat.size != current.size) {
        throw StateError('File changed while reading tags');
      }
      files.add(
        TagFile(
          path,
          (
            title: value(AudioTagField.title, metadata?.title),
            artist: value(AudioTagField.artist, metadata?.artist),
            album: value(AudioTagField.album, metadata?.album),
          ),
          stat.modified,
          stat.size,
          durationMs: metadata?.duration?.inMilliseconds ?? 0,
          fields: {
            for (final field in supported.skip(_basicFields.length))
              field: value(field),
          },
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

TagEdit? planTagEdit(
  TagFile file,
  TagChanges requested, {
  Map<AudioTagField, String> fields = const {},
}) {
  final wanted = {
    AudioTagField.title: ?requested.title,
    AudioTagField.artist: ?requested.artist,
    AudioTagField.album: ?requested.album,
    ...fields,
  };
  final changes = {
    for (final field in editableTagFields(file.path))
      if (wanted[field] case final value? when value != file.valueOf(field))
        field: value,
  };
  return changes.isEmpty ? null : (file: file, changes: changes);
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

void _writeVerified(TagFile original, Map<AudioTagField, String> changes) {
  final file = File(original.path);
  // Keep the library writer's temporary filename inside a directory we own.
  final staging = file.parent.createTempSync('.ypm-tags-');
  final copy = File(p.join(staging.path, p.basename(file.path)));
  try {
    final native = editableTagFields(file.path).length > _basicFields.length
        ? NativeTags.instance
        : null;
    final title = changes[AudioTagField.title];
    final artist = changes[AudioTagField.artist];
    final album = changes[AudioTagField.album];
    if (native != null) {
      file.copySync(copy.path);
      final edits = {
        for (final MapEntry(:key, :value) in changes.entries) key.key: value,
      };
      native.write(copy.path, edits);
      final actual = native.read(copy.path, edits.keys);
      if (edits.entries.any(
        (entry) => (actual[entry.key]?.firstOrNull ?? '') != entry.value,
      )) {
        throw StateError('The format did not retain the requested tags');
      }
    } else if (p.extension(file.path).toLowerCase() == '.wav') {
      writeWaveTags(file, copy, {'INAM': title, 'IART': artist, 'IPRD': album});
    } else {
      file.copySync(copy.path);
      final metadata = tags.readAllMetadata(copy);
      if (title case final value?) metadata.setTitle(value);
      if (artist case final value?) metadata.setArtist(value);
      if (album case final value?) metadata.setAlbum(value);
      if (metadata is tags.Mp3Metadata) {
        tags.Id3v4Writer().write(copy, metadata);
      } else {
        tags.replaceMetadata(copy, metadata);
      }
    }
    if (native == null) {
      final actual = readLocalMetadata(copy, getImage: false);
      if ((actual.title ?? '') != (title ?? original.values.title) ||
          (actual.artist ?? '') != (artist ?? original.values.artist) ||
          (actual.album ?? '') != (album ?? original.values.album)) {
        throw StateError('The format did not retain the requested tags');
      }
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
