import 'dart:async';

import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:form_mobile/app/form_tokens.dart';
import 'package:form_mobile/features/feed/feed_cubit.dart';
import 'package:form_mobile/features/feed/feed_domain.dart';
import 'package:form_mobile/features/feed/feed_presentation.dart';
import 'package:form_mobile/features/feed/look_forecast.dart';
import 'package:form_mobile/features/feed/occasion_tile.dart';
import 'package:form_mobile/features/wardrobe/wardrobe_cubit.dart';
import 'package:form_mobile/generated/locale_keys.g.dart';
import 'package:form_mobile/models/look_weather.dart';
import 'package:form_mobile/models/wardrobe.dart';
import 'package:form_mobile/repository/look_repository.dart';
import 'package:form_mobile/repository/wardrobe_repository.dart';
import 'package:form_mobile/repository/weather_repository.dart';
import 'package:form_mobile/services/form_api.dart';
import 'package:form_mobile/utils/idempotency_key.dart';
import 'package:form_mobile/widgets/cached_media.dart';
import 'package:form_mobile/widgets/catalog_images_preparation.dart';
import 'package:form_mobile/widgets/first_pieces_invitation.dart';
import 'package:form_mobile/widgets/form_components.dart';
import 'package:go_router/go_router.dart';

/// Pieces one round may insist on. The planner builds the rest around them.
const maxMustHaves = 4;

/// The order pieces are listed in for picking must-haves, head to toe.
const _categoryOrder = [
  'coat',
  'jacket',
  'top',
  'dress',
  'pants',
  'skirt',
  'shoes',
  'bag',
  'hat',
  'scarf',
  'accessory',
];

/// One-tap suggestions with optional occasion, forecast and anchor pieces.
class CreateLookPage extends StatefulWidget {
  const CreateLookPage({
    this.occasion,
    this.itemIds = const [],
    super.key,
  });

  /// Preselected occasion, e.g. from an occasion stack.
  final String? occasion;

  /// Preselected must-have pieces, e.g. from a piece's stack.
  final List<String> itemIds;

  @override
  State<CreateLookPage> createState() => _CreateLookPageState();
}

class _CreateLookPageState extends State<CreateLookPage> {
  final _note = TextEditingController();
  LookWeather? _weather;
  var _showNote = false;
  late String? _occasion = widget.occasion;
  late final List<String> _mustHaves = [
    ...widget.itemIds.toSet().take(maxMustHaves),
  ];
  var _starting = false;
  ApiFailure? _failure;

  @override
  void dispose() {
    _note.dispose();
    super.dispose();
  }

  void _toggle(String id) {
    if (_starting) return;
    unawaited(HapticFeedback.selectionClick());
    setState(() {
      if (!_mustHaves.remove(id) && _mustHaves.length < maxMustHaves) {
        _mustHaves.add(id);
      }
    });
  }

