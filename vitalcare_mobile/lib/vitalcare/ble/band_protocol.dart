import 'dart:typed_data';

import '../api/models.dart';

/// The VitalCare band's BLE protocol (v2): packet layouts, commands, the
/// segment CSV and CRC-32. Pure Dart so it can be unit tested; the radio side
/// lives in `band_link.dart`.

const bandServiceUuid = '06b40001-765e-4d79-a126-f95ef3affd61';
const bandLiveUuid = '06b40002-765e-4d79-a126-f95ef3affd61';
const bandControlUuid = '06b40003-765e-4d79-a126-f95ef3affd61';
const bandSyncUuid = '06b40004-765e-4d79-a126-f95ef3affd61';
const bandStatusUuid = '06b40005-765e-4d79-a126-f95ef3affd61';

/// Bits of the `flags` byte of a live sample and of a stored record.
abstract final class BandFlag {
  static const timeInvalid = 0x01;
  static const tempInvalid = 0x02;
  static const bioInvalid = 0x04;
  static const loose = 0x08;

  /// The band is in a CRITICAL alarm (its NEWS2-based score, confirmed over time); in a stored
  /// record, it was at some point of the window. The one alert rule the app follows.
  static const alert = 0x10;
  static const spo2Invalid = 0x20;
  static const tempUnstable = 0x40;
  static const tempUncalibrated = 0x80;
}

const _noTemperature = -32768;

double? _temperature(int x100) => x100 == _noTemperature ? null : x100 / 100;

ByteData _bytes(List<int> value) =>
    ByteData.sublistView(Uint8List.fromList(value));

/// One reading the band sends every second (`live`, 16 bytes).
class LiveSample {
  LiveSample.fromBytes(List<int> value) : this._(_bytes(value));

  LiveSample._(ByteData b)
    : epochUtc = b.getUint32(0, Endian.little),
      skinTemperature = _temperature(b.getInt16(4, Endian.little)),
      heartRate = b.getUint16(6, Endian.little),
      spo2 = b.getUint8(8),
      confidence = b.getUint8(9),
      fingerStatus = b.getUint8(10),
      flags = b.getUint8(11),
      seq = b.getUint16(12, Endian.little),
      bodyTemperature = _temperature(b.getInt16(14, Endian.little));

  final int epochUtc;
  final double? skinTemperature;
  final int heartRate;
  final int spo2;
  final int confidence;

  /// 3 = a finger is on the sensor.
  final int fingerStatus;
  final int flags;
  final int seq;
  final double? bodyTemperature;

  bool get hasFinger => fingerStatus == 3;
  bool get heartRateValid => flags & BandFlag.bioInvalid == 0 && heartRate > 0;
  bool get spo2Valid => flags & BandFlag.spo2Invalid == 0 && spo2 > 0;
  bool get skinTemperatureValid =>
      flags & BandFlag.tempInvalid == 0 && skinTemperature != null;

  /// The settled body temperature, calibrated or not.
  bool get bodyTemperatureValid =>
      flags & BandFlag.tempUnstable == 0 && bodyTemperature != null;

  /// A body temperature the band predicts while it is still settling to the
  /// wrist (from about a minute after it is put on). Shown as provisional and
  /// uploaded like a settled one, so a quick 30 s – 1 min measurement still
  /// records a body temperature.
  bool get bodyTemperatureProvisional =>
      flags & BandFlag.tempUnstable != 0 && bodyTemperature != null;

  /// Settled but from a band not yet calibrated: saved like any settled one,
  /// and flagged on screen.
  bool get bodyTemperatureUncalibrated =>
      flags & BandFlag.tempUncalibrated != 0;
}

/// The band's state (`status`, 19 bytes).
class BandStatus {
  BandStatus.fromBytes(List<int> value) : this._(_bytes(value));

  BandStatus._(ByteData b)
    : version = b.getUint8(0),
      flags = b.getUint8(1),
      battery = b.getUint8(2) == 0xFF ? null : b.getUint8(2),
      epochUtc = b.getUint32(3, Endian.little),
      tzMinutes = b.getInt16(7, Endian.little),
      pendingSegments = b.getUint16(9, Endian.little),
      pendingBytes = b.getUint32(11, Endian.little),
      fsFreeBytes = b.getUint32(15, Endian.little);

  static const rtcValid = 0x01;
  static const sensorReady = 0x02;
  static const syncing = 0x04;
  static const logOverflow = 0x08;
  static const tempCalibrated = 0x10;

