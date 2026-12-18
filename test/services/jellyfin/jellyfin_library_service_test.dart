import 'dart:async';
import 'dart:convert';

import 'package:file/file.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:jellyfin_media_management_tool/services/jellyfin/jellyfin_auth_service.dart';
import 'package:jellyfin_media_management_tool/services/jellyfin/jellyfin_library_service.dart';

import '../../helpers/fs.dart';

void main() {
  late FileSystem fs;
  late Directory tempDir;

  setUp(() {
    fs = newMemoryFs();
    tempDir = fs.directory('/jf_lib_test')..createSync(recursive: true);
  });

  test('loads home rails, paginated grid, search, details, and toggles watched state', () async {
    var playedRequests = 0;

    final mock = MockClient((req) async {
      final path = req.url.path;
      if (path == '/System/Info/Public') {
        return http.Response(
          jsonEncode({'Id': 's1', 'ServerName': 'NAS', 'Version': '10.10.3'}),
          200,
        );
      }
      if (path == '/QuickConnect/Enabled') return http.Response('false', 200);
      if (path == '/Users/AuthenticateByName') {
        return http.Response(
          jsonEncode({
            'AccessToken': 'tok',
            'ServerId': 's1',
            'User': {'Id': 'u1', 'Name': 'reine'},
          }),
          200,
        );
      }
      if (path == '/Users/u1/Views') {
        return http.Response(
          jsonEncode({
            'Items': [
              {'Id': 'v-movies', 'Name': 'Movies', 'CollectionType': 'movies'},
              {
                'Id': 'v-shows',
                'Name': 'TV Shows',
                'CollectionType': 'tvshows',
              },
            ],
          }),
          200,
        );
      }
      if (path == '/Users/u1/Items/Resume') {
        return http.Response(
          jsonEncode({
            'Items': [
              {
                'Id': 'm1',
                'Name': 'Dune',
                'Type': 'Movie',
                'PartCount': 2,
                'ImageTags': {'Primary': 'p1'},
                'BackdropImageTags': ['b1'],
                'UserData': {'PlaybackPositionTicks': 50000000},
              },
            ],
            'TotalRecordCount': 1,
          }),
          200,
        );
      }
      if (path == '/Shows/NextUp') {
        return http.Response(
          jsonEncode({'Items': [], 'TotalRecordCount': 0}),
          200,
        );
      }
      if (path == '/Users/u1/Items/Latest') {
        return http.Response(
          jsonEncode([
            {
              'Id': 'm1',
              'Name': 'Dune',
              'Type': 'Movie',
              'PartCount': 2,
              'ImageTags': {'Primary': 'p1'},
            },
          ]),
          200,
        );
      }
      if (path == '/Genres') {
        return http.Response(
          jsonEncode({
            'Items': [
              {'Id': 'g1', 'Name': 'Sci-Fi'},
            ],
            'TotalRecordCount': 1,
          }),
          200,
        );
      }
      if (path == '/Users/u1/Items') {
        final start = int.parse(req.url.queryParameters['StartIndex'] ?? '0');
        final search = req.url.queryParameters['SearchTerm'];
        if (search != null) {
          return http.Response(
            jsonEncode({
              'Items': [
                {'Id': 'm-search', 'Name': 'Blade Runner', 'Type': 'Movie'},
              ],
              'TotalRecordCount': 1,
              'StartIndex': 0,
            }),
            200,
          );
        }
        return http.Response(
          jsonEncode({
            'Items': [
              {'Id': 'm-$start', 'Name': 'Item $start', 'Type': 'Movie'},
            ],
            'TotalRecordCount': 2,
            'StartIndex': start,
          }),
          200,
        );
      }
      if (path == '/Users/u1/Items/m1') {
        return http.Response(
          jsonEncode({
            'Id': 'm1',
            'Name': 'Dune',
            'Type': 'Movie',
            'PartCount': 2,
          }),
          200,
        );
      }
      if (path == '/Videos/m1/AdditionalParts') {
        return http.Response(
          jsonEncode({
            'Items': [
              {'Id': 'm1-p2', 'Name': 'Dune - Part 2', 'Type': 'Movie'},
            ],
            'TotalRecordCount': 1,
          }),
          200,
        );
      }
      if (path == '/Users/u1/Items/m1/SpecialFeatures') {
        return http.Response(jsonEncode([]), 200);
      }
      if (path == '/Items/m1/Similar') {
        return http.Response(
          jsonEncode({'Items': [], 'TotalRecordCount': 0}),
          200,
        );
      }
      if (path == '/Users/u1/PlayedItems/m1') {
        playedRequests++;
        return http.Response(jsonEncode({}), 200);
      }
      return http.Response('Not found', 404);
    });

    final auth = JellyfinAuthService(
      httpClient: mock,
      fileSystem: fs,
      storageDirProvider: () async => tempDir,
    );
    addTearDown(auth.dispose);
    await auth.init();
    final lib = JellyfinLibraryService(auth: auth);
    addTearDown(lib.dispose);

    final probe = await auth.probeServer('http://localhost:8096');
    await auth.loginWithPassword(
      probe: probe,
      username: 'reine',
      password: 'pw',
    );

    await lib.loadHome();
    expect(lib.views.length, 2);
    expect(lib.resumeItems.single.id, 'm1');
    expect(lib.heroItems.single.id, 'm1');

    await lib.openView('v-movies');
    expect(lib.gridItems.length, 1);
    expect(lib.hasMoreGrid, isTrue);

    await lib.loadGrid(reset: false);
    expect(lib.gridItems.length, 2);
    expect(lib.hasMoreGrid, isFalse);

    final bundle = await lib.loadDetailBundle('m1');
    expect(bundle.orderedParts.map((p) => p.id), ['m1', 'm1-p2']);

    final updated = await lib.togglePlayed(lib.resumeItems.single);
    expect(updated.userData.played, isTrue);
    expect(lib.resumeItems.single.userData.played, isTrue);
    expect(playedRequests, 1);
  });

  test('loadDetailBundle loads TV seasons/episodes with UUID mismatch fallback, empty /Seasons fallback, and Episode entry point', () async {
    final mock = MockClient((req) async {
      final path = req.url.path;
      if (path == '/System/Info/Public') {
        return http.Response(
          jsonEncode({'Id': 's1', 'ServerName': 'NAS', 'Version': '10.10.3'}),
          200,
        );
      }
      if (path == '/QuickConnect/Enabled') return http.Response('false', 200);
      if (path == '/Users/AuthenticateByName') {
        return http.Response(
          jsonEncode({
            'AccessToken': 'tok',
            'ServerId': 's1',
            'User': {'Id': 'u1', 'Name': 'reine'},
          }),
          200,
        );
      }
      if (path == '/Users/u1/Items/ser-uuid') {
        return http.Response(
          jsonEncode({'Id': 'ser-uuid', 'Name': 'Show A', 'Type': 'Series'}),
          200,
        );
      }
      if (path == '/Shows/ser-uuid/Seasons') {
        return http.Response(
          jsonEncode({
            'Items': [
              {
                'Id': '1111-2222',
                'Name': 'Season 1',
                'Type': 'Season',
                'IndexNumber': 1,
              },
            ],
            'TotalRecordCount': 1,
          }),
          200,
        );
      }
      if (path == '/Shows/ser-uuid/Episodes') {
        return http.Response(
          jsonEncode({
            'Items': [
              {
                'Id': 'ep-a2',
                'Name': 'Second Ep',
                'Type': 'Episode',
                'SeriesId': 'ser-uuid',
                'SeasonId': '11112222',
                'ParentIndexNumber': 1,
                'IndexNumber': 2,
              },
              {
                'Id': 'ep-a1',
                'Name': 'First Ep',
                'Type': 'Episode',
                'SeriesId': 'ser-uuid',
                'SeasonId': '11112222',
                'ParentIndexNumber': 1,
                'IndexNumber': 1,
              },
            ],
            'TotalRecordCount': 2,
          }),
          200,
        );
      }
      if (path == '/Users/u1/Items/ep-a1') {
        return http.Response(
          jsonEncode({
            'Id': 'ep-a1',
            'Name': 'First Ep',
            'Type': 'Episode',
            'SeriesId': 'ser-uuid',
            'SeasonId': '11112222',
            'ParentIndexNumber': 1,
            'IndexNumber': 1,
          }),
          200,
        );
      }
      if (path == '/Users/u1/Items/ser-flat') {
        return http.Response(
          jsonEncode({'Id': 'ser-flat', 'Name': 'Flat Show', 'Type': 'Series'}),
          200,
        );
      }
      if (path == '/Shows/ser-flat/Seasons') {
        return http.Response(
          jsonEncode({'Items': [], 'TotalRecordCount': 0}),
          200,
        );
      }
      if (path == '/Users/u1/Items' &&
          req.url.queryParameters['ParentId'] == 'ser-flat' &&
          req.url.queryParameters['IncludeItemTypes'] == 'Season') {
        return http.Response(
          jsonEncode({'Items': [], 'TotalRecordCount': 0}),
          200,
        );
      }
      if (path == '/Shows/ser-flat/Episodes') {
        return http.Response(
          jsonEncode({
            'Items': [
              {
                'Id': 'ep-f1',
                'Name': 'Pilot',
                'Type': 'Episode',
                'SeriesId': 'ser-flat',
                'ParentIndexNumber': 1,
                'IndexNumber': 1,
              },
            ],
            'TotalRecordCount': 1,
          }),
          200,
        );
      }
      if (path.endsWith('/SpecialFeatures')) {
        return http.Response(jsonEncode([]), 200);
      }
      if (path.endsWith('/Similar')) {
        return http.Response(
          jsonEncode({'Items': [], 'TotalRecordCount': 0}),
          200,
        );
      }
      return http.Response('Not found', 404);
    });

    final auth = JellyfinAuthService(
      httpClient: mock,
      fileSystem: fs,
      storageDirProvider: () async => tempDir,
    );
    addTearDown(auth.dispose);
    await auth.init();
    final lib = JellyfinLibraryService(auth: auth);
    addTearDown(lib.dispose);

    final probe = await auth.probeServer('http://localhost:8096');
    await auth.loginWithPassword(
      probe: probe,
      username: 'reine',
      password: 'pw',
    );

    // 1. Series with hyphenated vs non-hyphenated SeasonId UUIDs sorts & groups under Season 1.
    final uuidBundle = await lib.loadDetailBundle('ser-uuid');
    expect(uuidBundle.seasons.single.id, '1111-2222');
    expect(uuidBundle.episodesBySeason['1111-2222']?.map((e) => e.id), [
      'ep-a1',
      'ep-a2',
    ]);

    // 2. Flat show with empty /Seasons synthesizes Season 1 from ParentIndexNumber.
    final flatBundle = await lib.loadDetailBundle('ser-flat');
    expect(flatBundle.seasons.single.indexNumber, 1);
    final syntheticId = flatBundle.seasons.single.id;
    expect(flatBundle.episodesBySeason[syntheticId]?.map((e) => e.id), [
      'ep-f1',
    ]);

    // 3. Opening an Episode entry loads parent series seasons & episodes cleanly.
    final epBundle = await lib.loadDetailBundle('ep-a1');
    expect(epBundle.seasons.single.id, '1111-2222');
    expect(epBundle.episodesBySeason['1111-2222']?.map((e) => e.id), [
      'ep-a1',
      'ep-a2',
    ]);
  });

  test('discards stale grid responses on view switch and ignores updates after dispose', () async {
    final firstViewStarted = Completer<void>();
    final firstViewRelease = Completer<void>();

    final mock = MockClient((req) async {
      final path = req.url.path;
      if (path == '/System/Info/Public') {
        return http.Response(
          jsonEncode({'Id': 's1', 'ServerName': 'NAS', 'Version': '10.10.3'}),
          200,
        );
      }
      if (path == '/QuickConnect/Enabled') return http.Response('false', 200);
      if (path == '/Users/AuthenticateByName') {
        return http.Response(
          jsonEncode({
            'AccessToken': 'tok',
            'ServerId': 's1',
            'User': {'Id': 'u1', 'Name': 'reine'},
          }),
          200,
        );
      }
      if (path == '/Genres') {
        return http.Response(
          jsonEncode({'Items': [], 'TotalRecordCount': 0}),
          200,
        );
      }
      if (path == '/Users/u1/Items') {
        final parent = req.url.queryParameters['ParentId'];
        if (parent == 'view-1') {
          if (!firstViewStarted.isCompleted) firstViewStarted.complete();
          await firstViewRelease.future;
          return http.Response(
            jsonEncode({
              'Items': [
                {'Id': 'stale-1', 'Name': 'Stale Item', 'Type': 'Movie'},
              ],
              'TotalRecordCount': 1,
              'StartIndex': 0,
            }),
            200,
          );
        }
        return http.Response(
          jsonEncode({
            'Items': [
              {'Id': 'fresh-2', 'Name': 'Fresh Item', 'Type': 'Movie'},
            ],
            'TotalRecordCount': 1,
            'StartIndex': 0,
          }),
          200,
        );
      }
      return http.Response('Not found', 404);
    });

    final auth = JellyfinAuthService(
      httpClient: mock,
      fileSystem: fs,
      storageDirProvider: () async => tempDir,
    );
    addTearDown(auth.dispose);
    await auth.init();
    final probe = await auth.probeServer('http://localhost:8096');
    await auth.loginWithPassword(
      probe: probe,
      username: 'reine',
      password: 'pw',
    );

    final lib = JellyfinLibraryService(auth: auth);
    final staleFuture = lib.openView('view-1');
    await firstViewStarted.future;

    await lib.openView('view-2');
    expect(lib.gridItems.single.id, 'fresh-2');

    firstViewRelease.complete();
    await staleFuture;
    expect(lib.gridItems.single.id, 'fresh-2');

    // Clearing search on Home cancels in-flight grid loads and clears loading flags.
    await lib.openHome();
    expect(lib.loadingGrid, isFalse);
    expect(lib.loadingMore, isFalse);

    lib.setSearchQuery('pending');
    lib.dispose();
    // Mutators after dispose must be no-ops.
    lib.setSearchQuery('after-dispose');
    lib.setViewMode(LibraryViewMode.list);
  });
}
