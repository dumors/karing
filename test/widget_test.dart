// Smoke test for the app root widget.
//
// This replaces the Flutter template counter test, which never matched
// this app (there is no counter) and whose `main(List<String> args)`
// signature made the whole file fail to load under `flutter test`.
// Pumping MyApp needs the full app initialization (settings, server
// config, native channels), so this only verifies the root widget
// constructs with its launch arguments.
import 'package:flutter_test/flutter_test.dart';
import 'package:karing/my_app.dart';

void main() {
  test('MyApp constructs with launch arguments', () {
    final app = MyApp(
      args: const [],
      startFailedReason: null,
      startFailedReasonDesc: null,
    );
    expect(app.args, isEmpty);
    expect(app.startFailedReason, isNull);
  });
}
