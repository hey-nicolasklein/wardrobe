import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:form_mobile/models/look_weather.dart';
import 'package:form_mobile/services/app_database.dart';

class WeatherCity {
  const WeatherCity(
    this.name,
    this.latitude,
    this.longitude, {
    this.region,
    this.country,
    this.postcode,
  }) : fromDevice = false;

  /// Limit precision to roughly a kilometre before leaving the picker.
  WeatherCity.current(this.name, double lat, double lon)
    : latitude = (lat * 100).round() / 100,
      longitude = (lon * 100).round() / 100,
      fromDevice = true,
      region = null,
      country = null,
      postcode = null;

  factory WeatherCity.fromJson(Map<String, dynamic> json) => WeatherCity(
    json['name'] as String,
    (json['latitude'] as num).toDouble(),
    (json['longitude'] as num).toDouble(),
    region: json['region'] as String?,
    country: json['country'] as String?,
    postcode: json['postcode'] as String?,
  );

  final bool fromDevice;
  final String name;
  final double latitude;
  final double longitude;
  final String? region;
  final String? country;
  final String? postcode;

  Map<String, dynamic> toJson() => {
    'name': name,
    'latitude': latitude,
    'longitude': longitude,
    if (region != null) 'region': region,
    if (country != null) 'country': country,
    if (postcode != null) 'postcode': postcode,
  };
}

/// Public Open-Meteo calls use a separate client without FORM auth headers.
class WeatherRepository {
  WeatherRepository(this._db)
    : _client = Dio(
        BaseOptions(
          connectTimeout: const Duration(seconds: 5),
          receiveTimeout: const Duration(seconds: 5),
        ),
      );

  final AppDatabase _db;
  final Dio _client;

  Future<WeatherCity?> city() async {
    final value = await _db.preference('weather-city');
    if (value == null || value.isEmpty) return null;
    return WeatherCity.fromJson(jsonDecode(value) as Map<String, dynamic>);
  }

  Future<void> save(WeatherCity? city) async {
    if (city?.fromDevice ?? false) return;
    await _db.setPreference(
      'weather-city',
      city == null ? '' : jsonEncode(city),
    );
  }

  // Keep the text compact and only materialize the matching places.
  static String _decodePostcodes(ByteData bytes) =>
      utf8.decode(gzip.decode(Uint8List.sublistView(bytes)));

  static Future<String> _loadPostcodes() async {
    final bytes = await rootBundle.load('assets/weather/de-postcodes.tsv.gz');
    return compute(_decodePostcodes, bytes);
  }

  static final Future<String> _postcodes = _loadPostcodes();

  Future<List<WeatherCity>> search(String input, String language) async {
    final query = input.trim();
    if (query.isEmpty) return [];
    if (RegExp(r'^\d+$').hasMatch(query)) {
      if (query.length != 5) return [];
      final rows = RegExp(
        '^$query\t(.+)',
        multiLine: true,
      ).allMatches(await _postcodes);
      return [
        for (final row in rows)
          if (row[1]!.split('\t') case [
            final name,
            final region,
            final lat,
            final lon,
          ])
            WeatherCity(
              name,
              double.parse(lat),
              double.parse(lon),
              postcode: query,
              region: region,
              country: language == 'de' ? 'Deutschland' : 'Germany',
            ),
      ];
    }
    final result = await _client.get<Map<String, dynamic>>(
      'https://geocoding-api.open-meteo.com/v1/search',
      queryParameters: {'name': query, 'language': language, 'count': 6},
    );
    final rows = result.data?['results'] as List<dynamic>? ?? [];
    return [
      for (final row in rows.cast<Map<String, dynamic>>())
        WeatherCity.fromJson({
          ...row,
          'region': row['admin1'],
          'country': row['country'] ?? row['country_code'],
        }),
    ];
  }

  Future<List<ForecastDay>> forecast(WeatherCity city) async {
    final result = await _client.get<Map<String, dynamic>>(
      'https://api.open-meteo.com/v1/forecast',
      queryParameters: {
        'latitude': city.latitude,
        'longitude': city.longitude,
        'timezone': 'auto',
        'forecast_days': 2,
        'daily':
            'temperature_2m_min,temperature_2m_max,weather_code,uv_index_max',
      },
    );
    return parseDays(result.data!['daily'] as Map<String, dynamic>);
  }

  static List<ForecastDay> parseDays(Map<String, dynamic> daily) {
    num? value(String name, int day) =>
        (daily[name] as List<dynamic>?)?[day] as num?;
    return [
      for (var i = 0; i < 2; i++)
        ForecastDay(
          low: value('temperature_2m_min', i)!.round(),
          high: value('temperature_2m_max', i)!.round(),
          code: value('weather_code', i)!.toInt(),
          uv: value('uv_index_max', i)?.floor() ?? 0,
        ),
    ];
  }

  void close() => _client.close(force: true);
}
