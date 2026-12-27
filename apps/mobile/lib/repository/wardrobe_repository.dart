import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:drift/drift.dart';
import 'package:form_mobile/models/intake.dart';
import 'package:form_mobile/models/wardrobe.dart';
import 'package:form_mobile/repository/media_repository.dart';
import 'package:form_mobile/services/app_database.dart';
import 'package:form_mobile/services/form_api.dart';
import 'package:form_mobile/utils/idempotency_key.dart';
import 'package:form_mobile/utils/immutable_json.dart';

class ItemCommand {
  ItemCommand(this.path, this.method, Map<String, dynamic> fields)
    : body = immutableJson({
        ...fields,
        'idempotencyKey': newIdempotencyKey(),
      });

  factory ItemCommand.edit(WardrobeItem item, Map<String, dynamic> changes) =>
      ItemCommand('v1/wardrobe-items/${item.id}', 'PATCH', {
        ...changes,
        'expectedRecordVersion': item.recordVersion,
      });
  factory ItemCommand.delete(WardrobeItem item) => ItemCommand(
    'v1/wardrobe-items/${item.id}',
    'DELETE',
    {'expectedRecordVersion': item.recordVersion},
  );
  factory ItemCommand.restore(WardrobeItem item, String version) => ItemCommand(
    'v1/wardrobe-items/${item.id}/shelf-image-versions/$version/restore',
    'POST',
    {'expectedRecordVersion': item.recordVersion},
  );
  factory ItemCommand.generate(String id, String quality, String? feedback) =>
      ItemCommand('v1/generations', 'POST', {
        'wardrobeItemId': id,
        'quality': quality,
        'size': '816x816',
        'autoKeep': true,
        'feedback': feedback,
      });
  final String path;
  final String method;
  final Map<String, dynamic> body;
}

/// Domain snapshot stores a full detail separately from its newer list record.
class CachedItem {
  const CachedItem(this.item, this.detail);
  factory CachedItem.fromRecord(WardrobeRecord row) => CachedItem(
    WardrobeItem.fromJson(jsonDecode(row.itemJson) as Map<String, dynamic>),
    row.detailJson == null
        ? null
        : ItemDetail.fromJson(
            jsonDecode(row.detailJson!) as Map<String, dynamic>,
          ),
  );
  final WardrobeItem item;
  final ItemDetail? detail;
  String get thumbnailIdentity => item.previewIdentity;
  String get thumbnailPath => item.previewPath;
}

/// Cache identity and local path key of an item's cut-out preview image.
extension WardrobeItemPreview on WardrobeItem {
  String get previewIdentity => 'preview:$id:$recordVersion';
  String get previewPath => 'v1/wardrobe-items/$id/preview?v=$recordVersion';
}

/// Local-first wardrobe repository backed by Drift SQLite + MediaRepository.
/// Paid AI shelf-image generation calls `POST /v1/pipeline/shelf-image` and
/// polls `GET /v1/pipeline/jobs/:jobId`.
class WardrobeRepository {
  WardrobeRepository(this.database, this.api, this.scope, this.media);
  final AppDatabase database;
  final FormApi? api;
  final String scope;
  final MediaRepository media;
  final _changes = StreamController<void>.broadcast();
  Stream<void> get changes => _changes.stream;

  String _boxKey(String itemId) => 'item-bbox:$scope:$itemId';

  Future<List<CachedItem>> cached() async {
    final rows = await (database.select(
      database.wardrobeRecords,
    )..where((r) => r.scope.equals(scope))).get();
    final items = rows.map(CachedItem.fromRecord).toList()
      ..sort((a, b) => b.item.createdAt.compareTo(a.item.createdAt));
    return items;
  }

  Future<bool> hasSnapshot() async => true;

  Future<ItemDetail?> cachedDetail(String id) async {
    final row =
        await (database.select(database.wardrobeRecords)..where(
              (r) => r.scope.equals(scope) & r.id.equals(id),
            ))
            .getSingleOrNull();
    if (row == null) return null;
    final record = CachedItem.fromRecord(row);
    if (record.detail != null) return record.detail;
    return ItemDetail(
      wardrobeItem: record.item,
      sourcePhoto: SourcePhoto(
        id: record.item.sourcePhotoId,
        assetId: record.item.sourcePhotoId,
        createdAt: record.item.createdAt,
      ),
      shelfImageVersions: const [],
      generationAttempts: const [],
    );
  }

