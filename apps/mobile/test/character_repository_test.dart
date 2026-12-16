import 'dart:io';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:form_mobile/repository/character_sheet_repository.dart';
import 'package:form_mobile/repository/media_repository.dart';
import 'package:form_mobile/services/app_database.dart';

void main() {
  test(
    'creates, activates, and deletes character sheets locally',
    () async {
      final dir = await Directory.systemTemp.createTemp('form-char-repo-');
      final db = AppDatabase(NativeDatabase.memory());
      final media = MediaRepository(db, null, 'test', dir);
      final repo = CharacterSheetRepository(
        null,
        database: db,
        scope: 'test',
        media: media,
      );
      addTearDown(() async {
        await repo.close();
        await db.close();
        await dir.delete(recursive: true);
      });

      await media.saveBytes('asset-1', Uint8List.fromList([1, 2, 3]));
      await media.saveBytes('asset-2', Uint8List.fromList([4, 5, 6]));

      final firstId = await repo.create('asset-1', 'first note', 'key-1');
      final secondId = await repo.create('asset-2', '', 'key-2');

      var sheets = await repo.cached();
      expect(sheets.length, 2);
      expect((await repo.activeReady())?.id, secondId);

      await repo.activate(firstId, 'act-key');
      expect((await repo.activeReady())?.id, firstId);

      await repo.delete(secondId);
      sheets = await repo.cached();
      expect(sheets.map((s) => s.id), [firstId]);
      expect(await media.readBytes('asset-2'), isNull);
      expect(await media.readBytes('asset-1'), isNotNull);
    },
  );
}
