import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:form_mobile/models/look_weather.dart';
import 'package:form_mobile/models/wardrobe.dart';
import 'package:form_mobile/repository/look_repository.dart';
import 'package:form_mobile/repository/media_repository.dart';
import 'package:form_mobile/repository/proposal_pool.dart';
import 'package:form_mobile/repository/wardrobe_repository.dart';
import 'package:form_mobile/repository/weather_repository.dart';
import 'package:form_mobile/services/app_database.dart';
import 'package:form_mobile/services/form_api.dart';

import 'support/fake_server.dart';
import 'support/wardrobe_fixtures.dart';

WardrobeItem _item(String kind, String category, String warmth) {
  final json = itemJson(id: kind);
  (json['metadata'] as Map<String, dynamic>)['category'] = category;
  (json['traits'] as Map<String, dynamic>)
    ..['kind'] = kind
    ..['warmth'] = warmth;
  return WardrobeItem.fromJson(json);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'German postcode lookup works offline and retains leading zeroes',
    () async {
      final db = AppDatabase(NativeDatabase.memory());
      final repository = WeatherRepository(db);
      addTearDown(db.close);
      addTearDown(repository.close);

      final result = (await repository.search(' 66113 ', 'de')).single;
      expect(result.name, 'Saarbrücken');
      expect(result.region, 'Saarland');
      expect(result.country, 'Deutschland');
      expect(result.latitude, closeTo(49.24, 0.05));
      expect(result.longitude, closeTo(6.98, 0.05));
      await repository.save(result);
      expect((await repository.city())!.toJson(), result.toJson());
      final places = await repository.search('01067', 'en');
      expect(places.first.name, 'Dresden');
      expect(places.first.postcode, '01067');
      expect(places.first.latitude, closeTo(51.05, 0.05));
      expect(places.length, greaterThan(1));
      expect(await repository.search('00000', 'de'), isEmpty);
      expect(await repository.search('6611', 'de'), isEmpty);
    },
  );

  test(
    'two-day forecast keeps simultaneous rain and UV, distinguishes snow',
    () {
      final days = WeatherRepository.parseDays({
        'temperature_2m_min': [13.2, -4],
        'temperature_2m_max': [28.1, 1],
        'weather_code': [95, 86],
        'uv_index_max': [6.1, null],
      });
      expect(days.first.weather.rain, isTrue);
      expect(days.first.weather.sun, isTrue);
      expect(days.first.weather.warmth, 'light');
      expect(days.last.weather.snow, isTrue);
      expect(days.last.weather.rain, isFalse);
      expect(days.last.weather.warmth, 'warm');
    },
  );

  test('seasonal fallback reverses in the southern hemisphere', () {
    expect(LookWeather.season(DateTime(2026, 12), 52).warmth, 'warm');
    expect(LookWeather.season(DateTime(2026, 12), -36).warmth, 'light');
    expect(LookWeather.season(DateTime(2026, 4), 52).warmth, 'mid');
  });

  final closet = [
    _item('t-shirt', 'top', 'light'),
    _item('sweater', 'top', 'warm'),
    _item('jeans', 'pants', 'mid'),
    _item('boots', 'shoes', 'warm'),
    _item('sandals', 'shoes', 'light'),
    _item('coat', 'coat', 'warm'),
    _item('sunglasses', 'accessory', 'mid'),
    _item('rain jacket', 'jacket', 'mid'),
    _item('blazer', 'jacket', 'mid'),
  ];

  test('trainers do not receive a rain gear bonus', () {
    const rain = LookWeather('mid', rain: true);
    expect(
      rain.score(_item('trainers', 'shoes', 'mid')),
      lessThan(rain.score(_item('boots', 'shoes', 'mid'))),
    );
  });

  test('curation retains exact picks and a sole bottom, prefers rain gear', () {
    final candidates = weatherCandidates(
      closet,
      const LookWeather('warm', rain: true),
      ['t-shirt'],
    );
    final ids = candidates.map((item) => item.id);
    expect(
      ids,
      containsAll(['t-shirt', 'sweater', 'jeans', 'rain jacket', 'boots']),
    );
    expect(ids, isNot(contains('sandals')));
    expect(ids, isNot(contains('blazer')));
  });

  test(
    'planner receives suitable candidates and a layer, without location data',
    () async {
      final db = AppDatabase(NativeDatabase.memory());
      Map<String, dynamic>? sent;
      final adapter = FakeServer((request) async {
        if (request.path == 'v1/pipeline/propose-looks') {
          sent = request.data as Map<String, dynamic>;
          return jsonResponse('{"jobId":"test"}', 202);
        }
        return jsonResponse('{"status":"completed","result":{"proposals":[]}}');
      });
      final api = FormApi(Dio()..httpClientAdapter = adapter);
      final media = MediaRepository(db, api, 'test', Directory.systemTemp);
      final wardrobe = WardrobeRepository(db, api, 'test', media);
      final looks = LookRepository(db, api, 'test', media, wardrobe: wardrobe);
      addTearDown(api.close);
      addTearDown(db.close);
      addTearDown(wardrobe.close);
      addTearDown(looks.close);
      for (final item in closet) {
        await db
            .into(db.wardrobeRecords)
            .insert(
              WardrobeRecordsCompanion.insert(
                scope: 'test',
                id: item.id,
                itemJson: jsonEncode(item),
              ),
            );
      }
      await looks.propose(const {
        'weather': LookWeather('warm', rain: true),
        'allowLocal': true,
        'exactItemIds': ['t-shirt'],
      });
      expect(sent!['categories'], ['jacket']);
      expect(sent!['exactItemIds'], ['t-shirt']);
      expect(sent!.keys, isNot(contains('weather')));
      expect(sent!.keys, isNot(contains('allowLocal')));
      expect(jsonEncode(sent!['candidates']), isNot(contains('sandals')));
      expect(jsonEncode(sent!['candidates']), contains('rain jacket'));
    },
  );

  test(
    'offline deck respects anchors, changing weather, exclusions and saving',
    () async {
      final db = AppDatabase(NativeDatabase.memory());
      final media = MediaRepository(db, null, 'test', Directory.systemTemp);
      final wardrobe = WardrobeRepository(db, null, 'test', media);
      final looks = LookRepository(db, null, 'test', media, wardrobe: wardrobe);
      addTearDown(db.close);
      addTearDown(wardrobe.close);
      addTearDown(looks.close);
      for (final item in closet) {
        await db
            .into(db.wardrobeRecords)
            .insert(
              WardrobeRecordsCompanion.insert(
                scope: 'test',
                id: item.id,
                itemJson: jsonEncode(item),
              ),
            );
      }
      await looks.propose(const {
        'offline': true,
        'allowLocal': true,
        'weather': LookWeather('light', sun: true),
      });
      final summer = await looks.proposals();
      expect(summer, hasLength(3));
      for (final card in summer) {
        expect(
          card.wardrobeItemIds,
          unorderedEquals(['t-shirt', 'jeans', 'sandals', 'sunglasses']),
        );
      }
      await looks.propose(
        const {
          'offline': true,
          'allowLocal': true,
          'weather': LookWeather('warm', snow: true),
          'exactItemIds': ['t-shirt'],
          'occasion': 'casual',
        },
        excludedItemIds: ['rain jacket', 'blazer'],
      );
      final winter = (await looks.proposals()).first;
      expect(
        winter.wardrobeItemIds,
        unorderedEquals(['t-shirt', 'jeans', 'coat', 'boots']),
      );
      await looks.keepProposal(winter.id);
      expect((await looks.cached()).single.look.settings?.occasion, 'casual');
    },
  );
}
