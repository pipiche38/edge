// What an Oura that sends no hypnogram still says about a day: when its wearer
// was in bed, how fast they breathed, and what they did per minute. Driven
// through a real sync of the emulated ring, then read back as a day is served.

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:openstrap_edge/ble/adapters/oura.dart' show kOuraMotionKey;
import 'package:openstrap_edge/ble/oura_link.dart';
import 'package:openstrap_edge/compute/inputs/canonical.dart';
import 'package:openstrap_edge/compute/inputs/oura_inputs.dart';
import 'package:openstrap_edge/data/db.dart';
import 'package:openstrap_protocol/openstrap_protocol.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'support/fake_oura_ring.dart';

const _id = 'oura-bed-met';
const _key = [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16];
const _date = '2026-10-03';

int _sec(int day, int h, [int m = 0]) =>
    DateTime(2026, 10, day, h, m).millisecondsSinceEpoch ~/ 1000;

List<int> _event(int tag, int ds, List<int> body) =>
    [tag, body.length + 4, ..._u32(ds), ...body];
List<int> _u32(int v) => [for (var i = 0; i < 4; i++) (v >> (8 * i)) & 0xff];

final int _t0 = _sec(2, 20);
int _ds(int sec) => 1000 + (sec - _t0) * 10;

void _weight(double? kg) => SharedPreferences.setMockInitialValues({
      'local_profile_json': jsonEncode({'weight_kg': ?kg}),
    });

Future<void> _sync(List<(int sec, int tag, List<int> body)> events) async {
  final ring = FakeOuraRing(key: _key, installedKey: _key)
    ..add(_event(kOuraEvtTimeSync, 1000, _u32(_t0)));
  for (final (sec, tag, body) in [...events]
    ..sort((a, b) => a.$1.compareTo(b.$1))) {
    ring.add(_event(tag, _ds(sec), body));
  }
  await OuraLink.instance
      .ingestForTest(_id, _key, ring.reply, nowSeconds: () => _sec(5, 0));
}

/// A heart rate every five minutes over `[from, to)`.
List<(int, int, List<int>)> _hr(int from, int to) => [
      for (var t = from; t < to; t += 300) (t, kOuraEvtHrv, [55, 40]),
    ];

/// Ten-minute activity records over `[from, to)`, each minute at [met].
List<(int, int, List<int>)> _met(int from, int to, double met) => [
      for (var t = from + 600; t <= to; t += 600)
        (t, kOuraEvtActivityInfo, [0, ...List.filled(10, (met * 10).round())]),
    ];

(int, int, List<int>) _bed(int from, int to, {int? stampedAt}) =>
    (stampedAt ?? to, kOuraEvtBedtime, [..._u32(_ds(from)), ..._u32(_ds(to))]);

