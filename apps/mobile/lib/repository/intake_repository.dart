import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:drift/drift.dart';
import 'package:form_mobile/models/intake.dart';
import 'package:form_mobile/models/wardrobe.dart';
import 'package:form_mobile/repository/wardrobe_repository.dart';
import 'package:form_mobile/services/app_database.dart';
import 'package:form_mobile/services/form_api.dart';
import 'package:form_mobile/services/photo_preparation.dart';
import 'package:form_mobile/utils/idempotency_key.dart';

class IntakeRepository {
  IntakeRepository(
    this.database,
    this.api,
    this.scope,
    this.directory,
    this.prepare,
    this.refreshWardrobe, {
    this.wardrobe,
  });
  final AppDatabase database;
  final FormApi? api;
  final String scope;
  final Directory directory;
  final PhotoPreparation prepare;
  final Future<void> Function() refreshWardrobe;
  final WardrobeRepository? wardrobe;

  Future<List<IntakeDraft>> load() async {
    final records = await (database.select(
      database.intakeRecords,
    )..where((r) => r.scope.equals(scope))).get();
    final drafts = records.map((r) {
      final json = jsonDecode(r.draftJson) as Map<String, dynamic>;
      return IntakeDraft.fromJson({
        ...json,
        'filePath': _local(json['filePath'] as String),
      });
    }).toList();
    for (final draft in drafts.where((d) => d.phase == DraftPhase.discarded)) {
      await remove(draft);
    }
    return drafts.where((d) => d.phase != DraftPhase.discarded).toList();
  }

  Future<void> persist(IntakeDraft draft) => database
      .into(database.intakeRecords)
      .insertOnConflictUpdate(
        IntakeRecordsCompanion.insert(
          scope: scope,
          id: draft.id,
          draftJson: jsonEncode(draft.toJson()),
        ),
      );

  /// The photo's path in the current [directory]. Saved paths are absolute
  /// and name the app container of the launch that wrote them; iOS moves the
  /// container on app updates and reinstalls, the file name stays.
  String _local(String path) => '${directory.path}/${path.split('/').last}';

  Future<void> cleanOrphanFiles() async {
    if (!directory.existsSync()) return;
    final records = await database.select(database.intakeRecords).get();
    final protectedPaths = records
        .map(
          (row) => _local(
            (jsonDecode(row.draftJson) as Map<String, dynamic>)['filePath']
                as String,
          ),
        )
        .toSet();
    await for (final file in directory.list()) {
      if (file is File &&
          file.path.endsWith('.jpg') &&
          !protectedPaths.contains(file.path)) {
        await file.delete();
      }
    }
  }

  Future<IntakeDraft> add(String path, {String ownership = 'owning'}) async {
    final photo = await prepare.prepare(path);
    final id = intakeKey();
    await directory.create(recursive: true);
    final file = File('${directory.path}/$id.jpg');
    await file.writeAsBytes(photo.bytes, flush: true);
    final preference = await database.preference('wardrobe-quality');
    final draft = IntakeDraft(
      id: id,
      filePath: file.path,
      ownership: ownership == 'wanting' ? 'wanting' : 'owning',
      width: photo.width,
      height: photo.height,
      completionKey: intakeKey(),
      detectionKey: intakeKey(),
      quality: ['low', 'medium', 'high'].contains(preference)
          ? preference!
          : 'low',
    );
    try {
      await persist(draft);
    } on Object {
      await file.delete();
      rethrow;
    }
    return draft;
  }

  Future<void> remove(IntakeDraft draft) async {
    // Keep the tombstone until deletion succeeds, including after a restart.
    draft.phase = DraftPhase.discarded;
    await persist(draft);
    final file = File(draft.filePath);
    if (file.existsSync()) await file.delete();
    if (draft.sourceId != null &&
        draft.choices.every((c) => c.itemId == null)) {
      await wardrobe?.media.delete(draft.sourceId!);
    }
    await (database.delete(
      database.intakeRecords,
    )..where((r) => r.scope.equals(scope) & r.id.equals(draft.id))).go();
  }

  /// Stores the prepared intake photo locally in MediaRepository so it is
  /// ready for stateless pipeline calls. Zero server upload needed.
  Future<void> upload(
    IntakeDraft draft,
    void Function(double) progress,
    bool Function() canContinue,
  ) async {
    if (!canContinue()) return;
    if (draft.sourceId == null) {
      final bytes = await File(draft.filePath).readAsBytes();
      final sourceAssetId = newIdempotencyKey();
      await wardrobe?.media.saveBytes(sourceAssetId, bytes, extension: 'jpg');
      draft.sourceId = sourceAssetId;
    }
    progress(1);
    draft.phase = DraftPhase.uploaded;
    await persist(draft);
  }

