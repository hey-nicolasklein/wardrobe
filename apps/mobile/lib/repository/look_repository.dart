import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:drift/drift.dart';
import 'package:form_mobile/features/feed/look_commands.dart';
import 'package:form_mobile/models/look.dart';
import 'package:form_mobile/models/look_weather.dart';
import 'package:form_mobile/repository/character_sheet_repository.dart';
import 'package:form_mobile/repository/look_collection_repository.dart';
import 'package:form_mobile/repository/look_json.dart';
import 'package:form_mobile/repository/media_repository.dart';
import 'package:form_mobile/repository/proposal_pool.dart';
import 'package:form_mobile/repository/wardrobe_repository.dart';
import 'package:form_mobile/services/app_database.dart';
import 'package:form_mobile/services/form_api.dart';
import 'package:form_mobile/utils/idempotency_key.dart';

class CachedLook {
  const CachedLook(this.look);

  factory CachedLook.fromRecord(LookRecord row) => CachedLook(
    Look.fromJson(
      normalizeLookJson(
        jsonDecode(row.lookJson) as Map<String, dynamic>,
      ),
    ),
  );

  final Look look;

  String get previewIdentity =>
      look.assetId == null ? 'look:${look.id}' : 'asset:${look.assetId!}';

  String previewPath(String assetId) => 'v1/assets/$assetId/content';
}

const _shotsByStyle = <String, List<String>>{
  'candid': [
    'candid-mid-laugh',
    'candid-over-shoulder',
    'candid-walking-past',
    'candid-waiting',
    'candid-busy-hands',
  ],
  'street': [
    'street-low-wide',
    'street-walking',
    'street-side-lean',
    'street-crossing',
    'street-wide-scene',
  ],
  'mirror': [
    'mirror-straight',
    'mirror-angled',
    'mirror-step',
  ],
};

/// Local-first look repository backed by Drift SQLite + MediaRepository.
/// AI look planning and rendering call `/v1/pipeline/propose-looks` and
/// `/v1/pipeline/generate-look` and poll `/v1/pipeline/jobs/:jobId`.
class LookRepository {
  LookRepository(
    this.database,
    this.api,
    this.scope,
    this.media, {
    this.wardrobe,
    this.characters,
    this.collections,
  });

  final AppDatabase database;
  final FormApi? api;
  final String scope;
  final MediaRepository media;
  WardrobeRepository? wardrobe;
  CharacterSheetRepository? characters;
  LookCollectionRepository? collections;

  final _changes = StreamController<void>.broadcast();
  Stream<void> get changes => _changes.stream;

  static const _startsKey = 'look-starts';
  static const _likedPrefix = 'look-liked-';
  static const _savedPrefix = 'look-saved-';

  String get _tryOnKey => 'try-on-photos:$scope';
  String get _hiddenShotsKey => 'hidden-shots:$scope';
  String get _proposalsKey => 'look-proposals:$scope';

  Future<List<CachedLook>> cached() async =>
      (await (database.select(database.lookRecords)
                ..where((r) => r.scope.equals(scope))
                ..orderBy([(r) => OrderingTerm.desc(r.createdAt)]))
              .get())
          .map(CachedLook.fromRecord)
          .toList();

  Future<bool> hasSnapshot() async => true;

