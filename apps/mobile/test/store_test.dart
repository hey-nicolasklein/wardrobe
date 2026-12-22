import 'package:flutter_test/flutter_test.dart';
import 'package:form_mobile/features/settings/credits_cubit.dart';
import 'package:form_mobile/features/settings/store_cubit.dart';
import 'package:form_mobile/repository/credits_repository.dart';
import 'package:form_mobile/repository/store_repository.dart';

import 'credits_test.dart' show CreditsApi;

const _pack = StoreOffer(
  productId: 'form_credits_100',
  title: '100 Credits',
  price: '2,99 €',
  subscription: false,
);

class FakeStore extends StoreRepository {
  FakeStore() : super(apiKey: 'key', api: null);

  bool cancel = false;
  Exception? failure;

  @override
  Future<List<StoreOffer>> offers() async => [_pack];

  @override
  Future<bool> buy(StoreOffer offer) async {
    if (failure != null) throw failure!;
    return !cancel;
  }
}

void main() {
  test('a purchase waits until the webhook has booked the credits', () async {
    final api = CreditsApi();
    var balance = 3;
    api.respond = () => {'metered': true, 'balance': balance};
    final credits = CreditsCubit(CreditsRepository(api));
    await credits.refresh();

    final store = StoreCubit(
      FakeStore(),
      creditsArrived: () => credits.refreshUntilAbove(
        3,
        interval: const Duration(milliseconds: 1),
      ),
    );
    await store.load();
    expect(store.state.offers.single.productId, 'form_credits_100');

    // The webhook books the credits only on the third balance check.
    var checks = 0;
    api.respond = () {
      if (++checks == 3) balance = 103;
      return {'metered': true, 'balance': balance};
    };
    await store.buy(_pack);
    expect(credits.state?.balance, 103);
    expect(store.state.buying, isNull);
    expect(store.state.failed, isFalse);
  });

  test('cancelling is quiet and a store error is shown', () async {
    final repository = FakeStore()..cancel = true;
    var waited = false;
    final store = StoreCubit(
      repository,
      creditsArrived: () async => waited = true,
    );
    await store.buy(_pack);
    expect(waited, isFalse);
    expect(store.state.failed, isFalse);

    repository.failure = Exception('store down');
    await store.buy(_pack);
    expect(store.state.failed, isTrue);
    expect(store.state.buying, isNull);
  });
}
