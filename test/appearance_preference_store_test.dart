import 'package:flutter_test/flutter_test.dart';
import 'package:ledger/data/appearance_preference_store.dart';

void main() {
  test('appearance bootstrap cache is isolated by account', () async {
    final store = MemoryAppearancePreferenceStore();

    await store.write('alice', 'Light');
    await store.write('bob', 'Dark');

    expect(await store.read('alice'), 'Light');
    expect(await store.read('bob'), 'Dark');
    expect(await store.read('carol'), isNull);
  });

  test('appearance bootstrap cache rejects unknown values', () async {
    final store = MemoryAppearancePreferenceStore();

    await expectLater(store.write('alice', 'Sepia'), throwsArgumentError);
  });
}
