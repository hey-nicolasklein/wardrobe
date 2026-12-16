import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:form_mobile/features/feed/look_proposals_cubit.dart';
import 'package:form_mobile/models/wardrobe.dart';
import 'package:form_mobile/repository/look_repository.dart';
import 'package:form_mobile/repository/media_repository.dart';
import 'package:form_mobile/repository/wardrobe_repository.dart';
import 'package:form_mobile/services/app_database.dart';
import 'package:form_mobile/services/form_api.dart';

import 'support/fake_server.dart';

void main() {
  test(
    'proposals cubit fetches proposals via pipeline and keeps locally',
    () async {
      final dir = await Directory.systemTemp.createTemp('form-proposals-');
      final db = AppDatabase(NativeDatabase.memory());
      final fakePng = Uint8List.fromList([137, 80, 78, 71, 1, 2]);
      final fakeWebp = Uint8List.fromList([82, 73, 70, 70, 3, 4]);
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
                'traits': null,
                'model': 'gpt-image-2.5-flare',
                'quality': 'low',
                'size': '816x816',
                'promptVersion': 'laid-flat-v6',
                'providerRequestId': 'req-1',
                'costMicrounits': 1000,
              },
            }),
          );
        }
        if (request.path == 'v1/pipeline/propose-looks') {
          return jsonResponse(
            jsonEncode({'jobId': 'job-prop-0123456789abcdef'}),
            202,
          );
        }
        if (request.path == 'v1/pipeline/jobs/job-prop-0123456789abcdef') {
          return jsonResponse(
            jsonEncode({
              'jobId': 'job-prop-0123456789abcdef',
              'kind': 'propose-looks',
              'status': 'completed',
              'result': {
                'proposals': [
                  {
                    'itemIds': ['item-1'],
                    'concept': null,
                    'reasons': [
                      {'kind': 'fresh'},
                    ],
                  },
                ],
              },
            }),
          );
        }
        return jsonResponse('{}', 404);
      });
      final api = FormApi(Dio()..httpClientAdapter = adapter);
      final media = MediaRepository(db, api, 'test', dir);
      final wardrobe = WardrobeRepository(db, api, 'test', media);
      final looks = LookRepository(db, api, 'test', media, wardrobe: wardrobe);
      addTearDown(() async {
        await looks.close();
        await wardrobe.close();
        api.close();
        await db.close();
        await dir.delete(recursive: true);
      });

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
      await wardrobe.generateShelfImage('item-1');

      await looks.propose(const {'style': 'candid', 'completion': 'wardrobe'});
      final cubit = LookProposalsCubit(
        looks,
        pollInterval: const Duration(milliseconds: 20),
      );
      addTearDown(cubit.close);

      await cubit.refresh();
      expect(cubit.state.proposals!.length, 1);
      expect(cubit.state.proposals!.first.wardrobeItemIds, ['item-1']);

      await looks.keepProposal(cubit.state.proposals!.first.id);
      expect((await looks.cached()).single.look.kind, 'combination');
    },
  );
}
