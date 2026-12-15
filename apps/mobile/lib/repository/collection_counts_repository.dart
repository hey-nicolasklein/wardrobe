import 'package:drift/drift.dart';
import 'package:form_mobile/repository/cached_repository.dart';
import 'package:form_mobile/services/app_database.dart';
import 'package:form_mobile/services/form_api.dart';

enum Collection { feed, wardrobe }

/// Counts Feed and Wardrobe items directly from the local Drift database.
class CollectionCountsRepository {
  const CollectionCountsRepository(this._database, this._api, this._scope);

  final AppDatabase _database;
  // Kept for constructor compatibility with tests/callers.
  // ignore: unused_field
  final FormApi? _api;
  final String _scope;

  CachedRepository<int> collection(Collection collection) => CachedRepository(
    readCache: () async =>
        (await (_database.select(_database.collectionSummaries)..where(
                  (row) =>
                      row.scope.equals(_scope) &
                      row.collection.equals(collection.name),
                ))
                .getSingleOrNull())
            ?.count,
    fetch: () async {
      if (collection == Collection.feed) {
        final rows = await (_database.select(
          _database.lookRecords,
        )..where((row) => row.scope.equals(_scope))).get();
        return rows.length;
      }
      final rows = await (_database.select(
        _database.wardrobeRecords,
      )..where((row) => row.scope.equals(_scope))).get();
      return rows.length;
    },
    writeCache: (count) async {
      await _database
          .into(_database.collectionSummaries)
          .insertOnConflictUpdate(
            CollectionSummariesCompanion.insert(
              scope: _scope,
              collection: collection.name,
              count: count,
              updatedAt: DateTime.now().toUtc(),
            ),
          );
    },
  );
}
