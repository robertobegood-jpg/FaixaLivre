import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import '../../version.dart';
import '../lrc.dart';
import 'tag_editor.dart';

typedef OnlineTagMatch = ({
  String title,
  String artist,
  String? album,
  String? albumArtist,
});

/// Looks up text metadata without reading or uploading the audio or its path.
class OnlineTrackLookup {
  static final _clock = Stopwatch()..start();
  static var _nextRequest = Duration.zero;

  final _http = HttpClient()
    ..connectionTimeout = const Duration(seconds: 8)
    ..userAgent =
        '$appName-TagEditor/$appVersion (https://github.com/$releaseRepository)';
  final _results = <Uri, Object?>{};
  bool _closed = false;

  Future<OnlineTagMatch?> lookup(TrackTags query, {int durationMs = 0}) async {
    final title = query.title.trim();
    final artist = query.artist.trim();
    if (title.isEmpty || artist.isEmpty || _closed) return null;
    OnlineTagMatch? primary;
    Object? primaryError;
    try {
      primary = await _lookupMusicBrainz(query, durationMs);
    } catch (error) {
      if (_closed) rethrow;
      primaryError = error;
    }
    if (primary?.album != null) return primary;
    try {
      final fallback = await _lookupDeezer(query, durationMs);
      return fallback ?? primary;
    } catch (_) {
      if (primary != null && !_closed) return primary;
      if (primaryError != null) throw primaryError;
      rethrow;
    }
  }

  Future<OnlineTagMatch?> _lookupMusicBrainz(
    TrackTags query,
    int durationMs,
  ) async {
    final text =
        'recording:"${_escape(query.title.trim())}" AND artist:"${_escape(query.artist.trim())}" AND status:official';
    final result = await _get(
      Uri.https('musicbrainz.org', '/ws/2/recording', {
        'query': text,
        'fmt': 'json',
        'limit': '20',
      }),
    );
    if (result is! Map || result['recordings'] is! List) {
      throw const FormatException('Unexpected MusicBrainz response');
    }
    final matched = _matchMusicBrainz(
      query,
      result['recordings'] as List,
      durationMs: durationMs,
    );
    if (matched == null) return null;
    final (:tags, :creditPath) = matched;
    if (tags.albumArtist != null || creditPath == null) return tags;
    try {
      final credit = await _get(
        Uri.https('musicbrainz.org', creditPath, {
          'fmt': 'json',
          'inc': 'artist-credits',
        }),
      );
      if (credit is Map &&
          credit['title'] is String &&
          _matchKey(credit['title'] as String) == _matchKey(tags.album!)) {
        final name = _creditName(credit['artist-credit']);
        if (name.isNotEmpty) {
          return (
            title: tags.title,
            artist: tags.artist,
            album: tags.album,
            albumArtist: name,
          );
        }
      }
    } catch (_) {
      if (_closed) rethrow;
      // Recording tags are still useful when the release endpoint is unavailable.
    }
    return tags;
  }

  Future<OnlineTagMatch?> _lookupDeezer(TrackTags query, int durationMs) async {
    final text =
        'artist:"${_escape(query.artist.trim())}" track:"${_escape(query.title.trim())}"';
    final result = await _get(
      Uri.https('api.deezer.com', '/search', {'q': text, 'limit': '20'}),
    );
    if (result is! Map || result['data'] is! List) {
      throw const FormatException('Unexpected Deezer response');
    }
    final wantedTitle = _matchKey(query.title);
    final wantedArtist = _matchKey(query.artist);
    final wantedAlbum = _matchKey(query.album);
    final albums = <String, ({int id, String title})>{};
    String? title;
    String? artist;
    for (final row in (result['data'] as List).whereType<Map>()) {
      final trackTitle = row['title'];
      final credit = row['artist'];
      final length = row['duration'];
      if (trackTitle is! String ||
          _matchKey(trackTitle) != wantedTitle ||
          credit is! Map ||
          credit['name'] is! String ||
          _matchKey(credit['name'] as String) != wantedArtist ||
          (length is num &&
              !_compatibleRecordingLength(durationMs, length * 1000))) {
        continue;
      }
      title ??= trackTitle;
      artist ??= credit['name'] as String;
      final album = row['album'];
      if (album is Map && album['id'] is int && album['title'] is String) {
        final name = album['title'] as String;
        final key = _matchKey(name);
        if (key.isNotEmpty && (wantedAlbum.isEmpty || wantedAlbum == key)) {
          albums.putIfAbsent(key, () => (id: album['id'] as int, title: name));
        }
      }
    }
    if (title == null || artist == null) return null;
    final album = albums.length == 1 ? albums.values.single : null;
    String? albumArtist;
    if (album != null) {
      try {
        final details = await _get(
          Uri.https('api.deezer.com', '/album/${album.id}'),
        );
        if (details
            case {
              'title': final String name,
              'artist': {'name': final String credit},
            }
            when _matchKey(name) == _matchKey(album.title) &&
                credit.trim().isNotEmpty) {
          albumArtist = credit;
        }
      } catch (_) {
        if (_closed) rethrow;
      }
    }
    return (
      title: title,
      artist: artist,
      album: album?.title,
      albumArtist: albumArtist,
    );
  }