void main() {
  setUp(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    await LocalDb.close();
    LocalDb.dbName = 'oura_bed_and_met_test.db';
    final dir = await databaseFactory.getDatabasesPath();
    await databaseFactory.deleteDatabase(p.join(dir, LocalDb.dbName));
    await LocalDb.upsertDevice(
        id: _id,
        adapterId: kOuraFamily,
        remoteId: 'AA:BB:CC:00:00:08',
        label: 'oura');
    _weight(70);
  });
  tearDownAll(LocalDb.close);

  final from = _sec(2, 12), to = _sec(3, 14);

  test('the bed window bounds a night with no hypnogram, last statement wins',
      () async {
    await _sync([
      ..._hr(_sec(2, 23), _sec(3, 7)),
      _bed(_sec(2, 23), _sec(3, 3)),
      _bed(_sec(2, 23), _sec(3, 7)),
    ]);
    final night = (await ouraNight(_id, from, to))!;
    expect(night.epochs.single.startSec, _sec(2, 23));
    expect(night.epochs.single.endSec, _sec(3, 7));
  });

  test('a window the ring was not worn through, or under an hour, is no night',
      () async {
    await _sync([
      ..._hr(_sec(2, 23), _sec(3, 1)), // two of eight hours
      _bed(_sec(2, 23), _sec(3, 7)),
      ..._hr(_sec(3, 9), _sec(3, 10)),
      _bed(_sec(3, 9), _sec(3, 9, 40)),
    ]);
    expect(await ouraBedWindow(_id, from, to), isNull);
  });

  test('a window ending after the record that reports it is a misread',
      () async {
    await _sync([
      ..._hr(_sec(2, 23), _sec(3, 7)),
      _bed(_sec(2, 23), _sec(3, 7), stampedAt: _sec(3, 6)),
    ]);
    expect(await LocalDb.ringBedWindows(_id, from, to), isEmpty);
  });

  test('breathing is stored as the mean of a batch, unreadable ones left out',
      () async {
    List<int> period(int breath8) => [130, 0, 0, 0, breath8, 0, 0, 1, 0, 0];
    await _sync([
      (_sec(3, 1), kOuraEvtSleepPeriodInfo, period(14 * 8)),
      (_sec(3, 1, 1), kOuraEvtSleepPeriodInfo, period(16 * 8)),
      (_sec(3, 1, 2), kOuraEvtSleepPeriodInfo, period(0)),
    ]);
    final rows = [
      for (final o in await LocalDb.observationsForDay(_date))
        if (o['vendor_key'] == 'respiration_avg') o['value'],
    ];
    expect(rows, [15.0]);
  });

  group('active calories', () {
    test('are what each minute has above 1.5 MET, at the wearer\'s weight',
        () async {
      await _sync([
        ..._met(_sec(3, 0), _sec(3, 10), 1.0),
        ..._met(_sec(3, 10), _sec(3, 11), 3.5),
        ..._met(_sec(3, 11), _sec(4, 0), 1.0),
      ]);
      // 60 min x 2 MET x 0.0175 x 70 kg.
      expect(await ouraActiveKcal(_id, _date), closeTo(147, 0.01));
    });

    test('a record across midnight gives each day its own minutes', () async {
      await _sync([
        ..._met(_sec(2, 23, 55), _sec(4, 0, 5), 2.5),
      ]);
      final covered = [
        for (final o in await LocalDb.observationsForDay(_date))
          if (o['vendor_key'] == 'met_covered_min') o['value'] as num,
      ];
      expect(covered.reduce((a, b) => a + b), 1440);
    });

    test('a record read again a few seconds off counts once', () async {
      final day = _met(_sec(3, 0), _sec(4, 0), 2.5);
      await _sync(day);
      final once = await ouraActiveKcal(_id, _date);
      await _sync([for (final (t, tag, body) in day) (t + 4, tag, body)]);
      expect(await ouraActiveKcal(_id, _date), once);
    });

    test('are absent under half a day of records, or without a weight',
        () async {
      await _sync(_met(_sec(3, 0), _sec(3, 11), 2.5));
      expect(await ouraActiveKcal(_id, _date), isNull);
      await _sync(_met(_sec(3, 11), _sec(4, 0), 2.5));
      expect(await ouraActiveKcal(_id, _date), isNotNull);
      _weight(null);
      expect(await ouraActiveKcal(_id, _date), isNull);
    });
  });

  group('movement', () {
    List<(int, int, List<int>)> motion(int from, int to, int seconds) => [
          for (var t = from; t < to; t += 30)
            (t, kOuraEvtMotion, [0x60 | seconds, 1, 2, 3]),
        ];

    test('is the time the ring counted motion in, and absent with none',
        () async {
      expect(await ouraMotionMin(_id, _date), isNull);
      await _sync([
        ...motion(_sec(3, 10), _sec(3, 11), 29),
        ...motion(_sec(3, 15), _sec(3, 15, 30), 10),
      ]);
      // 120 records of 29 s and 60 of 10 s.
      expect(await ouraMotionMin(_id, _date), closeTo(68, 0.01));
      final rows = [
        for (final o in await LocalDb.observationsForDay(_date))
          if (o['vendor_key'] == kOuraMotionKey) o,
      ];
      expect(rows.length, lessThan(25));
    });

    test('read again, a few seconds off or not, counts once', () async {
      final day = motion(_sec(3, 9, 2), _sec(3, 12), 20);
      await _sync(day);
      final once = await ouraMotionMin(_id, _date);
      await _sync(day);
      expect(await ouraMotionMin(_id, _date), once);
      await _sync([for (final (t, tag, body) in day) (t + 4, tag, body)]);
      expect(await ouraMotionMin(_id, _date), closeTo(once!, once * 0.02));
    });

    test('has no line of its own among the scores or on the timeline',
        () async {
      await _sync(motion(_sec(3, 10), _sec(3, 11), 29));
      expect(await deviceOwnScores(_id, _date), isEmpty);
      expect(
          await timelineObservations(await LocalDb.observationsForDay(_date)),
          isEmpty);
    });
  });
}
