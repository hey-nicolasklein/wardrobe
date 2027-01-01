import 'package:flutter_test/flutter_test.dart';
import 'package:form_mobile/features/feed/look_commands.dart';

void main() {
  test('only a reshoot asks for another perspective', () {
    LookCommand create({bool reshoot = false}) => LookCommand.create(
      exactItemIds: const [],
      categories: const [],
      occasion: null,
      parentLookId: 'look-parent',
      reshoot: reshoot,
    );
    expect(create().body['reshoot'], isNot(true));
    expect(create(reshoot: true).body['reshoot'], isTrue);
  });
}
