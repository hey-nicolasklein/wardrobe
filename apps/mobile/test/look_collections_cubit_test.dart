import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:form_mobile/features/feed/look_collections_cubit.dart';
import 'package:form_mobile/repository/look_collection_repository.dart';
import 'package:form_mobile/services/app_database.dart';

void main() {
  late AppDatabase database;
  late LookCollectionsCubit cubit;

  setUp(() async {
    database = AppDatabase(NativeDatabase.memory());
    cubit = LookCollectionsCubit(
      LookCollectionRepository(database, null, 'test'),
    );
  });

  tearDown(() async {
    await cubit.close();
    await database.close();
  });

  test('a new Sammlung holds the look it was started from', () async {
    await cubit.create(name: 'Urlaub', emoji: '🌴', lookId: 'look-a');

    expect(collectionsOf(cubit.state, 'look-a').single.name, 'Urlaub');
    final reloaded = LookCollectionsCubit(cubit.repository);
    await reloaded.loadCache();
    expect(reloaded.state.single.lookIds, ['look-a']);
    await reloaded.close();
  });

  test('filing toggles look membership locally and persists', () async {
    final created = await cubit.create(name: 'Urlaub', emoji: '🌴');
    await cubit.toggle(created.id, 'look-a');
    expect(cubit.state.single.lookIds, ['look-a']);

    await cubit.toggle(created.id, 'look-a');
    expect(cubit.state.single.lookIds, isEmpty);
  });
}