  Future<OnlineLyrics?> lookupLyrics(
    TrackTags query, {
    int durationMs = 0,
  }) async {
    if (query.title.trim().isEmpty || query.artist.trim().isEmpty || _closed) {
      return null;
    }
    final seconds = (durationMs / 1000).round();
    final result = await _get(
      Uri.https('lrclib.net', '/api/get', {
        'track_name': query.title.trim(),
        'artist_name': query.artist.trim(),
        if (query.album.trim().isNotEmpty) 'album_name': query.album.trim(),
        if (seconds >= 1 && seconds <= 3600) 'duration': '$seconds',
      }),
      allowMissing: true,
    );
    if (result is Map) {
      final exact = matchOnlineLyrics(query, result, durationMs: durationMs);
      if (exact != null) return exact;
    } else if (result != null) {
      throw const FormatException('Unexpected LRCLIB response');
    }
    final alternatives = await _get(
      Uri.https('lrclib.net', '/api/search', {
        'track_name': query.title.trim(),
        'artist_name': query.artist.trim(),
      }),
    );
    if (alternatives is! List) {
      throw const FormatException('Unexpected LRCLIB search response');
    }
    return selectOnlineLyrics(query, alternatives, durationMs: durationMs);
  }

  Future<Object?> _get(Uri uri, {bool allowMissing = false}) async {
    if (_results.containsKey(uri)) return _results[uri];
    // Space requests globally, including when a user cancels and starts again.
    while (!_closed && _clock.elapsed < _nextRequest) {
      await Future<void>.delayed(_nextRequest - _clock.elapsed);
    }
    if (_closed) throw StateError('The lookup is closed');
    _nextRequest = _clock.elapsed + const Duration(milliseconds: 1100);
    final request = await _http
        .getUrl(uri)
        .timeout(const Duration(seconds: 10));
    request.followRedirects = false;
    request.headers.set(HttpHeaders.acceptHeader, 'application/json');
    try {
      final response = await request.close().timeout(
        const Duration(seconds: 12),
      );
      if (allowMissing && response.statusCode == HttpStatus.notFound) {
        await response.drain<void>().timeout(const Duration(seconds: 8));
        _results[uri] = null;
        return null;
      }
      if (response.statusCode != HttpStatus.ok) {
        throw HttpException('HTTP status ${response.statusCode}', uri: uri);
      }
      final body = await response
          .transform(utf8.decoder)
          .join()
          .timeout(const Duration(seconds: 12));
      return _results[uri] = jsonDecode(body);
    } catch (_) {
      request.abort();
      rethrow;
    }
  }

  void close() {
    if (_closed) return;
    _closed = true;
    _http.close(force: true);
  }
}

