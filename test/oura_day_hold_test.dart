// Daytime heart rate from the ring: held by day only, never into the night.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openstrap_edge/ble/oura_day_hold.dart';
import 'package:openstrap_edge/ble/oura_link.dart';
import 'package:openstrap_edge/data/db.dart';
import 'package:openstrap_edge/l10n/app_localizations.dart';
import 'package:openstrap_edge/state/app_state.dart';
import 'package:openstrap_edge/state/prefs.dart';
import 'package:openstrap_edge/sync/paired_device.dart' show PairedDevice;
import 'package:openstrap_edge/ui2/profile/wearable_numbers.dart';
import 'package:openstrap_edge/ui2/ui2.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// Signed seconds from 04:00, as a night is stored.
double _clock(int h, [int m = 0]) =>
    ((h >= 16 ? h - 24 : h) - 4) * 3600.0 + m * 60;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  group('the night band', () {
    test('runs from an hour before an early bedtime to after a late waking',
        () {
      final beds = [
        for (final m in [0, 10, 20, 30, 40, 50, 55, 59]) _clock(23, m),
      ];
      // Eight hours each.
      final mids = [for (final b in beds) b + 4 * 3600];
      final band = ouraNightBand(beds, mids);
      expect(band.from, 22 * 3600 + 20 * 60);
      expect(band.to, 8 * 3600 + 25 * 60);
    });

    test('is not moved by one odd night', () {
      final beds = [for (var i = 0; i < 9; i++) _clock(23)];
      final mids = [for (final b in beds) b + 4 * 3600];
      final usual = ouraNightBand(beds, mids);
      beds[4] = _clock(4);
      mids[4] = _clock(8);
      expect(ouraNightBand(beds, mids), usual);
    });

    test('is wide with too few nights, or nights all over the clock', () {
      expect(ouraNightBand([_clock(1)], [_clock(5)]), kOuraNightBandDefault);
      final beds = [for (final h in [16, 20, 0, 6, 10, 14]) _clock(h)];
      expect(ouraNightBand(beds, [for (final b in beds) b + 4 * 3600]),
          kOuraNightBandDefault);
    });

    test('covers midnight, and a day sleeper', () {
      const night = (from: 22 * 3600, to: 8 * 3600);
      expect(inOuraNightBand(night, 23 * 3600), isTrue);
      expect(inOuraNightBand(night, 3 * 3600), isTrue);
      expect(inOuraNightBand(night, 22 * 3600), isTrue);
      expect(inOuraNightBand(night, 8 * 3600), isFalse);
      const day = (from: 7 * 3600, to: 16 * 3600);
      expect(inOuraNightBand(day, 12 * 3600), isTrue);
      expect(inOuraNightBand(day, 23 * 3600), isFalse);
    });
  });

  testWidgets('the ring is held by day, without a screen, and let go',
      (t) async {
    SharedPreferences.setMockInitialValues({});
    final ring = OuraLink.instance;
    final hold = OuraDayHold.instance;
    var open = 0;
    ring
      ..liveRetry = const Duration(milliseconds: 5)
      ..dayRetry = const Duration(milliseconds: 5)
      ..dayCheck = const Duration(milliseconds: 5)
      ..liveSessionForTest = (until) async {
        open++;
        await until;
        open--;
      };
    Future<void> settle() => t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 60)));

    late AppState app;
    await t.runAsync(() async {
      await Prefs.reload();
      await LocalDb.close();
      LocalDb.dbName = 'oura_day_hold_test.db';
      await databaseFactory.deleteDatabase(
          p.join(await databaseFactory.getDatabasesPath(), LocalDb.dbName));
      app = AppState.forTesting();
      await LocalDb.upsertDevice(
          id: 'ring', adapterId: 'oura', remoteId: 'remote', label: 'Ring');
      await app.refreshSensors();
    });
    await settle();
    expect(open, 0, reason: 'off until the user turns it on');

    // The app itself holds and lets go; only the clock is the test's.
    final noon = DateTime(2026, 10, 3, 12), night = DateTime(2026, 10, 3, 23);
    var now = night;
    hold.clock = () => now;
    addTearDown(() => hold.clock = DateTime.now);
    await t.runAsync(() => hold.setOn(true));
    await settle();
    expect(open, 0, reason: 'turned on in the evening, it waits for the day');
    now = noon;
    await settle();
    expect(open, 1);
    now = night;
    await settle();
    expect(open, 0, reason: 'the evening ends it with nobody there');
    now = noon;
    await settle();
    expect(open, 1);

    // A battery that runs low is kept for the night.
    Future<void> battery(int pct) => t.runAsync(() async {
          await LocalDb.setDeviceBattery('ring', pct);
          await hold.refresh();
        });
    await battery(12);
    await settle();
    expect(open, 0);
    await battery(80);
    await settle();
    expect(open, 1);

    // A band paired meanwhile records the day itself.
    app.paired = PairedDevice('r1', 's1', generation: 'gen4');
    app.notifyListeners();
    await settle();
    expect(open, 0);
    app.paired = null;
    app.notifyListeners();
    await settle();
    expect(open, 1);

    await t.runAsync(() => hold.setOn(false));
    await settle();
    expect(open, 0);

    ring.liveSessionForTest = null;
    ring.debugLiveReading('ring', null);
    app.dispose();
    await t.runAsync(LocalDb.close);
  });

  testWidgets('the switch says when the ring is left to the night', (t) async {
    SharedPreferences.setMockInitialValues({});
    await t.runAsync(Prefs.reload);
    await t.pumpWidget(MaterialApp(
      theme: buildTheme(Brightness.light),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: const Scaffold(body: OuraDayHeartRateRow()),
    ));
    await t.pump();
    expect(find.text('All-day heart rate'), findsOneWidget);
    expect(find.textContaining('Paused from'), findsOneWidget);
    expect(OuraDayHold.instance.on, isFalse);
    await t.runAsync(() async {
      await t.tap(find.text('All-day heart rate'));
      await Future<void>.delayed(const Duration(milliseconds: 80));
    });
    await t.pump();
    expect(OuraDayHold.instance.on, isTrue);
    await t.runAsync(LocalDb.close);
  });

  testWidgets('the switch holds the largest text on a small phone', (t) async {
    SharedPreferences.setMockInitialValues({});
    t.view.physicalSize = const Size(320, 640);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    for (final locale in AppLocalizations.supportedLocales) {
      await t.pumpWidget(MaterialApp(
        theme: buildTheme(Brightness.light),
        locale: locale,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        builder: (c, child) => MediaQuery(
            data: MediaQuery.of(c)
                .copyWith(textScaler: const TextScaler.linear(3.1)),
            child: child!),
        home: const Scaffold(
            body: SingleChildScrollView(child: OuraDayHeartRateRow())),
      ));
      await t.pump();
      expect(t.takeException(), isNull, reason: '$locale');
    }
    await t.runAsync(LocalDb.close);
  });
}
