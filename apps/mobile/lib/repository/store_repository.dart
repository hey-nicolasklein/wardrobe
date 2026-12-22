import 'dart:io';

import 'package:flutter/services.dart';
import 'package:form_mobile/services/form_api.dart';
import 'package:purchases_flutter/purchases_flutter.dart';

/// One credit product as the store sells it, with the price in the
/// customer's currency.
class StoreOffer {
  const StoreOffer({
    required this.productId,
    required this.title,
    required this.price,
    required this.subscription,
    this.package,
  });

  final String productId;

  /// The store's product name, shown for products the app has no copy for.
  final String title;
  final String price;
  final bool subscription;

  /// The RevenueCat package to buy. Null only in tests.
  final Package? package;
}

/// Buys credits through RevenueCat. RevenueCat knows the person by our
/// account ID, so its webhook books the credits on the right account. The
/// app never books credits itself; it only waits for the balance to grow.
class StoreRepository {
  StoreRepository({required this.apiKey, required this.api});

  /// The RevenueCat public SDK key. Empty hides purchases.
  final String apiKey;
  final FormApi? api;

  bool _configured = false;
  String? _accountId;

  bool get available => apiKey.isNotEmpty && Platform.isIOS && api != null;

  /// The offers of the current RevenueCat offering, subscription first.
  Future<List<StoreOffer>> offers() async {
    await _identify();
    final offering = (await Purchases.getOfferings()).current;
    final offers = [
      for (final package in offering?.availablePackages ?? <Package>[])
        StoreOffer(
          productId: package.storeProduct.identifier,
          title: package.storeProduct.title,
          price: package.storeProduct.priceString,
          subscription:
              package.storeProduct.productCategory ==
              ProductCategory.subscription,
          package: package,
        ),
    ]..sort((a, b) => (b.subscription ? 1 : 0) - (a.subscription ? 1 : 0));
    return offers;
  }

  /// Opens the store sheet. False when the person cancels it.
  Future<bool> buy(StoreOffer offer) async {
    await _identify();
    try {
      await Purchases.purchase(PurchaseParams.package(offer.package!));
      return true;
    } on PlatformException catch (error) {
      if (PurchasesErrorHelper.getErrorCode(error) ==
          PurchasesErrorCode.purchaseCancelledError) {
        return false;
      }
      rethrow;
    }
  }

  /// Apple requires a way to restore purchases. Credits were already booked
  /// at purchase time, so this only re-links the store account.
  Future<void> restore() async {
    await _identify();
    await Purchases.restorePurchases();
  }

  /// Forgets the signed-in account so the next person starts fresh.
  Future<void> signOut() async {
    if (_accountId == null) return;
    _accountId = null;
    await Purchases.logOut();
  }

  Future<void> _identify() async {
    final session = await api!.request('v1/auth/session');
    final accountId =
        (session['session'] as Map<String, dynamic>?)?['accountId'];
    if (accountId is! String) {
      throw const FormApiException(ApiFailure.incompatible);
    }
    if (!_configured) {
      await Purchases.configure(
        PurchasesConfiguration(apiKey)..appUserID = accountId,
      );
      _configured = true;
    } else if (_accountId != accountId) {
      await Purchases.logIn(accountId);
    }
    _accountId = accountId;
  }
}