String _escape(String text) =>
    text.replaceAll(r'\', r'\\').replaceAll('"', r'\"');

String _matchKey(String text) =>
    text.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');

String _creditName(Object? credits) {
  if (credits is! List) return '';
  return [
    for (final credit in credits.whereType<Map>())
      if (credit['name'] case final String name)
        '$name${credit['joinphrase'] is String ? credit['joinphrase'] : ''}',
  ].join().trim();
}

/// Requires a matching credited artist and title. An album is suggested only
/// when there is one plausible release title across the matching recordings.
OnlineTagMatch? matchOnlineTags(
  TrackTags query,
  List<dynamic> recordings, {
  int durationMs = 0,
}) => _matchMusicBrainz(query, recordings, durationMs: durationMs)?.tags;

bool _compatibleRecordingLength(int wanted, num found) =>
    wanted <= 0 ||
    found <= 0 ||
    (wanted - found).abs() <= math.max(5000, wanted * 0.05);

final _mbid = RegExp(r'^[a-f0-9-]{36}$');

({OnlineTagMatch tags, String? creditPath})? _matchMusicBrainz(
  TrackTags query,
  List<dynamic> recordings, {
  required int durationMs,
}) {
  final wantedTitle = _matchKey(query.title);
  final wantedArtist = _matchKey(query.artist);
  final wantedAlbum = _matchKey(query.album);
  if (wantedTitle.isEmpty || wantedArtist.isEmpty) return null;

  final candidates =
      <({String title, String artist, Map<String, String> albums})>[];
  final albumArtists = <String, Map<String, String>>{};
  final releasePaths = <String, Set<String>>{};
  final groupPaths = <String, Set<String>>{};
  for (final row in recordings.whereType<Map>()) {
    final title = row['title'];
    final credits = row['artist-credit'];
    final length = row['length'];
    if (title is! String ||
        _matchKey(title) != wantedTitle ||
        credits is! List) {
      continue;
    }
    if (length is num && !_compatibleRecordingLength(durationMs, length)) {
      continue;
    }
    final artist = _creditName(credits);
    if (_matchKey(artist) != wantedArtist) continue;

    final albumTitles = <String, String>{};
    final regularAlbums = <String, String>{};
    final releases = row['releases'];
    if (releases is List) {
      for (final release in releases.whereType<Map>()) {
        if (release['status'] != 'Official') continue;
        final title = release['title'];
        if (title is! String || title.trim().isEmpty) continue;
        final key = _matchKey(title);
        albumTitles.putIfAbsent(key, () => title);
        final credit = _creditName(release['artist-credit']);
        if (credit.isNotEmpty) {
          (albumArtists[key] ??= {}).putIfAbsent(
            _matchKey(credit),
            () => credit,
          );
        }
        final group = release['release-group'];
        if (release['id'] case final String id when _mbid.hasMatch(id)) {
          (releasePaths[key] ??= {}).add('/ws/2/release/$id');
        }
        if (group case {'id': final String id} when _mbid.hasMatch(id)) {
          (groupPaths[key] ??= {}).add('/ws/2/release-group/$id');
        }
        if (group is Map &&
            group['primary-type'] == 'Album' &&
            (group['secondary-types'] == null ||
                group['secondary-types'] is List &&
                    (group['secondary-types'] as List).isEmpty)) {
          regularAlbums.putIfAbsent(key, () => title);
        }
      }
    }
    final albums = wantedAlbum.isNotEmpty
        ? {
            if (albumTitles[wantedAlbum] case final String album)
              wantedAlbum: album,
          }
        : regularAlbums.isNotEmpty
        ? regularAlbums
        : albumTitles;
    candidates.add((title: title, artist: artist, albums: albums));
  }
  if (candidates.isEmpty) return null;
  final releases = <String, String>{
    for (final candidate in candidates) ...candidate.albums,
  };
  final best = candidates.firstWhere(
    (candidate) => candidate.albums.isNotEmpty,
    orElse: () => candidates.first,
  );
  final album = releases.length == 1 ? releases.entries.single : null;
  final albumCredits = albumArtists[album?.key];
  final paths = releasePaths[album?.key];
  final groups = groupPaths[album?.key];
  return (
    tags: (
      title: best.title,
      artist: best.artist,
      album: album?.value,
      albumArtist: albumCredits?.length == 1
          ? albumCredits!.values.single
          : null,
    ),
    creditPath: (albumCredits?.length ?? 0) > 1
        ? null
        : paths?.length == 1
        ? paths!.single
        : groups?.length == 1
        ? groups!.single
        : null,
  );
}

// Prefer an exact album, then the nearest recording length. A slight duration
// mismatch is acceptable for plain lyrics from the same album.
OnlineLyrics? selectOnlineLyrics(
  TrackTags query,
  List<dynamic> rows, {
  required int durationMs,
}) {
  final wantedAlbum = _matchKey(query.album);
  ({OnlineLyrics lyrics, bool sameAlbum, num distance})? best;
  for (final row in rows.whereType<Map>()) {
    final album = row['albumName'];
    final seconds = row['duration'];
    final sameAlbum =
        wantedAlbum.isNotEmpty &&
        album is String &&
        _matchKey(album) == wantedAlbum;
    final distance = durationMs > 0 && seconds is num && seconds > 0
        ? (durationMs - seconds * 1000).abs()
        : double.infinity;
    var lyrics = matchOnlineLyrics(query, row, durationMs: durationMs);
    if (lyrics == null && sameAlbum && distance <= 5000) {
      final plain = row['plainLyrics'];
      if (plain is String &&
          plain.trim().isNotEmpty &&
          matchOnlineLyrics(query, row, durationMs: 0) != null) {
        lyrics = (text: plain.trim(), synced: false);
      }
    }
    if (lyrics == null) continue;
    final previous = best;
    if (previous == null ||
        (sameAlbum && !previous.sameAlbum) ||
        (sameAlbum == previous.sameAlbum &&
            (distance < previous.distance ||
                (distance == previous.distance &&
                    lyrics.synced &&
                    !previous.lyrics.synced)))) {
      best = (lyrics: lyrics, sameAlbum: sameAlbum, distance: distance);
    }
  }
  return best?.lyrics;
}

OnlineLyrics? matchOnlineLyrics(
  TrackTags query,
  Map<dynamic, dynamic> row, {
  int durationMs = 0,
}) {
  final title = row['trackName'];
  final artist = row['artistName'];
  final album = row['albumName'];
  final seconds = row['duration'];
  if (row['instrumental'] == true ||
      title is! String ||
      _matchKey(title) != _matchKey(query.title) ||
      artist is! String ||
      _matchKey(artist) != _matchKey(query.artist)) {
    return null;
  }
  if (durationMs > 0 && seconds is num && seconds > 0) {
    if ((durationMs - seconds * 1000).abs() > 2500) return null;
  } else if (query.album.trim().isEmpty ||
      album is! String ||
      _matchKey(album) != _matchKey(query.album)) {
    return null;
  }
  final synced = row['syncedLyrics'];
  if (synced is String &&
      parseLrc(synced).any((line) => line.text.isNotEmpty)) {
    return (text: synced.trim(), synced: true);
  }
  final plain = row['plainLyrics'];
  if (plain is String && plain.trim().isNotEmpty) {
    return (text: plain.trim(), synced: false);
  }
  return null;
}
