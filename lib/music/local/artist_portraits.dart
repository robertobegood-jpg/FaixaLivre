import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import '../../version.dart';

String _nameKey(String name) =>
    name.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');

Iterable<Map> _results(Object? response) =>
    response is Map && response['data'] is List
    ? (response['data'] as List).whereType<Map>()
    : const [];

bool _matchesName(Object? value, String key) =>
    value is String && _nameKey(value) == key;

List<Map> _artistMatches(String name, Object? response) =>
    _results(response)
        .where((row) => _matchesName(row['name'], _nameKey(name)))
        .toList();

/// When artists share a name, corroborate the identity with a local album
/// credited to exactly one of them.
String? matchingArtistPortrait(
  String name,
  Object? response, {
  String album = '',
  Object? albumResponse,
}) {
  var matches = _artistMatches(name, response);
  if (matches.length > 1 && album.isNotEmpty) {
    final albumKey = _nameKey(album);
    final artistKey = _nameKey(name);
    final ids = <int>{};
    for (final row in _results(albumResponse)) {
      final artist = row['artist'];
      if (_matchesName(row['title'], albumKey) &&
          artist is Map &&
          _matchesName(artist['name'], artistKey) &&
          artist['id'] is int) {
        ids.add(artist['id'] as int);
      }
    }
    if (ids.length != 1) return null;
    matches = matches.where((row) => row['id'] == ids.single).toList();
  }
  if (matches.length != 1) return null;
  final picture = matches.single['picture_medium'];
  final uri = picture is String ? Uri.tryParse(picture) : null;
  if (uri == null ||
      uri.scheme != 'https' ||
      uri.host != 'cdn-images.dzcdn.net' ||
      uri.userInfo.isNotEmpty ||
      uri.hasPort ||
      !RegExp(r'^/images/artist/[0-9a-f]{32}/[A-Za-z0-9-]+\.jpg$')
          .hasMatch(uri.path)) {
    return null;
  }
  return uri.toString();
}

/// Lookups are shared between visible cards. A small queue avoids flooding the
/// provider when scrolling, and settled results are retained for this session.
final class ArtistPortraits {
  ArtistPortraits._();
  static final instance = ArtistPortraits._();

  static const _timeout = Duration(seconds: 7);
  final _cache = <(String, String), Future<String?>>{};
  final _pending = Queue<Future<void> Function()>();
  late final _http = HttpClient()
    ..connectionTimeout = _timeout
    ..userAgent =
        '$appName/$appVersion (https://github.com/$releaseRepository)';
  int _active = 0;

  Future<String?> find(String name, {String album = ''}) {
    final key = (_nameKey(name), _nameKey(album));
    if (const {
      '',
      'various artists',
      'vários artistas',
      'varios artistas',
      'unknown artist',
      'artista desconhecido',
    }.contains(key.$1)) {
      return Future.value();
    }
    if (_cache.remove(key) case final previous?) {
      return _cache[key] = previous;
    }
    if (_pending.length >= 40) return Future.value();
    final result = Completer<String?>();
    _cache[key] = result.future;
    if (_cache.length > 512) _cache.remove(_cache.keys.first);
    _pending.add(() async {
      try {
        result.complete(await _lookup(name.trim(), album.trim()));
      } catch (_) {
        if (identical(_cache[key], result.future)) _cache.remove(key);
        result.complete(null);
      }
    });
    _schedule();
    return result.future;
  }

  void _schedule() {
    while (_active < 3 && _pending.isNotEmpty) {
      final next = _pending.removeFirst();
      _active++;
      unawaited(
        next().whenComplete(() {
          _active--;
          _schedule();
        }),
      );
    }
  }

  Future<String?> _lookup(String name, String album) async {
    final artists = await _search('artist', name);
    final albums = album.isNotEmpty && _artistMatches(name, artists).length > 1
        ? await _search('album', '$name $album')
        : null;
    return matchingArtistPortrait(
      name,
      artists,
      album: album,
      albumResponse: albums,
    );
  }

  Future<Object?> _search(String type, String query) async {
    final uri = Uri.https('api.deezer.com', '/search/$type', {
      'q': query,
      'limit': '15',
    });
    final request = await _http.getUrl(uri).timeout(_timeout);
    request.followRedirects = false;
    try {
      final response = await request.close().timeout(_timeout);
      if (response.statusCode != HttpStatus.ok) {
        await response.drain<void>().timeout(_timeout);
        throw HttpException('Artist search failed', uri: uri);
      }
      final body = await response
          .transform(utf8.decoder)
          .join()
          .timeout(_timeout);
      final data = jsonDecode(body);
      if (data is Map && data.containsKey('error')) {
        throw HttpException('Artist provider unavailable', uri: uri);
      }
      return data;
    } catch (_) {
      request.abort();
      rethrow;
    }
  }
}
