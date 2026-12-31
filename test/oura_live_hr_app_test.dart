// The live heart rate card with a ring and no band: it asks the ring only while
// it is on screen, says what is going on, and stores nothing.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openstrap_edge/ble/adapters/host.dart' show HrsReading;
import 'package:openstrap_edge/ble/oura_link.dart';
import 'package:openstrap_edge/data/db.dart';
import 'package:openstrap_edge/state/app_state.dart';
import 'package:openstrap_edge/sync/paired_device.dart' show PairedDevice;
import 'package:openstrap_edge/ui2/ui2.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

const _id = 'ring-under-test';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  testWidgets('from opening the card to closing it', (t) async {
    SharedPreferences.setMockInitialValues({});
    final ring = OuraLink.instance;
    var open = 0;
    ring.liveRetry = const Duration(milliseconds: 10);
    ring.liveSessionForTest = (until) async {
      open++;
      await until;
      open--;
    };
    late AppState app;
    await t.runAsync(() async {
      await LocalDb.close();
      LocalDb.dbName = 'oura_live_hr_app_test.db';
      await databaseFactory.deleteDatabase(
          p.join(await databaseFactory.getDatabasesPath(), LocalDb.dbName));
      app = AppState.forTesting();
      await LocalDb.upsertDevice(
          id: _id, adapterId: 'oura', remoteId: 'remote', label: 'Ring');
      await app.refreshSensors();
    });
    Future<void> settle() async {
      await t.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 40)));
      await t.pump();
    }

    await t.pumpWidget(ChangeNotifierProvider<AppState>.value(
      value: app,
      child: MaterialApp(
        theme: buildTheme(Brightness.light),
        home: const Scaffold(body: SingleChildScrollView(child: LiveHrCard())),
      ),
    ));
    await settle();
    expect(app.ringIsLiveSource, isTrue);
    expect(open, 0, reason: 'nothing owns the live view yet');
    expect(find.textContaining('Connecting to your ring'), findsOneWidget);
    expect(find.textContaining('No band is paired'), findsNothing);

    // Waiting for a sync is not connecting, and the card says which.
    ring.debugSyncing(true);
    await t.pump();
    expect(find.textContaining('Syncing the ring'), findsOneWidget);
    ring.debugSyncing(false);
    await t.pump();
    expect(find.textContaining('Connecting to your ring'), findsOneWidget);

    app.retainLiveHrView();
    await settle();
    expect(open, 1);

    ring.debugLiveReading(_id, const HrsReading());
    await t.pump();
    expect(find.textContaining('No beat in the last'), findsOneWidget);

    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    ring.debugLiveReading(_id, HrsReading(bpm: 61, atSec: now));
    await t.pump();
    expect(find.text('61'), findsOneWidget);
    expect(app.liveHr, 61);

    // A band paired meanwhile is the live source, not the ring.
    app.paired = PairedDevice('r1', 's1', generation: 'gen4');
    app.notifyListeners();
    await settle();
    expect(open, 0);
    app.paired = null;
    app.notifyListeners();
    await settle();
    expect(open, 1);

    app.releaseLiveHrView();
    ring.debugLiveReading(_id, null);
    await settle();
    expect(open, 0);
    expect(app.liveHr, isNull);

    await t.runAsync(() async {
      final db = await LocalDb.instance;
      for (final table in ['decoded_onehz', 'decoded_rr']) {
        expect(await db.query(table), isEmpty, reason: table);
      }
    });
    await t.pumpWidget(const SizedBox());
    app.dispose();
    ring.liveSessionForTest = null;
    ring.liveRetry = const Duration(seconds: 3);
    await t.runAsync(LocalDb.close);
  });
}
