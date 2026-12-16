import 'dart:async';

import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:form_mobile/app/form_tokens.dart';
import 'package:form_mobile/features/feed/forecast_scene.dart';
import 'package:form_mobile/generated/locale_keys.g.dart';
import 'package:form_mobile/repository/weather_repository.dart';
import 'package:geolocator/geolocator.dart';

/// These actions are only mounted while the manual search field is empty.
/// Dismissing the picker or starting a search discards any pending fix.
class WeatherLocationActions extends StatefulWidget {
  const WeatherLocationActions({required this.current, super.key});
  final WeatherCity? current;

  @override
  State<WeatherLocationActions> createState() => _WeatherLocationActionsState();
}

class _WeatherLocationActionsState extends State<WeatherLocationActions> {
  var _busy = false;
  var _locating = false;
  String? _notice;

  Future<void> _locate() async {
    if (_busy) return;
    final route = ModalRoute.of(context)!;
    FocusScope.of(context).unfocus();
    setState(() {
      _busy = true;
      _notice = null;
    });
    try {
      final enabled = await Geolocator.isLocationServiceEnabled();
      if (!mounted || !route.isCurrent) return;
      if (!enabled) {
        _notice = LocaleKeys.weatherDisabled;
        return;
      }
      var permission = await Geolocator.checkPermission();
      if (!mounted || !route.isCurrent) return;
      if (permission == LocationPermission.denied) {
        final proceed = await showDialog<bool>(
          context: context,
          builder: (_) => const _LocationPrompt(),
        );
        if (!mounted || !route.isCurrent || proceed != true) return;
        permission = await Geolocator.requestPermission();
        if (!mounted || !route.isCurrent) return;
      }
      if (permission != LocationPermission.whileInUse &&
          permission != LocationPermission.always) {
        _notice = LocaleKeys.weatherDenied;
        return;
      }
      setState(() => _locating = true);
      final position = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.low,
          timeLimit: Duration(seconds: 12),
        ),
      );
      if (!mounted || !route.isCurrent) return;
      final city = WeatherCity.current(
        context.tr(LocaleKeys.weatherHere),
        position.latitude,
        position.longitude,
      );
      Navigator.pop(context, (city: city));
    } on LocationServiceDisabledException {
      _notice = LocaleKeys.weatherDisabled;
    } on PermissionDeniedException {
      _notice = LocaleKeys.weatherDenied;
    } on Object {
      _notice = LocaleKeys.weatherLocationFailed;
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _locating = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Material(
        color: FormTokens.surface,
        borderRadius: BorderRadius.circular(FormTokens.cardRadius),
        clipBehavior: Clip.antiAlias,
        child: Column(
          children: [
            _LocationRow(
              icon: _locating
                  ? const CupertinoActivityIndicator(radius: 8)
                  : Icon(
                      widget.current?.fromDevice == true
                          ? Icons.refresh_rounded
                          : Icons.near_me_outlined,
                    ),
              label: context.tr(switch (widget.current) {
                _ when _locating => LocaleKeys.weatherLocating,
                WeatherCity(fromDevice: true) =>
                  LocaleKeys.weatherRefreshLocation,
                _ => LocaleKeys.weatherUseLocation,
              }),
              onPressed: _busy ? null : _locate,
            ),
            if (widget.current case final current?) ...[
              const Divider(height: 1, indent: 48, endIndent: 16),
              _LocationRow(
                icon: const Icon(Icons.location_off_outlined),
                label: context.tr(
                  current.fromDevice
                      ? LocaleKeys.weatherEndLocation
                      : LocaleKeys.weatherRemove,
                ),
                onPressed: () => Navigator.pop(context, (city: null)),
              ),
            ],
          ],
        ),
      ),
      if (_notice case final notice?) ...[
        const SizedBox(height: 12),
        Semantics(
          liveRegion: true,
          child: Text(context.tr(notice), style: FormTokens.body),
        ),
        if (notice == LocaleKeys.weatherDenied ||
            notice == LocaleKeys.weatherDisabled)
          TextButton(
            style: TextButton.styleFrom(padding: EdgeInsets.zero),
            onPressed: () => unawaited(
              notice == LocaleKeys.weatherDisabled
                  ? Geolocator.openLocationSettings()
                  : Geolocator.openAppSettings(),
            ),
            child: Text(context.tr(LocaleKeys.intake_openSettings)),
          ),
      ],
    ],
  );
}

class _LocationRow extends StatelessWidget {
  const _LocationRow({
    required this.icon,
    required this.label,
    required this.onPressed,
  });
  final Widget icon;
  final String label;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) => TextButton(
    style: TextButton.styleFrom(
      minimumSize: const Size.fromHeight(48),
      padding: const EdgeInsets.only(top: 12, right: 16, bottom: 12),
      iconSize: 20,
      shape: const RoundedRectangleBorder(),
    ),
    onPressed: onPressed,
    child: Row(
      children: [
        SizedBox(width: 48, child: Center(child: icon)),
        Expanded(child: Text(label)),
      ],
    ),
  );
}

class _LocationPrompt extends StatelessWidget {
  const _LocationPrompt();

  @override
  Widget build(BuildContext context) => Dialog(
    backgroundColor: FormTokens.paper,
    insetPadding: const EdgeInsets.symmetric(horizontal: 28, vertical: 24),
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(FormTokens.sheetRadius),
    ),
    clipBehavior: Clip.antiAlias,
    child: SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ColoredBox(
            color: Sky.partial.tint,
            child: const Row(
              children: [
                SizedBox(width: 22),
                Expanded(child: Text('FORM', style: FormTokens.wordmark)),
                ForecastScene(Sky.partial, selection: 0),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(22, 22, 22, 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  context.tr(LocaleKeys.weatherLocateTitle),
                  style: FormTokens.heading.copyWith(
                    fontSize: 24,
                    height: 1.24,
                  ),
                ),
                const SizedBox(height: 12),
                Text(
                  context.tr(LocaleKeys.weatherLocateBody),
                  style: FormTokens.body,
                ),
                const SizedBox(height: 22),
                FilledButton(
                  onPressed: () => Navigator.pop(context, true),
                  child: Text(context.tr(LocaleKeys.weatherContinue)),
                ),
                TextButton(
                  onPressed: () => Navigator.pop(context, false),
                  child: Text(context.tr(LocaleKeys.weatherNotNow)),
                ),
              ],
            ),
          ),
        ],
      ),
    ),
  );
}
