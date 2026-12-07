import 'package:file_selector/file_selector.dart';
import 'package:flutter/widgets.dart';
import 'package:path/path.dart' as p;

import '../data.dart';
import '../l10n/l10n.dart';
import '../music/local/music_export.dart';
import '../music/local/local_source.dart';
import '../state.dart';
import '../theme.dart' show tx;
import '../ui.dart';

void exportExistingPlaylistFile(BuildContext context) async {
  final l = context.l10n;
  const types = XTypeGroup(label: 'M3U', extensions: ['m3u', 'm3u8']);
  final playlist = await openFile(acceptedTypeGroups: [types]);
  if (playlist == null || !context.mounted) return;

  try {
    final paths = await readExportPlaylist(playlist.path);
    if (!context.mounted) return;
    final entries = context.appRead.local?.entries ?? <LocalEntry>[];
    final multiDisc = _multiDiscAlbums(entries);
    final byPath = {
      for (final entry in entries) p.normalize(entry.path): entry,
    };
    final items = paths.map((path) {
      final entry = byPath[path];
      return (
        path: path,
        artist: entry?.artists.join(', ') ?? '',
        album: entry?.album ?? '',
        albumArtist: entry?.albumArtist ?? '',
        disc: entry?.disc ?? 0,
        multiDisc:
            entry != null && multiDisc.contains(LocalSource.albumId(entry)),
      );
    }).toList();
    await _export(context, p.basenameWithoutExtension(playlist.name), items);
  } catch (_) {
    showToast(l.exportFailed);
  }
}

/// Exports the local audio behind playlist rows, keeping their current order.
/// A streaming row can resolve to a local file only when the match is unique.
Future<void> exportTracks(
  BuildContext context,
  String name,
  List<Track> tracks,
) async {
  if (!context.mounted) return;
  final entries = context.appRead.local?.entries ?? <LocalEntry>[];
  final multiDisc = _multiDiscAlbums(entries);
  final byPath = {for (final entry in entries) entry.path: entry};
  String normalize(String s) =>
      s.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');
  final byTitleArtist = <(String, String), List<ExportTrack>>{};
  for (final entry in entries) {
    final artist = entry.artists.join(', ');
    final key = (normalize(entry.title), normalize(artist));
    (byTitleArtist[key] ??= []).add((
      path: entry.path,
      artist: artist,
      album: entry.album,
      albumArtist: entry.albumArtist,
      disc: entry.disc,
      multiDisc: multiDisc.contains(LocalSource.albumId(entry)),
    ));
  }
  final items = <ExportTrack>[];
  for (final track in tracks) {
    final ref = track.ref;
    final entry = ref?.source == 'local' ? byPath[ref!.id] : null;
    if (entry != null) {
      items.add((
        path: entry.path,
        artist: entry.artists.join(', '),
        album: entry.album,
        albumArtist: entry.albumArtist,
        disc: entry.disc,
        multiDisc: multiDisc.contains(LocalSource.albumId(entry)),
      ));
      continue;
    }
    if (track.artist.trim().isEmpty) continue;
    final options =
        byTitleArtist[(normalize(track.title), normalize(track.artist))] ?? [];
    final matching = track.album.trim().isEmpty
        ? options
        : options.where((x) => normalize(x.album) == normalize(track.album));
    if (matching.length == 1) items.add(matching.single);
  }
  await _export(context, name, items, missing: tracks.length - items.length);
}

Set<String> _multiDiscAlbums(Iterable<LocalEntry> entries) => {
  for (final entry in entries)
    if (entry.album.isNotEmpty && entry.disc > 1) LocalSource.albumId(entry),
};

bool _exportRunning = false;

Future<void> _export(
  BuildContext context,
  String name,
  List<ExportTrack> tracks, {
  int missing = 0,
}) async {
  if (_exportRunning) return;
  final l = context.l10n;
  if (tracks.isEmpty) {
    showToast(l.exportUnavailable);
    return;
  }
  _exportRunning = true;
  try {
    final dir = await getDirectoryPath(confirmButtonText: l.actionSelect);
    if (dir == null || !context.mounted) return;
    final close = showDialogCard(
      context,
      title: l.exportMusic,
      body: (_) => tx(l.stateLoading, 14),
    );
    try {
      final result = await exportLocalMusic(
        dir,
        name,
        tracks,
        fallback: l.tabSongs,
        unknownArtist: l.tabAlbumArtists,
        unknownAlbum: l.tabAlbums,
      );
      close();
      if (!context.mounted) return;
      showTextDialog(
        context,
        l.exportMusic,
        [
          result.directory,
          l.countSongs(result.copied),
          if (missing > 0) '${l.exportUnavailable} (${l.countSongs(missing)})',
          if (result.failed.isNotEmpty)
            '${l.exportFailed} (${l.countSongs(result.failed.length)})',
        ].join('\n\n'),
      );
    } catch (_) {
      close();
      showToast(l.exportFailed);
    }
  } finally {
    _exportRunning = false;
  }
}
