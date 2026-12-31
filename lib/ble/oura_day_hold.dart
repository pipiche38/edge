// Daytime heart rate from an Oura ring: when it may be held in the mode that
// measures all the time.
//
// Left alone, the ring takes a daytime reading only now and then. Held in its
// live mode it measures without a break and keeps the beats in its own history,
// so nothing here stores a live reading: the next sync brings them.
//
// The same mode at NIGHT costs the night. A ring held in it does not run its
// sleep measurements, so the hold ends well before the wearer's usual bedtime
// and starts again after they are usually up. If the app dies in between, the
// ring drops out of the mode by itself some 20 s after the last request.
//
// Off by default: it costs the ring's battery.

import 'package:flutter/foundation.dart';

import '../compute/onehz_pipeline.dart' show kSleepClockAnchorSec;
import '../data/db.dart';
import '../state/prefs.dart';
import 'adapters/_registry.dart' show kOura;

/// Seconds of the local day the ring is left alone in: [from] in the evening,
/// [to] in the morning.
typedef OuraNightBand = ({int from, int to});

/// Until enough nights are known: early and late enough for most people.
const OuraNightBand kOuraNightBandDefault = (from: 20 * 3600, to: 11 * 3600);

/// The fewest nights [ouraNightBand] learns from.
const int kOuraNightBandMinNights = 5;

/// Under this the ring's battery is kept for the night.
const int kOuraDayHoldMinBatteryPct = 20;

/// The band around the recent nights' [onsets] and [mids] (`sleep_onset_sec`
/// and `midsleep_sec`, signed seconds from 04:00, one of each a night): from an
/// hour before an early bedtime to half an hour after a late waking, early and
/// late being the quartiles, so one odd night does not move it.
OuraNightBand ouraNightBand(List<double> onsets, List<double> mids) {
  final n = onsets.length;
  if (n < kOuraNightBandMinNights || mids.length != n) {
    return kOuraNightBandDefault;
  }
  final beds = [...onsets]..sort();
  final wakes = [for (var i = 0; i < n; i++) 2 * mids[i] - onsets[i]]..sort();
  int clock(double fromAnchor) =>
      (fromAnchor.round() + kSleepClockAnchorSec) % 86400;
  final from = beds[n ~/ 4] - 3600, to = wakes[(n * 3) ~/ 4] + 1800;
  // Nights all over the clock leave no day to hold.
  if (to <= from || to - from > 20 * 3600) return kOuraNightBandDefault;
  return (from: clock(from), to: clock(to));
}

/// Whether [secOfDay] is inside [band], which may cross midnight.
bool inOuraNightBand(OuraNightBand band, int secOfDay) => band.from <= band.to
    ? secOfDay >= band.from && secOfDay < band.to
    : secOfDay >= band.from || secOfDay < band.to;

class OuraDayHold extends ChangeNotifier {
  OuraDayHold._();
  static final OuraDayHold instance = OuraDayHold._();

  static const String prefKey = 'oura_day_heart_rate';

  bool get on => Prefs.getBool(prefKey, false);

  Future<bool> setOn(bool value) async {
    final ok = await Prefs.setBoolAcked(prefKey, value);
    if (value) await refresh();
    notifyListeners();
    return ok;
  }

  OuraNightBand get band => _band;
  OuraNightBand _band = kOuraNightBandDefault;
  int? _batteryPct;
  DateTime? _readAt;

  @visibleForTesting
  DateTime Function() clock = DateTime.now;

  /// Re-read the usual nights and the ring's battery. A failed read keeps what
  /// is known.
  Future<void> refresh() async {
    _readAt = clock();
    try {
      // Imported nights too: a bedtime is a bedtime.
      final onsets = await LocalDb.trailingSeriesValues('sleep_onset_sec', 14,
          measuredOnly: false);
      final mids = await LocalDb.trailingSeriesValues('midsleep_sec', 14,
          measuredOnly: false);
      _band = ouraNightBand(onsets, mids);
      _batteryPct = null;
      for (final r in await LocalDb.deviceRows()) {
        if (r['adapter_id'] == kOura.id) {
          _batteryPct = (r['battery_pct'] as num?)?.round();
        }
      }
      notifyListeners();
    } catch (e) {
      debugPrint('[oura] usual nights not read: $e');
    }
  }

  /// Whether the ring may be held right now. Asked again and again while it
  /// is, so the evening ends a hold nobody touches.
  bool allowed() {
    if (!on) return false;
    final now = clock();
    final read = _readAt;
    if (read == null) {
      refresh();
      return false; // not before the usual nights are known
    }
    if (now.difference(read).abs() > const Duration(hours: 1)) refresh();
    final battery = _batteryPct;
    if (battery != null && battery < kOuraDayHoldMinBatteryPct) return false;
    return !inOuraNightBand(
        _band, now.hour * 3600 + now.minute * 60 + now.second);
  }
}
