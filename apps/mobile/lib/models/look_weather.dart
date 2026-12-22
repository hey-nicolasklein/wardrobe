import 'package:form_mobile/models/wardrobe.dart';

/// Only these clothing preferences travel with the deck. City and coordinates
/// stay out of FORM's API, including when a round is topped up.
class LookWeather {
  const LookWeather(
    this.warmth, {
    this.rain = false,
    this.snow = false,
    this.sun = false,
  });

  factory LookWeather.season(DateTime date, double latitude) {
    final month = (date.month + (latitude < 0 ? 6 : 0)) % 12;
    if (latitude.abs() < 23) return const LookWeather('light');
    return LookWeather(switch (month) {
      0 || 1 || 2 => 'warm',
      6 || 7 || 8 => 'light',
      _ => 'mid',
    });
  }

  final String warmth;
  final bool rain;
  final bool snow;
  final bool sun;

  bool get needsLayer => warmth == 'warm' || rain || snow;

  static final _shell = RegExp(r'\b(rain|regen)|waterproof|shell');
  static final _boots = RegExp('boot|stiefel');
  static final _poorInRain = RegExp('sandal|suede|flip.flop|fur|pelz|teddy');
  static final _summer = RegExp('shorts|tank top|short.sleeve');

  int score(WardrobeItem item) {
    final category = item.metadata.category;
    final traits = item.traits;
    final kind = traits?.kind.toLowerCase() ?? '';
    final outer = category == 'jacket' || category == 'coat';
    var points = switch (traits?.warmth) {
      null => 0,
      final value when value == warmth => 3,
      'mid' => 1,
      _ => -2,
    };
    if (outer) points += needsLayer ? 2 : (warmth == 'light' ? -6 : 0);
    if (rain && _shell.hasMatch(kind)) points += 6;
    if (rain && _poorInRain.hasMatch(kind)) points -= 5;
    if (warmth == 'warm' && _summer.hasMatch(kind)) points -= 4;
    if ((rain || snow) && _boots.hasMatch(kind)) points += 4;
    if (sun &&
        (category == 'hat' ||
            kind.contains('sunglasses') ||
            kind.contains('sonnenbrille'))) {
      points += 5;
    }
    return points;
  }
}

class ForecastDay {
  const ForecastDay({
    required this.low,
    required this.high,
    required this.code,
  });

  final int low;
  final int high;
  final int code;

  // WMO codes for snowfall, snow grains and snow showers.
  bool get snowy => const {71, 73, 75, 77, 85, 86}.contains(code);
  bool get wet => !snowy && code >= 51;

  LookWeather get weather => LookWeather(
    snowy || high <= 11 || (low <= 4 && high < 17)
        ? 'warm'
        : high >= 23
        ? 'light'
        : 'mid',
    snow: snowy,
    rain: wet,
    // A clear or mostly clear warm day stands in for a high UV index,
    // which the forecast does not include.
    sun: code <= 2 && high >= 22,
  );
}
