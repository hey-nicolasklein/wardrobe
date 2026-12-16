import 'dart:io';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:form_mobile/features/feed/composer_cubit.dart';
import 'package:form_mobile/models/wardrobe.dart';
import 'package:form_mobile/repository/character_sheet_repository.dart';
import 'package:form_mobile/repository/look_repository.dart';
import 'package:form_mobile/repository/media_repository.dart';
import 'package:form_mobile/repository/wardrobe_repository.dart';
import 'package:form_mobile/services/app_database.dart';

void main() {
  test('composer cubit builds local combination from selected items', () async {
    final dir = await Directory.systemTemp.createTemp('form-composer-');
    final db = AppDatabase(NativeDatabase.memory());
    final media = MediaRepository(db, null, 'test', dir);
    final wardrobe = WardrobeRepository(db, null, 'test', media);
    final characters = CharacterSheetRepository(
      null,
      database: db,
      scope: 'test',
      media: media,
    );
    final looks = LookRepository(
      db,
      null,
      'test',
      media,
      wardrobe: wardrobe,
      characters: characters,
    );
    final cubit = ComposerCubit(looks);
    addTearDown(() async {
      await cubit.close();
      await looks.close();
      await characters.close();
      await wardrobe.close();
      await db.close();
      await dir.delete(recursive: true);
    });

    await media.saveBytes('src-1', Uint8List.fromList([1, 2, 3]));
    final item = await wardrobe.createLocalItem(
      sourcePhotoAssetId: 'src-1',
      metadata: ItemMetadata(
        name: 'Navy Overshirt',
        category: 'jacket',
        colors: ['navy'],
        notes: null,
      ),
      state: 'owning',
    );

    cubit.toggleItem(item.id);
    expect(cubit.state.selectedIds, {item.id});

    final savedId = await looks.createCombination(
      cubit.state.selectedIds.toList(),
    );
    expect((await looks.cached()).single.look.id, savedId);
  });
}
