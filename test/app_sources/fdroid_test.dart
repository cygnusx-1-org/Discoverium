import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart';
import 'package:obtainium/app_sources/fdroid.dart';
import 'package:obtainium/providers/source_provider.dart' show SourceProvider;

/// Jitsi Meet as f-droid.org lists it: one build of each version per ABI, the
/// packages API giving only their versionCodes and suggesting the x86_64 one.
final _api = Response(
  jsonEncode({
    'packageName': 'org.jitsi.meet',
    'suggestedVersionCode': 26000004,
    'packages': [
      {'versionName': '26.0.0', 'versionCode': 26000004},
      {'versionName': '26.0.0', 'versionCode': 26000003},
      {'versionName': '26.0.0', 'versionCode': 26000002},
      {'versionName': '26.0.0', 'versionCode': 26000001},
      {'versionName': '25.6.1', 'versionCode': 25060104},
    ],
  }),
  200,
);

/// The parts of the app's page that say which ABI each build is for, as
/// f-droid.org served them on 2026-10-05.
String _build(String version, int code, List<String> abis) =>
    '''
<li class="package-version">
<div class="package-version-header">
<a name="$version"></a>
<a name="$code"></a>
<b>Version $version</b> ($code)
Added on Apr 19, 2026
</div>
${abis.isEmpty ? '' : '<p class="package-version-nativecode">${abis.map((a) => '<code class="package-nativecode">$a</code>').join('\n')}</p>'}
<p class="package-version-requirement">This version requires Android 8.0 or newer.</p>
</li>''';

final _page =
    '''
<ul class="package-versions-list">
${_build('26.0.0', 26000004, ['x86_64'])}
${_build('26.0.0', 26000003, ['x86'])}
${_build('26.0.0', 26000002, ['arm64-v8a'])}
${_build('26.0.0', 26000001, ['armeabi-v7a'])}
${_build('25.6.1', 25060104, [])}
</ul>''';

const _arm64And32 = ['arm64-v8a', 'armeabi-v7a', 'armeabi'];
const _arm64Only = ['arm64-v8a'];
const _emulator = ['x86_64', 'arm64-v8a'];

List<String> _offered({
  Map<int, List<String>>? nativecodes,
  List<String> deviceAbis = const [],
  bool filterByArch = true,
  bool suggested = true,
  bool highest = false,
}) => FDroid()
    .getAPKUrlsFromFDroidPackagesAPIResponse(
      _api,
      'https://f-droid.org/repo/org.jitsi.meet',
      'https://f-droid.org/packages/org.jitsi.meet',
      'F-Droid',
      additionalSettings: {
        'autoApkFilterByArch': filterByArch,
        'trySelectingSuggestedVersionCode': suggested,
        'autoSelectHighestVersionCode': highest,
      },
      nativecodes: nativecodes,
      deviceAbis: deviceAbis,
    )
    .apkUrls
    .map((e) => e.key)
    .toList();

/// The release date given when the page dates builds as [addedOn] says.
DateTime? _releaseDate(Map<int, DateTime> addedOn) => FDroid()
    .getAPKUrlsFromFDroidPackagesAPIResponse(
      _api,
      'https://f-droid.org/repo/org.jitsi.meet',
      'https://f-droid.org/packages/org.jitsi.meet',
      'F-Droid',
      additionalSettings: {
        'autoApkFilterByArch': true,
        'trySelectingSuggestedVersionCode': true,
      },
      nativecodes: FDroid.parseNativecodes(_page),
      deviceAbis: _arm64And32,
      addedOn: addedOn,
    )
    .releaseDate;

