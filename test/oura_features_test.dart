// The ring's own features: read from the ring, switched one at a time, and
// shown as the ring answered, never as asked.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openstrap_edge/ble/adapters/_registry.dart';
import 'package:openstrap_edge/ble/adapters/adapter.dart';
import 'package:openstrap_edge/ble/adapters/oura.dart';
import 'package:openstrap_edge/ble/oura_link.dart';
import 'package:openstrap_edge/l10n/app_localizations.dart';
import 'package:openstrap_edge/ui2/profile/oura_features.dart';
import 'package:openstrap_edge/ui2/ui2.dart';
import 'package:openstrap_protocol/openstrap_protocol.dart';

// Made up: no ring's key or challenge.
final _key = List<int>.generate(16, (i) => i);
final _nonce = <int>[0x2f, 0x10, 0x2c, ...List<int>.generate(15, (i) => i)];

/// A ring holding [modes]. It leaves out what it does not know, and with
/// [obeys] false it accepts a change and keeps its own setting.
(ReplayBandLink, Map<int, int>) _ring(Map<int, int> modes,
    {bool obeys = true, bool login = true}) {
  final link = ReplayBandLink();
  link.onWrite = (_, v) {
    void say(List<int> f) => link.feed(kOuraNotifyChar, f, atSec: 0);
    if (v[2] == 0x2b) say(_nonce);
    if (v[2] == 0x2d) say([0x2f, 0x02, 0x2e, login ? 0x00 : 0x01]);
    if (v[2] == 0x22) {
      if (obeys) modes[v[3]] = v[4];
      say([0x2f, 0x03, 0x23, v[3], 0x00]);
    }
    if (v[2] == 0x20 && modes[v[3]] != null) {
      say([0x2f, 0x06, 0x21, v[3], modes[v[3]]!, 1, 2, 0]);
    }
  };
  return (link, modes);
}

OuraAdapter _adapter() => OuraAdapter(
    key: _key,
    startCursorDs: 0,
    replyTimeout: const Duration(milliseconds: 50));

List<List<int>> _sets(ReplayBandLink l) => [
      for (final w in l.writes)
        if (w.$2[0] == 0x2f && w.$2[2] == 0x22) w.$2,
    ];

OuraFeatureStatus _st(int id, int mode) =>
    (feature: id, mode: mode, status: 1, state: 2);

Widget _app({Locale? locale, double scale = 1}) => MaterialApp(
      theme: buildTheme(Brightness.light),
      locale: locale,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      builder: (c, child) => MediaQuery(
          data: MediaQuery.of(c).copyWith(textScaler: TextScaler.linear(scale)),
          child: child!),
      home: const OuraFeaturesScreen(),
    );

void main() {
  test('reading asks for each feature and changes nothing', () async {
    final (link, _) = _ring({
      kOuraFeatureSpo2: 1,
      kOuraFeatureExerciseHr: 0,
      kOuraFeatureRealSteps: 1,
    });
    final got = (await _adapter().features(link))!;
    expect(got[kOuraFeatureSpo2]!.mode, kOuraFeatureAutomatic);
    expect(got[kOuraFeatureExerciseHr]!.mode, kOuraFeatureOff);
    // Not answered: not in it, and the ones after it still are.
    expect(got.containsKey(kOuraFeatureRawPpg), isFalse);
    expect(got.containsKey(kOuraFeatureRealSteps), isTrue);
    expect(_sets(link), isEmpty);
  });

  test('a change writes that feature only, and is read back', () async {
    final (link, _) = _ring({for (final f in kOuraSwitchableFeatures) f: 1});
    final got = (await _adapter()
        .features(link, set: (feature: kOuraFeatureSpo2, on: false)))!;
    expect(_sets(link), [ouraCmdSetFeature(kOuraFeatureSpo2, on: false)]);
    expect(got[kOuraFeatureSpo2]!.mode, kOuraFeatureOff);
    expect(got[kOuraFeatureRealSteps]!.mode, kOuraFeatureAutomatic);
  });

  test('a change the ring accepts and does not make reads as not made',
      () async {
    final (link, _) = _ring({kOuraFeatureSpo2: 0}, obeys: false);
    final got = (await _adapter()
        .features(link, set: (feature: kOuraFeatureSpo2, on: true)))!;
    expect(got[kOuraFeatureSpo2]!.mode, kOuraFeatureOff);
  });

  test('a ring that refuses the login is not written to', () async {
    final (link, _) = _ring({kOuraFeatureSpo2: 0}, login: false);
    expect(
        await _adapter()
            .features(link, set: (feature: kOuraFeatureSpo2, on: true)),
        isNull);
    expect(_sets(link), isEmpty);
  });

  group('the page', () {
    final ring = OuraLink.instance;
    tearDown(() => ring.featuresForTest = null);

    testWidgets('asks before a change, and shows the ring\'s answer',
        (t) async {
      final asked = <({int feature, bool on})?>[];
      var mode = 1;
      ring.featuresForTest = (set) async {
        asked.add(set);
        if (set != null) mode = set.on ? 1 : 0;
        return {for (final f in kOuraSwitchableFeatures) f: _st(f, mode)};
      };
      await t.pumpWidget(_app());
      await t.pump();
      expect(asked, [null]);
      expect(find.text('Movement patterns'), findsOneWidget);
      expect(find.textContaining('Not a step count'), findsOneWidget);

      await t.tap(find.text('Blood oxygen'));
      await t.pumpAndSettle();
      await t.tap(find.text('Cancel'));
      await t.pumpAndSettle();
      expect(asked, [null]);

      await t.tap(find.text('Blood oxygen'));
      await t.pumpAndSettle();
      await t.tap(find.text('Turn off'));
      await t.pumpAndSettle();
      expect(asked.last, (feature: kOuraFeatureSpo2, on: false));
      expect(find.text('The ring did not take the change.'), findsNothing);
    });

    testWidgets('says so when the ring keeps its own setting', (t) async {
      ring.featuresForTest = (_) async => {
            for (final f in kOuraSwitchableFeatures)
              if (f != kOuraFeatureRawPpg) f: _st(f, 0),
          };
      await t.pumpWidget(_app());
      await t.pump();
      expect(find.text('The ring says nothing about this one.'),
          findsOneWidget);
      await t.tap(find.text('Blood oxygen'));
      await t.pumpAndSettle();
      await t.tap(find.text('Turn on'));
      await t.pumpAndSettle();
      expect(find.text('The ring did not take the change.'), findsOneWidget);
    });

    testWidgets('a ring out of reach can be asked again', (t) async {
      var calls = 0;
      ring.featuresForTest = (_) async => ++calls == 1
          ? null
          : {for (final f in kOuraSwitchableFeatures) f: _st(f, 1)};
      await t.pumpWidget(_app());
      await t.pump();
      expect(find.text('The ring did not answer'), findsOneWidget);
      expect(find.text('Blood oxygen'), findsNothing);
      await t.tap(find.text('Try again'));
      await t.pumpAndSettle();
      expect(find.text('Blood oxygen'), findsOneWidget);
    });

    testWidgets('holds the largest text on a small phone', (t) async {
      t.view.physicalSize = const Size(320, 640);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      ring.featuresForTest = (_) async =>
          {for (final f in kOuraSwitchableFeatures) f: _st(f, 1)};
      for (final locale in AppLocalizations.supportedLocales) {
        await t.pumpWidget(const SizedBox());
        await t.pumpWidget(_app(locale: locale, scale: 3.1));
        await t.pump();
        await t.pump();
        expect(t.takeException(), isNull, reason: '$locale');
      }
    });
  });
}
