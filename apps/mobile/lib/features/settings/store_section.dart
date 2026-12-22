import 'dart:async';

import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:form_mobile/app/form_tokens.dart';
import 'package:form_mobile/features/settings/about_section.dart';
import 'package:form_mobile/features/settings/credits_cubit.dart';
import 'package:form_mobile/features/settings/store_cubit.dart';
import 'package:form_mobile/generated/locale_keys.g.dart';
import 'package:form_mobile/repository/store_repository.dart';
import 'package:form_mobile/widgets/form_components.dart';
import 'package:url_launcher/url_launcher.dart';

/// Apple's standard license agreement, which covers FORM's subscription.
final Uri termsOfUseUrl = Uri.parse(
  'https://www.apple.com/legal/internet-services/itunes/dev/stdeula/',
);

/// Copy for the products FORM sells, keyed by store product ID. The credit
/// amounts mirror `productCredits` in packages/service/src/billing.ts.
const Map<String, (String, String)> _productCopy = {
  'form_pro_monthly': (
    LocaleKeys.store_proTitle,
    LocaleKeys.store_proDetail,
  ),
  'form_credits_100': (
    LocaleKeys.store_packTitle,
    LocaleKeys.store_packDetail,
  ),
};

/// The credit offers on the credits page. Show it only when
/// [StoreRepository.available].
class StoreSection extends StatelessWidget {
  const StoreSection({super.key});

  @override
  Widget build(BuildContext context) {
    final repository = context.read<StoreRepository>();
    return BlocProvider(
      create: (context) {
        final credits = context.read<CreditsCubit>();
        final cubit = StoreCubit(
          repository,
          creditsArrived: () =>
              credits.refreshUntilAbove(credits.state?.balance ?? 0),
        );
        unawaited(cubit.load());
        return cubit;
      },
      child: const _StoreBody(),
    );
  }
}

class _StoreBody extends StatelessWidget {
  const _StoreBody();

  @override
  Widget build(BuildContext context) => BlocBuilder<StoreCubit, StoreState>(
    builder: (context, state) {
      final cubit = context.read<StoreCubit>();
      final muted = FormTokens.small.copyWith(color: FormTokens.muted);
      return FormPanel(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              context.tr(LocaleKeys.store_title),
              style: Theme.of(context).textTheme.titleLarge,
            ),
            const SizedBox(height: 4),
            Text(context.tr(LocaleKeys.store_body), style: muted),
            const SizedBox(height: 12),
            if (state.loading)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 16),
                child: Center(
                  child: SizedBox.square(
                    dimension: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                ),
              )
            else
              for (final offer in state.offers)
                _OfferRow(
                  offer: offer,
                  buying: state.buying == offer.productId,
                  enabled: state.buying == null,
                  onBuy: () => unawaited(cubit.buy(offer)),
                ),
            if (state.failed) ...[
              const SizedBox(height: 8),
              FormNotice(
                text: context.tr(LocaleKeys.store_failed),
                error: true,
              ),
            ],
            if (state.offers.any((offer) => offer.subscription)) ...[
              const SizedBox(height: 12),
              Text(context.tr(LocaleKeys.store_renewal), style: muted),
            ],
            const SizedBox(height: 4),
            Wrap(
              spacing: 4,
              children: [
                TextButton(
                  onPressed: () => unawaited(cubit.restore()),
                  child: Text(context.tr(LocaleKeys.store_restore)),
                ),
                TextButton(
                  onPressed: () => unawaited(
                    launchUrl(termsOfUseUrl, mode: LaunchMode.inAppBrowserView),
                  ),
                  child: Text(context.tr(LocaleKeys.store_terms)),
                ),
                TextButton(
                  onPressed: () => unawaited(
                    launchUrl(
                      privacyPolicyUrl,
                      mode: LaunchMode.inAppBrowserView,
                    ),
                  ),
                  child: Text(context.tr(LocaleKeys.settings_privacy)),
                ),
              ],
            ),
          ],
        ),
      );
    },
  );
}

class _OfferRow extends StatelessWidget {
  const _OfferRow({
    required this.offer,
    required this.buying,
    required this.enabled,
    required this.onBuy,
  });

  final StoreOffer offer;
  final bool buying;
  final bool enabled;
  final VoidCallback onBuy;

  @override
  Widget build(BuildContext context) {
    final copy = _productCopy[offer.productId];
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  copy == null ? offer.title : context.tr(copy.$1),
                  style: FormTokens.body,
                ),
                if (copy != null)
                  Text(
                    context.tr(buying ? LocaleKeys.store_buying : copy.$2),
                    style: FormTokens.small.copyWith(color: FormTokens.muted),
                  ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          FilledButton(
            onPressed: enabled ? onBuy : null,
            child: buying
                ? const SizedBox.square(
                    dimension: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : Text(offer.price),
          ),
        ],
      ),
    );
  }
}
