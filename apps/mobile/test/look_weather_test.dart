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
    'Bright Sky hours fold into local days with rain and snow',
    () {
      final today = DateTime(2026, 7, 2);
      Map<String, dynamic> hour(
        int day,
        int time,
        double temperature,
        String condition,
      ) => {
        'timestamp': today
            .add(Duration(days: day, hours: time))
            .toUtc()
            .toIso8601String(),
        'temperature': temperature,
        'condition': condition,
        'cloud_cover': 90,
        'precipitation': condition == 'rain' ? 1.2 : 0,
      };
      final days = WeatherRepository.parseDays([
        // A cold night outside the daytime window still sets the low.
        hour(0, 3, 13.2, 'snow'),
        for (var time = 7; time <= 21; time++)
          hour(
            0,
            time,
            18 + time / 2,
            time.isEven ? 'rain' : 'dry',
          ),
        for (var time = 0; time < 24; time++)
          hour(1, time, -4 + time / 5, 'snow'),
        // The day after tomorrow is ignored.
        hour(2, 12, 30, 'thunderstorm'),
      ], today);
      expect(days.first.low, 13);
      expect(days.first.high, 29);
      expect(days.first.weather.rain, isTrue);
      expect(days.first.weather.sun, isFalse);
      expect(days.first.weather.warmth, 'light');
      expect(days.last.weather.snow, isTrue);
      expect(days.last.weather.rain, isFalse);
      expect(days.last.weather.warmth, 'warm');
    },
  );

  test('a warm clear day counts as sunny, a cloudy one does not', () {
    final today = DateTime(2026, 7, 2);
    List<Map<String, dynamic>> day(int offset, int cloud) => [
      for (var time = 0; time < 24; time++)
        {
          'timestamp': today
              .add(Duration(days: offset, hours: time))
              .toUtc()
              .toIso8601String(),
          'temperature': 24.0,
          'condition': 'dry',
          'cloud_cover': cloud,
        },
    ];
    final days = WeatherRepository.parseDays([
      ...day(0, 10),
      ...day(1, 95),
    ], today);
    expect(days.first.code, 0);
    expect(days.first.weather.sun, isTrue);
    expect(days.last.code, 3);
    expect(days.last.weather.sun, isFalse);
  });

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
