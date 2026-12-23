import 'dart:async';
import 'dart:io';

import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:form_mobile/app/app_config.dart';
import 'package:form_mobile/app/collection_counts_cubit.dart';
import 'package:form_mobile/app/connection_cubit.dart';
import 'package:form_mobile/app/safe_bloc_observer.dart';
import 'package:form_mobile/features/feed/feed_cubit.dart';
import 'package:form_mobile/features/feed/look_collections_cubit.dart';
import 'package:form_mobile/features/intake/intake_bloc.dart';
import 'package:form_mobile/features/settings/character/character_cubit.dart';
import 'package:form_mobile/features/settings/credits_cubit.dart';
import 'package:form_mobile/features/settings/language_cubit.dart';
import 'package:form_mobile/features/settings/quality_cubit.dart';
import 'package:form_mobile/features/wardrobe/wardrobe_cubit.dart';
import 'package:form_mobile/repository/account_cache_repository.dart';
import 'package:form_mobile/repository/auth_repository.dart';
import 'package:form_mobile/repository/character_draft_repository.dart';
import 'package:form_mobile/repository/character_sheet_repository.dart';
import 'package:form_mobile/repository/collection_counts_repository.dart';
import 'package:form_mobile/repository/credits_repository.dart';
import 'package:form_mobile/repository/intake_repository.dart';
import 'package:form_mobile/repository/look_collection_repository.dart';
import 'package:form_mobile/repository/look_repository.dart';
import 'package:form_mobile/repository/media_repository.dart';
import 'package:form_mobile/repository/personal_repository.dart';
import 'package:form_mobile/repository/preferences_repository.dart';
import 'package:form_mobile/repository/server_repository.dart';
import 'package:form_mobile/repository/store_repository.dart';
import 'package:form_mobile/repository/wardrobe_repository.dart';
import 'package:form_mobile/repository/weather_repository.dart';
import 'package:form_mobile/services/app_database.dart';
import 'package:form_mobile/services/form_api.dart';
import 'package:form_mobile/services/look_output_service.dart';
import 'package:form_mobile/services/photo_preparation.dart';
import 'package:form_mobile/services/session_store.dart';
import 'package:form_mobile/utils/initial_language.dart';
import 'package:image_picker/image_picker.dart';
import 'package:inspire_blur/inspire_blur.dart';
import 'package:path_provider/path_provider.dart';