  final int version;
  final int flags;

  /// The protocol this app reads; a band on another one would be read wrong.
  static const supportedVersion = 2;

  static const incompatibleMessage =
      'Firmware thiết bị chưa tương thích với ứng dụng. '
      'Liên hệ phòng khám để cập nhật thiết bị; số đo chưa được ghi hay gửi.';

  static const overflowMessage =
      'Bộ nhớ thiết bị đã đầy, dữ liệu cũ nhất đã bị ghi đè. Hãy đồng bộ dữ liệu ngay.';

  /// The band speaks [supportedVersion]; anything else is refused at connect.
  bool get compatible => version == supportedVersion;

  /// The band's log filled up and its oldest records were overwritten; clears once all is synced.
  bool get logOverflowed => flags & logOverflow != 0;

  /// The band's body temperature offset was calibrated, not the default.
  bool get temperatureCalibrated => flags & tempCalibrated != 0;

  /// Percent; null when the band cannot read it.
  final int? battery;
  final int epochUtc;
  final int tzMinutes;
  final int pendingSegments;
  final int pendingBytes;
  final int fsFreeBytes;
}

/// What the phone writes to `control`.
abstract final class BandCommand {
  /// Sets the band's clock; [tzMinutes] defaults to the offset of [now].
  static Uint8List setTime(DateTime now, [int? tzMinutes]) =>
      (ByteData(7)
            ..setUint8(0, 0x01)
            ..setUint32(
              1,
              now.toUtc().millisecondsSinceEpoch ~/ 1000,
              Endian.little,
            )
            ..setInt16(
              5,
              tzMinutes ?? now.timeZoneOffset.inMinutes,
              Endian.little,
            ))
          .buffer
          .asUint8List();

  static Uint8List syncStart() => Uint8List.fromList([0x02]);

  static Uint8List syncAck(int segmentId) =>
      (ByteData(3)
            ..setUint8(0, 0x03)
            ..setUint16(1, segmentId, Endian.little))
          .buffer
          .asUint8List();

  static Uint8List syncAbort() => Uint8List.fromList([0x04]);

  /// Calibrates the body temperature to an oral thermometer's [celsius]; the band refuses it
  /// until the reading has settled. (0x05 CLEAR_LOG is for debugging only and stays out.)
  static Uint8List calibrateTemp(double celsius) =>
      (ByteData(3)
            ..setUint8(0, 0x07)
            ..setInt16(1, (celsius * 100).round(), Endian.little))
          .buffer
          .asUint8List();

  /// Puts the body temperature offset back to the default (0x06 with -32768).
  static Uint8List resetTempOffset() =>
      (ByteData(3)
            ..setUint8(0, 0x06)
            ..setInt16(1, _noTemperature, Endian.little))
          .buffer
          .asUint8List();
}

/// Why the band cannot be calibrated now, in Vietnamese; null when it can. The band refuses a
/// calibration until its reading has settled, and does not say so, so the app waits for it.
String? calibrationBlocker(LiveSample? last, {required bool connected}) {
  if (!connected) {
    return 'Thiết bị đo chưa kết nối. Hãy kết nối lại ở màn Đo sức khỏe.';
  }
  if (last == null || !last.hasFinger) {
    return 'Chưa nhận được số đo từ thiết bị. Hãy đeo thiết bị sát cổ tay.';
  }
  if (!last.bodyTemperatureValid || !last.skinTemperatureValid) {
    return 'Thiết bị chưa ổn định nhiệt nên chưa hiệu chuẩn được. '
        'Hãy đeo sát cổ tay ít nhất 15 phút.';
  }
  return null;
}

/// Why [reference] (an oral thermometer's °C) cannot calibrate the band at [last]'s skin
/// temperature, in Vietnamese; null when it can. The band takes offsets of 0–8 °C only.
String? referenceProblem(LiveSample last, double? reference) {
  if (reference == null || reference < 34 || reference > 43) {
    return 'Nhập nhiệt độ đo bằng nhiệt kế, từ 34 đến 43 °C.';
  }
  final skin = last.skinTemperature;
  final offset = skin == null ? null : reference - skin;
  if (offset == null || offset < 0 || offset > 8) {
    return 'Nhiệt độ ${reference.toStringAsFixed(1)} °C chênh quá xa nhiệt độ da '
        '(${skin?.toStringAsFixed(1) ?? '--'} °C). Hãy kiểm tra lại số trên nhiệt kế.';
  }
  return null;
}

