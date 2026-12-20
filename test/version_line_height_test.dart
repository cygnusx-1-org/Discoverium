import 'dart:async';
import 'dart:convert';
import 'dart:io';

// ignore: implementation_imports
import 'package:easy_localization/src/localization.dart';
// ignore: implementation_imports
import 'package:easy_localization/src/translations.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:obtainium/pages/apps.dart';
import 'package:obtainium/providers/apps_provider.dart';
import 'package:obtainium/providers/notifications_provider.dart';
import 'package:obtainium/providers/settings_provider.dart';
import 'package:obtainium/providers/source_provider.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeAppsProvider extends ChangeNotifier implements AppsProvider {
  _FakeAppsProvider(this.settingsProvider, this.dir);

  final Directory dir;

  @override
  Directory? cachedAppsDir;

  @override
  Directory get iconsCacheDir => dir;

  @override
  final SettingsProvider settingsProvider;

  @override
  Map<String, AppInMemory> apps = {};

  @override
  bool loadingApps = false;

  @override
  Future<void> waitForAppsToLoad() async {}

  @override
  Completer<List<App>>? updateCheckCompleter;

  @override
  CancellationToken? updateCheckCancellation;

  @override
  final ValueNotifier<double?> refreshProgress = ValueNotifier<double?>(null);

  @override
  void notify() => notifyListeners();

  @override
  Iterable<AppInMemory> getAppValues() => apps.values;

  @override
  bool get isBg => false;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeNotificationsProvider implements NotificationsProvider {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

AppInMemory _app(
  String id, {
  String? installedVersion,
  int? installedVersionCode,
  required String latestVersion,
  required int latestVersionCode,
}) => AppInMemory(
  App(
    id: id,
    url: 'https://example.com/$id',
    author: 'Author',
    name: id,
    installedVersion: installedVersion,
    installedVersionCode: installedVersionCode,
    latestVersion: latestVersion,
    latestVersionCode: latestVersionCode,
    latestVersionName: latestVersion,
    apkUrls: [MapEntry('$id.apk', 'https://example.com/$id.apk')],
    preferredApkIndex: 0,
    additionalSettings: const {},
  ),
  null,
  null,
  null,
);

void main() {
  setUpAll(() {
    Localization.load(
      const Locale('en'),
      translations: Translations(
        jsonDecode(File('assets/translations/en.json').readAsStringSync())
            as Map<String, dynamic>,
      ),
    );
  });

  // Android's Roboto has no "→", and the font Android draws it from instead
  // is taller. The test font has no "→" either, and Montserrat, which has one
  // and is taller, stands in for that fallback.
  testWidgets('an update\'s version line is as tall as a plain version\'s', (
    tester,
  ) async {
    await tester.runAsync(() async {
      final bytes = File(
        'assets/fonts/Montserrat-Regular.ttf',
      ).readAsBytesSync();
      await (FontLoader(
        'Montserrat',
      )..addFont(Future.value(ByteData.sublistView(bytes)))).load();
    });
    SharedPreferences.setMockInitialValues({
      'tactileFeedbackEnabled': false,
      'checkOnStart': false,
    });
    final settings = SettingsProvider()
      ..prefs = await SharedPreferences.getInstance();
    final dir = Directory.systemTemp.createTempSync('obtainium_version_line');
    addTearDown(() => dir.deleteSync(recursive: true));
    const packageManager = MethodChannel('android_package_manager');
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      packageManager,
      (_) async => null,
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        packageManager,
        null,
      ),
    );
    final appsProvider = _FakeAppsProvider(settings, dir)
      ..cachedAppsDir = dir
      ..apps = {
        'com.example.update': _app(
          'com.example.update',
          installedVersion: '1.0.0',
          installedVersionCode: 1,
          latestVersion: '2.0.0',
          latestVersionCode: 2,
        ),
        'com.example.new': _app(
          'com.example.new',
          latestVersion: '3.0.0',
          latestVersionCode: 3,
        ),
      };
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<SettingsProvider>.value(value: settings),
          ChangeNotifierProvider<AppsProvider>.value(value: appsProvider),
          Provider<NotificationsProvider>.value(
            value: _FakeNotificationsProvider(),
          ),
          Provider<SourceProvider>.value(value: SourceProvider()),
        ],
        child: MaterialApp(
          theme: ThemeData(fontFamilyFallback: const ['Montserrat']),
          home: const AppsPage(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    double height(Finder finder) => tester.getSize(finder).height;

    // The app list.
    expect(
      height(find.text('1.0.0 → 2.0.0')),
      height(find.text('Not installed')),
    );

    // The install/update dialog.
    await tester.tap(find.text('Update'));
    await tester.pumpAndSettle();
    Finder inDialog(String text) =>
        find.descendant(of: find.byType(Dialog), matching: find.text(text));
    expect(height(inDialog('1.0.0 → 2.0.0')), height(inDialog('3.0.0')));
  });
}
