import 'dart:async';

import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:form_mobile/app/form_tokens.dart';
import 'package:form_mobile/features/feed/weather_location_actions.dart';
import 'package:form_mobile/generated/locale_keys.g.dart';
import 'package:form_mobile/repository/weather_repository.dart';
import 'package:form_mobile/widgets/form_components.dart';
import 'package:url_launcher/url_launcher.dart';

/// Turns the forecast on with the current location, refreshes or ends it.
/// Pops `(city: null)` to stop using the location.
class WeatherLocationSheet extends StatelessWidget {
  const WeatherLocationSheet({required this.current, super.key});
  final WeatherCity? current;

  @override
  Widget build(BuildContext context) => FormSheet(
    title: context.tr(LocaleKeys.weatherCity),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        WeatherLocationActions(current: current),
        const SizedBox(height: 12),
        Text(
          context.tr(LocaleKeys.weatherPrivacy),
          style: FormTokens.small.copyWith(color: FormTokens.noteInk),
        ),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton(
            style: TextButton.styleFrom(padding: EdgeInsets.zero),
            onPressed: () => unawaited(launchUrl(weatherSource)),
            child: Text(
              'Deutscher Wetterdienst via Bright Sky · CC BY 4.0 ↗',
              style: FormTokens.small.copyWith(color: FormTokens.green),
            ),
          ),
        ),
      ],
    ),
  );
}

final weatherSource = Uri.https('brightsky.dev', '/');