/// The band took a calibration to [reference]: its status says calibrated and its settled body
/// temperature now reads [reference] within 0.2 °C.
bool calibrationTook(BandStatus? status, LiveSample sample, double reference) =>
    (status?.temperatureCalibrated ?? false) &&
    sample.bodyTemperatureValid &&
    !sample.bodyTemperatureUncalibrated &&
    (sample.bodyTemperature! - reference).abs() <= 0.2 + 1e-9;

/// What the phone saves for a band it calibrated: the band's assignment, so a calibration made
/// for an earlier patient (or one this phone never made) does not match.
String calibrationTag(DateTime? assignedAt) =>
    assignedAt?.toUtc().toIso8601String() ?? '';

/// The band carries a calibration this phone did not make for its current assignment: it goes
/// back to the default offset before anything is measured or synced.
bool mustResetCalibration(
  BandStatus status,
  String? savedTag,
  DateTime? assignedAt,
) => status.temperatureCalibrated && savedTag != calibrationTag(assignedAt);

/// One notification of `sync`: a 5-byte header and its payload.
class SyncPacket {
  SyncPacket.fromBytes(List<int> value)
    : segmentId = _bytes(value).getUint16(0, Endian.little),
      chunkIndex = _bytes(value).getUint16(2, Endian.little),
      type = value[4],
      payload = value.sublist(5);

  static const data = 0;
  static const segmentEnd = 1;
  static const done = 2;

  final int segmentId;
  final int chunkIndex;
  final int type;
  final List<int> payload;

  /// For [segmentEnd]: the segment's size and CRC-32.
  int get totalBytes => _bytes(payload).getUint32(0, Endian.little);
  int get crc => _bytes(payload).getUint32(4, Endian.little);
}

final _crcTable = List<int>.generate(256, (n) {
  var c = n;
  for (var k = 0; k < 8; k++) {
    c = c & 1 != 0 ? 0xEDB88320 ^ (c >> 1) : c >> 1;
  }
  return c;
});

/// CRC-32 as zlib computes it. Pass the previous result as [prev] to continue
/// over more bytes.
int crc32(List<int> data, [int prev = 0]) {
  var c = prev ^ 0xFFFFFFFF;
  for (final byte in data) {
    c = _crcTable[(c ^ byte) & 0xFF] ^ (c >> 8);
  }
  return c ^ 0xFFFFFFFF;
}

/// The band's [BandFlag.alert] as the server takes a device's verdict, for a live sample and a
/// stored record alike: CRITICAL on each valid measure outside NEWS2's normal band, with that
/// band's edge. When the values are back inside it (a stored window's averages), the first valid
/// measure is named without a threshold (the server says "bất thường"). No flag, no alert: the
/// band alone decides CRITICAL, so the app never says otherwise; WARNING is left to the server.
List<Json> deviceAlerts(
  int flags, {
  int? spo2,
  int? heartRate,
  double? bodyTemperature,
}) {
  if (flags & BandFlag.alert == 0) return const [];
  Json critical(String metric, [String? operator, num? threshold]) => {
    'metric': metric,
    'severity': 'CRITICAL',
    'operator': ?operator,
    'threshold': ?threshold,
  };
  final named = [
    if (spo2 != null && spo2 < 96) critical('SPO2', 'BELOW', 96),
    if (heartRate != null && heartRate > 90)
      critical('HEART_RATE', 'ABOVE', 90),
    if (heartRate != null && heartRate < 51)
      critical('HEART_RATE', 'BELOW', 51),
    if (bodyTemperature != null && bodyTemperature > 38)
      critical('BODY_TEMPERATURE', 'ABOVE', 38),
    if (bodyTemperature != null && bodyTemperature < 36.1)
      critical('BODY_TEMPERATURE', 'BELOW', 36.1),
  ];
  if (named.isNotEmpty) return named;
  final metric = spo2 != null
      ? 'SPO2'
      : heartRate != null
      ? 'HEART_RATE'
      : bodyTemperature != null
      ? 'BODY_TEMPERATURE'
      : null;
  return metric == null ? const [] : [critical(metric)];
}

/// One 10-second average the band stored. Values are null when absent (0).
class BandRecord {
  const BandRecord({
    required this.ts,
    this.skin,
    this.body,
    this.hr,
    this.spo2,
    this.confidence = 0,
    this.flags = 0,
  });

  /// UTC epoch seconds at the end of the window.
  final int ts;
  final double? skin;
  final double? body;
  final int? hr;
  final int? spo2;
  final int confidence;
  final int flags;

