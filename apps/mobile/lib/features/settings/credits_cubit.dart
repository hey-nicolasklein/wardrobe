import 'package:bloc/bloc.dart';
import 'package:form_mobile/repository/credits_repository.dart';

/// The signed-in account's credit balance. Null until the first fetch
/// succeeds and again after sign-out. Failed refreshes keep the last value.
class CreditsCubit extends Cubit<Credits?> {
  CreditsCubit(this._repository) : super(null);

  final CreditsRepository _repository;
  int _requestId = 0;

  Future<void> refresh() async {
    final id = ++_requestId;
    try {
      final credits = await _repository.fetch();
      if (!isClosed && id == _requestId) emit(credits);
    } on Object {
      // The wallet stays on its last known balance.
    }
  }

  /// Store credits arrive by webhook a few seconds after the purchase, so
  /// this polls until the balance exceeds [balance] or [attempts] run out.
  Future<void> refreshUntilAbove(
    int balance, {
    int attempts = 15,
    Duration interval = const Duration(seconds: 2),
  }) async {
    for (var i = 0; i < attempts && !isClosed; i++) {
      await refresh();
      if ((state?.balance ?? balance) > balance) return;
      await Future<void>.delayed(interval);
    }
  }

  void clear() {
    _requestId++;
    if (!isClosed) emit(null);
  }
}
