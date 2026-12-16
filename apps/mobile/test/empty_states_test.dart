import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:easy_localization/src/localization.dart';
import 'package:easy_localization/src/translations.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:form_mobile/app/connection_cubit.dart';
import 'package:form_mobile/app/form_theme.dart';
import 'package:form_mobile/features/feed/composer_cubit.dart';
import 'package:form_mobile/features/feed/create_look_page.dart';
import 'package:form_mobile/features/feed/feed_cubit.dart';
import 'package:form_mobile/features/feed/feed_page.dart';
import 'package:form_mobile/features/feed/look_composer_page.dart';
import 'package:form_mobile/features/feed/look_forecast.dart';
import 'package:form_mobile/features/intake/intake_bloc.dart';
import 'package:form_mobile/features/intake/intake_page.dart';
import 'package:form_mobile/features/settings/credits_cubit.dart';
import 'package:form_mobile/features/settings/quality_cubit.dart';
import 'package:form_mobile/features/wardrobe/wardrobe_cubit.dart';
import 'package:form_mobile/features/wardrobe/wardrobe_filter.dart';
import 'package:form_mobile/features/wardrobe/wardrobe_page.dart';
import 'package:form_mobile/models/look_weather.dart';
import 'package:form_mobile/models/wardrobe.dart';
import 'package:form_mobile/repository/credits_repository.dart';
import 'package:form_mobile/repository/look_repository.dart';
import 'package:form_mobile/repository/media_repository.dart';
import 'package:form_mobile/repository/wardrobe_repository.dart';
import 'package:form_mobile/repository/weather_repository.dart';
import 'package:form_mobile/services/form_api.dart';
import 'package:form_mobile/widgets/form_components.dart';
import 'package:geolocator/geolocator.dart';
import 'package:go_router/go_router.dart';

import 'support/wardrobe_fixtures.dart';

class _Localization extends LocalizationsDelegate<Localization> {
  const _Localization();

  @override
  bool isSupported(Locale locale) => locale.languageCode == 'de';

  @override
  Future<Localization> load(Locale locale) {
    Localization.load(
      locale,
      translations: Translations(
        jsonDecode(File('assets/translations/de.json').readAsStringSync())
            as Map<String, dynamic>,
      ),
    );
    return SynchronousFuture(Localization.instance);
  }

  @override
  bool shouldReload(_Localization old) => false;
}

class _Wardrobe extends Cubit<WardrobeState> implements WardrobeCubit {
  _Wardrobe(super.initialState);
  int refreshes = 0;

  @override
  Future<void> refresh() async {
    refreshes++;
  }

  void show(WardrobeState next) => emit(next);