  Future<void> _start() async {
    if (_starting) return;
    FocusScope.of(context).unfocus();
    final records = context.read<WardrobeCubit>().state.items;
    if (records == null) return;
    final eligibleIds = eligibleComposerItems(
      records,
    ).map((item) => item.id).toSet();
    _mustHaves.retainWhere(eligibleIds.contains);
    if (proposalBlockKey(records, selectedIds: _mustHaves) != null) return;
    final looks = context.read<LookRepository>();
    final note = _note.text.trim();
    final body = <String, dynamic>{
      'exactItemIds': [..._mustHaves],
      'allowLocal': true,
      'offline': context.read<FeedCubit?>()?.state.online == false,
      if (_weather != null) 'weather': _weather,
      'categories': <String>[],
      'occasion': _occasion,
      'style': 'candid',
      'completion': 'wardrobe',
      'idempotencyKey': newIdempotencyKey(),
      // Only heads the deck. The planner has no free-text input yet.
      if (note.isNotEmpty) 'label': note,
    };
    setState(() {
      _starting = true;
      _failure = null;
    });
    unawaited(HapticFeedback.mediumImpact());
    try {
      await looks.propose(body);
      if (!mounted) return;
      context.pushReplacement('/feed/proposals', extra: body);
    } on FormApiException catch (error) {
      if (mounted) setState(() => _failure = error.failure);
    } finally {
      if (mounted) setState(() => _starting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final wardrobe = context.watch<WardrobeCubit>().state;
    if (wardrobe.items == null) {
      return FormSheet(
        title: context.tr(LocaleKeys.createLook),
        child: wardrobe.failure != null
            ? FormNotice(text: context.tr(wardrobe.failureKey))
            : const FormPieceSkeletons(),
      );
    }
    final eligibleIds = eligibleComposerItems(
      wardrobe.items!,
    ).map((item) => item.id).toSet();
    final preparingPreselection = wardrobe.items!.any(
      (record) =>
          widget.itemIds.contains(record.item.id) &&
          record.item.state != 'archived' &&
          !eligibleIds.contains(record.item.id),
    );
    if (preparingPreselection) {
      return FormSheet(
        title: context.tr(LocaleKeys.createLook),
        child: const CatalogImagesPreparation(),
      );
    }
    if (eligibleIds.isEmpty) {
      return FormSheet(
        title: context.tr(LocaleKeys.createLook),
        child: wardrobe.items!.any((record) => record.item.state != 'archived')
            ? const CatalogImagesPreparation()
            : const FirstPiecesInvitation(),
      );
    }
    _mustHaves.retainWhere(eligibleIds.contains);
    final blocked = proposalBlockKey(wardrobe.items!, selectedIds: _mustHaves);
    final items = eligibleComposerItems(wardrobe.items!);
    final weather = _weather;
    final scores = {
      for (final item in items) item.id: weather?.score(item) ?? 0,
    };
    items.sort((a, b) {
      final match = scores[b.id]!.compareTo(scores[a.id]!);
      if (match != 0) return match;
      final category = _categoryOrder
          .indexOf(a.metadata.category)
          .compareTo(_categoryOrder.indexOf(b.metadata.category));
      return category != 0 ? category : b.createdAt.compareTo(a.createdAt);
    });
    // Give the first row a mix of pieces even in a wardrobe full of coats.
    if (weather != null) {
      final seen = <String>{};
      final first = items
          .where((item) {
            final slot = switch (item.metadata.category) {
              'jacket' || 'coat' => 'outer',
              'pants' || 'skirt' => 'lower',
              final category => category,
            };
            return scores[item.id]! > 0 && seen.add(slot);
          })
          .take(4)
          .toList();
      items
        ..removeWhere(first.contains)
        ..insertAll(0, first);
    }
    final motion = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : FormTokens.quick;
    final heading = FormTokens.heading.copyWith(fontSize: 22);
    return FormSheet(
      title: context.tr(LocaleKeys.createLook),
      footer: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        spacing: 8,
        children: [
          if (blocked != null) ...[
            FormNotice(text: context.tr(blocked)),
            OutlinedButton(
              onPressed: () => context.push('/wardrobe/intake'),
              child: Text(context.tr(LocaleKeys.looksAddPiece)),
            ),
          ],
          if (_failure != null)
            FormNotice(text: apiFailureText(context, _failure!), error: true),
          LookResize(
            child: _mustHaves.isEmpty
                ? const SizedBox.shrink()
                : Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    spacing: 8,
                    children: [
                      for (final id in _mustHaves)
                        _PickedPiece(
                          key: ValueKey(id),
                          item: items.firstWhere((item) => item.id == id),
                          onRemove: () => _toggle(id),
                        ),
                    ],
                  ),
          ),
          FilledButton(
            onPressed: _starting || blocked != null ? null : _start,
            child: AnimatedSwitcher(
              duration: motion,
              child: _starting
                  ? const SizedBox.square(
                      dimension: 20,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: Colors.white,
                      ),
                    )
                  : Text(
                      context.tr(
                        _mustHaves.isEmpty
                            ? LocaleKeys.createShowAll
                            : LocaleKeys.createShowAround,
                      ),
                      key: ValueKey(_mustHaves.isEmpty),
                    ),
            ),
          ),
          Text(
            context.tr(LocaleKeys.createFree),
            textAlign: TextAlign.center,
            style: FormTokens.small,
          ),
        ],
      ),
      slivers: [
        SliverToBoxAdapter(
          child: AbsorbPointer(
            absorbing: _starting,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (context.read<WeatherRepository?>() case final repository?)
                  LookForecast(
                    repository: repository,
                    onChange: (value) => setState(() => _weather = value),
                  ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        context.tr(LocaleKeys.createOccasionTitle),
                        style: heading,
                      ),
                    ),
                    IconButton(
                      tooltip: context.tr(LocaleKeys.createNoteHint),
                      onPressed: () => setState(() => _showNote = !_showNote),
                      icon: Icon(
                        _showNote
                            ? Icons.expand_less
                            : _note.text.isEmpty
                            ? Icons.edit_outlined
                            : Icons.edit,
                        size: 20,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Row(
                  spacing: 8,
                  children: [
                    for (final preset in occasionPresets)
                      Expanded(
                        child: OccasionTile(
                          icon: preset.icon,
                          label: context.tr(preset.label),
                          colors: FormTokens.occasions[preset.value ?? '']!,
                          selected: _occasion == preset.value,
                          onTap: () {
                            unawaited(HapticFeedback.selectionClick());
                            setState(
                              () => _occasion = _occasion == preset.value
                                  ? null
                                  : preset.value,
                            );
                          },
                        ),
                      ),
                  ],
                ),
                LookResize(
                  child: !_showNote
                      ? const SizedBox.shrink()
                      : Padding(
                          padding: const EdgeInsets.only(top: 10),
                          child: TextField(
                            controller: _note,
                            autofocus: true,
                            textCapitalization: TextCapitalization.sentences,
                            decoration: InputDecoration(
                              hintText: context.tr(LocaleKeys.createNoteHint),
                            ),
                          ),
                        ),
                ),
                const SizedBox(height: 24),
                Text(context.tr(LocaleKeys.createPiecesTitle), style: heading),
                const SizedBox(height: 4),
                Text(
                  context.tr(
                    weather == null
                        ? LocaleKeys.createPiecesBody
                        : LocaleKeys.createPiecesWeather,
                    namedArgs: {'max': '$maxMustHaves'},
                  ),
                  style: FormTokens.small.copyWith(color: FormTokens.noteInk),
                ),
                const SizedBox(height: 12),
              ],
            ),
          ),
        ),
        SliverPadding(
          padding: const EdgeInsets.only(bottom: 16),
          sliver: SliverGrid.builder(
            gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: 4,
              mainAxisSpacing: 8,
              crossAxisSpacing: 8,
            ),
            itemCount: items.length,
            itemBuilder: (context, index) {
              final item = items[index];
              final position = _mustHaves.indexOf(item.id);
              final full = _mustHaves.length >= maxMustHaves && position < 0;
              return Semantics(
                button: true,
                selected: position >= 0,
                label: item.metadata.name,
                excludeSemantics: true,
                enabled: !full,
                onTap: full ? null : () => _toggle(item.id),
                child: GestureDetector(
                  onTap: full ? null : () => _toggle(item.id),
                  child: AnimatedOpacity(
                    duration: motion,
                    opacity: full ? 0.4 : 1,
                    child: AnimatedContainer(
                      duration: motion,
                      curve: FormTokens.easeOut,
                      padding: const EdgeInsets.all(6),
                      decoration: BoxDecoration(
                        color: FormTokens.tileTint(
                          item.id,
                          item.metadata.colors,
                        ),
                        borderRadius: BorderRadius.circular(
                          FormTokens.cardRadius,
                        ),
                        border: Border.all(
                          color: position >= 0
                              ? FormTokens.green
                              : Colors.transparent,
                          width: 2.5,
                        ),
                      ),
                      child: Stack(
                        clipBehavior: Clip.none,
                        fit: StackFit.expand,
                        children: [
                          CachedMedia(
                            identity: item.previewIdentity,
                            previewPath: item.previewPath,
                            online: !wardrobe.stale,
                          ),
                          Positioned(
                            top: -2,
                            right: -2,
                            child: AnimatedScale(
                              scale: position >= 0 ? 1 : 0,
                              duration: motion,
                              curve: FormTokens.pop,
                              child: CircleAvatar(
                                radius: 10,
                                backgroundColor: FormTokens.green,
                                child: Text(
                                  '${position + 1}',
                                  style: const TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w700,
                                    color: Colors.white,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}

class _PickedPiece extends StatelessWidget {
  const _PickedPiece({required this.item, required this.onRemove, super.key});
  final WardrobeItem item;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    label: context.tr(
      LocaleKeys.proposalsMarkKeptLabel,
      namedArgs: {'name': item.metadata.name},
    ),
    onTap: onRemove,
    excludeSemantics: true,
    child: GestureDetector(
      onTap: onRemove,
      child: SizedBox.square(
        dimension: 48,
        child: Stack(
          fit: StackFit.expand,
          children: [
            CachedMedia(
              identity: item.previewIdentity,
              previewPath: item.previewPath,
              online: true,
              entrance: MediaEntrance.shelf,
            ),
            const Positioned(
              top: 0,
              right: 0,
              child: CircleAvatar(
                radius: 8,
                backgroundColor: FormTokens.green,
                child: Icon(Icons.close, size: 12, color: Colors.white),
              ),
            ),
          ],
        ),
      ),
    ),
  );
}
