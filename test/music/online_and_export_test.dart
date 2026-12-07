import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:yesplaymusic/music/local/local_source.dart';
import 'package:yesplaymusic/music/local/music_export.dart';
import 'package:yesplaymusic/music/local/musicbrainz_tags.dart';
import 'package:yesplaymusic/music/local/tag_editor.dart';

import 'local_source_test.dart' show wav;

Map<String, Object?> recording({
  String artist = 'Artist',
  int duration = 180000,
  List<String> albums = const ['The Album'],
}) => {
  'title': 'Song',
  'length': duration,
  'artist-credit': [
    {'name': artist},
  ],
  'releases': [
    for (final album in albums)
      {
        'status': 'Official',
        'title': album,
        'release-group': {'primary-type': 'Album', 'secondary-types': []},
      },
  ],
};

void main() {
  test(
    'online tags reject wrong artists and versions and omit ambiguous albums',
    () {
      const query = (title: 'song', artist: 'artist', album: '');
      expect(
        matchOnlineTags(query, [
          recording(artist: 'Someone else'),
          recording(duration: 220000),
          recording(),
        ], durationMs: 180000),
        (title: 'Song', artist: 'Artist', album: 'The Album'),
      );
      expect(
        matchOnlineTags(query, [
          recording(albums: ['First', 'Second']),
        ]),
        (title: 'Song', artist: 'Artist', album: null),
      );
      expect(matchOnlineTags(query, [recording(artist: 'Other')]), isNull);
      expect(
        matchOnlineTags((title: 'Song', artist: '', album: ''), [recording()]),
        isNull,
      );
    },
  );

  test('lyrics prefer timestamps and reject a different recording length', () {
    const query = (title: 'Song', artist: 'Artist', album: 'The Album');
    const row = {
      'trackName': 'Song',
      'artistName': 'Artist',
      'albumName': 'The Album',
      'duration': 180,
      'syncedLyrics': '[00:00.00] Line',
      'plainLyrics': 'Line',
    };
    expect(matchOnlineLyrics(query, row, durationMs: 180000)?.synced, isTrue);
    expect(
      matchOnlineLyrics(query, {...row, 'syncedLyrics': ''})?.synced,
      isFalse,
    );
    expect(matchOnlineLyrics(query, row, durationMs: 195000), isNull);
    expect(matchOnlineLyrics(query, {...row, 'instrumental': true}), isNull);
  });

  test('writes approved text lyrics beside the audio and preserves an existing lyric file', () async {
    final temp = Directory.systemTemp.createTempSync('ypm_online_');
    addTearDown(() => temp.deleteSync(recursive: true));
    final audio = wav(p.join(temp.path, 'First.wav'));
    final backup = audio.readAsBytesSync();
    final info = (await readTagFiles([audio.path])).files.single;

    final first = await writeLyricEdits([
      (file: info, lyrics: (text: 'A line', synced: false)),
    ]);
    expect(first.paths, {audio.path});
    final local = LocalSource(folders: [temp.path], cacheDir: temp.path);
    expect((await local.lyrics(audio.path)).plain, 'A line');

    final synced = await writeLyricEdits([
      (file: info, lyrics: (text: '[00:00.00] Timed', synced: true)),
    ]);
    expect(synced.paths, {audio.path});
    expect((await local.lyrics(audio.path)).lrc, '[00:00.00] Timed');
    final repeat = await writeLyricEdits([
      (file: info, lyrics: (text: '[00:00.00] Different', synced: true)),
    ]);
    expect(repeat.failed, [audio.path]);
    expect(
      File(p.join(temp.path, 'First.lrc')).readAsStringSync(),
      '[00:00.00] Timed',
    );
    expect(audio.readAsBytesSync(), backup);
  });

  test('copies an existing playlist in order, preserves repeated entries and leaves originals in place', () async {
    final temp = Directory.systemTemp.createTempSync('ypm_export_');
    addTearDown(() => temp.deleteSync(recursive: true));
    final original = Directory(p.join(temp.path, 'source'))..createSync();
    final dest = Directory(p.join(temp.path, 'destination'))..createSync();
    final first = wav(p.join(original.path, 'First.wav'));
    final second = wav(p.join(original.path, 'Second.wav'));
    final playlist = File(p.join(original.path, 'Existing.m3u8'))
      ..writeAsStringSync('#EXTM3U\nSecond.wav\nFirst.wav\nSecond.wav\n');
    final paths = await readExportPlaylist(playlist.path);
    expect(paths, [second.path, first.path, second.path]);
    final result = await exportLocalMusic(
      dest.path,
      'Existing',
      [
        for (final path in paths)
          (path: path, artist: 'Artist', album: 'Album'),
      ],
      fallback: 'Tracks',
      unknownArtist: 'Unknown artist',
      unknownAlbum: 'Unknown album',
    );
    expect(result.copied, 2);
    expect(result.failed, isEmpty);
    final exported = File(p.join(result.directory, 'Existing.m3u8'));
    expect(exported.readAsLinesSync(), [
      '#EXTM3U',
      'Artist/Album/Second.wav',
      'Artist/Album/First.wav',
      'Artist/Album/Second.wav',
    ]);
    expect(
      File(p.join(result.directory, 'Artist', 'Album', 'First.wav'))
          .readAsBytesSync(),
      first.readAsBytesSync(),
    );
    expect(playlist.readAsLinesSync(), [
      '#EXTM3U',
      'Second.wav',
      'First.wav',
      'Second.wav',
    ]);
  });
}