  Future<List<CachedItem>> refresh() async {
    final records = await cached();
    await database
        .into(database.collectionSummaries)
        .insertOnConflictUpdate(
          CollectionSummariesCompanion.insert(
            scope: scope,
            collection: 'wardrobe-records',
            count: records.length,
            updatedAt: DateTime.now(),
          ),
        );
    return records;
  }

  Future<void> refreshAndNotify() async {
    await refresh();
    if (!_changes.isClosed) _changes.add(null);
  }

  Future<ItemDetail> detail(String id) async {
    final existing = await cachedDetail(id);
    if (existing == null) {
      throw const FormApiException(
        ApiFailure.rejected,
        code: 'wardrobe-item-not-found',
      );
    }
    return existing;
  }

  /// Moves a queued piece to "generating" once its job got a slot.
  Future<void> _markGenerating(String id, String attemptId) async {
    final latest = await cachedDetail(id);
    if (latest == null) return;
    await _saveDetail(
      ItemDetail(
        wardrobeItem: WardrobeItem.fromJson({
          ...latest.wardrobeItem.toJson(),
          'status': 'generating',
        }),
        sourcePhoto: latest.sourcePhoto,
        shelfImageVersions: latest.shelfImageVersions,
        generationAttempts: [
          for (final a in latest.generationAttempts)
            a.id == attemptId
                ? GenerationAttempt.fromJson({
                    ...a.toJson(),
                    'state': 'processing',
                  })
                : a,
        ],
      ),
    );
  }

  Future<void> _saveDetail(ItemDetail detail) async {
    await database
        .into(database.wardrobeRecords)
        .insertOnConflictUpdate(
          WardrobeRecordsCompanion.insert(
            scope: scope,
            id: detail.wardrobeItem.id,
            itemJson: jsonEncode(detail.wardrobeItem.toJson()),
            detailJson: Value(jsonEncode(detail.toJson())),
          ),
        );
    if (!_changes.isClosed) _changes.add(null);
  }

  /// Creates a new wardrobe item locally from a saved source photo asset.
  Future<WardrobeItem> createLocalItem({
    required String sourcePhotoAssetId,
    required ItemMetadata metadata,
    required String state,
    DetectionBox? boundingBox,
    String? id,
  }) async {
    final itemId = id ?? newIdempotencyKey();
    final now = DateTime.now().toUtc();
    final item = WardrobeItem(
      id: itemId,
      sourcePhotoId: sourcePhotoAssetId,
      state: state,
      status: 'queued',
      metadata: metadata,
      currentShelfImageVersionId: null,
      recordVersion: 1,
      createdAt: now,
      updatedAt: now,
    );
    final detail = ItemDetail(
      wardrobeItem: item,
      sourcePhoto: SourcePhoto(
        id: sourcePhotoAssetId,
        assetId: sourcePhotoAssetId,
        createdAt: now,
      ),
      shelfImageVersions: const [],
      generationAttempts: const [],
    );
    if (boundingBox != null) {
      await database.setPreference(
        _boxKey(itemId),
        jsonEncode(boundingBox.toJson()),
      );
    }
    // Store the source photo as initial preview so the card isn't blank while
    // generating.
    final sourceBytes = await media.readBytes(sourcePhotoAssetId);
    if (sourceBytes != null) {
      await media.saveBytes(
        item.previewIdentity,
        sourceBytes,
        extension: 'jpg',
      );
    }
    await _saveDetail(detail);
    return item;
  }

  /// Bump when the server's `kind` instructions change in a way existing
  /// pieces should catch up with. 2: length and leg shape in kind. 3: unusual
  /// surfaces such as faux fur in kind.
  static const kindVersion = 3;
  static const _kindCategories = {'coat', 'jacket', 'dress', 'skirt', 'pants'};
  String get _kindVersionKey => 'kind-version:$scope';
  bool _refreshingKinds = false;

