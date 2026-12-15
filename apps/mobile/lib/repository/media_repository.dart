import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart';
import 'package:form_mobile/services/app_database.dart';
import 'package:form_mobile/services/form_api.dart';
import 'package:path/path.dart' as path;

/// Local-first media store backed by app-support files and Drift metadata.
/// Locally created user assets are stored with `protected = true` so they are
/// never evicted by cache cleanup.
class MediaRepository {
  MediaRepository(
    this.database,
    this.api,
    this.scope,
    this.directory, {
    this.maxBytes = 200 * 1024 * 1024,
  });

  final AppDatabase database;
  final FormApi? api;
  final String scope;
  final Directory directory;
  final int maxBytes;
  final Map<String, Future<File?>> _pending = {};
  Future<void> _queue = Future.value();

  Future<T> _serial<T>(Future<T> Function() work) {
    final result = _queue.then((_) => work());
    _queue = result.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return result;
  }

  /// Resolves a stored file's path inside the current [directory], surviving
  /// iOS app container path changes across updates.
  File _resolveLocalFile(String storedPath) {
    final direct = File(storedPath);
    if (direct.existsSync()) return direct;
    return File(path.join(directory.path, path.basename(storedPath)));
  }

  /// Stores [bytes] locally under [identity]. Protected by default so
  /// local-first assets are never evicted.
  Future<File> saveBytes(
    String identity,
    Uint8List bytes, {
    String extension = 'bin',
    bool protected = true,
  }) => _serial(() async {
    await directory.create(recursive: true);
    final existing =
        await (database.select(database.mediaCacheEntries)..where(
              (r) => r.scope.equals(scope) & r.assetId.equals(identity),
            ))
            .getSingleOrNull();
    final safeName = identity.replaceAll(RegExp('[^A-Za-z0-9._-]'), '_');
    final file = File(
      path.join(
        directory.path,
        '${DateTime.now().microsecondsSinceEpoch}-$safeName.$extension',
      ),
    );
    await file.writeAsBytes(bytes, flush: true);
    await database
        .into(database.mediaCacheEntries)
        .insertOnConflictUpdate(
          MediaCacheEntriesCompanion.insert(
            scope: scope,
            assetId: identity,
            localPath: file.path,
            byteCount: bytes.length,
            lastAccessedAt: DateTime.now(),
            protected: Value(protected),
          ),
        );
    if (existing != null && existing.localPath != file.path) {
      final oldFile = _resolveLocalFile(existing.localPath);
      if (oldFile.existsSync()) await oldFile.delete();
    }
    return file;
  });

  /// Reads raw bytes for [identity] from local storage, or null if missing.
  Future<Uint8List?> readBytes(String identity) async {
    final file = await _cachedFile(identity);
    if (file == null) return null;
    return file.readAsBytes();
  }

  /// Removes a single stored asset from disk and Drift.
  Future<void> delete(String identity) => _serial(() async {
    final entry =
        await (database.select(database.mediaCacheEntries)..where(
              (r) => r.scope.equals(scope) & r.assetId.equals(identity),
            ))
            .getSingleOrNull();
    if (entry != null) await _remove(entry);
  });

  Future<File?> load(
    String identity, {
    String? previewPath,
    bool online = true,
  }) async {
    final cached = await _cachedFile(identity);
    if (cached != null) return cached;
    if (!online || api == null || previewPath == null) return null;
    return _pending.putIfAbsent(
      identity,
      () =>
          _serial(() async {
            final entry =
                await (database.select(database.mediaCacheEntries)..where(
                      (r) => r.scope.equals(scope) & r.assetId.equals(identity),
                    ))
                    .getSingleOrNull();
            try {
              final bytes = await api!.bytes(previewPath);
              if (bytes.length > maxBytes && !(entry?.protected ?? false)) {
                return null;
              }
              await directory.create(recursive: true);
              final file = File(
                path.join(
                  directory.path,
                  '${DateTime.now().microsecondsSinceEpoch}-'
                  '${identity.hashCode}.media',
                ),
              );
              await file.writeAsBytes(bytes, flush: true);
              await database
                  .into(database.mediaCacheEntries)
                  .insertOnConflictUpdate(
                    MediaCacheEntriesCompanion.insert(
                      scope: scope,
                      assetId: identity,
                      localPath: file.path,
                      byteCount: bytes.length,
                      lastAccessedAt: DateTime.now(),
                      protected: Value(entry?.protected ?? false),
                    ),
                  );
              await _evict(except: identity);
              return file;
            } on Exception {
              return null;
            }
          }).whenComplete(() {
            unawaited(_pending.remove(identity));
          }),
    );
  }

  Future<File?> _cachedFile(String identity) async {
    final entry =
        await (database.select(
              database.mediaCacheEntries,
            )..where((r) => r.scope.equals(scope) & r.assetId.equals(identity)))
            .getSingleOrNull();
    if (entry == null) return null;
    final file = _resolveLocalFile(entry.localPath);
    if (!file.existsSync()) return null;
    await (database.update(
      database.mediaCacheEntries,
    )..where((r) => r.scope.equals(scope) & r.assetId.equals(identity))).write(
      MediaCacheEntriesCompanion(lastAccessedAt: Value(DateTime.now())),
    );
    return file;
  }

  Future<void> _remove(MediaCacheEntry entry) async {
    final file = _resolveLocalFile(entry.localPath);
    if (file.existsSync()) await file.delete();
    await (database.delete(database.mediaCacheEntries)..where(
          (r) => r.scope.equals(entry.scope) & r.assetId.equals(entry.assetId),
        ))
        .go();
  }

  Future<void> _evict({String? except}) async {
    final entries = await (database.select(
      database.mediaCacheEntries,
    )..orderBy([(r) => OrderingTerm.asc(r.lastAccessedAt)])).get();
    var total = entries.fold(0, (n, e) => n + e.byteCount);
    for (final entry in entries) {
      if (total <= maxBytes) break;
      if (entry.protected ||
          (entry.scope == scope && entry.assetId == except)) {
        continue;
      }
      await _remove(entry);
      total -= entry.byteCount;
    }
  }

  Future<void> protect(String identity, {required bool protected}) => _serial(
    () async {
      await (database.update(database.mediaCacheEntries)
            ..where((r) => r.scope.equals(scope) & r.assetId.equals(identity)))
          .write(MediaCacheEntriesCompanion(protected: Value(protected)));
    },
  );

  Future<void> settle() => _queue;

  Future<void> clearDownloaded() => _serial(() async {
    final entries = await (database.select(
      database.mediaCacheEntries,
    )..where((r) => r.protected.equals(false))).get();
    for (final entry in entries) {
      await _remove(entry);
    }
  });

  Future<void> clearScope() => _serial(() async {
    final entries = await (database.select(
      database.mediaCacheEntries,
    )..where((r) => r.scope.equals(scope))).get();
    for (final entry in entries) {
      await _remove(entry);
    }
  });
}
