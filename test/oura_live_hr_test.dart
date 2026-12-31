// The ring's live heart rate: only while asked for, never stored, and the ring
// is left in the mode it was found in.

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:openstrap_edge/ble/adapters/_registry.dart';
import 'package:openstrap_edge/ble/adapters/adapter.dart';
import 'package:openstrap_edge/ble/adapters/oura.dart';
import 'package:openstrap_edge/ble/oura_link.dart';
import 'package:openstrap_protocol/openstrap_protocol.dart';

// Made up: no ring's key, challenge or beats.
final _key = List<int>.generate(16, (i) => i);
final _nonce = <int>[0x2f, 0x10, 0x2c, ...List<int>.generate(15, (i) => i)];

List<int> _beat(int ms, {int validity = 1}) => <int>[
      0x2f, 0x0f, 0x28, 0x02, 1, 2, 0, 0, //
      ms & 0xff, validity << 4 | ms >> 8, 0, 0, 0, 0, 0, 0, 0,
    ];

class _Ring {
  final link = ReplayBandLink();
  final until = Completer<void>();
  final lost = Completer<void>();
  final log = <String>[];
  final bpm = <int>[];
  var started = false;
  late final Future<void> done;

  /// [mode] is what the ring answers; null and it says nothing.
  _Ring({int? mode = kOuraDaytimeHrAutomatic, Duration? keepAlive}) {
    link.onWrite = (_, v) {
      void say(List<int> f) => link.feed(kOuraNotifyChar, f, atSec: 0);
      if (v[0] != 0x2f) return;
      if (v[2] == 0x2b) say(_nonce);
      if (v[2] == 0x2d) say(const [0x2f, 0x02, 0x2e, 0x00]);
      if (v[2] == 0x20 && mode != null) {
        say([0x2f, 0x06, 0x21, 0x02, mode, 1, 2, 0]);
      }
    };
    done = OuraAdapter(
      key: _key,
      startCursorDs: 0,
      replyTimeout: const Duration(milliseconds: 50),
    ).live(
      link,
      until: until.future,
      lost: lost.future,
      log: log.add,
      onBpm: bpm.add,
      onStarted: () => started = true,
      keepAlive: keepAlive ?? const Duration(seconds: 15),
    );
  }

  void beat(int ms, {int validity = 1}) =>
      link.feed(kOuraNotifyChar, _beat(ms, validity: validity), atSec: 0);
  List<List<int>> get writes => [for (final w in link.writes) w.$2];
}

Future<void> _settle([int ms = 20]) =>
    Future<void>.delayed(Duration(milliseconds: ms));

void main() {
  final live = ouraCmdSetDaytimeHrMode(kOuraDaytimeHrLive);

  test('beats come through, and the ring goes back to its own mode', () async {
    final r = _Ring();
    await _settle();
    expect(r.started, isTrue);
    r.beat(1000);
    await _settle();
    expect(r.bpm, [60]);
    r.until.complete();
    await r.done;
    expect(r.writes.sublist(r.writes.length - 2), [
      ouraCmdSubscribeDaytimeHr(false),
      ouraCmdSetDaytimeHrMode(kOuraDaytimeHrAutomatic),
    ]);
  });

  test('a ring whose daytime heart rate was off is left off, and one found '
      'live is left on automatic', () async {
    for (final (was, back) in [
      (kOuraDaytimeHrOff, kOuraDaytimeHrOff),
      (kOuraDaytimeHrLive, kOuraDaytimeHrAutomatic),
    ]) {
      final r = _Ring(mode: was);
      await _settle();
      r.until.complete();
      await r.done;
      expect(r.writes.last, ouraCmdSetDaytimeHrMode(back));
    }
  });

  test('a ring that does not say its mode is never switched', () async {
    final r = _Ring(mode: null);
    await r.done;
    expect(r.started, isFalse);
    expect(r.writes.where((w) => w[2] == 0x22 || w[2] == 0x26), isEmpty);
  });

  test('a beat the ring does not vouch for is not shown, and one odd beat '
      'does not move the number', () async {
    final r = _Ring();
    await _settle();
    r.beat(400, validity: 2);
    for (final ms in [1000, 1000, 500, 1000]) {
      r.beat(ms);
    }
    await _settle();
    expect(r.bpm, hasLength(4));
    expect(r.bpm.last, 60);
    r.until.complete();
    await r.done;
  });

  test('it is asked for again while watched, and not once more after',
      () async {
    final r = _Ring(keepAlive: const Duration(milliseconds: 30));
    await _settle(120);
    r.until.complete();
    await r.done;
    final asked = r.writes.where((w) => w.join() == live.join()).length;
    expect(asked, greaterThan(1));
    await _settle(80);
    expect(r.writes.where((w) => w.join() == live.join()), hasLength(asked));
  });

  test('a link that drops without a word ends it at once, and nothing is '
      'written to it', () async {
    final r = _Ring();
    await _settle();
    r.beat(1000);
    r.beat(400, validity: 2);
    await _settle();
    final before = r.writes.length;
    r.lost.complete();
    await r.done.timeout(const Duration(seconds: 1));
    expect(r.writes, hasLength(before));
    expect(r.log.last, contains('2 live messages, 1 valid beats'));
    expect(r.log.last, contains('the link was lost'));

    final ended = _Ring();
    await _settle();
    ended.until.complete();
    await ended.done;
    ended.lost.complete(); // our own disconnect, afterwards
    await _settle();
    expect(ended.log.last, contains('mode back to 1'));
  });

  test('a lost link ends it', () async {
    final r = _Ring();
    await _settle();
    await r.link.close();
    await r.done.timeout(const Duration(seconds: 2));
  });

  group('the link', () {
    final ring = OuraLink.instance;
    setUp(() => ring.liveRetry = const Duration(milliseconds: 10));
    tearDown(() async {
      ring.wantLive(false);
      await _settle(40);
      ring.liveSessionForTest = null;
      ring.liveRetry = const Duration(seconds: 3);
    });

    test('is up while wanted, reopens after a drop, and stops', () async {
      var opened = 0;
      var open = 0;
      ring.liveSessionForTest = (until) async {
        opened++;
        if (opened == 1) return; // dropped at once
        open++;
        await until;
        open--;
      };
      ring.wantLive(true);
      await _settle(60);
      expect((opened, open), (2, 1));
      ring.wantLive(false);
      await _settle(40);
      expect((opened, open), (2, 0));
    });

    test('a sync ends it first, and it comes back after', () async {
      final events = <String>[];
      ring.liveSessionForTest = (until) async {
        events.add('live');
        await until;
        await _settle(); // putting the ring back takes a moment
        events.add('ended');
      };
      ring.wantLive(true);
      await _settle();
      // Nothing is paired here, so the sync itself has nothing to do.
      await ring.sync().then((_) => events.add('synced'), onError: (Object _) {
        events.add('synced');
      });
      await _settle(60);
      expect(events, ['live', 'ended', 'synced', 'live']);
    });
  });
}
