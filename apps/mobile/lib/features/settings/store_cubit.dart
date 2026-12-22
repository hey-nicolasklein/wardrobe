import 'package:bloc/bloc.dart';
import 'package:form_mobile/repository/store_repository.dart';

class StoreState {
  const StoreState({
    this.offers = const [],
    this.loading = true,
    this.buying,
    this.failed = false,
  });

  final List<StoreOffer> offers;
  final bool loading;

  /// The product whose purchase is open or whose credits are on the way.
  final String? buying;

  /// The last load or purchase failed. Cancelling is not a failure.
  final bool failed;

  StoreState copyWith({
    List<StoreOffer>? offers,
    bool? loading,
    String? buying,
    bool clearBuying = false,
    bool? failed,
  }) => StoreState(
    offers: offers ?? this.offers,
    loading: loading ?? this.loading,
    buying: clearBuying ? null : buying ?? this.buying,
    failed: failed ?? this.failed,
  );
}

/// Loads the credit offers and buys one. [creditsArrived] runs after a
/// completed purchase and returns once the webhook has booked the credits.
class StoreCubit extends Cubit<StoreState> {
  StoreCubit(this._repository, {required this.creditsArrived})
    : super(const StoreState());

  final StoreRepository _repository;
  final Future<void> Function() creditsArrived;

  Future<void> load() async {
    emit(state.copyWith(loading: true, failed: false));
    try {
      final offers = await _repository.offers();
      if (!isClosed) emit(StoreState(offers: offers, loading: false));
    } on Object {
      if (!isClosed) emit(state.copyWith(loading: false, failed: true));
    }
  }

  Future<void> buy(StoreOffer offer) async {
    if (state.buying != null) return;
    emit(state.copyWith(buying: offer.productId, failed: false));
    try {
      if (await _repository.buy(offer)) await creditsArrived();
      if (!isClosed) emit(state.copyWith(clearBuying: true));
    } on Object {
      if (!isClosed) emit(state.copyWith(clearBuying: true, failed: true));
    }
  }

  Future<void> restore() async {
    try {
      await _repository.restore();
    } on Object {
      if (!isClosed) emit(state.copyWith(failed: true));
    }
  }
}