void main() {
  final nativecodes = FDroid.parseNativecodes(_page);

  group('F-Droid package URLs (#3584)', () {
    const appId = 'org.proninyaroslav.libretorrent';
    const pageUrl = 'https://f-droid.org/en/packages/$appId/';
    const standardUrl = 'https://f-droid.org/packages/$appId/';

    test('normalizes localized and direct links to the same URL', () {
      final source = FDroid();
      for (final url in [
        'https://f-droid.org/packages/$appId',
        'https://f-droid.org/pl/packages/$appId',
        'https://f-droid.org/packages/$appId?ref=share#latest',
        pageUrl,
        standardUrl,
      ]) {
        expect(source.standardizeUrl(url), standardUrl, reason: url);
      }
    });

    test('normalizes only the official host when selected manually', () {
      String normalize(String url) => SourceProvider()
          .getSource(url, overrideSource: FDroid().sourceIdentifier)
          .standardizeUrl(url);

      const custom = 'https://example.org/fdroid/packages/$appId';
      expect(normalize(pageUrl), standardUrl);
      expect(normalize(custom), custom);
    });
  });

  test('parseNativecodes reads the ABIs of each build on the page', () {
    expect(nativecodes, {
      26000004: ['x86_64'],
      26000003: ['x86'],
      26000002: ['arm64-v8a'],
      26000001: ['armeabi-v7a'],
      25060104: <String>[],
    });
  });

  test('parsePageMetadata reads when each build was added', () {
    expect(FDroid.parsePageMetadata(_page).addedOn, {
      for (final code in nativecodes.keys) code: DateTime(2026, 4, 19),
    });
  });

  group('release date', () {
    test('is when the offered build was added', () {
      expect(
        _releaseDate({
          26000004: DateTime(2026, 4, 20),
          26000002: DateTime(2026, 4, 19),
        }),
        DateTime(2026, 4, 19),
      );
    });

    test('falls back to another build of the same version', () {
      expect(
        _releaseDate({
          26000004: DateTime(2026, 4, 20),
          25060104: DateTime(2026, 1, 2),
        }),
        DateTime(2026, 4, 20),
      );
    });

    test('is unknown when the page dates no build of the version', () {
      expect(_releaseDate({25060104: DateTime(2026, 1, 2)}), isNull);
    });
  });

  group('getAPKUrlsFromFDroidPackagesAPIResponse', () {
    test('offers the suggested build when it cannot tell ABIs apart', () {
      // IzzyOnDroid, or an F-Droid page that could not be read.
      expect(_offered(deviceAbis: _arm64And32), [
        'org.jitsi.meet_26000004.apk',
      ]);
    });

    test('does not offer a suggested build for another ABI', () {
      expect(_offered(nativecodes: nativecodes, deviceAbis: _arm64And32), [
        'org.jitsi.meet_26000002.apk',
      ]);
    });

    test('offers the builds of the suggested version this device can run', () {
      expect(
        _offered(
          nativecodes: nativecodes,
          deviceAbis: _arm64And32,
          filterByArch: false,
        ),
        ['org.jitsi.meet_26000002.apk', 'org.jitsi.meet_26000001.apk'],
      );
      expect(
        _offered(
          nativecodes: nativecodes,
          deviceAbis: _arm64Only,
          filterByArch: false,
        ),
        ['org.jitsi.meet_26000002.apk'],
      );
    });

    test('keeps a suggested build this device can run', () {
      expect(_offered(nativecodes: nativecodes, deviceAbis: _emulator), [
        'org.jitsi.meet_26000004.apk',
      ]);
    });

    test('picks the highest versionCode among the right ABI', () {
      expect(
        _offered(
          nativecodes: nativecodes,
          deviceAbis: _arm64And32,
          suggested: false,
          highest: true,
        ),
        ['org.jitsi.meet_26000002.apk'],
      );
    });

    test('filters the latest version by ABI without a suggestion', () {
      expect(
        _offered(
          nativecodes: nativecodes,
          deviceAbis: _arm64And32,
          suggested: false,
        ),
        ['org.jitsi.meet_26000002.apk'],
      );
    });

    test('offers an older version when no build of the latest runs', () {
      // 25.6.1 has no native code, so it runs anywhere.
      expect(
        _offered(
          nativecodes: nativecodes,
          deviceAbis: const ['riscv64'],
          suggested: false,
        ),
        ['org.jitsi.meet_25060104.apk'],
      );
    });

    test('falls back to every build when none runs on this device', () {
      expect(
        _offered(
          nativecodes: {
            ...nativecodes,
            25060104: ['x86'],
          },
          deviceAbis: const ['riscv64'],
          suggested: false,
        ),
        [
          'org.jitsi.meet_26000004.apk',
          'org.jitsi.meet_26000003.apk',
          'org.jitsi.meet_26000002.apk',
          'org.jitsi.meet_26000001.apk',
        ],
      );
    });
  });
}
