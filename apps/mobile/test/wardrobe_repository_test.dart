import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:form_mobile/models/wardrobe.dart';
import 'package:form_mobile/repository/media_repository.dart';
import 'package:form_mobile/repository/wardrobe_repository.dart';
import 'package:form_mobile/services/app_database.dart';
import 'package:form_mobile/services/form_api.dart';

import 'support/fake_server.dart';

void main() {
  test(
    'creates, edits, generates via pipeline, and deletes locally',
    () async {
      final dir = await Directory.systemTemp.createTemp('form-wardrobe-repo-');
      final db = AppDatabase(NativeDatabase.memory());
      final fakePng = Uint8List.fromList([137, 80, 78, 71, 1, 2, 3]);
      final fakeWebp = Uint8List.fromList([82, 73, 70, 70, 4, 5, 6]);
      final adapter = FakeServer((request) async {
        if (request.path == 'v1/pipeline/shelf-image') {
          return jsonResponse(
            jsonEncode({'jobId': 'job-shelf-0123456789abcdef'}),
            202,
          );
        }
        if (request.path == 'v1/pipeline/jobs/job-shelf-0123456789abcdef') {
          return jsonResponse(
            jsonEncode({
              'jobId': 'job-shelf-0123456789abcdef',
              'kind': 'shelf-image',
              'status': 'completed',
              'result': {
                'transparentPngBase64': base64Encode(fakePng),
                'previewWebpBase64': base64Encode(fakeWebp),
                'traits': {
                  'warmth': 'mid',
                  'kind': 'overshirt',
                  'brand': null,
                  'formality': 'casual',
                },
                'model': 'gpt-image-2.5-flare',
                'quality': 'low',
                'size': '816x816',
                'promptVersion': 'laid-flat-v6',
                'providerRequestId': 'req-1',
                'costMicrounits': 12000,
              },
            }),
          );
        }
        return jsonResponse('{}', 404);
      });
      final api = FormApi(Dio()..httpClientAdapter = adapter);
      final media = MediaRepository(db, api, 'test', dir);
      final repo = WardrobeRepository(db, api, 'test', media);
      addTearDown(() async {
        await repo.close();
        api.close();
        await db.close();
        await dir.delete(recursive: true);
      });

      await media.saveBytes('source-1', Uint8List.fromList([0xff, 0xd8, 0xff]));
      final created = await repo.createLocalItem(
        sourcePhotoAssetId: 'source-1',
        metadata: ItemMetadata(
          name: 'Navy Overshirt',
          category: 'jacket',
          colors: ['navy'],
          notes: null,
        ),
        state: 'owning',
      );
      expect(created.status, 'queued');

      // Generate shelf image via stateless pipeline
      await repo.generateShelfImage(created.id);
      final afterGen = await repo.detail(created.id);
      expect(afterGen.wardrobeItem.status, 'ready');
      expect(afterGen.wardrobeItem.traits?.kind, 'overshirt');
      expect(afterGen.shelfImageVersions.length, 1);
      expect(
        await media.readBytes(afterGen.wardrobeItem.previewIdentity),
        fakeWebp,
      );

      // Edit metadata locally
      await repo.execute(
        created.id,
        ItemCommand.edit(afterGen.wardrobeItem, {
          'metadata': ItemMetadata(
            name: 'Dark Navy Overshirt',
            category: 'jacket',
            colors: ['navy'],
            notes: 'favorite',
          ).toJson(),
        }),
      );
      final afterEdit = await repo.detail(created.id);
      expect(afterEdit.wardrobeItem.metadata.name, 'Dark Navy Overshirt');

      // Delete locally
      await repo.execute(
        created.id,
        ItemCommand.delete(afterEdit.wardrobeItem),
      );
      expect(await repo.cached(), isEmpty);
    },
  );

  test('a piece shows as waiting until its job gets a slot', () async {
    final dir = await Directory.systemTemp.createTemp('form-wardrobe-wait-');
    final db = AppDatabase(NativeDatabase.memory());
    final submitted = <String>[];
    final adapter = FakeServer((request) async {
      if (request.path == 'v1/pipeline/shelf-image') {
        submitted.add(request.path);
        return jsonResponse(jsonEncode({'jobId': 'job-wait'}), 202);
      }
      if (request.path == 'v1/pipeline/jobs/job-wait') {
        return jsonResponse(
          jsonEncode({
            'jobId': 'job-wait',
            'kind': 'shelf-image',
            'status': 'completed',
            'result': {
              'transparentPngBase64': base64Encode([137, 80, 78, 71]),
              'previewWebpBase64': base64Encode([82, 73, 70, 70]),
              'traits': null,
              'model': 'gpt-image-2.5-flare',
              'quality': 'low',
              'size': '816x816',
              'promptVersion': 'laid-flat-v6',
              'providerRequestId': 'req-wait',
              'costMicrounits': 12000,
            },
          }),
        );
      }
      return jsonResponse('{}', 404);
    });
    final api = FormApi(Dio()..httpClientAdapter = adapter);
    final media = MediaRepository(db, api, 'test', dir);
    final repo = WardrobeRepository(db, api, 'test', media);
    addTearDown(() async {
      await repo.close();
      api.close();
      await db.close();
      await dir.delete(recursive: true);
    });
    await media.saveBytes('source-1', Uint8List.fromList([0xff, 0xd8, 0xff]));
    final created = await repo.createLocalItem(
      sourcePhotoAssetId: 'source-1',
      metadata: ItemMetadata(
        name: 'Navy Overshirt',
        category: 'jacket',
        colors: ['navy'],
        notes: null,
      ),
      state: 'owning',
    );

    final busy = Completer<void>();
    final others = [
      for (var i = 0; i < FormApi.maxParallelJobs; i++)
        api.withJobSlot(() => busy.future),
    ];
    final generation = repo.generateShelfImage(created.id);
    await pumpEventQueue();
    final waiting = await repo.detail(created.id);
    expect(waiting.wardrobeItem.status, 'queued');
    expect(waiting.generationAttempts.first.state, 'queued');
    expect(waiting.generating, isTrue);
    expect(submitted, isEmpty);

    busy.complete();
    await Future.wait(others);
    await generation;
    final done = await repo.detail(created.id);
    expect(done.wardrobeItem.status, 'ready');
    expect(submitted, hasLength(1));
  });

  test('existing coats catch up on kind once, other traits stay', () async {
    final dir = await Directory.systemTemp.createTemp('form-wardrobe-kind-');
    final db = AppDatabase(NativeDatabase.memory());
    final png = Uint8List.fromList([137, 80, 78, 71, 1, 2, 3]);
    var itemId = '';
    var classifyCalls = 0;
    final adapter = FakeServer((request) async {
      switch (request.path) {
        case 'v1/pipeline/shelf-image':
          return jsonResponse(jsonEncode({'jobId': 'job-shelf'}), 202);
        case 'v1/pipeline/jobs/job-shelf':
          return jsonResponse(
            jsonEncode({
              'jobId': 'job-shelf',
              'kind': 'shelf-image',
              'status': 'completed',
              'result': {
                'transparentPngBase64': base64Encode(png),
                'previewWebpBase64': base64Encode(png),
                'traits': {
                  'warmth': 'warm',
                  'kind': 'fur coat',
                  'brand': null,
                  'formality': 'casual',
                },
              },
            }),
          );
        case 'v1/pipeline/classify-traits':
          classifyCalls++;
          return jsonResponse(jsonEncode({'jobId': 'job-traits'}), 202);
        case 'v1/pipeline/jobs/job-traits':
          return jsonResponse(
            jsonEncode({
              'jobId': 'job-traits',
              'kind': 'classify-traits',
              'status': 'completed',
              'result': {
                'traits': {
                  itemId: {
                    'warmth': 'mid',
                    'kind': 'ankle-length fur coat',
                    'brand': null,
                    'formality': 'formal',
                  },
                },
              },
            }),
          );
      }
      return jsonResponse('{}', 404);
    });
    final api = FormApi(Dio()..httpClientAdapter = adapter);
    final media = MediaRepository(db, api, 'test', dir);
    final repo = WardrobeRepository(db, api, 'test', media);
    addTearDown(() async {
      await repo.close();
      api.close();
      await db.close();
      await dir.delete(recursive: true);
    });

    await media.saveBytes('source-1', Uint8List.fromList([0xff, 0xd8, 0xff]));
    final created = await repo.createLocalItem(
      sourcePhotoAssetId: 'source-1',
      metadata: ItemMetadata(
        name: 'Long Fur Coat',
        category: 'coat',
        colors: ['beige'],
        notes: null,
      ),
      state: 'owning',
    );
    itemId = created.id;
    await repo.generateShelfImage(created.id);

    await repo.refreshKinds();
    await repo.refreshKinds();

    final traits = (await repo.detail(created.id)).wardrobeItem.traits!;
    expect(traits.kind, 'ankle-length fur coat');
    expect(traits.warmth, 'warm');
    expect(traits.formality, 'casual');
    expect(classifyCalls, 1);
  });
}
