import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:yesplaymusic/music/local/local_source.dart';
import 'package:yesplaymusic/music/local/music_export.dart';
import 'package:yesplaymusic/music/local/musicbrainz_tags.dart';
import 'package:yesplaymusic/music/local/native_tags.dart';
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
        'artist-credit': [
          {'name': 'Various Artists'},
        ],
        'release-group': {'primary-type': 'Album', 'secondary-types': []},
      },
  ],
};

void main() {
  test(
    'TagLib edits album artist and extended fields without replacing other tags',
    () async {
      final temp = Directory.systemTemp.createTempSync('faixalivre_tags_');
      addTearDown(() => temp.deleteSync(recursive: true));
      final first = wav(p.join(temp.path, 'Faixa ã.wav'));
      final second = wav(p.join(temp.path, 'Outra faixa.wav'));
      final native = NativeTags.instance!;
      native.write(first.path, {
        'TITLE': 'Faixa 1',
        'ARTIST': 'Convidada',
        'ALBUM': 'Coletânea',
        'COMMENT': 'Preserve este comentário',
      });
      native.write(second.path, {
        'TITLE': 'Faixa 2',
        'ARTIST': 'Convidado',
        'ALBUM': 'Coletânea',
      });
      final files = (await readTagFiles([first.path, second.path])).files;
      expect(files, hasLength(2));
      final edits = [
        for (final file in files)
          planTagEdit(
            file,
            (title: null, artist: null, album: null),
            fields: {
              AudioTagField.albumArtist: 'Vários artistas',
              AudioTagField.genre: 'Música brasileira',
              AudioTagField.composer: 'Compositora',
              AudioTagField.track: file.path == first.path ? '1/2' : '2/2',
              AudioTagField.disc: '1/1',
            },
          )!,
      ];
      final result = await writeTagEdits(edits);
      expect(result.failed, isEmpty);
      expect(result.saved, 2);
      expect(native.read(first.path, ['COMMENT'])['COMMENT'], [
        'Preserve este comentário',
      ]);

      final source = LocalSource(
        folders: [temp.path],
        cacheDir: p.join(temp.path, 'cache'),
      );
      await source.scan();
      expect(
        source.entries.map((e) => e.albumArtist),
        everyElement('Vários artistas'),
      );
      expect(
        source.entries.map((e) => e.artists.single),
        containsAll(['Convidada', 'Convidado']),
      );
      final albumArtist = await source.artist(
        LocalSource.artistId('Vários artistas'),
      );
      expect(
        source.tracksForAlbumArtist(LocalSource.artistId('Vários artistas')),
        hasLength(2),
      );
      expect(albumArtist.albums, hasLength(1));
    },
    skip: NativeTags.instance == null
        ? 'Requires the Windows TagLib build'
        : false,
  );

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
        (
          title: 'Song',
          artist: 'Artist',
          album: 'The Album',
          albumArtist: 'Various Artists',
        ),
      );
      expect(
        matchOnlineTags(query, [
          recording(albums: ['First', 'Second']),
        ]),
        (title: 'Song', artist: 'Artist', album: null, albumArtist: null),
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

  test(
    'lyric search ranks matching albums and avoids unreliable timestamps',
    () {
      const query = (title: 'Song', artist: 'Artist', album: 'Studio');
      const row = {
        'trackName': 'Song',
        'artistName': 'Artist',
        'albumName': 'Studio',
        'duration': 180,
        'syncedLyrics': '[00:00.00] Studio line',
        'plainLyrics': 'Studio line',
      };
      expect(
        selectOnlineLyrics(query, [
          {...row, 'albumName': 'Live', 'duration': 184},
          {...row, 'artistName': 'Someone else', 'duration': 184},
          {...row, 'duration': 225},
          row,
        ], durationMs: 184000),
        (text: 'Studio line', synced: false),
      );
      expect(
        selectOnlineLyrics(query, [
          {...row, 'albumName': 'Digital edition'},
        ], durationMs: 181000)?.synced,
        isTrue,
      );
      expect(selectOnlineLyrics(query, [row], durationMs: 225000), isNull);
    },
  );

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
    const firstName = '01 - A long original recording name with accents á.WAV';
    final first = wav(p.join(original.path, firstName));
    final second = wav(p.join(original.path, 'Second.wav'));
    final playlist = File(p.join(original.path, 'Existing.m3u8'))
      ..writeAsStringSync('#EXTM3U\nSecond.wav\n$firstName\nSecond.wav\n');
    final paths = await readExportPlaylist(playlist.path);
    expect(paths, [second.path, first.path, second.path]);
    final result = await exportLocalMusic(
      dest.path,
      'Existing',
      [
        for (final path in paths)
          (
            path: path,
            artist: 'Track Artist',
            album: 'Album',
            albumArtist: 'Artist',
            disc: path == first.path ? 1 : 2,
            multiDisc: false,
          ),
      ],
      fallback: 'Tracks',
      unknownArtist: 'Unknown artist',
      unknownAlbum: 'Unknown album',
    );
    expect(result.copied, 2);
    expect(result.failed, isEmpty);
    expect(result.directory, p.join(dest.path, 'Music'));
    final exported = File(p.join(result.directory, 'Existing.m3u8'));
    expect(exported.readAsLinesSync(), [
      '#EXTM3U',
      'Artist/Album (Disc 2)/Second.wav',
      'Artist/Album (Disc 1)/$firstName',
      'Artist/Album (Disc 2)/Second.wav',
    ]);
    expect(
      File(p.join(result.directory, 'Artist', 'Album (Disc 1)', firstName))
          .readAsBytesSync(),
      first.readAsBytesSync(),
    );
    expect(playlist.readAsLinesSync(), [
      '#EXTM3U',
      'Second.wav',
      firstName,
      'Second.wav',
    ]);
  });
  test(
    'reuses identical files and leaves different same-name files intact',
    () async {
      final temp = Directory.systemTemp.createTempSync('ypm_export_conflicts_');
      addTearDown(() => temp.deleteSync(recursive: true));
      final music = Directory(p.join(temp.path, 'Music'))..createSync();
      final source = Directory(p.join(temp.path, 'source'))..createSync();
      final audio = wav(p.join(source.path, '01 - Faixa.WAV'));
      final track = (
        path: audio.path,
        artist: 'Track artist',
        album: 'Album',
        albumArtist: 'Album artist',
        disc: 1,
        multiDisc: false,
      );
      Future<ExportResult> export() => exportLocalMusic(
        music.path,
        'List',
        [track],
        fallback: 'Tracks',
        unknownArtist: 'Unknown',
        unknownAlbum: 'Unknown',
      );
      final first = await export();
      expect(first.directory, music.path);
      expect(first.copied, 1);
      final target = File(
        p.join(music.path, 'Album artist', 'Album', '01 - Faixa.WAV'),
      );
      expect(target.readAsBytesSync(), audio.readAsBytesSync());
      expect((await export()).copied, 1);
      expect(
        music.listSync().whereType<File>().map((f) => p.basename(f.path)),
        ['List.m3u8'],
      );
      target.writeAsStringSync('Existing device copy');
      expect((await export()).failed, [audio.path]);
      expect(target.readAsStringSync(), 'Existing device copy');
      expect(audio.existsSync(), isTrue);
    },
  );
}