  Future<List<CachedLook>> refresh() async {
    final records = await cached();
    await database
        .into(database.collectionSummaries)
        .insertOnConflictUpdate(
          CollectionSummariesCompanion.insert(
            scope: scope,
            collection: 'look-records',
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

  Future<void> _upsertLook(Look look) async {
    await database
        .into(database.lookRecords)
        .insertOnConflictUpdate(
          LookRecordsCompanion.insert(
            scope: scope,
            id: look.id,
            lookJson: jsonEncode(look.toJson()),
            createdAt: look.createdAt,
          ),
        );
    if (!_changes.isClosed) _changes.add(null);
  }

  Future<Look?> _findLook(String lookId) async {
    final row =
        await (database.select(database.lookRecords)..where(
              (r) => r.scope.equals(scope) & r.id.equals(lookId),
            ))
            .getSingleOrNull();
    if (row == null) return null;
    return CachedLook.fromRecord(row).look;
  }

  // -------------------------------------------------------------------------
  // Try-on photos (stored locally in Preferences + MediaRepository)
  // -------------------------------------------------------------------------

  Future<List<String>> tryOnBases() async {
    final raw = await database.preference(_tryOnKey);
    if (raw != null && raw.isNotEmpty) {
      try {
        return (jsonDecode(raw) as List<dynamic>).cast<String>();
      } on Object {
        // fall through
      }
    }
    return [
      ...{
        for (final entry in await cached())
          if (entry.look.baseAssetId != null) entry.look.baseAssetId!,
      },
    ];
  }

  Future<String> uploadTryOnPhoto(Uint8List jpeg) async {
    final assetId = newIdempotencyKey();
    await media.saveBytes(assetId, jpeg, extension: 'jpg');
    final existing = await tryOnBases();
    await database.setPreference(
      _tryOnKey,
      jsonEncode([
        assetId,
        for (final id in existing)
          if (id != assetId) id,
      ]),
    );
    return assetId;
  }

  Future<void> deleteTryOnPhoto(String assetId) async {
    final existing = await tryOnBases();
    await database.setPreference(
      _tryOnKey,
      jsonEncode([
        for (final id in existing)
          if (id != assetId) id,
      ]),
    );
    // Keep file if still referenced by a finished try-on look.
    final used = (await cached()).any((c) => c.look.baseAssetId == assetId);
    if (!used) await media.delete(assetId);
  }

  // -------------------------------------------------------------------------
  // Likes & Shot weights (purely local)
  // -------------------------------------------------------------------------

  Future<void> setLiked(String lookId, {required bool liked}) async {
    final row =
        await (database.select(database.lookRecords)..where(
              (r) => r.scope.equals(scope) & r.id.equals(lookId),
            ))
            .getSingleOrNull();
    if (row != null) {
      final json = jsonDecode(row.lookJson) as Map<String, dynamic>
        ..['liked'] = liked;
      await (database.update(database.lookRecords)..where(
            (r) => r.scope.equals(scope) & r.id.equals(lookId),
          ))
          .write(LookRecordsCompanion(lookJson: Value(jsonEncode(json))));
    }
    if (!_changes.isClosed) _changes.add(null);
  }

  Future<void> uploadLocalHearts(Iterable<Look> looks) async {}

  Future<List<String>> hiddenShots() async {
    final raw = await database.preference(_hiddenShotsKey);
    if (raw == null || raw.isEmpty) return const [];
    try {
      return (jsonDecode(raw) as List<dynamic>).cast<String>();
    } on Object {
      return const [];
    }
  }

  Future<List<String>> setShotHidden(
    String shot, {
    required bool hidden,
  }) async {
    final current = (await hiddenShots()).toSet();
    if (hidden) {
      current.add(shot);
    } else {
      current.remove(shot);
    }
    final next = current.toList()..sort();
    await database.setPreference(_hiddenShotsKey, jsonEncode(next));
    return next;
  }

  Future<List<Map<String, dynamic>>> shotWeights() async {
    const likeBoost = 0.5;
    const maxLikeBoost = 2.0;
    const recentLooks = 3;
    const recentFactor = 0.35;

    final looks = (await cached()).map((c) => c.look).toList();
    final hidden = (await hiddenShots()).toSet();

    final likesByShot = <String, int>{};
    for (final look in looks) {
      final shot = look.concept?.shot;
      if (look.liked && shot != null) {
        likesByShot[shot] = (likesByShot[shot] ?? 0) + 1;
      }
    }
    final recentShots = <String>{
      for (final look
          in looks.where((l) => l.concept?.shot != null).take(recentLooks))
        look.concept!.shot!,
    };

    final result = <Map<String, dynamic>>[];
    for (final entry in _shotsByStyle.entries) {
      final style = entry.key;
      final shots = entry.value;
      final allHidden = shots.every(hidden.contains);
      final weighted = <Map<String, dynamic>>[];
      var total = 0.0;
      for (final shot in shots) {
        final likes = likesByShot[shot] ?? 0;
        final isHidden = hidden.contains(shot);
        final isRecent = recentShots.contains(shot);
        final boost = (likes * likeBoost).clamp(0.0, maxLikeBoost);
        final weight = isHidden && !allHidden
            ? 0.0
            : (1.0 + boost) * (isRecent ? recentFactor : 1.0);
        total += weight;
        weighted.add({
          'style': style,
          'shot': shot,
          'likes': likes,
          'recent': isRecent,
          'hidden': isHidden,
          'weight': weight,
        });
      }
      for (final row in weighted) {
        final weight = row['weight'] as double;
        result.add({
          ...row,
          'chance': total > 0 ? weight / total : 0.0,
        });
      }
    }
    return result;
  }

  // -------------------------------------------------------------------------
  // Combinations & Proposals
  // -------------------------------------------------------------------------

  Future<String> createCombination(
    List<String> itemIds, {
    String? occasion,
    String? idempotencyKey,
  }) async {
    final id = newIdempotencyKey();
    final now = DateTime.now().toUtc();
    final look = Look(
      id: id,
      kind: 'combination',
      state: 'ready',
      assetId: null,
      wardrobeItemIds: List<String>.from(itemIds),
      characterSheetId: null,
      parentLookId: null,
      concept: null,
      settings: occasion != null
          ? LookSettings(
              occasion: occasion,
              style: 'candid',
              completion: 'wardrobe',
              categories: const [],
            )
          : null,
      model: 'combination',
      quality: 'low',
      size: '768x960',
      providerRequestId: null,
      costMicrounits: 0,
      failureCategory: null,
      createdAt: now,
      finishedAt: now,
    );
    await _upsertLook(look);
    return id;
  }

  Future<void> setItems(String lookId, List<String> itemIds) async {
    final existing = await _findLook(lookId);
    if (existing == null) return;
    final json = existing.toJson()
      ..['wardrobeItemIds'] = List<String>.from(itemIds);
    await _upsertLook(Look.fromJson(json));
  }

  Future<List<Look>> proposals() async {
    final raw = await database.preference(_proposalsKey);
    if (raw == null || raw.isEmpty) return const [];
    try {
      return [
        for (final entry in jsonDecode(raw) as List<dynamic>)
          Look.fromJson(normalizeLookJson(entry as Map<String, dynamic>)),
      ];
    } on Object {
      return const [];
    }
  }

  Future<void> _saveProposals(List<Look> list) => database.setPreference(
    _proposalsKey,
    jsonEncode([for (final l in list) l.toJson()]),
  );

  Future<void> keepProposal(String lookId) async {
    final open = await proposals();
    final target = open.where((l) => l.id == lookId).firstOrNull;
    if (target == null) return;
    await createCombination(
      target.wardrobeItemIds,
      occasion: target.settings?.occasion,
    );
    await _saveProposals([
      for (final l in open)
        if (l.id != lookId) l,
    ]);
  }

  Future<void> propose(
    Map<String, dynamic> body, {
    int count = 3,
    bool append = false,
    List<String> excludedItemIds = const [],
    List<String> discardLookIds = const [],
  }) async {
    final weather = body['weather'] as LookWeather?;
    final exactItemIds =
        (body['exactItemIds'] as List<dynamic>?)?.cast<String>() ?? const [];
    final categories =
        (body['categories'] as List<dynamic>?)?.cast<String>() ?? const [];
    final quick = body['allowLocal'] == true;
    final deliberate = exactItemIds.isNotEmpty || categories.isNotEmpty;
    final items = await wardrobe?.cached() ?? const <CachedItem>[];
    final eligible = [
      for (final entry in items)
        if (entry.item.state != 'archived' &&
            (entry.item.state == 'owning' ||
                exactItemIds.contains(entry.item.id) ||
                (!quick && deliberate)) &&
            entry.item.currentShelfImageVersionId != null &&
            (!excludedItemIds.contains(entry.item.id) ||
                exactItemIds.contains(entry.item.id)))
          entry.item,
    ];
    final readyItems = weather == null
        ? eligible
        : weatherCandidates(eligible, weather, exactItemIds);
    if (readyItems.isEmpty) {
      throw const FormApiException(
        ApiFailure.rejected,
        code: 'wardrobe-empty',
      );
    }

    final existingOpen = await proposals();
    final keptOpen = append
        ? existingOpen.where((l) => !discardLookIds.contains(l.id)).toList()
        : <Look>[];

    final style = (body['style'] as String?) ?? 'candid';
    final completion = (body['completion'] as String?) ?? 'wardrobe';
    final occasion = body['occasion'] as String?;

    Future<List<dynamic>> request() async {
      final client = api;
      if (client == null || body['offline'] == true) {
        throw const FormApiException(ApiFailure.unavailable);
      }
      final history = await cached();
      final recentLooks = history
          .where((c) => c.look.isReady)
          .take(12)
          .map(
            (c) => {
              'itemIds': c.look.wardrobeItemIds,
              'concept': c.look.concept?.toJson(),
            },
          )
          .toList();

      final likedOutfits = <Map<String, dynamic>>[];
      if (collections != null) {
        final byLookId = {
          for (final c in history) c.look.id: c.look,
        };
        final byItemId = {
          for (final c in readyItems) c.id: c,
        };
        for (final collection in await collections!.cached()) {
          for (final lid in collection.lookIds.take(10)) {
            final look = byLookId[lid];
            if (look == null) continue;
            final outfit = <Map<String, dynamic>>[];
            for (final iid in look.wardrobeItemIds) {
              final item = byItemId[iid];
              if (item == null) continue;
              outfit.add({
                'name': item.metadata.name,
                'category': item.metadata.category,
                'colors': item.metadata.colors,
                if (item.traits != null)
                  'traits': {
                    'warmth': item.traits!.warmth,
                    'kind': item.traits!.kind,
                    'formality': item.traits!.formality,
                  },
              });
            }
            if (outfit.isNotEmpty) {
              likedOutfits.add({
                'collection': collection.name,
                'outfit': outfit,
              });
            }
          }
        }
      }

      return client.withJobSlot(() async {
        final submitted = await client.request(
          'v1/pipeline/propose-looks',
          method: 'POST',
          data: {
            'candidates': [
              for (final entry in readyItems)
                {
                  'id': entry.id,
                  'metadata': entry.metadata.toJson(),
                  if (entry.traits != null) ...{
                    'warmth': entry.traits!.warmth,
                    'kind': entry.traits!.kind,
                    'formality': entry.traits!.formality,
                  },
                  'createdAt': entry.createdAt.toUtc().toIso8601String(),
                },
            ],
            'exactItemIds': exactItemIds,
            'categories': [
              ...categories,
              if (weather != null)
                ?layerCategory(readyItems, weather, exactItemIds),
            ],
            'occasion': occasion,
            'style': style,
            'completion': completion,
            'count': count,
            'excludedItemIds': excludedItemIds,
            'recentLooks': recentLooks,
            'siblingLooks': [
              for (final s in keptOpen)
                {
                  'itemIds': s.wardrobeItemIds,
                  'concept': s.concept?.toJson(),
                },
            ],
            'likedOutfits': likedOutfits.take(40).toList(),
            'shotWeights': await shotWeights(),
          },
        );
        final jobId = submitted['jobId'] as String?;
        if (jobId == null || jobId.isEmpty) {
          throw const FormApiException(ApiFailure.incompatible);
        }
        final result = await client.pollPipelineJob(jobId);
        return result['proposals'] as List<dynamic>? ?? const [];
      });
    }

    late final List<dynamic> rawProposals;
    try {
      rawProposals = await request();
    } on FormApiException catch (error) {
      if (error.failure != ApiFailure.unavailable || !quick) {
        rethrow;
      }
      rawProposals = localProposals(
        pool: readyItems,
        exact: exactItemIds,
        weather: weather,
        occasion: occasion,
        count: count,
        recent: keptOpen.expand((look) => look.wardrobeItemIds),
      );
    }
    final now = DateTime.now().toUtc();
    final created = <Look>[
      for (final raw in rawProposals.cast<Map<String, dynamic>>())
        Look(
          id: newIdempotencyKey(),
          state: 'proposed',
          assetId: null,
          wardrobeItemIds: (raw['itemIds'] as List<dynamic>).cast<String>(),
          characterSheetId: null,
          parentLookId: null,
          concept: raw['concept'] is Map<String, dynamic>
              ? LookConcept.fromJson(raw['concept'] as Map<String, dynamic>)
              : null,
          settings: LookSettings(
            occasion: occasion,
            style: style,
            completion: completion,
            categories: categories,
          ),
          model: 'gpt-image-2.5-flare',
          quality: 'low',
          size: '768x960',
          providerRequestId: null,
          costMicrounits: null,
          failureCategory: null,
          createdAt: now,
          finishedAt: now,
          reasons: [
            for (final r in (raw['reasons'] as List<dynamic>? ?? const []))
              LookReason.fromJson(r as Map<String, dynamic>),
          ],
        ),
    ];

    // Merge against latest open proposals so picks/adjustments made during
    // the network call are not overwritten.
    final latestOpen = await proposals();
    final mergedBase = append
        ? latestOpen.where((l) => !discardLookIds.contains(l.id)).toList()
        : <Look>[];
    await _saveProposals([...mergedBase, ...created]);
  }

  /// Applies swipe marks to open local proposals in place.
  Future<List<Look>> adjustProposals({
    List<String> keep = const [],
    List<String> exclude = const [],
    List<String> except = const [],
    LookWeather? weather,
  }) async {
    final open = await proposals();
    final items = await wardrobe?.cached() ?? const <CachedItem>[];
    final byId = {for (final c in items) c.item.id: c.item};
    final pool = items
        .map((c) => c.item)
        .where(
          (i) => i.state != 'archived' && i.currentShelfImageVersionId != null,
        )
        .toList();

    if (weather != null) {
      pool.sort((a, b) => weather.score(b).compareTo(weather.score(a)));
    }

    bool sameSlot(String a, String b) {
      if (a == b) return true;
      const lower = {'pants', 'skirt'};
      const outer = {'jacket', 'coat'};
      const dressSlots = {'dress', 'top', 'pants', 'skirt'};
      if (lower.contains(a) && lower.contains(b)) return true;
      if (outer.contains(a) && outer.contains(b)) return true;
      if (a == 'dress') return dressSlots.contains(b);
      if (b == 'dress') return dressSlots.contains(a);
      return false;
    }

    final adjusted = <Look>[];
    for (final look in open) {
      if (except.contains(look.id)) {
        adjusted.add(look);
        continue;
      }
      final current = [
        for (final id in look.wardrobeItemIds)
          if (byId[id] != null) byId[id]!,
      ];
      final keptSet = keep.toSet();
      final gaps = <String>[
        for (final p in current)
          if (exclude.contains(p.id) && !keptSet.contains(p.id))
            p.metadata.category,
      ];
      final next = [
        for (final p in current)
          if (!exclude.contains(p.id) || keptSet.contains(p.id)) p,
      ];
      for (final keptId in keep) {
        final kept = byId[keptId];
        if (kept == null || next.any((p) => p.id == kept.id)) continue;
        next
          ..removeWhere(
            (p) => sameSlot(p.metadata.category, kept.metadata.category),
          )
          ..add(kept);
      }
      for (final category in gaps) {
        if (next.any((p) => sameSlot(p.metadata.category, category))) continue;
        final replacement = pool
            .where(
              (p) =>
                  p.metadata.category == category &&
                  !exclude.contains(p.id) &&
                  !current.any((old) => old.id == p.id),
            )
            .firstOrNull;
        if (replacement != null) next.add(replacement);
      }
      final json = look.toJson()
        ..['wardrobeItemIds'] = [for (final p in next) p.id];
      adjusted.add(Look.fromJson(json));
    }
    await _saveProposals(adjusted);
    return adjusted;
  }

  /// Renders a picked proposal via `/v1/pipeline/generate-look`.
  Future<void> render(String lookId, {required String quality}) async {
    final open = await proposals();
    final target = open.where((l) => l.id == lookId).firstOrNull;
    if (target == null) return;
    await _saveProposals([
      for (final l in open)
        if (l.id != lookId) l,
    ]);
    final activeSheet = await characters?.activeReady();
    final generating = Look(
      id: target.id,
      state: 'generating',
      assetId: null,
      wardrobeItemIds: target.wardrobeItemIds,
      characterSheetId: activeSheet?.id,
      parentLookId: null,
      concept: target.concept,
      settings: target.settings,
      model: 'gpt-image-2.5-flare',
      quality: quality,
      size: '768x960',
      providerRequestId: null,
      costMicrounits: null,
      failureCategory: null,
      createdAt: DateTime.now().toUtc(),
      finishedAt: null,
    );
    await _upsertLook(generating);
    unawaited(
      _runGenerateLook(
        generating,
        mode: 'inspiration',
        style: target.settings?.style ?? 'candid',
        completion: target.settings?.completion ?? 'wardrobe',
        occasion: target.settings?.occasion,
      ),
    );
  }

  // -------------------------------------------------------------------------
  // Look generation (Inspiration & Try-On) via stateless pipeline
  // -------------------------------------------------------------------------

  Future<String> createImage(
    String lookId, {
    required String mode,
    required String idempotencyKey,
    String? baseAssetId,
    String quality = 'low',
    String? style,
  }) async {
    final parent = await _findLook(lookId);
    if (parent == null) {
      throw const FormApiException(ApiFailure.rejected, code: 'look-not-found');
    }
    final activeSheet = mode == 'inspiration'
        ? await characters?.activeReady()
        : null;
    final id = newIdempotencyKey();
    final now = DateTime.now().toUtc();
    final look = Look(
      id: id,
      kind: mode == 'try-on' ? 'try-on' : 'inspiration',
      state: 'generating',
      assetId: null,
      wardrobeItemIds: parent.wardrobeItemIds,
      characterSheetId: activeSheet?.id,
      parentLookId: parent.id,
      baseAssetId: baseAssetId,
      concept: null,
      settings: mode == 'inspiration'
          ? LookSettings(
              occasion: parent.settings?.occasion,
              style: style ?? 'candid',
              completion: 'wardrobe',
              categories: const [],
            )
          : null,
      model: 'gpt-image-2.5-flare',
      quality: quality,
      size: '768x960',
      providerRequestId: null,
      costMicrounits: null,
      failureCategory: null,
      createdAt: now,
      finishedAt: null,
    );
    await _upsertLook(look);
    unawaited(
      _runGenerateLook(
        look,
        mode: mode == 'try-on' ? 'try-on' : 'inspiration',
        style: style ?? 'candid',
        completion: 'wardrobe',
        occasion: parent.settings?.occasion,
      ),
    );
    return id;
  }

  Future<String> create(LookCommand command, List<String> startItemIds) async {
    final lookId = await executeCreate(command);
    await rememberLookStart(lookId, startItemIds);
    await refreshAndNotify();
    return lookId;
  }

  Future<String> executeCreate(LookCommand command) async {
    final body = command.body;
    final exactItemIds =
        (body['exactItemIds'] as List<dynamic>?)?.cast<String>() ?? const [];
    final baseAssetId = body['baseAssetId'] as String?;
    final parentLookId = body['parentLookId'] as String?;
    final quality = (body['quality'] as String?) ?? 'low';
    final style = (body['style'] as String?) ?? 'candid';
    final occasion = body['occasion'] as String?;
    final preserveComposition = (body['preserveComposition'] as bool?) ?? false;
    final reshoot = (body['reshoot'] as bool?) ?? false;
    final completion =
        (body['completion'] as String?) ??
        ((body['completeWithWardrobe'] as bool? ?? true)
            ? 'wardrobe'
            : 'model');
    final categories =
        (body['categories'] as List<dynamic>?)?.cast<String>() ?? const [];

    final parent = parentLookId != null ? await _findLook(parentLookId) : null;
    final itemIds = exactItemIds.isNotEmpty
        ? exactItemIds
        : (parent?.wardrobeItemIds ?? const <String>[]);
    final mode = baseAssetId != null ? 'try-on' : 'inspiration';
    final activeSheet = mode == 'inspiration'
        ? await characters?.activeReady()
        : null;

    final id = newIdempotencyKey();
    final now = DateTime.now().toUtc();
    final look = Look(
      id: id,
      kind: mode,
      state: 'generating',
      assetId: null,
      wardrobeItemIds: itemIds,
      characterSheetId: activeSheet?.id,
      parentLookId: parentLookId,
      baseAssetId: baseAssetId,
      concept: preserveComposition ? parent?.concept : null,
      settings: mode == 'inspiration'
          ? LookSettings(
              occasion: occasion ?? parent?.settings?.occasion,
              style: style,
              completion: completion,
              categories: categories,
            )
          : null,
      model: 'gpt-image-2.5-flare',
      quality: quality,
      size: '768x960',
      providerRequestId: null,
      costMicrounits: null,
      failureCategory: null,
      createdAt: now,
      finishedAt: null,
    );
    await _upsertLook(look);

    unawaited(
      _runGenerateLook(
        look,
        mode: mode,
        style: style,
        completion: completion,
        occasion: occasion ?? parent?.settings?.occasion,
        preserveComposition: preserveComposition,
        referenceAssetId: preserveComposition ? parent?.assetId : null,
        reshoot: reshoot,
        excludeShot: reshoot ? parent?.concept?.shot : null,
      ),
    );
    return id;
  }

  Future<void> execute(LookCommand command) async {
    final deletedId = command.lookId;
    if (deletedId != null && command.method == 'DELETE') {
      final existing = await _findLook(deletedId);
      await (database.delete(
        database.lookRecords,
      )..where((r) => r.scope.equals(scope) & r.id.equals(deletedId))).go();
      if (existing?.assetId != null) await media.delete(existing!.assetId!);
      if (existing?.feedAssetId != null) {
        await media.delete(existing!.feedAssetId!);
      }
      if (collections != null) {
        for (final collection in await collections!.cached()) {
          if (collection.lookIds.contains(deletedId)) {
            await collections!.setLook(
              collection.id,
              deletedId,
              included: false,
            );
          }
        }
      }
      if (!_changes.isClosed) _changes.add(null);
      return;
    }

    if (command.path.endsWith('/retry')) {
      final segments = command.path.split('/');
      final lookId = segments[segments.length - 2];
      final existing = await _findLook(lookId);
      if (existing == null) return;
      final retrying = Look.fromJson({
        ...existing.toJson(),
        'state': 'generating',
        'failureCategory': null,
      });
      await _upsertLook(retrying);
      unawaited(
        _runGenerateLook(
          retrying,
          mode: existing.isTryOn ? 'try-on' : 'inspiration',
          style: existing.settings?.style ?? 'candid',
          completion: existing.settings?.completion ?? 'wardrobe',
          occasion: existing.settings?.occasion,
        ),
      );
    }
  }

  Future<void> _runGenerateLook(
    Look look, {
    required String mode,
    required String style,
    required String completion,
    String? occasion,
    bool preserveComposition = false,
    String? referenceAssetId,
    bool reshoot = false,
    String? excludeShot,
  }) async {
    final client = api;
    if (client == null) {
      await _markFailed(look, 'unavailable');
      return;
    }
    try {
      final cachedItems = await wardrobe?.cached() ?? const <CachedItem>[];
      final byId = {for (final c in cachedItems) c.item.id: c};

      var garmentIds = look.wardrobeItemIds;
      // If no specific items were passed (e.g. random inspiration), pick from
      // the local closet.
      if (garmentIds.isEmpty) {
        garmentIds = cachedItems
            .where(
              (c) =>
                  c.item.state == 'owning' &&
                  c.item.currentShelfImageVersionId != null,
            )
            .take(4)
            .map((c) => c.item.id)
            .toList();
      }

      final garmentsPayload = <Map<String, dynamic>>[];
      final formMap = <String, dynamic>{};

      for (final id in garmentIds) {
        final record = byId[id];
        if (record == null) {
          await _markFailed(look, 'missing-garment-assets');
          return;
        }
        final detail = record.detail ?? await wardrobe?.cachedDetail(id);
        final shelfAssetId = detail?.currentImage?.transparentAssetId;
        final origAssetId =
            detail?.sourcePhoto.assetId ?? record.item.sourcePhotoId;
        final shelfBytes = shelfAssetId != null
            ? await media.readBytes(shelfAssetId)
            : await media.readBytes(record.item.previewIdentity);
        final sourceBytes = await media.readBytes(origAssetId);
        final origBytes = sourceBytes ?? shelfBytes;
        if (shelfBytes == null || origBytes == null) {
          await _markFailed(look, 'missing-garment-assets');
          return;
        }

        final index = garmentsPayload.length;
        garmentsPayload.add({
          'id': record.item.id,
          'name': record.item.metadata.name,
          'category': record.item.metadata.category,
          'colors': record.item.metadata.colors,
          if (record.item.traits != null) ...{
            'kind': record.item.traits!.kind,
            'warmth': record.item.traits!.warmth,
            'formality': record.item.traits!.formality,
          },
          if (sourceBytes != null)
            'boundingBox': (await wardrobe?.storedBoundingBox(id))?.toJson(),
        });
        formMap['garment_shelf_$index'] = MultipartFile.fromBytes(
          shelfBytes,
          filename: 'shelf_$index.png',
        );
        formMap['garment_orig_$index'] = MultipartFile.fromBytes(
          origBytes,
          filename: 'orig_$index.jpg',
        );
      }

      if (garmentsPayload.isEmpty) {
        await _markFailed(look, 'missing-garment-assets');
        return;
      }

      String? identityNote;
      if (mode == 'try-on') {
        final baseBytes = look.baseAssetId != null
            ? await media.readBytes(look.baseAssetId!)
            : null;
        if (baseBytes == null) {
          await _markFailed(look, 'missing-base-photo');
          return;
        }
        formMap['basePhoto'] = MultipartFile.fromBytes(
          baseBytes,
          filename: 'base.jpg',
        );
      } else {
        final sheets = await characters?.cached() ?? const <CharacterSheet>[];
        final sheet =
            (look.characterSheetId != null
                ? sheets.where((s) => s.id == look.characterSheetId).firstOrNull
                : null) ??
            await characters?.activeReady();
        identityNote = sheet?.note;
        final sheetBytes = sheet?.assetId != null
            ? await media.readBytes(sheet!.assetId!)
            : null;
        if (sheetBytes == null) {
          await _markFailed(look, 'missing-character-sheet');
          return;
        }
        formMap['characterSheet'] = MultipartFile.fromBytes(
          sheetBytes,
          filename: 'character.jpg',
        );
      }

      if (preserveComposition && referenceAssetId != null) {
        final refBytes = await media.readBytes(referenceAssetId);
        if (refBytes != null) {
          formMap['referenceImage'] = MultipartFile.fromBytes(
            refBytes,
            filename: 'reference.png',
          );
        }
      }

      final recentLooks = (await cached())
          .where((c) => c.look.isReady && c.look.id != look.id)
          .take(12)
          .map(
            (c) => {
              'itemIds': c.look.wardrobeItemIds,
              'concept': c.look.concept?.toJson(),
            },
          )
          .toList();

      formMap['payload'] = jsonEncode({
        'mode': mode,
        'garments': garmentsPayload,
        'quality': look.quality,
        'size': look.size,
        'style': style,
        'completion': completion,
        'occasion': occasion,
        'identityNote': identityNote,
        'concept': look.concept?.toJson(),
        'preserveComposition': preserveComposition,
        'reshoot': reshoot,
        'excludeShot': excludeShot,
        'shotWeights': await shotWeights(),
        'recentLooks': recentLooks,
        'categories': look.settings?.categories ?? const <String>[],
      });

      final form = FormData.fromMap(formMap);
      final result = await client.withJobSlot(
        () async {
          final submitted = await client.postMultipart(
            'v1/pipeline/generate-look',
            form.clone(),
          );
          final jobId = submitted['jobId'] as String?;
          if (jobId == null || jobId.isEmpty) return null;
          return client.pollPipelineJob(jobId);
        },
        stillWanted: () async => await _findLook(look.id) != null,
      );
      if (result == null) {
        await _markFailed(look, 'incompatible');
        return;
      }
      // Guard against recreating a look deleted or reset while generating.
      if (await _findLook(look.id) == null) return;
      final pngBytes = base64Decode(result['pngBase64'] as String);
      final feedBytes = base64Decode(result['feedWebpBase64'] as String);
      final assetId = newIdempotencyKey();
      final feedAssetId = newIdempotencyKey();
      await media.saveBytes(assetId, pngBytes, extension: 'png');
      await media.saveBytes(feedAssetId, feedBytes, extension: 'webp');

      final ready = Look(
        id: look.id,
        kind: look.kind,
        state: 'ready',
        assetId: assetId,
        feedAssetId: feedAssetId,
        wardrobeItemIds:
            (result['itemIds'] as List<dynamic>?)?.cast<String>() ??
            look.wardrobeItemIds,
        characterSheetId: look.characterSheetId,
        parentLookId: look.parentLookId,
        baseAssetId: look.baseAssetId,
        liked: look.liked,
        concept: result['concept'] is Map<String, dynamic>
            ? LookConcept.fromJson(result['concept'] as Map<String, dynamic>)
            : look.concept,
        settings: look.settings,
        model: (result['model'] as String?) ?? look.model,
        quality: (result['quality'] as String?) ?? look.quality,
        size: (result['size'] as String?) ?? look.size,
        providerRequestId: result['providerRequestId'] as String?,
        costMicrounits: (result['costMicrounits'] as num?)?.toInt(),
        failureCategory: null,
        createdAt: look.createdAt,
        finishedAt: DateTime.now().toUtc(),
      );
      await _upsertLook(ready);
    } on FormApiException catch (error) {
      await _markFailed(look, error.code ?? error.failure.name);
    } on Object {
      await _markFailed(look, 'internal');
    }
  }

  Future<void> _markFailed(Look look, String category) async {
    if (await _findLook(look.id) == null) return;
    final failed = Look(
      id: look.id,
      kind: look.kind,
      state: 'failed',
      assetId: look.assetId,
      feedAssetId: look.feedAssetId,
      wardrobeItemIds: look.wardrobeItemIds,
      characterSheetId: look.characterSheetId,
      parentLookId: look.parentLookId,
      baseAssetId: look.baseAssetId,
      liked: look.liked,
      concept: look.concept,
      settings: look.settings,
      model: look.model,
      quality: look.quality,
      size: look.size,
      providerRequestId: look.providerRequestId,
      costMicrounits: look.costMicrounits,
      failureCategory: category,
      createdAt: look.createdAt,
      finishedAt: DateTime.now().toUtc(),
    );
    await _upsertLook(failed);
  }

  Future<Map<String, List<String>>> loadLookStarts() async {
    final raw = await database.preference(_startsKey);
    if (raw == null || raw.isEmpty) return {};
    try {
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      return decoded.map(
        (key, value) => MapEntry(
          key,
          (value as List<dynamic>).map((entry) => entry as String).toList(),
        ),
      );
    } on Object {
      return {};
    }
  }

  Future<void> rememberLookStart(String lookId, List<String> itemIds) async {
    final starts = await loadLookStarts();
    starts[lookId] = List<String>.from(itemIds);
    await database.setPreference(_startsKey, jsonEncode(starts));
  }

  Future<bool> lookMarked(String lookId, {required bool liked}) async {
    final value = await database.preference(
      (liked ? _likedPrefix : _savedPrefix) + lookId,
    );
    return value == 'true';
  }

  Future<void> setLookMarked(
    String lookId, {
    required bool liked,
    required bool marked,
  }) async {
    await database.setPreference(
      (liked ? _likedPrefix : _savedPrefix) + lookId,
      marked.toString(),
    );
    if (!_changes.isClosed) _changes.add(null);
  }

  Future<void> close() => _changes.close();
}
