import 'dart:async';
import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:form_mobile/models/look.dart';
import 'package:form_mobile/repository/media_repository.dart';
import 'package:form_mobile/services/app_database.dart';
import 'package:form_mobile/services/form_api.dart';
import 'package:form_mobile/utils/idempotency_key.dart';

/// Local-first repository for character sheets stored in Drift +
/// MediaRepository.
class CharacterSheetRepository {
  CharacterSheetRepository(
    this.api, {
    required this.database,
    required this.scope,
    this.media,
  });

  final FormApi? api;
  final AppDatabase database;
  final String scope;
  final MediaRepository? media;
  final _changes = StreamController<void>.broadcast();
  Stream<void> get changes => _changes.stream;

  Future<List<CharacterSheet>> cached() async {
    final rows = await (database.select(
      database.characterRecords,
    )..where((r) => r.scope.equals(scope))).get();
    return sort(
      rows
          .map(
            (r) => CharacterSheet.fromJson(
              jsonDecode(r.sheetJson) as Map<String, dynamic>,
            ),
          )
          .toList(),
    );
  }

  static List<CharacterSheet> sort(List<CharacterSheet> sheets) =>
      sheets..sort((a, b) {
        final date = b.createdAt.compareTo(a.createdAt);
        return date == 0 ? a.id.compareTo(b.id) : date;
      });

  Future<List<CharacterSheet>> fetch() async {
    final records = await cached();
    if (!_changes.isClosed) _changes.add(null);
    return records;
  }

  Future<CharacterSheet?> activeReady() async =>
      (await cached()).where((s) => s.isActiveReady).firstOrNull;

  Future<void> activate(String id, String key) async {
    await database.transaction(() async {
      for (final sheet in await cached()) {
        final json = sheet.toJson()..['active'] = sheet.id == id;
        await (database.update(
          database.characterRecords,
        )..where((r) => r.scope.equals(scope) & r.id.equals(sheet.id))).write(
          CharacterRecordsCompanion(sheetJson: Value(jsonEncode(json))),
        );
      }
    });
    if (!_changes.isClosed) _changes.add(null);
  }

  Future<void> delete(String id) async {
    final sheets = await cached();
    final target = sheets.where((s) => s.id == id).firstOrNull;
    await (database.delete(
      database.characterRecords,
    )..where((r) => r.scope.equals(scope) & r.id.equals(id))).go();
    if (target?.assetId != null) {
      await media?.delete(target!.assetId!);
    }
    if (!_changes.isClosed) _changes.add(null);
  }

  Future<String> create(String assetId, String note, String key) async {
    final id = newIdempotencyKey();
    final now = DateTime.now().toUtc();
    final trimmedNote = note.trim();
    final sheet = CharacterSheet(
      id: id,
      state: 'ready',
      referenceAssetIds: [assetId],
      note: trimmedNote.isEmpty ? null : trimmedNote,
      assetId: assetId,
      active: true,
      model: 'photo-collage-v1',
      quality: 'high',
      size: '864x1536',
      providerRequestId: null,
      costMicrounits: 0,
      failureCategory: null,
      createdAt: now,
      finishedAt: now,
    );
    await database.transaction(() async {
      for (final existing in await cached()) {
        if (!existing.active) continue;
        final json = existing.toJson()..['active'] = false;
        await (database.update(database.characterRecords)..where(
              (r) => r.scope.equals(scope) & r.id.equals(existing.id),
            ))
            .write(
              CharacterRecordsCompanion(sheetJson: Value(jsonEncode(json))),
            );
      }
      await database
          .into(database.characterRecords)
          .insert(
            CharacterRecordsCompanion.insert(
              scope: scope,
              id: sheet.id,
              sheetJson: jsonEncode(sheet.toJson()),
            ),
          );
    });
    if (!_changes.isClosed) _changes.add(null);
    return id;
  }

  Future<void> close() => _changes.close();
}
