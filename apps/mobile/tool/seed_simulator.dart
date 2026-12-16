// Run with scripts/seed-simulator.py. Using the real Drift schema and DTOs
// makes a stale backup mapping fail before installing anything on the device.
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:form_mobile/models/look.dart';
import 'package:form_mobile/models/wardrobe.dart';
import 'package:form_mobile/repository/look_json.dart';
import 'package:form_mobile/repository/wardrobe_repository.dart';
import 'package:form_mobile/services/app_database.dart';

void main() {
  test(
    'build local wardrobe from the backup',
    () async {
      final stage = Platform.environment['FORM_SEED_STAGE']!;
      final json =
          jsonDecode(File('$stage/manifest.json').readAsStringSync())
              as Map<String, dynamic>;
      final scope = json['scope'] as String;
      List<Map<String, dynamic>> rows(String key) =>
          (json[key] as List<dynamic>).cast<Map<String, dynamic>>();
      final media = (json['media'] as Map<String, dynamic>)
          .cast<String, String>();
      final db = AppDatabase(NativeDatabase(File('$stage/form.sqlite')));
      addTearDown(db.close);
      final directory = Directory('$stage/media')..createSync();
      final now = DateTime.now();
      await db.transaction(() async {
        for (final row in rows('details')) {
          final detail = ItemDetail.fromJson(row);
          final item = detail.wardrobeItem;
          expect(media.containsKey(detail.sourcePhoto.assetId), isTrue);
          for (final version in detail.shelfImageVersions) {
            expect(media.containsKey(version.transparentAssetId), isTrue);
            expect(media.containsKey(version.keyedAssetId), isTrue);
          }
          if (item.currentShelfImageVersionId != null) {
            expect(detail.currentImage, isNotNull);
          }
          final preview =
              detail.currentImage?.transparentAssetId ??
              detail.sourcePhoto.assetId;
          media[item.previewIdentity] = media[preview]!;
          await db
              .into(db.wardrobeRecords)
              .insert(
                WardrobeRecordsCompanion.insert(
                  scope: scope,
                  id: item.id,
                  itemJson: jsonEncode(item),
                  detailJson: Value(jsonEncode(detail)),
                ),
              );
        }
        for (final row in rows('looks')) {
          final look = Look.fromJson(normalizeLookJson(row));
          for (final id in [
            ?look.assetId,
            ?look.feedAssetId,
            ?look.baseAssetId,
          ]) {
            expect(media.containsKey(id), isTrue);
          }
          await db
              .into(db.lookRecords)
              .insert(
                LookRecordsCompanion.insert(
                  scope: scope,
                  id: look.id,
                  lookJson: jsonEncode(look),
                  createdAt: look.createdAt,
                ),
              );
        }
        for (final row in rows('sheets')) {
          final sheet = CharacterSheet.fromJson(row);
          expect(media.containsKey(sheet.assetId), isTrue);
          for (final reference in sheet.referenceAssetIds) {
            expect(media.containsKey(reference), isTrue);
          }
          await db
              .into(db.characterRecords)
              .insert(
                CharacterRecordsCompanion.insert(
                  scope: scope,
                  id: sheet.id,
                  sheetJson: jsonEncode(sheet),
                ),
              );
        }
        for (final entry in media.entries) {
          final name = entry.key.replaceAll(RegExp('[^A-Za-z0-9._-]'), '_');
          final copy = File(entry.value).copySync('${directory.path}/$name');
          await db
              .into(db.mediaCacheEntries)
              .insert(
                MediaCacheEntriesCompanion.insert(
                  scope: scope,
                  assetId: entry.key,
                  localPath: name,
                  byteCount: copy.lengthSync(),
                  lastAccessedAt: now,
                  protected: const Value(true),
                ),
              );
        }
        for (final (collection, key) in [
          ('wardrobe', 'details'),
          ('feed', 'looks'),
        ]) {
          await db
              .into(db.collectionSummaries)
              .insert(
                CollectionSummariesCompanion.insert(
                  scope: scope,
                  collection: collection,
                  count: rows(key).length,
                  updatedAt: now,
                ),
              );
        }
        await db.setPreference('onboarding-seen', 'true');
        await db.setPreference('language', 'de');
        await db.setPreference(
          'look-collections:$scope',
          jsonEncode(json['collections']),
        );
        await db.setPreference(
          'try-on-photos:$scope',
          jsonEncode(json['bases']),
        );
        await db.setPreference(
          'weather-city',
          jsonEncode({'name': 'Berlin', 'latitude': 52.52, 'longitude': 13.41}),
        );
      });
      stdout.writeln(
        '${rows("details").length} items, ${rows("looks").length} looks, '
        '${rows("sheets").length} sheets, ${media.length} media entries.',
      );
    },
    timeout: const Timeout(Duration(minutes: 2)),
  );
}
