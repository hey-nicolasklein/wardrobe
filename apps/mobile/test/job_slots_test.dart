import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:form_mobile/services/form_api.dart';

void main() {
  test(
    'runs at most five pipeline jobs at once and starts the rest in order',
    () async {
      final api = FormApi(Dio());
      final gates = List.generate(8, (_) => Completer<void>());
      final started = <int>[];

      final jobs = [
        for (var i = 0; i < gates.length; i++)
          api.withJobSlot(() async {
            started.add(i);
            await gates[i].future;
            return i;
          }),
      ];
      await pumpEventQueue();
      expect(started, [0, 1, 2, 3, 4]);

      gates[2].complete();
      await pumpEventQueue();
      expect(started, [0, 1, 2, 3, 4, 5]);

      for (final gate in gates) {
        if (!gate.isCompleted) gate.complete();
      }
      expect(await Future.wait(jobs), [0, 1, 2, 3, 4, 5, 6, 7]);
      expect(started, [0, 1, 2, 3, 4, 5, 6, 7]);
    },
  );

  test('a failed job frees its slot', () async {
    final api = FormApi(Dio());
    final gates = List.generate(5, (_) => Completer<void>());
    final running = [
      for (final gate in gates) api.withJobSlot(() => gate.future),
    ];
    var sixthStarted = false;
    final sixth = api.withJobSlot(() async => sixthStarted = true);
    await pumpEventQueue();
    expect(sixthStarted, isFalse);

    gates.first.completeError(StateError('rejected'));
    await expectLater(running.first, throwsStateError);
    expect(await sixth, isTrue);

    for (final gate in gates.skip(1)) {
      gate.complete();
    }
    await Future.wait(running.skip(1));
  });

  test('resubmits while the server reports every slot busy', () async {
    final api = FormApi(Dio())..busyRetryDelay = Duration.zero;
    var submits = 0;
    final result = await api.withJobSlot(() async {
      submits++;
      if (submits < 3) {
        throw const FormApiException(
          ApiFailure.rejected,
          code: 'too-many-active-jobs',
        );
      }
      return 'done';
    });
    expect(result, 'done');
    expect(submits, 3);
  });

  test(
    'drops a queued job when the account changed or its record is gone',
    () async {
      String? token = 'first';
      final api = FormApi(Dio(), token: () => token);
      final gates = List.generate(5, (_) => Completer<void>());
      final running = [
        for (final gate in gates) api.withJobSlot(() => gate.future),
      ];
      var submitted = false;
      final otherAccount = api.withJobSlot(() async => submitted = true);
      token = 'second';
      final deleted = api.withJobSlot(
        () async => submitted = true,
        stillWanted: () async => false,
      );
      await pumpEventQueue();
      for (final gate in gates) {
        gate.complete();
      }
      await Future.wait(running);

      await expectLater(
        otherAccount,
        throwsA(
          isA<FormApiException>().having(
            (e) => e.code,
            'code',
            'session-changed',
          ),
        ),
      );
      await expectLater(
        deleted,
        throwsA(
          isA<FormApiException>().having(
            (e) => e.code,
            'code',
            'job-cancelled',
          ),
        ),
      );
      expect(submitted, isFalse);
      // Both dropped jobs gave their slots back.
      final gatesAgain = List.generate(5, (_) => Completer<void>());
      var started = 0;
      final again = [
        for (final gate in gatesAgain)
          api.withJobSlot(() {
            started++;
            return gate.future;
          }),
      ];
      await pumpEventQueue();
      expect(started, 5);
      for (final gate in gatesAgain) {
        gate.complete();
      }
      await Future.wait(again);
    },
  );
}
