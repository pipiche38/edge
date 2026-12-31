// What an Oura ring measures by itself, asked from the ring and switched on it.
// Nothing here is stored: the ring keeps its own setting, and the page shows
// only what the ring answered.

import 'dart:async' show unawaited;

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:openstrap_protocol/openstrap_protocol.dart';

import '../../ble/oura_link.dart';
import '../../l10n/app_localizations.dart';
import '../ui2.dart';
import 'profile.dart';

class OuraFeaturesScreen extends StatefulWidget {
  const OuraFeaturesScreen({super.key});

  @override
  State<OuraFeaturesScreen> createState() => _OuraFeaturesScreenState();
}

class _OuraFeaturesScreenState extends State<OuraFeaturesScreen> {
  Map<int, OuraFeatureStatus>? _known;
  bool _busy = true;

  /// The feature the ring did not take the last change of.
  int? _refused;

  @override
  void initState() {
    super.initState();
    unawaited(_ask());
  }

  Future<void> _ask({({int feature, bool on})? set}) async {
    setState(() {
      _busy = true;
      _refused = null;
    });
    final got = await OuraLink.instance.features(set: set);
    if (!mounted) return;
    setState(() {
      _busy = false;
      _known = got;
      final now = set == null ? null : got?[set.feature];
      if (now != null && (now.mode != kOuraFeatureOff) != set!.on) {
        _refused = set.feature;
      }
    });
  }

  Future<void> _flip(int feature, String name, bool on) async {
    final l = AppLocalizations.of(context)!;
    final ok = await showDialog<bool>(
      context: context,
      animationStyle: sheetMotion(context),
      builder: (dc) => AlertDialog(
        scrollable: true,
        title: Text(name),
        content: Text(on ? l.ouraFeaturesAskOn : l.ouraFeaturesAskOff),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dc, false),
            child: Text(l.actionCancel),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dc, true),
            child: Text(on ? l.ouraFeaturesTurnOn : l.ouraFeaturesTurnOff),
          ),
        ],
      ),
    );
    if (ok == true && mounted) await _ask(set: (feature: feature, on: on));
  }

  @override
  Widget build(BuildContext c) {
    final p = P.of(c);
    final l = AppLocalizations.of(c)!;
    final known = _known;
    Widget row(int id, IconData icon, String name, String sub) {
      final mode = known?[id]?.mode;
      final on = mode == null ? null : mode != kOuraFeatureOff;
      return SetRow(icon, C.teal, name,
          sub: _refused == id
              ? l.ouraFeaturesRefused
              : known != null && mode == null
                  ? l.ouraFeaturesNoAnswer
                  : sub,
          toggle: on,
          chevron: false,
          onTap: _busy || on == null
              ? null
              : () => unawaited(_flip(id, name, !on)));
    }

    return Scaffold(
      backgroundColor: p.bg,
      body: SafeArea(
        child: Column(children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: S.x4),
            child: NavBar(l.ouraFeaturesTitle),
          ),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(S.x4, 0, S.x4, S.x10),
              children: [
                if (_busy)
                  StatusCard(l.ouraFeaturesAsking, l.ouraFeaturesAskingWhy,
                      leading: const SizedBox.square(
                          dimension: 20,
                          child: CircularProgressIndicator(strokeWidth: 2)))
                else if (known == null)
                  StatusCard(
                      l.ouraFeaturesUnreachable, l.ouraFeaturesUnreachableWhy,
                      fix: l.homeTryAgain, onFix: () => unawaited(_ask())),
                if (known != null) ...[
                  if (_busy) const SizedBox(height: S.x5),
                  Surface(
                    pad: const EdgeInsets.symmetric(horizontal: S.x4),
                    child: Column(children: [
                      row(kOuraFeatureSpo2, LucideIcons.droplet,
                          l.ouraFeatureSpo2, l.ouraFeatureSpo2Sub),
                      Divider(color: p.line, height: 1),
                      row(kOuraFeatureExerciseHr, LucideIcons.heartPulse,
                          l.ouraFeatureExerciseHr, l.ouraFeatureStoredSub),
                      Divider(color: p.line, height: 1),
                      row(kOuraFeatureRealSteps, LucideIcons.footprints,
                          l.ouraFeatureMovement, l.ouraFeatureMovementSub),
                      Divider(color: p.line, height: 1),
                      row(kOuraFeatureRawPpg, LucideIcons.activity,
                          l.ouraFeatureRawPpg, l.ouraFeatureStoredSub),
                    ]),
                  ),
                ],
              ],
            ),
          ),
        ]),
      ),
    );
  }
}
