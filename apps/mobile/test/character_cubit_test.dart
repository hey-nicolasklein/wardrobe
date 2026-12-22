import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:form_mobile/features/settings/character/character_cubit.dart';
import 'package:form_mobile/repository/character_sheet_repository.dart';
import 'package:form_mobile/services/app_database.dart';

void main() {
  test('loads local character sheets and activates/deletes cleanly', () async {
    final db = AppDatabase(NativeDatabase.memory());
    final repo = CharacterSheetRepository(null, database: db, scope: 'test');
    final cubit = CharacterCubit(repo);
    addTearDown(() async {
      await cubit.close();
      await repo.close();
      await db.close();
    });

    final firstId = await repo.create('asset-1', 'note', 'key-1');
    final secondId = await repo.create('asset-2', '', 'key-2');

    await cubit.loadCache();
    expect(cubit.state.sheets.length, 2);
    expect(cubit.state.active?.id, secondId);

    cubit.setOnline(online: true);
    await cubit.stream.firstWhere((s) => s.canMutate);
    await cubit.activate(firstId);
    expect(cubit.state.active?.id, firstId);

    await cubit.delete(secondId);
    expect(cubit.state.sheets.map((s) => s.id), [firstId]);
  });
}
