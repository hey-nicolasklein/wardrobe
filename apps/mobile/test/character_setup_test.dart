import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:form_mobile/features/settings/character/character_setup_cubit.dart';
import 'package:form_mobile/repository/character_draft_repository.dart';
import 'package:form_mobile/repository/character_sheet_repository.dart';
import 'package:form_mobile/repository/media_repository.dart';
import 'package:form_mobile/services/app_database.dart';
import 'package:form_mobile/services/photo_preparation.dart';
import 'package:image/image.dart' as img;

Future<String> _writeSamplePhoto(Directory dir, String name) async {
  final image = img.Image(width: 200, height: 200);
  img.fill(image, color: img.ColorRgb8(180, 140, 120));
  final file = File('${dir.path}/$name');
  await file.writeAsBytes(img.encodeJpg(image), flush: true);
  return file.path;
}

void main() {
  test(
    'character setup renders and saves collage locally into MediaRepository',
    () async {
      final dir = await Directory.systemTemp.createTemp('form-char-setup-');
      final db = AppDatabase(NativeDatabase.memory());
      final media = MediaRepository(
        db,
        null,
        'test',
        Directory('${dir.path}/media'),
      );
      final sheets = CharacterSheetRepository(
        null,
        database: db,
        scope: 'test',
        media: media,
      );
      final drafts = CharacterDraftRepository(
        sheets,
        Directory('${dir.path}/drafts'),
        PhotoPreparation(),
      );
      final photoPath = await _writeSamplePhoto(dir, 'me.jpg');
      final cubit = CharacterSetupCubit(
        drafts,
        online: true,
        pick: () async => [photoPath],
      );
      addTearDown(() async {
        await cubit.close();
        await sheets.close();
        await db.close();
        await dir.delete(recursive: true);
      });

      await cubit.choose();
      expect(cubit.state.draft?.photos.length, 1);

      await cubit.next();
      expect(cubit.state.step, CharacterStep.review);
      expect(cubit.state.draft?.previewPath, isNotNull);

      await cubit.submit();
      expect(cubit.state.step, CharacterStep.finished);

      final active = await sheets.activeReady();
      expect(active, isNotNull);
      expect(active!.assetId, isNotNull);
      expect(await media.readBytes(active.assetId!), isNotNull);
    },
  );
}