  bool get timeValid => flags & BandFlag.timeInvalid == 0;
  bool get heartRateValid => flags & BandFlag.bioInvalid == 0 && hr != null;
  bool get spo2Valid => flags & BandFlag.spo2Invalid == 0 && spo2 != null;
  bool get skinTemperatureValid =>
      flags & BandFlag.tempInvalid == 0 && skin != null;
  bool get bodyTemperatureValid =>
      flags & BandFlag.tempUnstable == 0 && body != null;

  /// Worth an alert: the band flagged it, or it breaks one of the server's [rules] for the
  /// patient. Such a row is kept as it is, never averaged away, so the server raises for it
  /// exactly what it raised when every row was uploaded.
  bool abnormal([List<AlertThreshold> rules = const []]) =>
      bandAlerts.isNotEmpty ||
      rules.any(
        (rule) => rule.breachedBy(switch (rule.metric) {
          'HEART_RATE' => heartRateValid ? hr : null,
          'SPO2' => spo2Valid ? spo2 : null,
          'SKIN_TEMPERATURE' => skinTemperatureValid ? skin : null,
          'BODY_TEMPERATURE' => body,
          _ => null,
        }),
      );

  List<Json> get bandAlerts => deviceAlerts(
    flags,
    spo2: spo2Valid ? spo2 : null,
    heartRate: heartRateValid ? hr : null,
    bodyTemperature: bodyTemperatureValid ? body : null,
  );

  /// The reading to upload, or null when the record cannot be placed in time
  /// or holds no valid value.
  DeviceReading? toReading(String deviceCode) {
    if (!timeValid) return null;
    final reading = DeviceReading(
      clientRecordId: '$deviceCode-$ts',
      measuredAt: DateTime.fromMillisecondsSinceEpoch(ts * 1000, isUtc: true),
      heartRate: heartRateValid ? hr : null,
      spo2: spo2Valid ? spo2!.toDouble() : null,
      skinTemperature: skinTemperatureValid ? skin : null,
      // Settled or still settling, calibrated or not: any body temperature the band gives is
      // sent, so a quick measurement still records one.
      bodyTemperature: body,
      alerts: bandAlerts,
    );
    // ponytail: empty records (band off the wrist) are dropped, not sent as INVALID.
    return reading.heartRate == null &&
            reading.spo2 == null &&
            reading.skinTemperature == null &&
            reading.bodyTemperature == null
        ? null
        : reading;
  }
}

int? _present(int value) => value == 0 ? null : value;

/// Parses a segment: `#v3` rows `ts,t100,tb100,hr,spo2,conf,flags`, or `#v2`
/// rows without `tb100`. Header and malformed lines are skipped.
List<BandRecord> parseBandCsv(String csv) {
  final records = <BandRecord>[];
  for (final raw in csv.split('\n')) {
    final line = raw.trim();
    if (line.isEmpty ||
        line.codeUnitAt(0) < 0x30 ||
        line.codeUnitAt(0) > 0x39) {
      continue;
    }
    final cells = line.split(',').map(int.tryParse).toList();
    if ((cells.length != 7 && cells.length != 6) || cells.contains(null)) {
      continue;
    }
    final v = cells.cast<int>();
    final v3 = v.length == 7;
    final t100 = v[1];
    final tb100 = v3 ? v[2] : 0;
    final rest = v3 ? v.sublist(3) : v.sublist(2);
    records.add(
      BandRecord(
        ts: v[0],
        skin: t100 == 0 ? null : t100 / 100,
        body: tb100 == 0 ? null : tb100 / 100,
        hr: _present(rest[0]),
        spo2: _present(rest[1]),
        confidence: rest[2],
        flags: rest[3],
      ),
    );
  }
  return records;
}

