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
}
