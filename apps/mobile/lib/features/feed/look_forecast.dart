import 'dart:async';

import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:form_mobile/app/form_tokens.dart';
import 'package:form_mobile/features/feed/forecast_scene.dart';
import 'package:form_mobile/features/feed/weather_city_picker.dart';
import 'package:form_mobile/generated/locale_keys.g.dart';
import 'package:form_mobile/models/look_weather.dart';
import 'package:form_mobile/repository/weather_repository.dart';
import 'package:form_mobile/widgets/form_components.dart';
import 'package:url_launcher/url_launcher.dart';

class LookForecast extends StatefulWidget {
  const LookForecast({
    required this.repository,
    required this.onChange,
    super.key,
  });
  final WeatherRepository repository;
  final ValueChanged<LookWeather?> onChange;

  @override
  State<LookForecast> createState() => _LookForecastState();
}

enum _Mode { today, tomorrow, off }

class _LookForecastState extends State<LookForecast> {
  WeatherCity? _city;
  List<ForecastDay>? _days;
  var _loading = false;
  _Mode _selected = _Mode.today;
  var _revision = 0;

  @override
  void initState() {
    super.initState();
    unawaited(_restore());
  }

  Future<void> _restore() async {
    try {
      final city = await widget.repository.city();
      if (mounted && city != null && _revision == 0) await _load(city);
    } on Object {
      // Invalid preferences leave the city picker available.
    }
  }

  Future<void> _choose() async {
    final choice = await showFormSheet<({WeatherCity? city})>(
      context: context,
      builder: (_) =>
          WeatherCityPicker(repository: widget.repository, current: _city),
    );
    if (!mounted || choice == null) return;
    var city = choice.city;
    if (city == null && (_city?.fromDevice ?? false)) {
      // Ending a one-time lookup restores the manually selected city.
      city = await widget.repository.city();
    } else if (!(city?.fromDevice ?? false)) {
      await widget.repository.save(city);
    }
    if (mounted) await _load(city);
  }

  void _publish() {
    final city = _city;
    if (city == null || _selected == _Mode.off) {
      widget.onChange(null);
      return;
    }
    widget.onChange(
      _days?[_selected.index].weather ??
          LookWeather.season(DateTime.now(), city.latitude),
    );
  }