  /// Classifies the kind of existing coats, jackets, dresses, skirts and pants
  /// again once per [kindVersion], so look generation knows how long they
  /// fall or how the legs are cut. Only kind changes; the other traits stay.
  /// Failures leave the version unset, so the next start tries again.
  Future<void> refreshKinds() async {
    final client = api;
    if (client == null || _refreshingKinds) return;
    if (await database.preference(_kindVersionKey) == '$kindVersion') return;
    _refreshingKinds = true;
    try {
      final pending = <(ItemDetail, Uint8List)>[];
      for (final record in await cached()) {
        if (!_kindCategories.contains(record.item.metadata.category)) continue;
        final detail = await cachedDetail(record.item.id);
        final image = detail?.currentImage;
        if (detail == null || image == null) continue;
        final bytes = await media.readBytes(image.transparentAssetId);
        if (bytes != null) pending.add((detail, bytes));
      }
      // One piece per request: in batches of 20 the model blurred lengths,
      // calling most coats knee-length and balloon pants wide-leg.
      for (final piece in pending) {
        final batch = [piece];
        final result = await client.withJobSlot(() async {
          final submitted = await client.postMultipart(
            'v1/pipeline/classify-traits',
            FormData.fromMap({
              'payload': jsonEncode({
                'items': [
                  for (final (detail, _) in batch)
                    {
                      'id': detail.wardrobeItem.id,
                      'metadata': detail.wardrobeItem.metadata.toJson(),
                    },
                ],
              }),
              for (final (index, (_, bytes)) in batch.indexed)
                'image_$index': MultipartFile.fromBytes(
                  bytes,
                  filename: 'item_$index.png',
                ),
            }),
          );
          final jobId = submitted['jobId'] as String?;
          if (jobId == null || jobId.isEmpty) return null;
          return client.pollPipelineJob(jobId);
        });
        if (result == null) return;
        final traits = result['traits'];
        if (traits is! Map<String, dynamic>) return;
        for (final (detail, _) in batch) {
          final classified = traits[detail.wardrobeItem.id];
          final latest = await cachedDetail(detail.wardrobeItem.id);
          if (classified is! Map<String, dynamic> || latest == null) continue;
          final fresh = ItemTraits.fromJson(classified);
          final current = latest.wardrobeItem.traits;
          final item = latest.wardrobeItem;
          await _saveDetail(
            ItemDetail(
              wardrobeItem: WardrobeItem(
                id: item.id,
                sourcePhotoId: item.sourcePhotoId,
                state: item.state,
                status: item.status,
                metadata: item.metadata,
                traits: current == null
                    ? fresh
                    : ItemTraits(
                        warmth: current.warmth,
                        kind: fresh.kind,
                        brand: current.brand,
                        formality: current.formality,
                      ),
                currentShelfImageVersionId: item.currentShelfImageVersionId,
                recordVersion: item.recordVersion,
                createdAt: item.createdAt,
                updatedAt: item.updatedAt,
              ),
              sourcePhoto: latest.sourcePhoto,
              shelfImageVersions: latest.shelfImageVersions,
              generationAttempts: latest.generationAttempts,
            ),
          );
        }
      }
      await database.setPreference(_kindVersionKey, '$kindVersion');
    } on Object {
      // Offline or the server refused; the next start tries again.
    } finally {
      _refreshingKinds = false;
    }
  }

  /// Where the item sits in its source photo, when it was detected on this
  /// device. Look generation crops the source photo to it.
  Future<DetectionBox?> storedBoundingBox(String itemId) async {
    final raw = await database.preference(_boxKey(itemId));
    if (raw == null || raw.isEmpty) return null;
    try {
      return DetectionBox.fromJson(jsonDecode(raw) as Map<String, dynamic>);
    } on Object {
      return null;
    }
  }

