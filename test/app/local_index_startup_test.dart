import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:yesplaymusic/music/local/local_index.dart';
import 'package:yesplaymusic/music/local/tag_editor.dart';
import 'package:yesplaymusic/music/models.dart' as m;
import 'package:yesplaymusic/music/source.dart';
import 'package:yesplaymusic/state.dart';

import '../music/local_source_test.dart' show wav;

class _FakeRemote extends Source {
  _FakeRemote(String id) : info = m.SourceInfo(id: id, name: id);

  @override
  final m.SourceInfo info;

  @override
  final Set<String> ops = const {Op.home, Op.library};
}

void _writePrefs(Map<String, Object?> patch) {
  final f = File(p.join(AppState.supportDir(), 'prefs.json'));
  f.parent.createSync(recursive: true);
  final existing = f.existsSync()
      ? (jsonDecode(f.readAsStringSync()) as Map).cast<String, Object?>()
      : <String, Object?>{};
  f.writeAsStringSync(jsonEncode({...existing, ...patch}));
}

void _clearTestState() {
  for (final name in ['prefs.json', 'local_index.json']) {
    final f = File(p.join(AppState.supportDir(), name));
    if (f.existsSync()) f.deleteSync();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory music;

  setUp(() {
    _clearTestState();
    music = Directory.systemTemp.createTempSync('ypm_app_local_');
  });

  tearDown(() {
    _clearTestState();
    if (music.existsSync()) music.deleteSync(recursive: true);
  });

  test(
    'opens the cached library on startup and rescans only on request',
    () async {
      wav(
        p.join(music.path, 'SZA', 'SOS', '01.wav'),
        info: {'INAM': 'Kill Bill', 'IART': 'SZA', 'IPRD': 'SOS', 'ITRK': '1'},
      );
      _writePrefs({
        'source': 'local',
        'musicFolders': [music.path],
      });

      // First launch: full scan persists local_index.json.
      final first = AppState();
      await first.initLocalLibrary();
      expect(first.hasLibrary, isTrue);
      expect(first.libraryAlbums.map((a) => a.title), ['SOS']);
      expect(first.local!.lastScanParsedCount, 1);
      expect(
        File(p.join(AppState.supportDir(), 'local_index.json')).existsSync(),
        isTrue,
      );
      first.dispose();

      // Second launch: a file added while closed appears only after a manual scan.
      wav(
        p.join(music.path, 'SZA', 'SOS', '02.wav'),
        info: {'INAM': 'New Song', 'IART': 'SZA', 'IPRD': 'SOS'},
      );
      final second = AppState();
      await second.initLocalLibrary();
      expect(second.hasLibrary, isTrue);
      expect(second.libraryAlbums.map((a) => a.title), ['SOS']);
      expect(second.scanning, isFalse);

      expect(second.local!.trackCount, 1);
      await second.rescanLibrary();
      expect(second.local!.trackCount, 2);
      expect(second.local!.lastScanParsedCount, 1);
      second.dispose();
    },
  );

  test('switching from a plugin reuses the cached local library', () async {
    wav(
      p.join(music.path, 'Old', '01.wav'),
      info: {'INAM': 'Old Song', 'IART': 'A', 'IPRD': 'Old Album'},
    );
    _writePrefs({
      'source': 'local',
      'musicFolders': [music.path],
    });

    // Seed local_index.json.
    final seed = AppState();
    await seed.initLocalLibrary();
    seed.dispose();

    // Add a new file on disk while app is closed, and switch saved source to a plugin.
    wav(
      p.join(music.path, 'New', '02.wav'),
      info: {'INAM': 'New Song', 'IART': 'B', 'IPRD': 'New Album'},
    );
    _writePrefs({
      'source': 'remote',
      'musicFolders': [music.path],
    });

    final app = AppState();
    app.sources.add(_FakeRemote('remote'));
    app.pluginsLoaded = true;
    await app.initLocalLibrary();

    // Cached album is hydrated, but disk was not scanned yet.
    expect(app.scanning, isFalse);
    expect(app.libraryAlbums.map((a) => a.title), ['Old Album']);

    app.setSource('local');
    expect(app.scanning, isFalse);
    expect(app.libraryAlbums.map((a) => a.title), ['Old Album']);
    await app.rescanLibrary();
    expect(app.libraryAlbums.map((a) => a.title).toSet(), {
      'Old Album',
      'New Album',
    });
    expect(app.local!.lastScanParsedCount, 1);
    app.dispose();
  });

  test(
    'saves automatic and manual tags without scanning other files',
    () async {
      final first = wav(
        p.join(music.path, '01. Artista - Faixa.wav'),
        info: {'IPRD': 'Original', 'ICMT': 'Keep'},
      );
      final second = wav(p.join(music.path, '02. Artista - Outra.wav'));
      _writePrefs({
        'source': 'local',
        'musicFolders': [music.path],
      });
      final app = AppState();
      addTearDown(app.dispose);
      await app.initLocalLibrary();
      wav(p.join(music.path, 'added-after-scan.wav'));

      final loaded = await readTagFiles([first.path, second.path]);
      expect(loaded.failed, isEmpty);
      final edits = [
        for (final file in loaded.files)
          planTagEdit(file, (
            title: suggestTags(file).title,
            artist: suggestTags(file).artist,
            album: 'Cole\u00e7\u00e3o',
          ))!,
      ];
      expect((await app.saveLocalTags(edits)).saved, 2);
      expect(app.local!.trackCount, 2);
      expect(app.local!.entries.map((entry) => entry.title), [
        'Faixa',
        'Outra',
      ]);
      expect(app.local!.entries.map((entry) => entry.album).toSet(), {
        'Cole\u00e7\u00e3o',
      });
      expect(
        app.local!.entries.every((entry) => entry.artists.single == 'Artista'),
        isTrue,
      );
      expect(latin1.decode(first.readAsBytesSync()), contains('Keep'));
      expect(
        loadLocalIndex(p.join(AppState.supportDir(), 'local_index.json'))
            .map((entry) => entry.album)
            .toSet(),
        {'Cole\u00e7\u00e3o'},
      );
    },
  );

  test('unreadable folder retains cached tracks during rescan', () async {
    wav(
      p.join(music.path, '01.wav'),
      info: {'INAM': 'Track 1', 'IART': 'Artist', 'IPRD': 'Album 1'},
    );
    _writePrefs({
      'source': 'local',
      'musicFolders': [music.path],
    });

    final app = AppState();
    await app.initLocalLibrary();
    expect(app.libraryAlbums.map((a) => a.title), ['Album 1']);

    Process.runSync('chmod', ['000', music.path]);
    addTearDown(() => Process.runSync('chmod', ['755', music.path]));

    await app.rescanLibrary();
    expect(app.unreadableFolders, [music.path]);
    expect(app.hasLibrary, isTrue);
    expect(app.libraryAlbums.map((a) => a.title), ['Album 1']);
    expect(
      loadLocalIndex(p.join(AppState.supportDir(), 'local_index.json')).length,
      1,
    );
    app.dispose();
  }, skip: Platform.isWindows ? 'needs POSIX permissions' : null);
}