  Future<void> _load(WeatherCity? city) async {
    final revision = ++_revision;
    setState(() {
      _city = city;
      if (city == null) _selected = _Mode.today;
      _days = null;
      _loading = city != null;
    });
    _publish();
    if (city == null) return;
    try {
      final days = await widget.repository.forecast(city);
      if (!mounted || revision != _revision) return;
      setState(() => _days = days);
      _publish();
    } on Object {
      // Keep the seasonal fallback or off mode on failure.
    } finally {
      if (mounted && revision == _revision) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final city = _city;
    final days = _days;
    final sky = _selected == _Mode.off
        ? Sky.free
        : days == null
        ? Sky.clouds
        : Sky.forDay(days[_selected.index]);
    final motion = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : FormTokens.sheetDuration;
    return LookResize(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: TextButton(
                  style: TextButton.styleFrom(
                    alignment: Alignment.centerLeft,
                    padding: EdgeInsets.zero,
                  ),
                  onPressed: _choose,
                  child: Row(
                    children: [
                      const Icon(Icons.place_outlined, size: 17),
                      const SizedBox(width: 5),
                      Flexible(
                        child: Text(
                          city?.name ?? context.tr(LocaleKeys.weatherChoose),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      const SizedBox(width: 4),
                      const Icon(Icons.expand_more, size: 15),
                    ],
                  ),
                ),
              ),
              if (city != null)
                TextButton(
                  style: TextButton.styleFrom(padding: EdgeInsets.zero),
                  onPressed: () =>
                      unawaited(launchUrl(Uri.https('open-meteo.com', '/'))),
                  child: Text(
                    'Open-Meteo',
                    style: FormTokens.small.copyWith(color: FormTokens.noteInk),
                  ),
                ),
            ],
          ),
          if (city != null)
            AnimatedContainer(
              clipBehavior: Clip.antiAlias,
              duration: motion,
              curve: FormTokens.easeOut,
              decoration: BoxDecoration(
                color: sky.tint,
                borderRadius: BorderRadius.circular(FormTokens.panelRadius),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Stack(
                    alignment: Alignment.centerLeft,
                    children: [
                      const SizedBox(width: double.infinity, height: 104),
                      Positioned.fill(
                        child: FractionallySizedBox(
                          alignment: Alignment.bottomRight,
                          widthFactor: .4,
                          child: FittedBox(
                            alignment: Alignment.bottomRight,
                            child: AnimatedSwitcher(
                              duration: motion,
                              child: ForecastScene(
                                sky,
                                key: ValueKey(sky),
                                selection: _selected.index,
                              ),
                            ),
                          ),
                        ),
                      ),
                      FractionallySizedBox(
                        widthFactor: .63,
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(16, 14, 0, 14),
                          child: _ForecastCopy(
                            selected: _selected,
                            days: days,
                            loading: _loading,
                            retry: () => unawaited(_load(city)),
                          ),
                        ),
                      ),
                    ],
                  ),
                  Padding(
                    padding: const EdgeInsets.all(5),
                    child: CupertinoSlidingSegmentedControl<_Mode>(
                      backgroundColor: Colors.white.withValues(alpha: .38),
                      thumbColor: FormTokens.switchSelected,
                      groupValue: _selected,
                      children: {
                        for (final mode in _Mode.values)
                          mode: _ForecastLabel(
                            mode: mode,
                            day: mode == _Mode.off ? null : _days?[mode.index],
                          ),
                      },
                      onValueChanged: (mode) {
                        if (mode == null || mode == _selected) return;
                        unawaited(HapticFeedback.selectionClick());
                        setState(() => _selected = mode);
                        _publish();
                      },
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class _ForecastLabel extends StatelessWidget {
  const _ForecastLabel({required this.day, required this.mode});
  final ForecastDay? day;
  final _Mode mode;

  @override
  Widget build(BuildContext context) {
    final title = context.tr(switch (mode) {
      _Mode.today => LocaleKeys.lookDateToday,
      _Mode.tomorrow => LocaleKeys.weatherTomorrow,
      _Mode.off => LocaleKeys.weatherOff,
    });
    final forecast = day;
    final range = forecast == null
        ? ''
        : context.tr(
            LocaleKeys.weatherRange,
            namedArgs: {'low': '${forecast.low}', 'high': '${forecast.high}'},
          );
    return Semantics(
      label: forecast == null
          ? title
          : '$title, ${context.tr(Sky.forDay(forecast).label)}, $range',
      excludeSemantics: true,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 5),
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                title,
                textAlign: TextAlign.center,
                style: FormTokens.body.copyWith(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
              if (mode == _Mode.off)
                const Icon(
                  Icons.auto_awesome_outlined,
                  size: 17,
                  color: FormTokens.green,
                )
              else
                Text(
                  forecast == null
                      ? '–'
                      : '${forecast.low}° / ${forecast.high}°',
                  textAlign: TextAlign.center,
                  style: FormTokens.numerals.copyWith(
                    color: FormTokens.green,
                    fontSize: 14,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ForecastCopy extends StatelessWidget {
  const _ForecastCopy({
    required this.selected,
    required this.days,
    required this.loading,
    required this.retry,
  });

  final _Mode selected;
  final List<ForecastDay>? days;
  final bool loading;
  final VoidCallback retry;

  String _advice(BuildContext context, ForecastDay? day) {
    final weather = day?.weather;
    final advice = [
      if (weather == null)
        context.tr(LocaleKeys.weatherIgnored)
      else if (weather.snow)
        context.tr(LocaleKeys.weatherSnow)
      else if (weather.rain)
        context.tr(LocaleKeys.weatherRain)
      else if (!weather.sun)
        context.tr(switch (weather.warmth) {
          'warm' => LocaleKeys.weatherWarm,
          'light' => LocaleKeys.weatherLight,
          _ => LocaleKeys.weatherMid,
        }),
      if (weather?.sun ?? false)
        context.tr(LocaleKeys.weatherUv, namedArgs: {'uv': '${day!.uv}'}),
    ];
    return advice.join(' ');
  }

  @override
  Widget build(BuildContext context) {
    final captions = [
      for (final mode in _Mode.values)
        if (mode == _Mode.off)
          (Sky.free, _advice(context, null))
        else if (days case final forecast?)
          (
            Sky.forDay(forecast[mode.index]),
            _advice(context, forecast[mode.index]),
          )
        else
          (
            null,
            context.tr(
              loading
                  ? LocaleKeys.weatherLoading
                  : LocaleKeys.weatherUnavailable,
            ),
          ),
    ];

    // Measure the tallest caption once for all tabs. Identical days share
    // a key so changing the selection leaves the text undisturbed.
    final copy = IndexedStack(
      key: ValueKey(captions[selected.index]),
      alignment: Alignment.centerLeft,
      index: selected.index,
      children: [
        for (final (sky, text) in captions)
          Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 5,
            children: [
              if (sky != null)
                Text(
                  context.tr(sky.label),
                  style: FormTokens.heading.copyWith(fontSize: 21, height: 1.2),
                ),
              Text(
                text,
                style: FormTokens.body.copyWith(
                  height: 1.32,
                  color: FormTokens.green,
                ),
              ),
              if (sky == null && !loading)
                TextButton.icon(
                  style: TextButton.styleFrom(padding: EdgeInsets.zero),
                  onPressed: retry,
                  label: Text(context.tr(LocaleKeys.retry)),
                  icon: const Icon(Icons.refresh, size: 17),
                ),
            ],
          ),
      ],
    );
    if (MediaQuery.disableAnimationsOf(context)) return copy;
    // The outgoing caption must clear before the next becomes visible.
    return AnimatedSwitcher(
      duration: const Duration(milliseconds: 240),
      switchInCurve: const Interval(.45, 1, curve: Curves.easeOut),
      switchOutCurve: const Interval(.55, 1, curve: Curves.easeIn),
      child: copy,
    );
  }
}

/// Bypass AnimatedSize entirely with Reduce Motion. A zero-duration size
/// animation can request a second layout while the first is still running.
class LookResize extends StatelessWidget {
  const LookResize({required this.child, super.key});
  final Widget child;

  @override
  Widget build(BuildContext context) => MediaQuery.disableAnimationsOf(context)
      ? child
      : AnimatedSize(
          duration: FormTokens.quick,
          curve: FormTokens.easeOut,
          alignment: Alignment.topCenter,
          child: child,
        );
}
