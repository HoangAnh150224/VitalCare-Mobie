import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../api/api.dart';
import 'band_link.dart';
import 'band_protocol.dart';

/// Uploads what the band stored to the patient's record, one averaged reading
/// per cycle, then lets the band delete it.
Future<BandSyncSummary> syncBand(
  BandLink link,
  String deviceCode, {
  void Function()? onUpload,
}) async {
  // The cycle's own sync may be running: wait for it instead of failing the user's.
  while (link.syncing) {
    await Future<void>.delayed(const Duration(milliseconds: 500));
  }
  return link.sync(
    (readings, pendingRecords) {
      onUpload?.call();
      return Api.instance.devices.uploadReadings(
        deviceCode,
        readings,
        pendingOnDevice: pendingRecords,
        battery: link.status.value?.battery,
      );
    },
    cycleMinutes: BandWatch.cycleMinutes,
    rules: BandWatch.thresholds,
  );
}

/// Keeps the band connected for as long as the app is open, whatever screen
/// is showing, syncs it once every cycle, and sends an abnormal live reading
/// to the server at once instead of waiting for the next sync.
// ponytail: lives only while the app is open; a foreground service (Android) is the upgrade for
// watching with the app closed.
abstract final class BandWatch {
  /// The band in use; null until [connect] succeeds. Replaced on reconnect.
  static final link = ValueNotifier<BandLink?>(null);

  /// What the patient is told while the band reads abnormal; null when fine.
  static final alert = ValueNotifier<String?>(null);

  static const _retryEvery = Duration(seconds: 15);

  /// Minutes between two syncs, and the span one kept reading stands for; the doctor's
  /// setting, taken when the band is connected and read again at every sync.
  static int cycleMinutes = 10;

  /// The server's alert rules for the wearer: a stored record breaking one is uploaded as it is.
  static List<AlertThreshold> thresholds = const [];

  static StreamSubscription<LiveSample>? _samples;
  static Timer? _retry;
  static Timer? _cycle;
  static bool _reconnecting = false;

  /// Connects to [deviceCode], worn by the patient since [assignedAt]. A calibration on the band
  /// that this phone did not make for that assignment is reset first (KAN-173).
  static Future<BandLink> connect(
    String deviceCode, {
    DateTime? assignedAt,
    int cycleMinutes = 10,
    List<AlertThreshold> thresholds = const [],
  }) async {
    await stop();
    BandWatch.cycleMinutes = cycleMinutes < 1 ? 1 : cycleMinutes;
    BandWatch.thresholds = thresholds;
    final band = await BandLink.connect(deviceCode);
    final status = band.status.value;
    try {
      if (status != null &&
          mustResetCalibration(
            status,
            await Calibrations.saved(deviceCode),
            assignedAt,
          )) {
        await band.resetTemperature();
      }
    } catch (_) {
      await band.disconnect();
      rethrow;
    }
    _attach(band);
    return band;
  }

  static Future<void> stop() async {
    _retry?.cancel();
    _retry = null;
    await _detach();
    alert.value = null;
  }

  static void _attach(BandLink band) {
    // A reconnect racing a Connect press must not leave the first one's listeners running.
    _samples?.cancel();
    final detector = LiveAlertDetector();
    _samples = band.live.listen((sample) {
      final reading = detector.check(
        sample,
        band.deviceCode,
        DateTime.now(),
        thresholds,
      );
      if (!detector.abnormal) alert.value = null;
      if (reading != null) _send(band, reading, detector);
    });
    band.connected.addListener(_onConnection);
    link.value = band;
    _everyCycle(band);
  }

  static void _everyCycle(BandLink band) {
    _cycle?.cancel();
    _cycle = Timer.periodic(
      Duration(minutes: cycleMinutes),
      (_) => _syncCycle(band),
    );
  }

  /// One cycle's sync, then the doctor's settings again: a cycle changed at the clinic is taken
  /// up here, not at the next launch.
  static Future<void> _syncCycle(BandLink band) async {
    if (band.syncing || !band.connected.value) return;
    var uploaded = false;
    try {
      await syncBand(band, band.deviceCode, onUpload: () => uploaded = true);
    } catch (_) {
      // Nothing is lost: the band keeps what was not acknowledged, and the next cycle tries again.
    }
    try {
      // Nothing to upload (the band is off the wrist) is still a sign of life for the server.
      if (!uploaded) {
        await Api.instance.devices.uploadReadings(
          band.deviceCode,
          const [],
          battery: band.status.value?.battery,
        );
      }
      final mine = (await Api.instance.devices.list())
          .where((d) => d.deviceCode.toUpperCase() == band.deviceCode)
          .firstOrNull;
      if (mine == null || link.value != band) return;
      thresholds = mine.thresholds;
      final minutes = mine.cycleMinutes < 1 ? 1 : mine.cycleMinutes;
      if (minutes != cycleMinutes) {
        cycleMinutes = minutes;
        _everyCycle(band);
      }
    } catch (_) {
      // No network: the settings in hand stay until the next cycle.
    }
  }

  static Future<void> _detach() async {
    final band = link.value;
    link.value = null;
    band?.connected.removeListener(_onConnection);
    _cycle?.cancel();
    _cycle = null;
    await _samples?.cancel();
    _samples = null;
    await band?.disconnect();
  }

  static Future<void> _send(
    BandLink band,
    DeviceReading reading,
    LiveAlertDetector detector,
  ) async {
    alert.value =
        '${detector.texts.join(', ')}. '
        'Đang báo cho phòng khám và người chăm sóc.';
    try {
      await Api.instance.devices.uploadReadings(band.deviceCode, [
        reading,
      ], battery: band.status.value?.battery);
    } catch (_) {
      // No network: sent again within the detector's retry while it stays abnormal.
      detector.failed(DateTime.now());
    }
  }

  static void _onConnection() {
    if (link.value?.connected.value == false) {
      _retry ??= Timer.periodic(_retryEvery, (_) => _reconnect());
    }
  }

  // ponytail: a browser only lets a page pick a Bluetooth device on a click, so on the web this
  // keeps failing quietly until the user presses Connect again; phones reconnect by themselves.
  static Future<void> _reconnect() async {
    final code = link.value?.deviceCode;
    if (_reconnecting || code == null) return;
    _reconnecting = true;
    try {
      final band = await BandLink.connect(code);
      _retry?.cancel();
      _retry = null;
      await _detach();
      _attach(band);
    } catch (_) {
      // Still out of reach: the timer tries again.
    } finally {
      _reconnecting = false;
    }
  }
}

/// The calibrations this phone made, one per band: the [calibrationTag] of the assignment it was
/// made for. Kept on the phone only, so a new phone or a reinstall calibrates again.
abstract final class Calibrations {
  static String _key(String deviceCode) =>
      'band_calibration_${deviceCode.toUpperCase()}';

  static Future<String?> saved(String deviceCode) async =>
      (await SharedPreferences.getInstance()).getString(_key(deviceCode));

  static Future<void> save(String deviceCode, DateTime? assignedAt) async =>
      (await SharedPreferences.getInstance()).setString(
        _key(deviceCode),
        calibrationTag(assignedAt),
      );

  static Future<void> forget(String deviceCode) async =>
      (await SharedPreferences.getInstance()).remove(_key(deviceCode));
}
