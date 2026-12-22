import 'package:dio/dio.dart';
import 'package:form_mobile/models/look_weather.dart';
import 'package:form_mobile/services/app_database.dart';

/// The device's position, rounded to roughly a kilometre before it leaves
/// the device.
class WeatherCity {
  WeatherCity.current(this.name, double lat, double lon)
    : latitude = (lat * 100).round() / 100,
      longitude = (lon * 100).round() / 100;

  final String name;
  final double latitude;
  final double longitude;
}

/// Forecasts from Bright Sky (DWD data, CC BY 4.0) through a separate client
/// without FORM auth headers. Only the opt-in is stored, never a position.
class WeatherRepository {
  WeatherRepository(this._db)
    : _client = Dio(
        BaseOptions(
          connectTimeout: const Duration(seconds: 5),
          receiveTimeout: const Duration(seconds: 5),
        ),
      );

  static const _optIn = 'weather-location';

  final AppDatabase _db;
  final Dio _client;

  Future<bool> enabled() async => await _db.preference(_optIn) == 'on';

  Future<void> setEnabled({required bool enabled}) =>
      _db.setPreference(_optIn, enabled ? 'on' : '');

  Future<List<ForecastDay>> forecast(WeatherCity city) async {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final result = await _client.get<Map<String, dynamic>>(
      'https://api.brightsky.dev/weather',
      queryParameters: {
        'lat': city.latitude,
        'lon': city.longitude,
        'date': today.toUtc().toIso8601String(),
        'last_date': today
            .add(const Duration(days: 2))
            .toUtc()
            .toIso8601String(),
        // Outside Germany, DWD forecast stations sit further apart.
        'max_dist': 200000,
      },
    );
    return parseDays(
      (result.data!['weather'] as List<dynamic>).cast<Map<String, dynamic>>(),
      today,
    );
  }

  /// Folds Bright Sky's hourly records into today and tomorrow, counted in
  /// the device's time zone. Conditions count only between 7 and 21 o'clock,
  /// when the outfit is worn, and map onto the WMO codes [ForecastDay] reads.
  static List<ForecastDay> parseDays(
    List<Map<String, dynamic>> hours,
    DateTime today,
  ) => [
    for (var day = 0; day < 2; day++)
      _day([
        for (final hour in hours)
          if (DateTime.parse(hour['timestamp'] as String).toLocal()
              case final time
              when DateTime(time.year, time.month, time.day) ==
                  today.add(Duration(days: day)))
            (time.hour, hour),
      ]),
  ];

  static ForecastDay _day(List<(int, Map<String, dynamic>)> hours) {
    final temperatures = [
      for (final (_, hour) in hours) (hour['temperature'] as num?)?.toDouble(),
    ].whereType<double>().toList();
    if (temperatures.isEmpty) throw const FormatException('No forecast');
    final daytime = [
      for (final (time, hour) in hours)
        if (time >= 7 && time <= 21) hour,
    ];
    int count(String condition) =>
        daytime.where((hour) => hour['condition'] == condition).length;
    num sum(String field) => daytime.fold<num>(
      0,
      (total, hour) => total + ((hour[field] as num?) ?? 0),
    );
    final cloud = daytime.isEmpty ? 100 : sum('cloud_cover') / daytime.length;
    final int code;
    if (count('thunderstorm') > 0) {
      code = 95;
    } else if (count('snow') >= 2) {
      code = 71;
    } else if (count('rain') + count('sleet') >= 2 ||
        sum('precipitation') >= 2) {
      code = 61;
    } else if (count('fog') >= 4) {
      code = 45;
    } else {
      code = cloud < 30 ? 0 : (cloud < 70 ? 2 : 3);
    }
    return ForecastDay(
      low: temperatures.reduce((a, b) => a < b ? a : b).round(),
      high: temperatures.reduce((a, b) => a > b ? a : b).round(),
      code: code,
    );
  }

  void close() => _client.close(force: true);
}
