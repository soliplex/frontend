import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _secureStorage =
    MethodChannel('plugins.it_nomads.com/flutter_secure_storage');

/// Registers `setUp`/`tearDown` hooks mocking the platform channels the
/// standard kit touches during provisioning (SharedPreferences and secure
/// storage), so `buildStandardKit` can run in a test environment.
void installPlatformMocks() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_secureStorage, (call) async {
      if (call.method == 'readAll') return <String, String>{};
      return null; // read / write / delete / containsKey / deleteAll
    });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_secureStorage, null);
  });
}

/// Overrides the secure-storage `readAll` handler to return [entries], so a
/// test can provision `buildStandardKit` with persisted servers. Writes and
/// deletes apply to [entries], and writes wait for [writesHeldUntil] when it is
/// set. Call inside the test body. It supersedes the empty handler
/// [installPlatformMocks] sets.
void seedSecureStorage(
  Map<String, String> entries, {
  Future<void>? writesHeldUntil,
}) {
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(_secureStorage, (call) async {
    final arguments = call.arguments as Map<Object?, Object?>;
    switch (call.method) {
      case 'readAll':
        return entries;
      case 'write':
        await writesHeldUntil;
        entries[arguments['key']! as String] = arguments['value']! as String;
      case 'delete':
        entries.remove(arguments['key']);
    }
    return null;
  });
}
