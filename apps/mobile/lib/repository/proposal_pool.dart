import 'dart:math';

import 'package:form_mobile/models/look_weather.dart';
import 'package:form_mobile/models/wardrobe.dart';

/// Weather is a preference within each clothing category. Always keep the
/// user's picks and a usable slot even in a very small wardrobe.
List<WardrobeItem> weatherCandidates(
  List<WardrobeItem> items,
  LookWeather weather,
  List<String> exact,
) {
  // A rain jacket and a wool coat compete for the same outer layer.
  String slot(WardrobeItem item) =>
      item.metadata.category == 'coat' ? 'jacket' : item.metadata.category;
  final scores = {for (final item in items) item.id: weather.score(item)};
  final best = <String, int>{};
  for (final item in items) {
    final category = slot(item);
    final score = scores[item.id]!;
    best[category] = max(score, best[category] ?? score);
  }
  final hot = weather.warmth == 'light' && !weather.needsLayer;
  return items.where((item) {
    if (exact.contains(item.id)) return true;
    final category = slot(item);
    if (hot && (category == 'jacket' || category == 'scarf')) return false;
    return scores[item.id]! >= best[category]! - 2;
  }).toList();
}

/// Use the planner's existing category constraint when an outer layer fits.
/// Never force the planner to pair explicit light picks with a winter coat.
String? layerCategory(
  List<WardrobeItem> items,
  LookWeather weather,
  List<String> exact,
) {
  if (!weather.needsLayer) return null;
  const outer = {'jacket', 'coat'};
  final fixed = items.where((item) => exact.contains(item.id));
  if (fixed.any((item) => outer.contains(item.metadata.category))) return null;
  final warmth = fixed.map((item) => item.traits?.warmth).toSet();
  final layers = items.where((item) {
    if (!outer.contains(item.metadata.category)) return false;
    final level = item.traits?.warmth;
    return !(level == 'warm' && warmth.contains('light') ||
        level == 'light' && warmth.contains('warm'));
  }).toList()..sort((a, b) => weather.score(b).compareTo(weather.score(a)));
  return layers.firstOrNull?.metadata.category;
}

/// Free combinations can still be tried on the device when FORM is offline.
/// Use each slot once and rotate equally suitable pieces between cards.
List<Map<String, dynamic>> localProposals({
  required List<WardrobeItem> pool,
  required List<String> exact,
  required LookWeather? weather,
  required String? occasion,
  required int count,
  required Iterable<String> recent,
}) {
  final used = {...recent};
  final choices = <Map<String, dynamic>>[];
  final picks = pool.where((item) => exact.contains(item.id)).toList();
  int rank(WardrobeItem item) {
    final formality = item.traits?.formality;
    final dressedUp = occasion == 'party' || occasion == 'night-out';
    final fits =
        (dressedUp && {'smart-casual', 'formal'}.contains(formality)) ||
        (occasion == 'casual' && formality == 'casual');
    return (weather?.score(item) ?? 0) +
        (fits ? 2 : 0) -
        (used.contains(item.id) ? 2 : 0);
  }

  for (var index = 0; index < count; index++) {
    final outfit = [...picks];
    final options = [...pool]..shuffle();
    final scores = {for (final item in options) item.id: rank(item)};
    options.sort((a, b) => scores[b.id]!.compareTo(scores[a.id]!));
    bool has(Set<String> slots) =>
        outfit.any((item) => slots.contains(item.metadata.category));
    void add(Set<String> slots) {
      if (has(slots)) return;
      final piece = options
          .where((item) => slots.contains(item.metadata.category))
          .firstOrNull;
      if (piece != null) outfit.add(piece);
    }

    const lower = {'pants', 'skirt'};
    if (!has({'dress', 'top', ...lower})) {
      final first = options
          .where(
            (item) =>
                {'dress', 'top', ...lower}.contains(item.metadata.category),
          )
          .firstOrNull;
      if (first?.metadata.category == 'dress' ||
          !options.any((item) => item.metadata.category == 'top') ||
          !options.any((item) => lower.contains(item.metadata.category))) {
        add({'dress'});
      }
    }
    if (!has({'dress'})) {
      add({'top'});
      add(lower);
    }
    add({'shoes'});
    if (weather?.needsLayer ?? index.isOdd) add({'jacket', 'coat'});
    if (weather?.sun ?? false) {
      final sun = options
          .where(
            (item) =>
                item.metadata.category == 'hat' ||
                item.traits?.kind.toLowerCase().contains('sunglasses') == true,
          )
          .firstOrNull;
      if (sun != null && !has({sun.metadata.category})) outfit.add(sun);
    }
    if (outfit.isEmpty) break;
    final ids = outfit.map((item) => item.id).toList();
    used.addAll(ids);
    choices.add({
      'itemIds': ids,
      'reasons': [
        if (exact.isNotEmpty) {'kind': 'your-pick', 'itemIds': exact},
        if (occasion != null) {'kind': 'occasion', 'occasion': occasion},
      ],
    });
  }
  return choices;
}