  @override
  void filter(WardrobeFilter filter) =>
      emit(WardrobeState(items: state.items, filter: filter, stale: false));

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Intake extends Cubit<IntakeState> implements IntakeBloc {
  _Intake() : super(const IntakeState());

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Media implements MediaRepository {
  @override
  Future<File?> load(
    String identity, {
    String? previewPath,
    bool online = true,
  }) async => null;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Feed extends Cubit<FeedState> implements FeedCubit {
  _Feed(super.initialState);
  int refreshes = 0;

  @override
  Future<void> refresh() async {
    refreshes++;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Connection extends Cubit<ConnectionStatus> implements ConnectionCubit {
  _Connection() : super(ConnectionStatus.ready);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Quality extends Cubit<QualityPreferences> implements QualityCubit {
  _Quality() : super(const QualityPreferences(feed: 'low', wardrobe: 'low'));

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Credits extends Cubit<Credits?> implements CreditsCubit {
  _Credits() : super(null);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Location extends GeolocatorPlatform {
  LocationPermission permission = LocationPermission.denied;
  LocationPermission answer = LocationPermission.whileInUse;
  bool enabled = true;
  int requests = 0;
  int reads = 0;

  @override
  Future<bool> isLocationServiceEnabled() async => enabled;

  @override
  Future<LocationPermission> checkPermission() async => permission;

  @override
  Future<LocationPermission> requestPermission() async {
    requests++;
    return permission = answer;
  }

  @override
  Future<Position> getCurrentPosition({
    LocationSettings? locationSettings,
  }) async {
    reads++;
    return Position(
      latitude: 49.24317,
      longitude: 6.97572,
      accuracy: 1000,
      timestamp: DateTime(2026),
      altitude: 0,
      altitudeAccuracy: 0,
      heading: 0,
      headingAccuracy: 0,
      speed: 0,
      speedAccuracy: 0,
    );
  }
}

class _Weather implements WeatherRepository {
  _Weather({this.offline = false, this.pending});
  final Completer<List<ForecastDay>>? pending;
  final names = Completer<List<WeatherCity>>();
  WeatherCity? saved = const WeatherCity('Berlin', 52, 13);
  WeatherCity? forecastCity;

  @override
  Future<void> save(WeatherCity? city) async => saved = city;

  @override
  Future<List<WeatherCity>> search(String query, String language) async {
    if (query == '66113') {
      return const [
        WeatherCity(
          'Saarbrücken',
          49,
          7,
          region: 'Saarland',
          country: 'Deutschland',
          postcode: '66113',
        ),
      ];
    }
    return names.future;
  }

  final bool offline;

  @override
  Future<WeatherCity?> city() async => saved;

  @override
  Future<List<ForecastDay>> forecast(WeatherCity city) async {
    forecastCity = city;
    if (offline) throw const SocketException('offline');
    if (pending != null) return pending!.future;
    return const [
      ForecastDay(low: -3, high: 2, code: 71, uv: 1),
      ForecastDay(low: 15, high: 27, code: 61, uv: 7),
    ];
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Looks implements LookRepository {
  final proposalBodies = <Map<String, dynamic>>[];

  @override
  Future<List<String>> tryOnBases() async => [];

  @override
  Future<void> propose(
    Map<String, dynamic> body, {
    int count = 3,
    bool append = false,
    List<String> excludedItemIds = const [],
    List<String> discardLookIds = const [],
  }) async {
    proposalBodies.add(body);
    throw const FormApiException(ApiFailure.unavailable);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

CachedItem _piece({
  String id = 'wardrobe-item-0001',
  String state = 'owning',
  String category = 'top',
  bool ready = true,
  String status = 'ready',
}) {
  final json = itemJson(id: id, state: state);
  (json['metadata'] as Map<String, dynamic>)['category'] = category;
  json['status'] = status;
  if (!ready) json['currentShelfImageVersionId'] = null;
  return CachedItem(WardrobeItem.fromJson(json), null);
}

const _delegates = <LocalizationsDelegate<dynamic>>[
  _Localization(),
  GlobalMaterialLocalizations.delegate,
  GlobalWidgetsLocalizations.delegate,
  GlobalCupertinoLocalizations.delegate,
];

void main() {
  Future<void> wardrobe(
    WidgetTester tester, {
    WardrobeFilter filter = const WardrobeFilter(),
    bool archived = false,
    bool loading = false,
    GoRouter? router,
  }) async {
    tester.view.physicalSize = const Size(402, 874);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final cubit = _Wardrobe(
      WardrobeState(
        items: loading ? null : [],
        filter: filter,
        loading: loading,
        stale: false,
      ),
    );
    final intake = _Intake();
    addTearDown(cubit.close);
    addTearDown(intake.close);
    await tester.pumpWidget(
      MultiBlocProvider(
        providers: [
          BlocProvider<WardrobeCubit>.value(value: cubit),
          BlocProvider<IntakeBloc>.value(value: intake),
        ],
        child: router != null
            ? MaterialApp.router(
                routerConfig: router,
                theme: formTheme(),
                locale: const Locale('de'),
                localizationsDelegates: _delegates,
                supportedLocales: const [Locale('de')],
              )
            : MaterialApp(
                theme: formTheme(),
                locale: const Locale('de'),
                localizationsDelegates: _delegates,
                supportedLocales: const [Locale('de')],
                home: WardrobePage(archived: archived),
              ),
      ),
    );
    await tester.pumpAndSettle();
  }

  for (final (scope, title, action) in [
    (
      'all',
      'Dein Schrank wartet auf sein erstes Stück.',
      'Erste Stücke hinzufügen',
    ),
    ('owning', 'Was trägst du am liebsten?', 'Erste Stücke hinzufügen'),
    ('wanting', 'Was fehlt dir noch?', 'Wunschstück hinzufügen'),
  ]) {
    testWidgets('$scope invites adding and hides finding tools', (
      tester,
    ) async {
      await wardrobe(tester, filter: WardrobeFilter(state: scope));
      expect(find.text(title), findsOneWidget);
      expect(find.text(action), findsOneWidget);
      expect(find.byType(FilledButton), findsOneWidget);
      expect(find.byType(TextField), findsNothing);
      expect(find.byType(FormAddButton), findsNothing);
      expect(find.text('Keine passenden Stücke.'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('wishlist invitation passes a validated intake preference', (
    tester,
  ) async {
    final router = GoRouter(
      initialLocation: '/wardrobe',
      routes: [
        GoRoute(path: '/wardrobe', builder: (_, _) => const WardrobePage()),
        GoRoute(
          path: '/wardrobe/intake',
          builder: (_, state) => Scaffold(
            body: Text(
              IntakePage(
                ownership: state.uri.queryParameters['state'],
              ).ownership,
            ),
          ),
        ),
      ],
    );
    addTearDown(router.dispose);
    await wardrobe(
      tester,
      filter: const WardrobeFilter(state: 'wanting'),
      router: router,
    );
    await tester.tap(find.text('Wunschstück hinzufügen'));
    await tester.pumpAndSettle();
    expect(find.text('wanting'), findsOneWidget);
    expect(const IntakePage(ownership: 'archived').ownership, 'owning');
  });

  testWidgets('real filters offer reset and preserve collection', (
    tester,
  ) async {
    await wardrobe(
      tester,
      filter: const WardrobeFilter(state: 'wanting', query: 'coat'),
    );
    expect(find.text('Keine passenden Stücke.'), findsOneWidget);
    await tester.tap(find.text('Filter zurücksetzen'));
    await tester.pumpAndSettle();
    expect(find.text('Was fehlt dir noch?'), findsOneWidget);
  });

  testWidgets('archive explains restoration with a back header and no tools', (
    tester,
  ) async {
    await wardrobe(tester, archived: true);
    expect(find.byType(FormPageHeader), findsOneWidget);
    expect(find.text('Hier ist es aufgeräumt.'), findsOneWidget);
    expect(find.textContaining('jederzeit zurückholen'), findsOneWidget);
    expect(find.byType(TextField), findsNothing);
    expect(find.textContaining('0 von 0'), findsNothing);
    expect(find.byType(FilledButton), findsNothing);
  });

  testWidgets('initial wardrobe loading shows skeletons', (tester) async {
    await wardrobe(tester, loading: true);
    expect(find.byType(FormPieceSkeletons), findsOneWidget);
    expect(find.byType(FormEmptyState), findsNothing);
  });

  Future<(_Wardrobe, _Feed)> lookSurface(
    WidgetTester tester,
    Widget page,
    List<CachedItem> items, {
    bool feedLoading = false,
    WardrobeState? wardrobeState,
    FeedState? feedState,
    _Looks? lookRepository,
    WeatherRepository? weather,
    bool disableAnimations = true,
  }) async {
    tester.view.physicalSize = const Size(402, 874);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final cubit = _Wardrobe(
      wardrobeState ?? WardrobeState(items: items, stale: false),
    );
    final feed = _Feed(
      feedState ?? FeedState(looks: feedLoading ? null : [], stale: false),
    );
    final connection = _Connection();
    final quality = _Quality();
    final credits = _Credits();
    addTearDown(quality.close);
    addTearDown(credits.close);
    addTearDown(cubit.close);
    addTearDown(feed.close);
    addTearDown(connection.close);
    await tester.pumpWidget(
      MultiRepositoryProvider(
        providers: [
          RepositoryProvider<MediaRepository>.value(value: _Media()),
          if (weather != null)
            RepositoryProvider<WeatherRepository>.value(value: weather),
          RepositoryProvider<LookRepository>.value(
            value: lookRepository ?? _Looks(),
          ),
        ],
        child: MultiBlocProvider(
          providers: [
            BlocProvider<WardrobeCubit>.value(value: cubit),
            BlocProvider<FeedCubit>.value(value: feed),
            BlocProvider<ConnectionCubit>.value(value: connection),
            BlocProvider<QualityCubit>.value(value: quality),
            BlocProvider<CreditsCubit>.value(value: credits),
          ],
          child: MaterialApp(
            theme: formTheme(),
            locale: const Locale('de'),
            supportedLocales: const [Locale('de')],
            localizationsDelegates: _delegates,
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(disableAnimations: disableAnimations),
              child: child!,
            ),
            home: Scaffold(body: page),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return (cubit, feed);
  }

  for (final state in ['owning', 'wanting']) {
    testWidgets('$state without a core guides selection before proposals', (
      tester,
    ) async {
      await lookSurface(tester, const CreateLookPage(), [_piece(state: state)]);
      final button = tester.widget<FilledButton>(
        find.widgetWithText(FilledButton, 'Vorschläge zeigen'),
      );
      expect(button.onPressed, isNull);
      expect(find.textContaining('Wähle ein Stück aus.'), findsOneWidget);
      expect(find.text('Stück hinzufügen'), findsOneWidget);
      // A selected wishlist piece also bypasses the automatic-core rule.
      await tester.tap(find.bySemanticsLabel('Linen shirt'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Wähle ein Stück aus.'), findsNothing);
      expect(
        tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
        isNotNull,
      );
      expect(tester.takeException(), isNull);
    });
  }

  for (final state in ['owning', 'wanting']) {
    testWidgets(
      'composer guides $state without a core and permits explicit categories',
      (tester) async {
        await lookSurface(tester, const LookComposerPage(), [
          _piece(state: state),
        ]);
        expect(
          tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
          isNull,
        );
        expect(find.textContaining('Wähle ein Stück aus.'), findsOneWidget);
        expect(find.text('Stück hinzufügen'), findsOneWidget);
        final context = tester.element(find.text('Stück hinzufügen'));
        final composer = context.read<ComposerCubit>()..toggleCategory('top');
        await tester.pumpAndSettle();
        expect(
          tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
          isNotNull,
        );
        expect(find.textContaining('Wähle ein Stück aus.'), findsNothing);
        composer.toggleCategory('dress');
        await tester.pumpAndSettle();
        expect(
          tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
          isNull,
        );
        expect(
          find.textContaining('Für eine gewählte Kategorie'),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'pending preselection shows preparation despite another ready piece',
    (tester) async {
      final looks = _Looks();
      await lookSurface(tester, const CreateLookPage(itemIds: ['pending']), [
        _piece(id: 'ready', category: 'dress'),
        _piece(id: 'pending', ready: false, status: 'generating'),
      ], lookRepository: looks);
      expect(
        find.text('Deine Stücke bekommen ihren Auftritt.'),
        findsOneWidget,
      );
      expect(find.text('Vorschläge zeigen'), findsNothing);
      expect(looks.proposalBodies, isEmpty);
    },
  );

  testWidgets('switching days keeps anchors and applies the new forecast', (
    tester,
  ) async {
    final looks = _Looks();
    await lookSurface(
      tester,
      const CreateLookPage(),
      [_piece(category: 'dress')],
      lookRepository: looks,
      weather: _Weather(),
    );
    expect(find.textContaining('Schnee'), findsOneWidget);
    await tester.tap(find.bySemanticsLabel('Linen shirt'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Ohne Wetter'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Schnee'), findsNothing);
    await tester.tap(find.text('Morgen'));
    await tester.pumpAndSettle();
    expect(find.textContaining('UV-Index 7'), findsOneWidget);
    expect(find.textContaining('Regenjacke'), findsOneWidget);
    await tester.tap(find.text('Darum herum kombinieren'));
    await tester.pumpAndSettle();
    final body = looks.proposalBodies.single;
    expect(body['exactItemIds'], ['wardrobe-item-0001']);
    expect((body['weather'] as LookWeather).sun, isTrue);
  });

  testWidgets(
    'weather off keeps the city and anchors even after a late forecast',
    (tester) async {
      final pending = Completer<List<ForecastDay>>();
      final weather = _Weather(pending: pending);
      final looks = _Looks();
      await lookSurface(
        tester,
        const CreateLookPage(),
        [_piece(category: 'dress')],
        lookRepository: looks,
        weather: weather,
      );
      await tester.tap(find.bySemanticsLabel('Linen shirt'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Ohne Wetter'));
      await tester.pumpAndSettle();
      pending.complete(await _Weather().forecast(weather.saved!));
      await tester.pumpAndSettle();
      expect(find.text('Freie Wahl'), findsOneWidget);
      expect(weather.saved?.name, 'Berlin');
      await tester.tap(find.text('Darum herum kombinieren'));
      await tester.pumpAndSettle();
      final body = looks.proposalBodies.single;
      expect(body['exactItemIds'], ['wardrobe-item-0001']);
      expect(body.containsKey('weather'), isFalse);
    },
  );

  testWidgets('postcode replaces a pending city search without submitting', (
    tester,
  ) async {
    final weather = _Weather();
    await lookSurface(tester, const CreateLookPage(), [
      _piece(category: 'dress'),
    ], weather: weather);
    await tester.tap(find.text('Berlin'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'London');
    await tester.pump(const Duration(milliseconds: 350));
    await tester.enterText(find.byType(TextField), '66113');
    await tester.pumpAndSettle();
    weather.names.complete([const WeatherCity('London', 51, 0)]);
    await tester.pumpAndSettle();
    expect(find.text('London'), findsNothing);
    expect(find.text('66113 · Saarland · Deutschland'), findsOneWidget);
    await tester.tap(find.text('Saarbrücken'));
    await tester.pumpAndSettle();
    expect(weather.saved?.name, 'Saarbrücken');
    expect(find.text('Saarbrücken'), findsOneWidget);
  });

  Future<(_Weather, _Location)> openLocation(WidgetTester tester) async {
    final original = GeolocatorPlatform.instance;
    final location = _Location();
    GeolocatorPlatform.instance = location;
    addTearDown(() => GeolocatorPlatform.instance = original);
    final weather = _Weather();
    await lookSurface(
      tester,
      LookForecast(repository: weather, onChange: (_) {}),
      [],
    );
    await tester.tap(find.text('Berlin'));
    await tester.pumpAndSettle();
    return (weather, location);
  }

  testWidgets(
    'declining FORM leaves manual search and never requests location',
    (tester) async {
      final (weather, location) = await openLocation(tester);
      await tester.tap(find.text('Aktuellen Standort verwenden'));
      await tester.pumpAndSettle();
      expect(find.text('Wetter an deinem Standort?'), findsOneWidget);
      expect(location.requests, 0);
      await tester.tap(find.text('Nicht jetzt'));
      await tester.pumpAndSettle();
      expect(location.requests, 0);
      expect(location.reads, 0);
      expect(weather.saved?.name, 'Berlin');
      await tester.enterText(find.byType(TextField), '66113');
      await tester.pumpAndSettle();
      expect(find.text('Saarbrücken'), findsOneWidget);
    },
  );

  testWidgets('opt-in requests one rounded fix and keeps the saved city', (
    tester,
  ) async {
    final (weather, location) = await openLocation(tester);
    await tester.tap(find.text('Aktuellen Standort verwenden'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Weiter'));
    await tester.pumpAndSettle();
    expect(location.requests, 1);
    expect(location.reads, 1);
    expect(weather.forecastCity?.latitude, 49.24);
    expect(weather.forecastCity?.longitude, 6.98);
    expect(weather.saved?.name, 'Berlin');
    await tester.tap(find.text('Aktueller Standort'));
    await tester.pumpAndSettle();
    final stop = find.text('Standort nicht mehr verwenden');
    expect(
      tester.getTopLeft(stop).dx,
      tester.getTopLeft(find.text('Standort aktualisieren')).dx,
    );
    await tester.tap(stop);
    await tester.pumpAndSettle();
    expect(weather.forecastCity?.name, 'Berlin');
    expect(location.reads, 1);
  });

  testWidgets('existing permission goes straight to a one-time forecast', (
    tester,
  ) async {
    final (_, location) = await openLocation(tester);
    location.permission = LocationPermission.whileInUse;
    expect(location.reads, 0);
    await tester.tap(find.text('Aktuellen Standort verwenden'));
    await tester.pumpAndSettle();
    expect(location.requests, 0);
    expect(location.reads, 1);
    expect(find.text('Aktueller Standort'), findsOneWidget);
  });

  testWidgets('denied or disabled location leaves manual alternatives', (
    tester,
  ) async {
    final (weather, location) = await openLocation(tester);
    location.answer = LocationPermission.deniedForever;
    await tester.tap(find.text('Aktuellen Standort verwenden'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Weiter'));
    await tester.pumpAndSettle();
    expect(find.text('Einstellungen öffnen'), findsOneWidget);
    await tester.tap(find.text('Aktuellen Standort verwenden'));
    await tester.pumpAndSettle();
    expect(location.requests, 1);
    location.enabled = false;
    await tester.tap(find.text('Aktuellen Standort verwenden'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Ortungsdienste'), findsOneWidget);
    expect(location.reads, 0);
    expect(weather.saved?.name, 'Berlin');
    expect(find.byType(TextField), findsOneWidget);
  });

  testWidgets('forecast captions never double up or move the tabs mid-switch', (
    tester,
  ) async {
    await lookSurface(
      tester,
      LookForecast(repository: _Weather(), onChange: (_) {}),
      [],
      disableAnimations: false,
    );
    final tab = find.text('Morgen');
    final origin = tester.getCenter(tab);
    await tester.tap(tab);
    await tester.pump();
    for (var frame = 0; frame < 16; frame++) {
      await tester.pump(const Duration(milliseconds: 16));
      final captions = tester.widgetList<FadeTransition>(
        find.byWidgetPredicate(
          (widget) => widget is FadeTransition && widget.child is IndexedStack,
        ),
      );
      expect(captions, isNotEmpty);
      expect(
        captions.where((fade) => fade.opacity.value > 0).length,
        lessThanOrEqualTo(1),
      );
      expect(tester.getCenter(tab), origin);
    }
    await tester.pumpAndSettle();
    expect(find.text('Regen'), findsOneWidget);
    expect(tester.getCenter(tab), origin);
    await tester.tap(find.text('Ohne Wetter'));
    await tester.pump(const Duration(milliseconds: 70));
    await tester.tap(find.text('Heute'));
    await tester.pumpAndSettle();
    expect(find.text('Schnee'), findsOneWidget);
    expect(tester.getCenter(tab), origin);
  });

  testWidgets('weather failure keeps one-tap suggestions available', (
    tester,
  ) async {
    final looks = _Looks();
    await lookSurface(
      tester,
      const CreateLookPage(),
      [_piece(category: 'dress')],
      lookRepository: looks,
      weather: _Weather(offline: true),
    );
    expect(find.textContaining('Jahreszeit'), findsOneWidget);
    await tester.tap(find.text('Vorschläge zeigen'));
    await tester.pumpAndSettle();
    expect(looks.proposalBodies.single['weather'], isA<LookWeather>());
  });

  testWidgets('unavailable deep-link selections are dropped before proposing', (
    tester,
  ) async {
    final looks = _Looks();
    await lookSurface(
      tester,
      const CreateLookPage(itemIds: ['archived', 'deleted']),
      [
        _piece(id: 'ready', category: 'dress'),
        _piece(id: 'archived', state: 'archived'),
      ],
      lookRepository: looks,
    );
    await tester.tap(find.text('Vorschläge zeigen'));
    await tester.pumpAndSettle();
    expect(looks.proposalBodies.single['exactItemIds'], isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a selection that loses eligibility cannot bypass the guard', (
    tester,
  ) async {
    final looks = _Looks();
    final (wardrobe, _) = await lookSurface(
      tester,
      const CreateLookPage(itemIds: ['top']),
      [
        _piece(id: 'top'),
      ],
      lookRepository: looks,
    );
    wardrobe.show(WardrobeState(items: [_piece(id: 'other')]));
    await tester.pumpAndSettle();
    expect(
      tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
      isNull,
    );
    expect(find.textContaining('Wähle ein Stück aus.'), findsOneWidget);
    expect(looks.proposalBodies, isEmpty);
  });

  for (final (name, wardrobeState, feedState) in [
    (
      'failed wardrobe',
      const WardrobeState(failure: ApiFailure.unavailable),
      const FeedState(looks: [], stale: false),
    ),
    (
      'offline without a snapshot',
      const WardrobeState(),
      const FeedState(looks: [], online: false),
    ),
  ]) {
    testWidgets(
      'Looks with $name shows unavailable and refresh retries both loads',
      (tester) async {
        final (wardrobe, feed) = await lookSurface(
          tester,
          const FeedPage(),
          [],
          wardrobeState: wardrobeState,
          feedState: feedState,
        );
        expect(find.text('Server nicht erreichbar'), findsOneWidget);
        expect(find.text('Erste Stücke hinzufügen'), findsNothing);
        expect(find.byType(FormEmptyState), findsNothing);
        expect(find.bySemanticsLabel('Looks werden geladen'), findsNothing);
        final refresh = tester.widget<CupertinoSliverRefreshControl>(
          find.byType(CupertinoSliverRefreshControl, skipOffstage: false),
        );
        await refresh.onRefresh!();
        expect(wardrobe.refreshes, 1);
        expect(feed.refreshes, 1);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('Looks waits for the first online wardrobe load', (tester) async {
    await lookSurface(
      tester,
      const FeedPage(),
      [],
      wardrobeState: const WardrobeState(loading: true),
    );
    expect(find.byType(FormEmptyState), findsNothing);
    expect(find.byType(FormNotice), findsNothing);
    expect(find.bySemanticsLabel('Looks werden geladen'), findsOneWidget);
  });

  testWidgets('an owned dress permits proposals without selecting a piece', (
    tester,
  ) async {
    await lookSurface(tester, const CreateLookPage(), [
      _piece(category: 'dress'),
    ]);
    expect(
      tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
      isNotNull,
    );
    expect(find.textContaining('Wähle ein Stück aus.'), findsNothing);
  });

  for (final (name, page) in <(String, Widget)>[
    ('create', const CreateLookPage()),
    ('composer', const LookComposerPage()),
    ('looks', const FeedPage()),
  ]) {
    for (final status in ['generating', 'failed']) {
      testWidgets(
        '$name with $status catalog images offers preparation, not intake',
        (tester) async {
          await lookSurface(tester, page, [
            _piece(ready: false, status: status),
          ]);
          expect(
            find.text('Deine Stücke bekommen ihren Auftritt.'),
            findsOneWidget,
          );
          expect(find.text('Zum Schrank'), findsOneWidget);
          expect(find.text('Erste Stücke hinzufügen'), findsNothing);
          expect(find.byType(FormAddButton), findsNothing);
          expect(tester.takeException(), isNull);
        },
      );
    }
  }

  testWidgets('empty Looks hides the header add button', (tester) async {
    await lookSurface(tester, const FeedPage(), []);
    expect(find.byType(FormAddButton), findsNothing);
    expect(find.text('Erste Stücke hinzufügen'), findsOneWidget);
  });

  testWidgets('loading Looks hides the header add button', (tester) async {
    await lookSurface(tester, const FeedPage(), [], feedLoading: true);
    expect(find.byType(FormAddButton), findsNothing);
    expect(find.byType(FormEmptyState), findsNothing);
  });

  testWidgets(
    'create look without owned pieces offers intake before any proposal',
    (tester) async {
      tester.view.physicalSize = const Size(402, 874);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final cubit = _Wardrobe(const WardrobeState(items: [], stale: false));
      addTearDown(cubit.close);
      final router = GoRouter(
        initialLocation: '/feed/create',
        routes: [
          GoRoute(
            path: '/feed/create',
            builder: (_, _) => const CreateLookPage(),
          ),
          GoRoute(
            path: '/wardrobe/intake',
            builder: (_, _) => const Scaffold(body: Text('Intake reached')),
          ),
        ],
      );
      addTearDown(router.dispose);
      // No LookRepository is supplied. The empty branch cannot make proposals.
      await tester.pumpWidget(
        BlocProvider<WardrobeCubit>.value(
          value: cubit,
          child: MaterialApp.router(
            routerConfig: router,
            theme: formTheme(),
            locale: const Locale('de'),
            supportedLocales: const [Locale('de')],
            localizationsDelegates: _delegates,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Deine Stücke. Neue Ideen.'), findsOneWidget);
      expect(find.text('Vorschläge zeigen'), findsNothing);
      await tester.tap(find.text('Erste Stücke hinzufügen'));
      await tester.pumpAndSettle();
      expect(find.text('Intake reached'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
