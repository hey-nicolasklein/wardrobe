import 'dart:async';

import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:form_mobile/app/form_tokens.dart';
import 'package:form_mobile/features/feed/weather_location_actions.dart';
import 'package:form_mobile/generated/locale_keys.g.dart';
import 'package:form_mobile/repository/weather_repository.dart';
import 'package:form_mobile/widgets/form_components.dart';
import 'package:url_launcher/url_launcher.dart';

class WeatherCityPicker extends StatefulWidget {
  const WeatherCityPicker({
    required this.repository,
    required this.current,
    super.key,
  });
  final WeatherRepository repository;
  final WeatherCity? current;

  @override
  State<WeatherCityPicker> createState() => _WeatherCityPickerState();
}

class _WeatherCityPickerState extends State<WeatherCityPicker> {
  final _query = TextEditingController();
  List<WeatherCity>? _results;
  Timer? _timer;
  var _revision = 0;
  var _busy = false;
  var _failed = false;

  @override
  void dispose() {
    _timer?.cancel();
    _query.dispose();
    super.dispose();
  }

  void _changed(String value, {bool submit = false}) {
    _timer?.cancel();
    final query = value.trim();
    final revision = ++_revision;
    final numeric = RegExp(r'^\d+$').hasMatch(query);
    setState(() {
      _failed = false;
      _busy = false;
      _results = null;
    });
    if (query.isEmpty) return;
    if (numeric && query.length != 5) {
      if (submit || query.length > 5) _results = [];
      return;
    }
    if (submit || numeric) {
      unawaited(_search(query, revision));
    } else if (query.length >= 2) {
      _timer = Timer(
        const Duration(milliseconds: 320),
        () => _search(query, revision),
      );
    }
  }

  Future<void> _search(String query, int revision) async {
    setState(() => _busy = true);
    try {
      final results = await widget.repository.search(
        query,
        Localizations.localeOf(context).languageCode,
      );
      if (mounted && revision == _revision) setState(() => _results = results);
    } on Object {
      if (mounted && revision == _revision) setState(() => _failed = true);
    } finally {
      if (mounted && revision == _revision) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final results = _results;
    return FormSheet(
      title: context.tr(LocaleKeys.weatherCity),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            controller: _query,
            autofocus: true,
            autocorrect: false,
            textInputAction: TextInputAction.search,
            onChanged: _changed,
            onSubmitted: (value) => _changed(value, submit: true),
            decoration: InputDecoration(
              prefixIcon: const Icon(Icons.search, size: 21),
              hintText: context.tr(LocaleKeys.weatherSearch),
              suffixIcon: _busy
                  ? const CupertinoActivityIndicator()
                  : _query.text.isEmpty
                  ? null
                  : IconButton(
                      tooltip: MaterialLocalizations.of(
                        context,
                      ).clearButtonTooltip,
                      icon: const Icon(
                        Icons.cancel,
                        size: 18,
                        color: FormTokens.muted,
                      ),
                      onPressed: () {
                        _query.clear();
                        _changed('');
                      },
                    ),
            ),
          ),
          const SizedBox(height: 10),
          if (_query.text.trim().isEmpty)
            WeatherLocationActions(current: widget.current),
          if (_failed || (results?.isEmpty ?? false))
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 8),
              child: Text(
                context.tr(
                  _failed
                      ? LocaleKeys.weatherSearchFailed
                      : LocaleKeys.weatherNone,
                ),
              ),
            ),
          if (results != null && results.isNotEmpty)
            Material(
              borderRadius: BorderRadius.circular(FormTokens.cardRadius),
              clipBehavior: Clip.antiAlias,
              color: FormTokens.surface,
              child: Column(
                children: [
                  for (final (i, result) in results.indexed) ...[
                    if (i > 0)
                      const Divider(height: 1, indent: 16, endIndent: 16),
                    _PlaceRow(city: result, current: widget.current),
                  ],
                ],
              ),
            ),
          const SizedBox(height: 12),
          Text(
            context.tr(LocaleKeys.weatherPrivacy),
            style: FormTokens.small.copyWith(color: FormTokens.noteInk),
          ),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              style: TextButton.styleFrom(padding: EdgeInsets.zero),
              onPressed: () => unawaited(
                launchUrl(Uri.https('www.geonames.org', '/postal-codes/')),
              ),
              child: Text(
                'GeoNames · CC BY 4.0 ↗',
                style: FormTokens.small.copyWith(color: FormTokens.green),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _PlaceRow extends StatelessWidget {
  const _PlaceRow({required this.city, required this.current});
  final WeatherCity city;
  final WeatherCity? current;

  @override
  Widget build(BuildContext context) {
    final selected =
        city.latitude == current?.latitude &&
        city.longitude == current?.longitude;
    final details = {city.postcode, city.region, city.country}
        .whereType<String>()
        .where((part) => part.isNotEmpty && part != city.name)
        .join(' · ');
    return Semantics(
      button: true,
      selected: selected,
      child: InkWell(
        onTap: () => Navigator.pop(context, (city: city)),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
          child: Row(
            spacing: 12,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: 2,
                  children: [
                    Text(
                      city.name,
                      style: FormTokens.title.copyWith(fontSize: 16),
                    ),
                    if (details.isNotEmpty)
                      Text(
                        details,
                        style: FormTokens.body.copyWith(
                          color: FormTokens.noteInk,
                          fontSize: 13,
                        ),
                      ),
                  ],
                ),
              ),
              Icon(
                selected ? Icons.check_rounded : Icons.chevron_right_rounded,
                size: 20,
                color: selected ? FormTokens.green : FormTokens.muted,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
