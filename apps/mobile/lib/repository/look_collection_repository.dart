import 'dart:convert';

import 'package:form_mobile/services/app_database.dart';
import 'package:form_mobile/services/form_api.dart';
import 'package:form_mobile/utils/idempotency_key.dart';

/// A Sammlung: a named group of looks, e.g. "🌴 Urlaub".
class LookCollection {
  const LookCollection({
    required this.id,
    required this.name,
    required this.emoji,
    this.lookIds = const [],
  });

  factory LookCollection.fromJson(Map<String, dynamic> json) => LookCollection(
    id: json['id'] as String,
    name: json['name'] as String,
    emoji: json['emoji'] as String,
    lookIds: (json['lookIds'] as List<dynamic>).cast<String>(),
  );

  final String id;
  final String name;
  final String emoji;

  /// Newest first.
  final List<String> lookIds;

  LookCollection withLook(String lookId, {required bool included}) =>
      LookCollection(
        id: id,
        name: name,
        emoji: emoji,
        lookIds: [
          if (included) lookId,
          for (final id in lookIds)
            if (id != lookId) id,
        ],
      );

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'emoji': emoji,
    'lookIds': lookIds,
  };
}

/// Sammlungen are stored locally in Drift preferences.
class LookCollectionRepository {
  LookCollectionRepository(this.database, this.api, this.scope);

  final AppDatabase database;
  // Kept for constructor compatibility with tests/callers.
  final FormApi? api;
  final String scope;

  String get _cacheKey => 'look-collections:$scope';

  Future<List<LookCollection>> cached() async {
    final raw = await database.preference(_cacheKey);
    if (raw == null || raw.isEmpty) return const [];
    try {
      return _parse(jsonDecode(raw) as List<dynamic>);
    } on Object {
      return const [];
    }
  }

  Future<List<LookCollection>> refresh() => cached();

  Future<void> remember(List<LookCollection> collections) =>
      database.setPreference(
        _cacheKey,
        jsonEncode([for (final c in collections) c.toJson()]),
      );

  Future<LookCollection> create({
    required String name,
    required String emoji,
  }) async {
    final current = await cached();
    final created = LookCollection(
      id: newIdempotencyKey(),
      name: name.trim(),
      emoji: emoji,
    );
    await remember([created, ...current]);
    return created;
  }

  Future<void> update(
    String collectionId, {
    required String name,
    required String emoji,
  }) async {
    final current = await cached();
    final updated = [
      for (final c in current)
        if (c.id == collectionId)
          LookCollection(
            id: c.id,
            name: name.trim(),
            emoji: emoji,
            lookIds: c.lookIds,
          )
        else
          c,
    ];
    await remember(updated);
  }

  Future<void> delete(String collectionId) async {
    final current = await cached();
    await remember([
      for (final c in current)
        if (c.id != collectionId) c,
    ]);
  }

  Future<void> setLook(
    String collectionId,
    String lookId, {
    required bool included,
  }) async {
    final current = await cached();
    final updated = [
      for (final c in current)
        if (c.id == collectionId)
          c.withLook(lookId, included: included)
        else
          c,
    ];
    await remember(updated);
  }

  static List<LookCollection> _parse(List<dynamic> json) => [
    for (final entry in json)
      LookCollection.fromJson(entry as Map<String, dynamic>),
  ];
}