/// [builder] learns whether the app should open with onboarding.
Future<void> bootstrap(
  FutureOr<Widget> Function({required bool onboarding}) builder,
) async {
  WidgetsFlutterBinding.ensureInitialized();
  // Loads the header blur shaders early so the first frame doesn't stutter.
  unawaited(Inspire.warmUp());
  Bloc.observer = SafeBlocObserver();
  await SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);
  await EasyLocalization.ensureInitialized();
  EasyLocalization.logger.enableLevels = [];

  final config = AppConfig.fromEnvironment();
  final database = AppDatabase.open();
  final preferences = PreferencesRepository(database);
  final savedLanguage = await preferences.language();
  final feedQuality = await preferences.feedQuality();
  final wardrobeQuality = await preferences.wardrobeQuality();
  final lookStyle = await preferences.lookStyle();
  final onboardingSeen = await preferences.onboardingSeen();
  final deviceLanguage =
      WidgetsBinding.instance.platformDispatcher.locale.languageCode;
  final language = initialLanguage(
    deviceLanguage: deviceLanguage,
    savedLanguage: savedLanguage,
  );
  final uri = config.apiUri;
  final sessions = SessionStore();
  await sessions.load();
  final api = uri == null
      ? null
      : FormApi.connect(uri, token: () => sessions.token);
  final auth = AuthRepository(
    api,
    sessions,
    googleClientId: config.googleClientId,
    googleServerClientId: config.googleServerClientId,
    appleEnabled: config.appleSignIn,
    passkeysEnabled: config.passkeySignIn,
  );
  final server = api == null ? null : ServerRepository(api);
  final store = StoreRepository(apiKey: config.revenueCatApiKey, api: api);

  final collectionCountsRepository = CollectionCountsRepository(
    database,
    api,
    uri?.toString() ?? '',
  );
  final collectionCounts = CollectionCountsCubit(collectionCountsRepository);
  await collectionCounts.loadCache();
  final support = await getApplicationSupportDirectory();
  final media = MediaRepository(
    database,
    api,
    uri?.toString() ?? '',
    Directory('${support.path}/media'),
  );
  final wardrobeRepository = WardrobeRepository(
    database,
    api,
    uri?.toString() ?? '',
    media,
  );
  final characterSheetRepository = CharacterSheetRepository(
    api,
    database: database,
    scope: uri?.toString() ?? '',
    media: media,
  );
  final lookCollectionRepository = LookCollectionRepository(
    database,
    api,
    uri?.toString() ?? '',
  );
  final lookRepository = LookRepository(
    database,
    api,
    uri?.toString() ?? '',
    media,
    wardrobe: wardrobeRepository,
    characters: characterSheetRepository,
    collections: lookCollectionRepository,
  );
  final characters = CharacterCubit(characterSheetRepository);
  await characters.loadCache();
  final lookOutput = LookOutputService(media);
  final wardrobe = WardrobeCubit(wardrobeRepository);
  await wardrobe.loadCache();
  final feed = FeedCubit(
    lookRepository,
    wardrobeRepository,
    characterSheetRepository,
  );
  await feed.loadCache();
  final lookCollections = LookCollectionsCubit(lookCollectionRepository);
  await lookCollections.loadCache();
  final characterDraftRepository = CharacterDraftRepository(
    characterSheetRepository,
    Directory('${support.path}/character-drafts'),
    PhotoPreparation(),
  );
  final intakeDirectory = Directory('${support.path}/intake');
  final intakeRepository = IntakeRepository(
    database,
    api,
    uri?.toString() ?? '',
    intakeDirectory,
    PhotoPreparation(),
    wardrobeRepository.refreshAndNotify,
    wardrobe: wardrobeRepository,
  );
  final accountCache = AccountCacheRepository(
    database,
    uri?.toString() ?? '',
    media,
    intakeDirectory,
    characterDraftRepository,
  );
  final personal = PersonalRepository(api);
  final intake = IntakeBloc(intakeRepository)
    ..add(const IntakeEvent(IntakeAction.restore));
  if (Platform.isAndroid) {
    final lost = await ImagePicker().retrieveLostData();
    if (lost.files != null) {
      intake.add(
        IntakeEvent(
          IntakeAction.add,
          paths: lost.files!.map((f) => f.path).toList(),
        ),
      );
    }
  }
  final app = await builder(onboarding: !onboardingSeen);

  runApp(
    MultiRepositoryProvider(
      providers: [
        RepositoryProvider<WeatherRepository>(
          create: (_) => WeatherRepository(database),
          dispose: (weather) => weather.close(),
        ),
        RepositoryProvider<MediaRepository>.value(value: media),
        RepositoryProvider<LookRepository>(
          create: (_) => lookRepository,
          dispose: (repository) => repository.close(),
        ),
        RepositoryProvider<CharacterSheetRepository>(
          create: (_) => characterSheetRepository,
          dispose: (repository) => repository.close(),
        ),
        RepositoryProvider<CharacterDraftRepository>.value(
          value: characterDraftRepository,
        ),
        RepositoryProvider<LookOutputService>.value(value: lookOutput),
        RepositoryProvider<WardrobeRepository>(
          create: (_) => wardrobeRepository,
          dispose: (repository) => repository.close(),
        ),
        RepositoryProvider<CollectionCountsRepository>.value(
          value: collectionCountsRepository,
        ),
        RepositoryProvider<AppConfig>.value(value: config),
        RepositoryProvider<AppDatabase>(
          create: (_) => database,
          dispose: (db) => db.close(),
        ),
        RepositoryProvider<AccountCacheRepository>.value(value: accountCache),
        RepositoryProvider<PersonalRepository>.value(value: personal),
        RepositoryProvider<AuthRepository>.value(value: auth),
        RepositoryProvider<StoreRepository>.value(value: store),
        RepositoryProvider<PreferencesRepository>.value(value: preferences),
        if (api != null)
          RepositoryProvider<FormApi>(
            create: (_) => api,
            dispose: (api) => api.close(),
          ),
        if (server != null)
          RepositoryProvider<ServerRepository>.value(value: server),
      ],
      child: MultiBlocProvider(
        providers: [
          BlocProvider(create: (_) => ConnectionCubit(server)),
          BlocProvider(create: (_) => collectionCounts),
          BlocProvider(create: (_) => CreditsCubit(CreditsRepository(api))),
          BlocProvider(create: (_) => wardrobe),
          BlocProvider(create: (_) => feed),
          BlocProvider(create: (_) => lookCollections),
          BlocProvider(create: (_) => characters),
          BlocProvider(create: (_) => intake),
          BlocProvider(create: (_) => LanguageCubit(preferences, language)),
          BlocProvider(
            create: (_) => QualityCubit(
              preferences,
              QualityPreferences(
                feed: feedQuality,
                wardrobe: wardrobeQuality,
                lookStyle: lookStyle,
              ),
            ),
          ),
        ],
        child: EasyLocalization(
          supportedLocales: const [Locale('de'), Locale('en')],
          fallbackLocale: const Locale('de'),
          startLocale: Locale(language),
          saveLocale: false,
          path: 'assets/translations',
          child: app,
        ),
      ),
    ),
  );
}