  /// Runs the stateless shelf-image generation pipeline for [id], polling until
  /// completed and saving the resulting transparent PNG, preview WebP, and
  /// traits locally.
  Future<void> generateShelfImage(
    String id, {
    String quality = 'low',
    String? feedback,
    DetectionBox? boundingBox,
  }) async {
    final client = api;
    if (client == null) throw const FormApiException(ApiFailure.unavailable);
    final current = await detail(id);
    final sourceBytes = await media.readBytes(current.sourcePhoto.assetId);
    if (sourceBytes == null) {
      throw const FormApiException(
        ApiFailure.rejected,
        code: 'source-photo-missing',
      );
    }

    final attemptId = newIdempotencyKey();
    final now = DateTime.now().toUtc();
    final pendingAttempt = GenerationAttempt(
      id: attemptId,
      wardrobeItemId: id,
      sourcePhotoId: current.sourcePhoto.id,
      detectionProposalId: null,
      // Waits for a job slot first, see FormApi.withJobSlot.
      state: 'queued',
      reviewedMetadata: current.wardrobeItem.metadata,
      model: 'gpt-image-2.5-flare',
      quality: quality,
      size: '816x816',
      promptVersion: 'laid-flat-v6',
      parentShelfImageVersionId:
          current.wardrobeItem.currentShelfImageVersionId,
      feedback: feedback,
      keyedAssetId: null,
      transparentAssetId: null,
      providerRequestId: null,
      costMicrounits: null,
      usage: null,
      costBreakdown: null,
      failureCategory: null,
      createdAt: now,
      finishedAt: null,
    );

    final queuedItem = WardrobeItem(
      id: current.wardrobeItem.id,
      sourcePhotoId: current.wardrobeItem.sourcePhotoId,
      state: current.wardrobeItem.state,
      status: 'queued',
      metadata: current.wardrobeItem.metadata,
      traits: current.wardrobeItem.traits,
      currentShelfImageVersionId:
          current.wardrobeItem.currentShelfImageVersionId,
      recordVersion: current.wardrobeItem.recordVersion,
      createdAt: current.wardrobeItem.createdAt,
      updatedAt: now,
    );
    await _saveDetail(
      ItemDetail(
        wardrobeItem: queuedItem,
        sourcePhoto: current.sourcePhoto,
        shelfImageVersions: current.shelfImageVersions,
        generationAttempts: [pendingAttempt, ...current.generationAttempts],
      ),
    );

    try {
      final box = boundingBox ?? await storedBoundingBox(id);
      final formMap = <String, dynamic>{
        'photo': MultipartFile.fromBytes(sourceBytes, filename: 'source.jpg'),
        'payload': jsonEncode({
          'metadata': current.wardrobeItem.metadata.toJson(),
          'boundingBox': box?.toJson(),
          'quality': quality,
          'size': '816x816',
          'feedback': feedback,
        }),
      };
      if (current.currentImage != null) {
        final prevBytes = await media.readBytes(
          current.currentImage!.transparentAssetId,
        );
        if (prevBytes != null) {
          formMap['previousShelfImage'] = MultipartFile.fromBytes(
            prevBytes,
            filename: 'previous.png',
          );
        }
      }

      final form = FormData.fromMap(formMap);
      final result = await client.withJobSlot(
        () async {
          await _markGenerating(id, attemptId);
          final submitted = await client.postMultipart(
            'v1/pipeline/shelf-image',
            form.clone(),
          );
          final jobId = submitted['jobId'] as String?;
          if (jobId == null || jobId.isEmpty) {
            throw const FormApiException(ApiFailure.incompatible);
          }
          return client.pollPipelineJob(jobId);
        },
        // Deleting the piece or resetting the wardrobe drops its attempt.
        stillWanted: () async =>
            (await cachedDetail(id))?.generationAttempts.any(
              (a) => a.id == attemptId,
            ) ??
            false,
      );
      final transparentBytes = base64Decode(
        result['transparentPngBase64'] as String,
      );
      final previewBytes = base64Decode(result['previewWebpBase64'] as String);
      final transparentAssetId = newIdempotencyKey();
      final versionId = newIdempotencyKey();
      final finishedAt = DateTime.now().toUtc();

      final latest = await detail(id);
      final nextVersion = latest.wardrobeItem.recordVersion + 1;
      await media.saveBytes(
        transparentAssetId,
        transparentBytes,
        extension: 'png',
      );

      final traitsJson = result['traits'];
      final traits = traitsJson is Map<String, dynamic>
          ? ItemTraits.fromJson(traitsJson)
          : latest.wardrobeItem.traits;

      final completedAttempt = GenerationAttempt(
        id: attemptId,
        wardrobeItemId: id,
        sourcePhotoId: latest.sourcePhoto.id,
        detectionProposalId: null,
        state: 'kept',
        reviewedMetadata: latest.wardrobeItem.metadata,
        model: (result['model'] as String?) ?? 'gpt-image-2.5-flare',
        quality: (result['quality'] as String?) ?? quality,
        size: (result['size'] as String?) ?? '816x816',
        promptVersion: (result['promptVersion'] as String?) ?? 'laid-flat-v6',
        parentShelfImageVersionId:
            latest.wardrobeItem.currentShelfImageVersionId,
        feedback: feedback,
        keyedAssetId: transparentAssetId,
        transparentAssetId: transparentAssetId,
        providerRequestId: result['providerRequestId'] as String?,
        costMicrounits: (result['costMicrounits'] as num?)?.toInt(),
        usage: null,
        costBreakdown: null,
        failureCategory: null,
        createdAt: now,
        finishedAt: finishedAt,
      );

      final newVersion = ShelfImageVersion(
        id: versionId,
        wardrobeItemId: id,
        generationAttemptId: attemptId,
        keyedAssetId: transparentAssetId,
        transparentAssetId: transparentAssetId,
        quality: completedAttempt.quality,
        size: completedAttempt.size,
        promptVersion: completedAttempt.promptVersion,
        keptAt: finishedAt,
      );

      final readyItem = WardrobeItem(
        id: latest.wardrobeItem.id,
        sourcePhotoId: latest.wardrobeItem.sourcePhotoId,
        state: latest.wardrobeItem.state,
        status: 'ready',
        metadata: latest.wardrobeItem.metadata,
        traits: traits,
        currentShelfImageVersionId: versionId,
        recordVersion: nextVersion,
        createdAt: latest.wardrobeItem.createdAt,
        updatedAt: finishedAt,
      );
      await media.saveBytes(
        readyItem.previewIdentity,
        previewBytes,
        extension: 'webp',
      );
      await media.delete(latest.wardrobeItem.previewIdentity);

      await _saveDetail(
        ItemDetail(
          wardrobeItem: readyItem,
          sourcePhoto: latest.sourcePhoto,
          shelfImageVersions: [newVersion, ...latest.shelfImageVersions],
          generationAttempts: [
            completedAttempt,
            for (final a in latest.generationAttempts)
              if (a.id != attemptId) a,
          ],
        ),
      );
    } on Object catch (error) {
      final latest = await cachedDetail(id);
      if (latest != null) {
        final failedAt = DateTime.now().toUtc();
        final failedAttempt = GenerationAttempt(
          id: attemptId,
          wardrobeItemId: id,
          sourcePhotoId: latest.sourcePhoto.id,
          detectionProposalId: null,
          state: 'failed',
          reviewedMetadata: latest.wardrobeItem.metadata,
          model: 'gpt-image-2.5-flare',
          quality: quality,
          size: '816x816',
          promptVersion: 'laid-flat-v6',
          parentShelfImageVersionId:
              latest.wardrobeItem.currentShelfImageVersionId,
          feedback: feedback,
          keyedAssetId: null,
          transparentAssetId: null,
          providerRequestId: null,
          costMicrounits: null,
          usage: null,
          costBreakdown: null,
          failureCategory: error is FormApiException ? error.code : 'internal',
          createdAt: now,
          finishedAt: failedAt,
        );
        final failedItem = WardrobeItem(
          id: latest.wardrobeItem.id,
          sourcePhotoId: latest.wardrobeItem.sourcePhotoId,
          state: latest.wardrobeItem.state,
          status: latest.wardrobeItem.currentShelfImageVersionId != null
              ? 'ready'
              : 'failed',
          metadata: latest.wardrobeItem.metadata,
          traits: latest.wardrobeItem.traits,
          currentShelfImageVersionId:
              latest.wardrobeItem.currentShelfImageVersionId,
          recordVersion: latest.wardrobeItem.recordVersion,
          createdAt: latest.wardrobeItem.createdAt,
          updatedAt: failedAt,
        );
        await _saveDetail(
          ItemDetail(
            wardrobeItem: failedItem,
            sourcePhoto: latest.sourcePhoto,
            shelfImageVersions: latest.shelfImageVersions,
            generationAttempts: [
              failedAttempt,
              for (final a in latest.generationAttempts)
                if (a.id != attemptId) a,
            ],
          ),
        );
      }
      rethrow;
    }
  }