  /// Submits the photo directly to `POST /v1/pipeline/detect` as multipart.
  Future<void> detect(IntakeDraft draft) async {
    final client = api;
    if (client == null) throw const FormApiException(ApiFailure.unavailable);
    final bytes = await File(draft.filePath).readAsBytes();
    final response = await client.postMultipart(
      'v1/pipeline/detect',
      FormData.fromMap({
        'photo': MultipartFile.fromBytes(bytes, filename: 'wardrobe.jpg'),
      }),
    );
    final jobId = response['jobId'] as String?;
    if (jobId == null || jobId.isEmpty) {
      throw const FormApiException(ApiFailure.incompatible);
    }
    draft
      ..intent = {'jobId': jobId}
      ..phase = DraftPhase.detecting;
    await persist(draft);
  }

  /// Polls `GET /v1/pipeline/jobs/<jobId>` once; IntakeBloc schedules retries.
  Future<void> poll(IntakeDraft draft) async {
    final client = api;
    if (client == null) throw const FormApiException(ApiFailure.unavailable);
    final jobId = draft.intent?['jobId'] as String?;
    if (jobId == null || jobId.isEmpty) {
      draft.phase = DraftPhase.manual;
      await persist(draft);
      return;
    }
    final Map<String, dynamic> data;
    try {
      data = await client.request('v1/pipeline/jobs/$jobId');
    } on FormApiException catch (error) {
      if (error.code == 'job-not-found') {
        // Expired or evicted on server restart: reset so retry re-detects.
        draft
          ..intent = null
          ..phase = DraftPhase.uploaded;
        await persist(draft);
        return;
      }
      rethrow;
    }
    final status = data['status'];
    if (status == 'failed') {
      final error = data['error'] as Map<String, dynamic>?;
      if (error?['retryable'] == false) {
        draft.phase = DraftPhase.manual;
      } else {
        // A timeout or rate limit says nothing about the photo, so the draft
        // waits for a retry, which detects again.
        draft
          ..intent = null
          ..phase = DraftPhase.uploaded;
        await persist(draft);
        throw StateError('Detection job $jobId failed.');
      }
    } else if (status == 'completed') {
      final result = data['result'] as Map<String, dynamic>?;
      if (result == null) {
        draft.phase = DraftPhase.manual;
      } else {
        if (result['subjectBox'] case final Map<String, dynamic> subject) {
          draft.subject = DetectionBox.fromJson(subject);
        }
        final proposals = (result['detections'] as List<dynamic>)
            .map((p) => DetectionProposal.fromJson(p as Map<String, dynamic>))
            .where((p) => p.category != 'unsupported');
        draft.choices.addAll(
          proposals.map(
            (p) => IntakeChoice(
              itemKey: intakeKey(),
              generationKey: intakeKey(),
              proposal: p,
              selected: p.category != 'accessory',
              ownership: draft.ownership,
            ),
          ),
        );
        draft.phase = draft.choices.isEmpty
            ? DraftPhase.manual
            : DraftPhase.ready;
      }
    }
    await persist(draft);
  }

  /// Creates each selected piece locally in Drift and triggers stateless
  /// shelf-image generation in the background.
  Future<void> save(IntakeDraft draft, bool Function() canContinue) async {
    final repo = wardrobe;
    for (final choice in draft.choices.where(
      (c) => c.selected && !c.enqueued,
    )) {
      if (!canContinue()) return;
      final metadata =
          choice.metadata ??
          ItemMetadata(
            name: choice.proposal!.name,
            category: choice.proposal!.category,
            colors: choice.proposal!.colors,
            notes: null,
          );
      if (choice.itemId == null && repo != null) {
        final created = await repo.createLocalItem(
          sourcePhotoAssetId: draft.sourceId!,
          metadata: metadata,
          state: choice.ownership,
          boundingBox: choice.proposal?.boundingBox,
        );
        choice.itemId = created.id;
        await persist(draft);
      }
      if (!canContinue()) return;
      if (repo != null && choice.itemId != null) {
        unawaited(
          repo
              .generateShelfImage(
                choice.itemId!,
                quality: draft.quality,
                boundingBox: choice.proposal?.boundingBox,
              )
              .catchError((Object _) {}),
        );
      }
      choice.enqueued = true;
      await persist(draft);
    }
    draft.phase = DraftPhase.finished;
    await persist(draft);
  }

  Future<void> finish(IntakeDraft draft) async {
    await refreshWardrobe();
    await remove(draft);
  }
}
