import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:form_mobile/features/feed/look_commands.dart';
import 'package:form_mobile/models/wardrobe.dart';
import 'package:form_mobile/repository/character_sheet_repository.dart';
import 'package:form_mobile/repository/look_repository.dart';
import 'package:form_mobile/repository/media_repository.dart';
import 'package:form_mobile/repository/wardrobe_repository.dart';
import 'package:form_mobile/services/app_database.dart';
import 'package:form_mobile/services/form_api.dart';

import 'support/fake_server.dart';

void main() {
  test(
    'manages combinations, try-on photos, shot weights, and look generation',
    () async {
      final dir = await Directory.systemTemp.createTemp('form-look-repo-');
      final db = AppDatabase(NativeDatabase.memory());
      final fakePng = Uint8List.fromList([137, 80, 78, 71, 9, 8]);
      final fakeWebp = Uint8List.fromList([82, 73, 70, 70, 7, 6]);
      final adapter = FakeServer((request) async {
        if (request.path == 'v1/pipeline/generate-look') {
          return jsonResponse(
            jsonEncode({'jobId': 'job-look-0123456789abcdef'}),
            202,
          );
        }
        if (request.path == 'v1/pipeline/jobs/job-look-0123456789abcdef') {
          return jsonResponse(
            jsonEncode({
              'jobId': 'job-look-0123456789abcdef',
              'kind': 'generate-look',
              'status': 'completed',
              'result': {
                'pngBase64': base64Encode(fakePng),
                'feedWebpBase64': base64Encode(fakeWebp),
                'width': 768,
                'height': 960,
                'itemIds': ['item-1'],
                'concept': {
                  'activity': 'walking',
                  'scene': 'city street',
                  'framing': 'full-body',
                  'mood': 'relaxed',
                  'shot': 'street-walking',
                },
                'model': 'gpt-image-2.5-flare',
                'quality': 'low',
                'size': '768x960',
                'providerRequestId': 'req-look',
                'costMicrounits': 24000,
              },
            }),
          );
        }
        return jsonResponse('{}', 404);
      });
      final api = FormApi(Dio()..httpClientAdapter = adapter);
      final media = MediaRepository(db, api, 'test', dir);
      final wardrobe = WardrobeRepository(db, api, 'test', media);
      final characters = CharacterSheetRepository(
        api,
        database: db,
        scope: 'test',
        media: media,
      );
      final looks = LookRepository(
        db,
        api,
        'test',
        media,
        wardrobe: wardrobe,
        characters: characters,
      );
      addTearDown(() async {
        await looks.close();
        await characters.close();
        await wardrobe.close();
        api.close();
        await db.close();
        await dir.delete(recursive: true);
      });

      // Seed local item + character sheet
      await media.saveBytes('src-1', Uint8List.fromList([1, 2, 3]));
      await wardrobe.createLocalItem(
        id: 'item-1',
        sourcePhotoAssetId: 'src-1',
        metadata: ItemMetadata(
          name: 'White Tee',
          category: 'top',
          colors: ['white'],
          notes: null,
        ),
        state: 'owning',
      );
      await media.saveBytes('char-1', Uint8List.fromList([4, 5, 6]));
      await characters.create('char-1', '', 'char-key');

      // Combinations are purely local
      final comboId = await looks.createCombination(['item-1']);
      expect((await looks.cached()).single.look.id, comboId);
      await looks.setLiked(comboId, liked: true);
      expect((await looks.cached()).single.look.liked, isTrue);

      // Try-on photos are stored locally
      final baseId = await looks.uploadTryOnPhoto(Uint8List.fromList([7, 8]));
      expect(await looks.tryOnBases(), [baseId]);
      await looks.deleteTryOnPhoto(baseId);
      expect(await looks.tryOnBases(), isEmpty);

      // Shot preferences & weights are computed locally
      await looks.setShotHidden('street-low-wide', hidden: true);
      expect(await looks.hiddenShots(), ['street-low-wide']);
      final weights = await looks.shotWeights();
      expect(
        weights.firstWhere((w) => w['shot'] == 'street-low-wide')['weight'],
        0.0,
      );

      // Generating a look calls the stateless pipeline and updates Drift
      final nextChange = looks.changes.first;
      final genId = await looks.executeCreate(
        LookCommand.create(
          exactItemIds: ['item-1'],
          categories: const [],
          occasion: null,
          style: 'street',
        ),
      );
      await nextChange;
      var generated = (await looks.cached())
          .firstWhere((c) => c.look.id == genId)
          .look;
      while (generated.isActive) {
        await looks.changes.first;
        generated = (await looks.cached())
            .firstWhere((c) => c.look.id == genId)
            .look;
      }
      expect(generated.state, 'ready');
      expect(generated.assetId, isNotNull);
      expect(await media.readBytes(generated.assetId!), fakePng);
      expect(await media.readBytes(generated.feedAssetId!), fakeWebp);
    },
  );
}