  Future<void> execute(String id, ItemCommand command) async {
    if (command.method == 'DELETE') {
      final existing = await cachedDetail(id);
      await (database.delete(
        database.wardrobeRecords,
      )..where((r) => r.scope.equals(scope) & r.id.equals(id))).go();
      if (existing != null) {
        await media.delete(existing.wardrobeItem.previewIdentity);
        for (final version in existing.shelfImageVersions) {
          await media.delete(version.transparentAssetId);
        }
      }
      if (!_changes.isClosed) _changes.add(null);
      return;
    }

    if (command.method == 'PATCH') {
      final existing = await detail(id);
      final body = command.body;
      final metadata = body['metadata'] is Map<String, dynamic>
          ? ItemMetadata.fromJson(body['metadata'] as Map<String, dynamic>)
          : existing.wardrobeItem.metadata;
      final state = body['state'] is String
          ? body['state'] as String
          : existing.wardrobeItem.state;
      final traits = body['traits'] is Map<String, dynamic>
          ? ItemTraits.fromJson(body['traits'] as Map<String, dynamic>)
          : existing.wardrobeItem.traits;
      final nextVersion = existing.wardrobeItem.recordVersion + 1;
      final updated = WardrobeItem(
        id: existing.wardrobeItem.id,
        sourcePhotoId: existing.wardrobeItem.sourcePhotoId,
        state: state,
        status: existing.wardrobeItem.status,
        metadata: metadata,
        traits: traits,
        currentShelfImageVersionId:
            existing.wardrobeItem.currentShelfImageVersionId,
        recordVersion: nextVersion,
        createdAt: existing.wardrobeItem.createdAt,
        updatedAt: DateTime.now().toUtc(),
      );
      // Carry preview bytes forward to the new previewIdentity.
      final prevPreview = await media.readBytes(
        existing.wardrobeItem.previewIdentity,
      );
      if (prevPreview != null) {
        await media.saveBytes(
          updated.previewIdentity,
          prevPreview,
          extension: 'webp',
        );
      }
      await _saveDetail(
        ItemDetail(
          wardrobeItem: updated,
          sourcePhoto: existing.sourcePhoto,
          shelfImageVersions: existing.shelfImageVersions,
          generationAttempts: existing.generationAttempts,
        ),
      );
      return;
    }

    if (command.path.endsWith('/restore')) {
      final segments = command.path.split('/');
      final versionId = segments[segments.length - 2];
      final existing = await detail(id);
      final target = existing.shelfImageVersions
          .where((v) => v.id == versionId)
          .firstOrNull;
      if (target == null) {
        throw const FormApiException(
          ApiFailure.rejected,
          code: 'version-not-found',
        );
      }
      final nextVersion = existing.wardrobeItem.recordVersion + 1;
      final updated = WardrobeItem(
        id: existing.wardrobeItem.id,
        sourcePhotoId: existing.wardrobeItem.sourcePhotoId,
        state: existing.wardrobeItem.state,
        status: 'ready',
        metadata: existing.wardrobeItem.metadata,
        traits: existing.wardrobeItem.traits,
        currentShelfImageVersionId: target.id,
        recordVersion: nextVersion,
        createdAt: existing.wardrobeItem.createdAt,
        updatedAt: DateTime.now().toUtc(),
      );
      final targetBytes = await media.readBytes(target.transparentAssetId);
      if (targetBytes != null) {
        await media.saveBytes(
          updated.previewIdentity,
          targetBytes,
          extension: 'png',
        );
      }
      await _saveDetail(
        ItemDetail(
          wardrobeItem: updated,
          sourcePhoto: existing.sourcePhoto,
          shelfImageVersions: existing.shelfImageVersions,
          generationAttempts: existing.generationAttempts,
        ),
      );
      return;
    }

    if (command.path == 'v1/generations') {
      await generateShelfImage(
        id,
        quality: (command.body['quality'] as String?) ?? 'low',
        feedback: command.body['feedback'] as String?,
      );
      return;
    }
  }

  Future<void> close() => _changes.close();
}
