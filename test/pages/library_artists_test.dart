import 'dart:collection';

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yesplaymusic/music/local/artist_portraits.dart';
import 'package:yesplaymusic/pages/library.dart';
import 'package:yesplaymusic/state.dart';

import 'pages_smoke_test.dart' show appFor, prepareEnv;

class _LibraryApp extends AppState {
  @override
  final SourceLibrary library = SourceLibrary();
}

List<LibraryArtist> artists(int count) => [
  for (var i = 0; i < count; i++)
    LibraryArtist(
      id: 'artist-$i',
      name: 'Listed Artist $i',
      cover: 'artist-avatar-$i',
      route: '/artist/@local/artist-$i',
      weight: count - i,
    ),
];

class _CountedArtists extends ListBase<LibraryArtist> {
  _CountedArtists(this.items);

  final List<LibraryArtist> items;
  int reads = 0;

  @override
  int get length => items.length;
  @override
  set length(int value) => throw UnsupportedError('Immutable snapshot');
  @override
  LibraryArtist operator [](int index) {
    reads++;
    return items[index];
  }

  @override
  void operator []=(int index, LibraryArtist value) =>
      throw UnsupportedError('Immutable snapshot');
}

void main() {
  setUpAll(prepareEnv);

  Future<(WidgetTester, _LibraryApp)> pumpArtists(
    WidgetTester tester,
    List<LibraryArtist> list,
  ) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final app = _LibraryApp();
    addTearDown(app.dispose);
    app.library.artists = list;
    await tester.pumpWidget(
      appFor(
        app,
        locale: const Locale('en'),
        child: const LibraryPage(tab: 'artists'),
      ),
    );
    await tester.pump();
    return (tester, app);
  }

  test('artist portrait requires one exact artist and a valid portrait host', () {
    const portrait =
        'https://cdn-images.dzcdn.net/images/artist/4da4e950a642d21a32c0d6ae32d31c4d/250x250-000000-80-0-0.jpg';
    const hit = {'name': 'Marisa Monte', 'picture_medium': portrait};
    const other = {'name': 'Outra artista', 'picture_medium': portrait};
    expect(
      matchingArtistPortrait(' MARISA  MONTE ', {
        'data': [hit, other],
      }),
      portrait,
    );
    expect(
      matchingArtistPortrait('Marisa', {
        'data': [hit],
      }),
      isNull,
    );
    expect(
      matchingArtistPortrait('Marisa Monte', {
        'data': [hit, hit],
      }),
      isNull,
    );
    expect(
      matchingArtistPortrait('Marisa Monte', {
        'data': [
          {
            ...hit,
            'picture_medium': portrait.replaceFirst('/artist/', '/cover/'),
          },
        ],
      }),
      isNull,
    );
  });

  test('the album credit distinguishes artists who share the same name', () {
    const portrait =
        'https://cdn-images.dzcdn.net/images/artist/4da4e950a642d21a32c0d6ae32d31c4d/250x250-000000-80-0-0.jpg';
    const artist = {'id': 5, 'name': 'Marisa Monte'};
    const artists = {
      'data': [
        {'id': 8, 'name': 'Marisa Monte'},
        {...artist, 'picture_medium': portrait},
      ],
    };
    expect(matchingArtistPortrait('Marisa Monte', artists), isNull);
    expect(
      matchingArtistPortrait(
        'Marisa Monte',
        artists,
        album: 'Infinito Particular',
        albumResponse: const {
          'data': [
            {'title': 'Infinito Particular', 'artist': artist},
          ],
        },
      ),
      portrait,
    );
  });

  testWidgets('album artists and track artists have distinct library tabs', (
    tester,
  ) async {
    final (_, app) = await pumpArtists(tester, const [
      LibraryArtist(
        name: 'Crédito do álbum',
        cover: '',
        route: '/artist/@local/album',
        weight: 1,
      ),
    ]);
    app.update(
      () => app.library.trackArtists = const [
        LibraryArtist(
          name: 'Intérprete convidado',
          cover: '',
          route: '/artist/@local/guest',
          weight: 1,
        ),
      ],
    );
    await tester.pumpAndSettle();
    expect(find.text('Album artists'), findsOneWidget);
    expect(find.text('Artists'), findsOneWidget);
    expect(find.text('Intérprete convidado'), findsNothing);
    await tester.tap(find.text('Artists'));
    await tester.pumpAndSettle();
    expect(app.path, '/library/track-artists');

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpWidget(appFor(app, locale: const Locale('en')));
    await tester.pumpAndSettle();
    expect(find.text('Intérprete convidado'), findsOneWidget);
    expect(find.text('Crédito do álbum'), findsNothing);
    await tester.tap(find.text('Intérprete convidado'));
    expect(app.path, '/artist/@local/guest');
  });

  testWidgets(
    'large artist list builds rows lazily and keeps decoding covers at display size',
    (tester) async {
      final (_, _) = await pumpArtists(tester, artists(1000));

      expect(find.text('Listed Artist 0'), findsOneWidget);
      expect(find.text('Listed Artist 999'), findsNothing);
      final mounted = find.textContaining('Listed Artist').evaluate().length;
      expect(mounted, greaterThan(0));
      expect(
        mounted,
        lessThan(100),
        reason: 'a 1000-artist list must not instantiate every row',
      );

      final images = tester.widgetList<Image>(find.byType(Image)).toList();
      expect(images, isNotEmpty);
      expect(images.where((image) => image.image is ResizeImage), isNotEmpty);
      expect(
        images.where((image) => image.image is FileImage),
        isEmpty,
        reason: 'library artwork should be decoded at its display size',
      );
      expect(tester.takeException(), isNull);

      final scrollable = tester.state<ScrollableState>(
        find.byType(Scrollable).first,
      );
      scrollable.position.jumpTo(scrollable.position.maxScrollExtent);
      await tester.pump();

      expect(find.text('Listed Artist 999'), findsOneWidget);
      expect(find.text('Listed Artist 0'), findsNothing);
      expect(
        find.textContaining('Listed Artist').evaluate().length,
        lessThan(100),
        reason: 'scrolling must replace rows instead of accumulating them',
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('tapping an artist row opens its artist page', (tester) async {
    final (_, app) = await pumpArtists(tester, artists(20));
    final before = app.path;

    await tester.tap(find.text('Listed Artist 1'));
    await tester.pump();

    expect(app.path, '/artist/@local/artist-1');
    expect(app.path, isNot(before));
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'album artist controls sort accents, counts and switch to an adaptive grid',
    (tester) async {
      const longName = 'Érica e o Conjunto de Música Brasileira';
      final (_, app) = await pumpArtists(tester, const [
        LibraryArtist(
          name: 'Zeca',
          cover: '',
          route: '/artist/@local/z',
          weight: 8,
          albumCount: 1,
        ),
        LibraryArtist(
          name: longName,
          cover: '',
          route: '/artist/@local/e',
          weight: 3,
          albumCount: 3,
        ),
      ]);

      double y(String name) => tester.getTopLeft(find.text(name)).dy;
      expect(y(longName), lessThan(y('Zeca')));

      await tester.tap(find.text('Album artist A–Z'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Most songs'));
      await tester.pumpAndSettle();
      expect(y('Zeca'), lessThan(y(longName)));

      app.setAlbumArtistSort(AlbumArtistSort.albumsMost);
      await tester.pumpAndSettle();
      expect(y(longName), lessThan(y('Zeca')));

      await tester.tap(find.text('Grid'));
      await tester.pumpAndSettle();
      final grid = find.byType(GridView);
      final wide =
          tester.widget<GridView>(grid).gridDelegate
              as SliverGridDelegateWithFixedCrossAxisCount;
      tester.view.physicalSize = const Size(860, 800);
      await tester.pumpAndSettle();
      final narrow =
          tester.widget<GridView>(grid).gridDelegate
              as SliverGridDelegateWithFixedCrossAxisCount;
      expect(narrow.crossAxisCount, lessThan(wide.crossAxisCount));
      expect(find.text(longName), findsOneWidget);
      final title = tester.renderObject<RenderParagraph>(find.text(longName));
      expect(title.didExceedMaxLines, isFalse);
      expect(tester.takeException(), isNull);
      await tester.tap(find.text(longName));
      await tester.pumpAndSettle();
      expect(app.path, '/artist/@local/e');
      app.setAlbumArtistGrid(false);
      app.setAlbumArtistSort(AlbumArtistSort.nameAscending);
      await tester.pumpAndSettle();
    },
  );

  testWidgets(
    'switching tabs reuses artist ordering until the library changes',
    (tester) async {
      final input = _CountedArtists(artists(100));
      tester.view.physicalSize = const Size(1440, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final app = _LibraryApp()..library.artists = input;
      addTearDown(app.dispose);
      app.open('/library/artists');
      await tester.pumpWidget(appFor(app, locale: const Locale('en')));
      await tester.pumpAndSettle();
      final firstReads = input.reads;
      expect(firstReads, greaterThan(0));
      app.replace('/library/playlists');
      await tester.pumpAndSettle();
      expect(find.text('Listed Artist 0'), findsNothing);
      app.replace('/library/artists');
      await tester.pumpAndSettle();
      expect(find.text('Listed Artist 0'), findsOneWidget);
      expect(input.reads, firstReads);

      final replacement = _CountedArtists(artists(101));
      app.update(() => app.library.artists = replacement);
      await tester.pumpAndSettle();
      expect(replacement.reads, greaterThan(0));
    },
  );

  testWidgets(
    'track artist sorting and layout are independent of album artists',
    (tester) async {
      tester.view.physicalSize = const Size(860, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final app = _LibraryApp()..library.artists = artists(2);
      addTearDown(app.dispose);
      app.library.trackArtists = const [
        LibraryArtist(
          name: 'Banda do Zeca',
          cover: '',
          route: '/artist/@local/zeca',
          weight: 7,
          albumCount: 1,
        ),
        LibraryArtist(
          name: 'Ana e o Conjunto de Música Brasileira',
          cover: '',
          route: '/artist/@local/ana',
          weight: 2,
          albumCount: 2,
        ),
      ];
      const ana = 'Ana e o Conjunto de Música Brasileira';
      const zeca = 'Banda do Zeca';
      double y(String name) => tester.getTopLeft(find.text(name)).dy;

      app.open('/library/track-artists');
      await tester.pumpWidget(appFor(app, locale: const Locale('pt')));
      await tester.pumpAndSettle();
      expect(y(ana), lessThan(y(zeca)));

      await tester.tap(find.text('Artista A-Z').hitTestable());
      await tester.pumpAndSettle();
      await tester.tap(find.text('Mais músicas').hitTestable());
      await tester.pumpAndSettle();
      expect(y(zeca), lessThan(y(ana)));

      await tester.tap(find.text('Grade').hitTestable());
      await tester.pumpAndSettle();
      expect(find.byType(GridView), findsOneWidget);
      expect(
        tester.renderObject<RenderParagraph>(find.text(ana)).didExceedMaxLines,
        isFalse,
      );
      expect(tester.takeException(), isNull);

      app.replace('/library/artists');
      await tester.pumpAndSettle();
      expect(find.byType(GridView), findsNothing);
      expect(app.albumArtistSort, AlbumArtistSort.nameAscending);

      app.replace('/library/track-artists');
      await tester.pumpAndSettle();
      expect(find.byType(GridView), findsOneWidget);
      expect(find.text('Mais músicas').hitTestable(), findsOneWidget);
      await tester.tap(find.text(ana).hitTestable());
      expect(app.path, '/artist/@local/ana');

      app.setArtistSort(AlbumArtistSort.nameAscending, trackArtists: true);
      app.setArtistGrid(false, trackArtists: true);
      await tester.pumpAndSettle();
    },
  );

  testWidgets('empty artist list keeps the empty state', (tester) async {
    await pumpArtists(tester, const []);

    expect(find.text('No artists yet'), findsOneWidget);
    expect(find.text('Go to Search'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('artists still loading keeps the loading notice', (tester) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final app = _LibraryApp();
    addTearDown(app.dispose);
    app.library.loading.add('artists');

    await tester.pumpWidget(
      appFor(
        app,
        locale: const Locale('en'),
        child: const LibraryPage(tab: 'artists'),
      ),
    );
    await tester.pump();

    expect(find.text('Loading…'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