/// What is uploaded for the band's 10-second [rows]: one averaged reading per cycle of
/// [cycleMinutes], each measure averaged over the rows where it is valid, and every row that is
/// [BandRecord.abnormal] by the patient's [rules] as it is. Rows without a valid time or any
/// value are dropped, as [BandRecord.toReading] drops them.
///
/// A cycle starts at the first row and runs [cycleMinutes] from there, not from the clock: the
/// app syncs once a cycle, so what one sync brings up is one cycle and gives one reading.
// ponytail: no state between calls, so a backlog cut by a segment's end gives one short cycle
// there; carry the open cycle over to the next segment if that ever matters.
List<DeviceReading> aggregateRecords(
  List<BandRecord> rows,
  int cycleMinutes,
  String deviceCode, {
  List<AlertThreshold> rules = const [],
}) {
  // One row of slack: two syncs a cycle apart are never exactly a cycle apart.
  final seconds = (cycleMinutes < 1 ? 1 : cycleMinutes) * 60 + 10;
  final readings = <DeviceReading>[];
  final cycles = <List<BandRecord>>[];
  final ordered = [
    for (final row in rows)
      if (row.timeValid) row,
  ]..sort((a, b) => a.ts.compareTo(b.ts));
  for (final row in ordered) {
    if (row.abnormal(rules)) {
      final reading = row.toReading(deviceCode);
      if (reading != null) readings.add(reading);
    } else if (cycles.isEmpty || row.ts - cycles.last.first.ts >= seconds) {
      cycles.add([row]);
    } else {
      cycles.last.add(row);
    }
  }
  double? mean(Iterable<num> values) =>
      values.isEmpty ? null : values.reduce((a, b) => a + b) / values.length;
  double? rounded(double? value, int scale) =>
      value == null ? null : (value * scale).round() / scale;
  for (final cycle in cycles) {
    final heartRate = mean([
      for (final r in cycle)
        if (r.heartRateValid) r.hr!,
    ]);
    final spo2 = mean([
      for (final r in cycle)
        if (r.spo2Valid) r.spo2!,
    ]);
    final skin = mean([
      for (final r in cycle)
        if (r.skinTemperatureValid) r.skin!,
    ]);
    final body = mean([
      for (final r in cycle)
        if (r.body != null) r.body!,
    ]);
    if (heartRate == null && spo2 == null && skin == null && body == null) {
      continue;
    }
    // The last row of the cycle names and dates the reading: a resend gives the same id.
    final ts = cycle.last.ts;
    readings.add(
      DeviceReading(
        clientRecordId: '$deviceCode-$ts',
        measuredAt: DateTime.fromMillisecondsSinceEpoch(ts * 1000, isUtc: true),
        heartRate: heartRate?.round(),
        spo2: rounded(spo2, 10),
        skinTemperature: rounded(skin, 100),
        bodyTemperature: rounded(body, 100),
      ),
    );
  }
  return readings;
}

/// When a live sample the band flagged [BandFlag.alert] is sent up at once: at the first one (the
/// band has already confirmed it), then every [repeat] for as long as the flag stays.
class LiveAlertDetector {
  static const repeat = Duration(seconds: 5);

  DateTime? _sentAt;

  /// True while the last sample was flagged.
  bool abnormal = false;

  static List<Json> alertsOf(LiveSample s) => deviceAlerts(
    s.flags,
    spo2: s.spo2Valid ? s.spo2 : null,
    heartRate: s.heartRateValid ? s.heartRate : null,
    bodyTemperature: s.bodyTemperatureValid ? s.bodyTemperature : null,
  );

  /// The reading to send for [sample], or null when there is nothing to send now.
  DeviceReading? check(LiveSample sample, String deviceCode, DateTime now) {
    final alerts = alertsOf(sample);
    abnormal = alerts.isNotEmpty;
    if (!abnormal) {
      _sentAt = null;
      return null;
    }
    final sentAt = _sentAt;
    if (sentAt != null && now.difference(sentAt) < repeat) return null;
    _sentAt = now;
    return DeviceReading(
      clientRecordId: '$deviceCode-live-${now.millisecondsSinceEpoch ~/ 1000}',
      measuredAt: now,
      heartRate: sample.heartRateValid ? sample.heartRate : null,
      spo2: sample.spo2Valid ? sample.spo2.toDouble() : null,
      skinTemperature: sample.skinTemperatureValid
          ? sample.skinTemperature
          : null,
      bodyTemperature: sample.bodyTemperatureValid
          ? sample.bodyTemperature
          : null,
      alerts: alerts,
    );
  }
}

/// "SpO₂ dưới 96%", or "SpO₂ bất thường" when the band gave no threshold: an alert in words.
String alertText(Json alert) {
  final (name, unit) = switch (alert['metric']) {
    'SPO2' => ('SpO₂', '%'),
    'HEART_RATE' => ('Nhịp tim', ' lần/phút'),
    _ => ('Thân nhiệt', '°C'),
  };
  final threshold = alert['threshold'];
  return threshold == null
      ? '$name bất thường'
      : '$name ${alert['operator'] == 'BELOW' ? 'dưới' : 'trên'} $threshold$unit';
}
