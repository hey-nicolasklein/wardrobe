import 'package:flutter_test/flutter_test.dart';
import 'package:form_mobile/repository/personal_repository.dart';

void main() {
  test('reset is a local no-op even without server connectivity', () async {
    const repository = PersonalRepository(null);
    await expectLater(repository.resetWardrobe(), completes);
  });
}
