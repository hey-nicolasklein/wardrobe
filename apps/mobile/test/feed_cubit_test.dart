import 'dart:io';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:form_mobile/features/feed/feed_cubit.dart';
import 'package:form_mobile/models/wardrobe.dart';
import 'package:form_mobile/repository/character_sheet_repository.dart';
import 'package:form_mobile/repository/look_repository.dart';
import 'package:form_mobile/repository/media_repository.dart';
import 'package:form_mobile/repository/wardrobe_repository.dart';
import 'package:form_mobile/services/app_database.dart';

void main() {
  test('feed cubit loads local looks, items, and character sheet', () async {
    final dir = await Directory.systemTemp.createTemp('form-feed-cubit-');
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
    final cubit = FeedCubit(looks, wardrobe, characters);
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
        name: 'White Tee',
        category: 'top',
        colors: ['white'],
        notes: null,
      ),
      state: 'owning',
    );
    await characters.create('char-1', '', 'key-1');
    final comboId = await looks.createCombination([item.id]);

    await cubit.loadCache();
    expect(cubit.state.looks!.map((l) => l.look.id), [comboId]);
    expect(cubit.state.hasActiveCharacterReference, isTrue);

    await looks.setLiked(comboId, liked: true);
    await cubit.loadCache();
    expect(cubit.state.looks!.single.look.liked, isTrue);
  });
}
