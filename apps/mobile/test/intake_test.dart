import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:form_mobile/features/intake/intake_bloc.dart';
import 'package:form_mobile/models/intake.dart';
import 'package:form_mobile/repository/intake_repository.dart';
import 'package:form_mobile/repository/media_repository.dart';
import 'package:form_mobile/repository/wardrobe_repository.dart';
import 'package:form_mobile/services/app_database.dart';
import 'package:form_mobile/services/form_api.dart';
import 'package:form_mobile/services/photo_preparation.dart';
import 'package:image/image.dart' as img;

import 'support/fake_server.dart';

Future<String> _writeJpeg(Directory dir, String name) async {
  final image = img.Image(width: 120, height: 120);
  img.fill(image, color: img.ColorRgb8(180, 170, 160));
  final file = File('${dir.path}/$name');
  await file.writeAsBytes(img.encodeJpg(image), flush: true);
  return file.path;
}

typedef _Harness = ({IntakeBloc bloc, WardrobeRepository wardrobe});

_Harness _harness(Directory dir, AppDatabase db, FakeServer adapter) {
  final api = FormApi(Dio()..httpClientAdapter = adapter);
  final media = MediaRepository(
    db,
    api,
    'test',
    Directory('${dir.path}/media'),
  );
  final wardrobe = WardrobeRepository(db, api, 'test', media);
  final repo = IntakeRepository(
    db,
    api,
    'test',
    Directory('${dir.path}/intake'),
    PhotoPreparation(),
    wardrobe.refreshAndNotify,
    wardrobe: wardrobe,
  );
  final bloc = IntakeBloc(
    repo,
    pollInterval: const Duration(milliseconds: 20),
  );
  addTearDown(() async {
    await bloc.close();
    await wardrobe.close();
    api.close();
    await db.close();
    await dir.delete(recursive: true);
  });
  return (bloc: bloc, wardrobe: wardrobe);
}

void main() {
  test(
    'intake detects via pipeline, saves locally, and triggers shelf generation',
    () async {
      final dir = await Directory.systemTemp.createTemp('form-intake-test-');
      final db = AppDatabase(NativeDatabase.memory());
      final fakePng = Uint8List.fromList([137, 80, 78, 71, 1, 2]);
      final fakeWebp = Uint8List.fromList([82, 73, 70, 70, 3, 4]);
      final adapter = FakeServer((request) async {
        if (request.path == 'v1/pipeline/detect') {
          return jsonResponse(
            jsonEncode({'jobId': 'job-detect-0123456789abcdef'}),
            202,
          );
        }
        if (request.path == 'v1/pipeline/jobs/job-detect-0123456789abcdef') {
          return jsonResponse(
            jsonEncode({
              'jobId': 'job-detect-0123456789abcdef',
              'kind': 'detect',
              'status': 'completed',
              'result': {
                'detections': [
                  {
                    'id': 'det-0123456789abcdef',
                    'name': 'Navy Overshirt',
                    'category': 'jacket',
                    'colors': ['navy'],
                    'boundingBox': {
                      'x': 100,
                      'y': 100,
                      'width': 500,
                      'height': 600,
                    },
                  },
                ],
                'subjectBox': {
                  'x': 50,
                  'y': 50,
                  'width': 800,
                  'height': 900,
                },
                'model': 'gpt-5.6-luna',
                'providerRequestId': 'req-1',
                'costMicrounits': 100,
              },
            }),
          );
        }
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
                'providerRequestId': 'req-2',
                'costMicrounits': 12000,
              },
            }),
          );
        }
        return jsonResponse('{}', 404);
      });
      final (:bloc, :wardrobe) = _harness(dir, db, adapter);

      final photoPath = await _writeJpeg(dir, 'outfit.jpg');
      bloc
        ..availability(online: true, foreground: true)
        ..add(IntakeEvent(IntakeAction.add, paths: [photoPath]));

      final readyState = await bloc.stream.firstWhere(
        (s) => s.drafts.isNotEmpty && s.drafts.first.phase == DraftPhase.ready,
      );
      final draft = readyState.drafts.first;
      expect(draft.choices.length, 1);
      expect(draft.choices.first.proposal!.name, 'Navy Overshirt');

      bloc.add(IntakeEvent(IntakeAction.save, id: draft.id));
      await bloc.stream.firstWhere((s) => s.drafts.isEmpty);

      final items = await wardrobe.cached();
      expect(items.length, 1);
      expect(items.first.item.metadata.name, 'Navy Overshirt');
    },
  );

  test(
    'a failed detection offers a retry instead of the manual form',
    () async {
      final dir = await Directory.systemTemp.createTemp('form-intake-test-');
      final db = AppDatabase(NativeDatabase.memory());
      var detects = 0;
      final adapter = FakeServer((request) async {
        if (request.path == 'v1/pipeline/detect') {
          detects++;
          return jsonResponse(
            jsonEncode({'jobId': 'job-detect-$detects'}),
            202,
          );
        }
        if (request.path == 'v1/pipeline/jobs/job-detect-1') {
          return jsonResponse(
            jsonEncode({
              'jobId': 'job-detect-1',
              'kind': 'detect',
              'status': 'failed',
              'error': {
                'category': 'timeout',
                'code': 'timeout',
                'message': 'Timed out.',
                'retryable': true,
              },
            }),
          );
        }
        if (request.path == 'v1/pipeline/jobs/job-detect-2') {
          return jsonResponse(
            jsonEncode({
              'jobId': 'job-detect-2',
              'kind': 'detect',
              'status': 'completed',
              'result': {
                'detections': [
                  {
                    'id': 'det-0123456789abcdef',
                    'name': 'White Faux-Fur Coat',
                    'category': 'coat',
                    'colors': ['white'],
                    'boundingBox': {
                      'x': 100,
                      'y': 100,
                      'width': 500,
                      'height': 600,
                    },
                  },
                ],
                'subjectBox': null,
                'model': 'gpt-5.6-luna',
                'providerRequestId': 'req-1',
                'costMicrounits': 100,
              },
            }),
          );
        }
        return jsonResponse('{}', 404);
      });
      final (:bloc, wardrobe: _) = _harness(dir, db, adapter);

      bloc
        ..availability(online: true, foreground: true)
        ..add(
          IntakeEvent(
            IntakeAction.add,
            paths: [await _writeJpeg(dir, 'outfit.jpg')],
          ),
        );

      final failed = await bloc.stream.firstWhere(
        (s) => s.drafts.isNotEmpty && s.drafts.first.failure != null,
      );
      expect(failed.drafts.first.phase, isNot(DraftPhase.manual));

      bloc.add(IntakeEvent(IntakeAction.retry, id: failed.drafts.first.id));
      final ready = await bloc.stream.firstWhere(
        (s) => s.drafts.isNotEmpty && s.drafts.first.phase == DraftPhase.ready,
      );
      expect(
        ready.drafts.first.choices.single.proposal!.name,
        'White Faux-Fur Coat',
      );
      expect(detects, 2);
    },
  );
}
