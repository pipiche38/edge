// The switch that takes the day's active calories from the ring's own record.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openstrap_edge/compute/inputs/oura_inputs.dart';
import 'package:openstrap_edge/data/db.dart';
import 'package:openstrap_edge/l10n/app_localizations.dart';
import 'package:openstrap_edge/state/prefs.dart';
import 'package:openstrap_edge/ui2/profile/wearable_numbers.dart';
import 'package:openstrap_edge/ui2/ui2.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

Widget _app({Locale? locale, double scale = 1}) => MaterialApp(
      theme: buildTheme(Brightness.light),
      locale: locale,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      builder: (c, child) => MediaQuery(
          data: MediaQuery.of(c).copyWith(textScaler: TextScaler.linear(scale)),
          child: child!),
      home: const Scaffold(
          body: SingleChildScrollView(child: OuraRingCaloriesRow())),
    );

void main() {
  setUpAll(() async {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    await LocalDb.close();
    LocalDb.dbName = 'oura_ring_calories_row_test.db';
  });
  tearDownAll(LocalDb.close);

  testWidgets('is off until tapped, and says it is experimental', (t) async {
    SharedPreferences.setMockInitialValues({});
    await t.runAsync(Prefs.reload);
    await t.pumpWidget(_app());
    expect(find.textContaining('Experimental.'), findsOneWidget);
    expect(Prefs.getBool(kOuraRingCaloriesPref, false), isFalse);
    await t.runAsync(() async {
      await t.tap(find.text('Calories from the ring'));
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
    await t.pump();
    expect(Prefs.getBool(kOuraRingCaloriesPref, false), isTrue);
  });

  testWidgets('holds the largest text on a small phone', (t) async {
    SharedPreferences.setMockInitialValues({});
    await t.runAsync(Prefs.reload);
    t.view.physicalSize = const Size(320, 640);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    for (final locale in AppLocalizations.supportedLocales) {
      await t.pumpWidget(_app(locale: locale, scale: 3.1));
      await t.pump();
      expect(t.takeException(), isNull, reason: '$locale');
    }
  });
}
