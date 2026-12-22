import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:vitalcare_mobile/vitalcare/ble/band_link.dart';
import 'package:vitalcare_mobile/vitalcare/ble/band_protocol.dart';
import 'package:vitalcare_mobile/vitalcare/api/models.dart';

List<int> hex(String s) => [
  for (var i = 0; i < s.length; i += 2)
    int.parse(s.substring(i, i + 2), radix: 16),
];

String toHex(List<int> b) =>
    b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();

void main() {
  test('live sample', () {
    final s = LiveSample.fromBytes(hex('78563412440e4e00625f03040201380e'));
    expect(s.epochUtc, 0x12345678);
    expect(s.skinTemperature, 36.52);
    expect(s.heartRate, 78);
    expect(s.spo2, 98);
    expect(s.confidence, 95);
    expect(s.fingerStatus, 3);
    expect(s.flags, 0x04);
    expect(s.seq, 0x0102);
    expect(s.bodyTemperature, 36.40);
    expect(s.heartRateValid, isFalse);
    expect(s.bodyTemperatureValid, isTrue);
  });

  test('live sample: provisional body temperature', () {
    List<int> sample(int flags, {bool body = true}) => [
      ...List.filled(11, 0),
      flags,
      0,
      0,
      ...(body ? [0x38, 0x0e] : [0x00, 0x80]),
    ];
    // Settling (TEMP_UNSTABLE) with a predicted number: shown, not settled.
    final settling = LiveSample.fromBytes(sample(0x40 | 0x80));
    expect(settling.bodyTemperature, 36.40);
    expect(settling.bodyTemperatureProvisional, isTrue);
    expect(settling.bodyTemperatureValid, isFalse);
    // Under a minute on the wrist: no number yet.
    final early = LiveSample.fromBytes(sample(0x40, body: false));
    expect(early.bodyTemperatureProvisional, isFalse);
    expect(early.bodyTemperatureValid, isFalse);
    // Settled.
    final settled = LiveSample.fromBytes(sample(0x80));
    expect(settled.bodyTemperatureProvisional, isFalse);
    expect(settled.bodyTemperatureValid, isTrue);
  });

  test('pending records estimate', () {
    // 600 rows in 20 400 bytes: 34 bytes a row.
    expect(pendingRecordsAfter(40800, 20400, 600), 1200);
    expect(pendingRecordsAfter(0, 20400, 600), 0);
    expect(pendingRecordsAfter(null, 20400, 600), isNull);
    expect(pendingRecordsAfter(40800, 0, 0), isNull);
  });

  test('provisional and uncalibrated temperatures are uploaded', () {
    // Settling (TEMP_UNSTABLE): the provisional body temperature is sent, so a quick
    // measurement still records one.
    final settling = parseBandCsv(
      '1761550000,3300,3550,70,97,90,${0x40 | 0x80}',
    ).single.toReading('X')!;
    expect(settling.bodyTemperature, 35.5);
    expect(settling.skinTemperature, 33.0);
    // Settled but uncalibrated (TEMP_UNCALIBRATED only): uploaded as usual.
    final uncalibrated = parseBandCsv(
      '1761550005,3300,3550,70,97,90,${0x80}',
    ).single.toReading('X')!;
    expect(uncalibrated.bodyTemperature, 35.5);
    // Under a minute on the wrist the band has no body temperature yet (tb100 = 0).
    final early = parseBandCsv(
      '1761550010,3300,0,70,97,90,${0x40 | 0x80}',
    ).single.toReading('X')!;
    expect(early.bodyTemperature, isNull);
  });

  test('live sample with invalid temperatures', () {
    final s = LiveSample.fromBytes([
      0,
      0,
      0,
      0,
      0x00,
      0x80,
      ...List.filled(8, 0),
      0x00,
      0x80,
    ]);
    expect(s.skinTemperature, isNull);
    expect(s.bodyTemperature, isNull);
  });

  test('status', () {
    final s = BandStatus.fromBytes([
      0x02, 0x05, 0x57, 0x00, 0x00, 0x00, 0x65, 0xA4, 0x01, 0x03, //
      0x00, 0x40, 0x9C, 0x00, 0x00, 0x40, 0x42, 0x0F, 0x00,
    ]);
    expect(s.version, 2);
    expect(s.flags, 0x05);
    expect(s.battery, 87);
    expect(s.epochUtc, 0x65000000);
    expect(s.tzMinutes, 420);
    expect(s.pendingSegments, 3);
    expect(s.pendingBytes, 40000);
    expect(s.fsFreeBytes, 1000000);
  });

  test('sync packets', () {
    final data = SyncPacket.fromBytes([0x07, 0x00, 0x02, 0x01, 0x00]);
    expect(data.segmentId, 7);
    expect(data.chunkIndex, 0x0102);
    expect(data.type, SyncPacket.data);

    final end = SyncPacket.fromBytes([
      0x07, 0x00, 0x03, 0x00, 0x01, 0x10, 0x27, 0x00, 0x00, //
      0x26, 0x39, 0xF4, 0xCB,
    ]);
    expect(end.segmentId, 7);
    expect(end.chunkIndex, 3);
    expect(end.type, SyncPacket.segmentEnd);
    expect(end.totalBytes, 10000);
    expect(end.crc, 0xCBF43926);
  });

  test('commands', () {
    final at = DateTime.fromMillisecondsSinceEpoch(
      0x12345678 * 1000,
      isUtc: true,
    );
    expect(toHex(BandCommand.setTime(at, -300)), '0178563412d4fe');
    expect(toHex(BandCommand.syncAck(0x012A)), '032a01');
    expect(toHex(BandCommand.syncStart()), '02');
    expect(toHex(BandCommand.syncAbort()), '04');
  });

  test('crc32', () {
    final bytes = ascii.encode('123456789');
    expect(crc32(bytes), 0xCBF43926);
    expect(crc32(bytes.sublist(4), crc32(bytes.sublist(0, 4))), 0xCBF43926);
  });

  test('csv v3', () {
    final records = parseBandCsv(
      '#v3\nts,t100,tb100,hr,spo2,conf,flags\n'
      '1761550000,3417,3637,62,98,95,128\n'
      '1761550010,3416,3636,64,0,92,160\n'
      '1761550020,3360,0,0,0,0,228\n',
    );
    expect(records, hasLength(3));
    expect(records[0].ts, 1761550000);
    expect(records[0].skin, 34.17);
    expect(records[0].body, 36.37);
    expect(records[0].hr, 62);
    expect(records[0].spo2, 98);
    expect(records[0].confidence, 95);
    expect(records[1].spo2Valid, isFalse);
    expect(records[2].body, isNull);
  });

  test('csv v2', () {
    final records = parseBandCsv(
      '#v2\r\nts,t100,hr,spo2,conf,flags\r\n1761550000,3417,62,98,95,0\r\n',
    );
    expect(records.single.skin, 34.17);
    expect(records.single.body, isNull);
    expect(records.single.hr, 62);
    expect(records.single.spo2, 98);
    expect(records.single.flags, 0);
  });

  test('record to reading', () {
    final ok = const BandRecord(
      ts: 1761550000,
      skin: 34.17,
      body: 36.37,
      hr: 62,
      spo2: 98,
      confidence: 95,
      flags: 0x80,
    ).toReading('VITALCARE-AB12')!;
    expect(ok.clientRecordId, 'VITALCARE-AB12-1761550000');
    expect(ok.measuredAt, DateTime.utc(2025, 10, 27, 7, 26, 40));
    expect(ok.measuredAt.isUtc, isTrue);
    expect(ok.heartRate, 62);
    expect(ok.spo2, 98);
    expect(ok.skinTemperature, 34.17);
    expect(ok.bodyTemperature, 36.37);
    expect(ok.toJson()['bodyTemperature'], 36.37);

    final noBio = parseBandCsv(
      '1761550010,3416,0,64,0,92,${0x04 | 0x20 | 0x40}',
    ).single.toReading('X')!;
    expect(noBio.heartRate, isNull);
    expect(noBio.spo2, isNull);
    expect(noBio.bodyTemperature, isNull);
    expect(noBio.skinTemperature, 34.16);

    expect(
      const BandRecord(ts: 5, skin: 34, hr: 60, flags: 0x01).toReading('X'),
      isNull,
    );
    expect(
      parseBandCsv(
        '1761550020,3360,0,0,0,0,${0x02 | 0x04 | 0x20 | 0x40 | 0x08}',
      ).single.toReading('X'),
      isNull,
    );
  });
  group('live alerts', () {
    LiveSample sample({
      int hr = 70,
      int spo2 = 98,
      int conf = 95,
      int flags = 0,
      int body = 3650,
    }) => LiveSample.fromBytes([
      0, 0, 0, 0, 0x48, 0x0d, hr & 0xff, hr >> 8, spo2, conf, 3, flags, 1, 0, //
      body & 0xff, (body >> 8) & 0xff,
    ]);
    const clinic = [
      AlertThreshold('HEART_RATE', true, 50),
      AlertThreshold('HEART_RATE', false, 120),
      AlertThreshold('SPO2', true, 94),
      AlertThreshold('BODY_TEMPERATURE', false, 38.5),
    ];
    final t0 = DateTime.utc(2026, 12, 22);

    /// The seconds at which [s] is sent, fed once a second for [seconds].
    List<int> sends(
      LiveSample s, {
      int seconds = 30,
      List<AlertThreshold> rules = clinic,
    }) {
      final detector = LiveAlertDetector();
      return [
        for (var i = 0; i < seconds; i++)
          if (detector.check(s, 'VC-1', t0.add(Duration(seconds: i)), rules) !=
              null)
            i,
      ];
    }

    test('each measure breaking a rule for 5 s in a row goes up at once', () {
      expect(sends(sample(hr: 45)), [4], reason: 'slow heart');
      expect(sends(sample(hr: 130)), [4], reason: 'fast heart');
      expect(sends(sample(spo2: 92)), [4], reason: 'low SpO₂');
      expect(sends(sample(body: 3900)), [4], reason: 'high body temperature');
      expect(sends(sample()), isEmpty, reason: 'all normal');
    });

    test(
      'what goes up carries every measure and only the band verdict as alerts',
      () {
        final detector = LiveAlertDetector();
        DeviceReading? sent;
        for (var i = 0; i < 5; i++) {
          sent = detector.check(sample(body: 3900), 'VC-1', t0, clinic);
        }
        expect(sent!.bodyTemperature, 39.0);
        expect(sent.heartRate, 70);
        expect(
          sent.alerts,
          isEmpty,
          reason: 'the server weighs its rules itself',
        );
        expect(detector.texts, ['Thân nhiệt trên 38.5°C']);
      },
    );

    test('a patient rule replaces the clinic one: SpO₂ under 85 %', () {
      const own = [AlertThreshold('SPO2', true, 85)];
      expect(sends(sample(spo2: 88), rules: own), isEmpty);
      expect(sends(sample(spo2: 84), rules: own), [4]);
    });

    test(
      'with no rules from the server, SpO₂ under 90 and a heart rate over 120',
      () {
        expect(sends(sample(spo2: 91), rules: const []), isEmpty);
        expect(sends(sample(spo2: 89), rules: const []), [4]);
        expect(sends(sample(hr: 121), rules: const []), [4]);
        expect(sends(sample(hr: 45), rules: const []), isEmpty);
      },
    );

    test(
      'a settling body temperature and a low-confidence heart rate or SpO₂ raise nothing',
      () {
        expect(
          sends(sample(body: 3900, flags: BandFlag.tempUnstable)),
          isEmpty,
        );
        expect(sends(sample(spo2: 85, conf: 79)), isEmpty);
        expect(sends(sample(hr: 140, conf: 50)), isEmpty);
      },
    );

    test(
      '10 minutes abnormal send at most 11 readings; another measure joining goes at once',
      () {
        expect(
          sends(sample(spo2: 92), seconds: 600).length,
          lessThanOrEqualTo(11),
        );
        final detector = LiveAlertDetector();
        final sent = <int>[];
        for (var i = 0; i < 40; i++) {
          final s = i < 20 ? sample(spo2: 92) : sample(spo2: 92, hr: 130);
          if (detector.check(s, 'VC-1', t0.add(Duration(seconds: i)), clinic) !=
              null) {
            sent.add(i);
          }
        }
        expect(sent, [
          4,
          24,
        ], reason: 'heart rate confirmed 5 s after it joined');
      },
    );

    test('a failed send is retried within 15 seconds', () {
      final detector = LiveAlertDetector();
      final sent = <int>[];
      for (var i = 0; i < 40; i++) {
        final now = t0.add(Duration(seconds: i));
        if (detector.check(sample(spo2: 92), 'VC-1', now, clinic) != null) {
          sent.add(i);
          if (i == 4) detector.failed(now);
        }
      }
      expect(sent, [4, 19]);
    });

    test('the band flag still goes up at once as CRITICAL, worded', () {
      final detector = LiveAlertDetector();
      final sent = detector.check(
        sample(spo2: 85, hr: 135, flags: 0x10),
        'VC-1',
        t0,
        clinic,
      )!;
      expect(sent.toJson()['alerts'], [
        {
          'metric': 'SPO2',
          'severity': 'CRITICAL',
          'operator': 'BELOW',
          'threshold': 96,
        },
        {
          'metric': 'HEART_RATE',
          'severity': 'CRITICAL',
          'operator': 'ABOVE',
          'threshold': 90,
        },
      ]);
      expect(detector.texts.first, 'SpO₂ dưới 96%');
      final latched = LiveAlertDetector().check(
        sample(flags: 0x10),
        'VC-1',
        t0,
      )!;
      expect(alertText(latched.alerts.single), 'SpO₂ bất thường');
      // A normal reading carries no alerts key at all.
      expect(
        DeviceReading(
          clientRecordId: 'a',
          measuredAt: t0,
        ).toJson().containsKey('alerts'),
        isFalse,
      );
    });
  });

  test('calibrateTemp encodes 0x07 and the reference x100, little-endian', () {
    expect(toHex(BandCommand.calibrateTemp(36.40)), '07380e');
    expect(toHex(BandCommand.calibrateTemp(37.05)), '07790e');
    expect(BandCommand.calibrateTemp(36.4), hasLength(3));
  });

  test(
    'only a protocol 2 status is compatible; 0x08 says the log overflowed',
    () {
      BandStatus status(int version, int flags) =>
          BandStatus.fromBytes([version, flags, 80, ...List.filled(16, 0)]);
      expect(status(2, 0x01).compatible, isTrue);
      expect(status(1, 0x01).compatible, isFalse);
      expect(status(3, 0x01).compatible, isFalse);
      expect(status(2, 0x01 | 0x08).logOverflowed, isTrue);
      expect(status(2, 0x01 | 0x10).logOverflowed, isFalse);
      expect(BandStatus.incompatibleMessage, contains('chưa tương thích'));
    },
  );

  test('the status says calibrated by its 0x10 flag', () {
    BandStatus status(int flags) =>
        BandStatus.fromBytes([2, flags, 80, ...List.filled(16, 0)]);
    expect(status(0x01 | 0x10).temperatureCalibrated, isTrue);
    expect(status(0x01).temperatureCalibrated, isFalse);
  });

  test('resetTempOffset sends 0x06 with -32768', () {
    expect(toHex(BandCommand.resetTempOffset()), '060080');
  });

  // skin 33.60 °C, body 35.80 °C unless given, finger on; flags as given.
  LiveSample warm(int flags, {int body = 0x0dfc}) => LiveSample.fromBytes([
    0, 0, 0, 0, 0x20, 0x0d, 70, 0, 98, 95, 3, flags, 1, 0, //
    body & 0xff, body >> 8,
  ]);
  BandStatus status(int flags) =>
      BandStatus.fromBytes([2, flags, 80, ...List.filled(16, 0)]);

  test(
    'calibrating waits for a connected, settled band and a plausible reference',
    () {
      expect(calibrationBlocker(warm(0x80), connected: true), isNull);
      expect(
        calibrationBlocker(warm(0x80), connected: false),
        contains('chưa kết nối'),
      );
      expect(
        calibrationBlocker(null, connected: true),
        contains('Chưa nhận được'),
      );
      expect(
        calibrationBlocker(warm(0x80 | 0x40), connected: true),
        contains('chưa ổn định nhiệt'),
      );
      expect(referenceProblem(warm(0x80), 36.4), isNull);
      expect(referenceProblem(warm(0x80), null), contains('từ 34 đến 43'));
      expect(referenceProblem(warm(0x80), 33.9), contains('từ 34 đến 43'));
      expect(referenceProblem(warm(0x80), 43.1), contains('từ 34 đến 43'));
      expect(
        referenceProblem(warm(0x80), 41.7),
        contains('chênh quá xa'),
        reason: 'offset 8.1 °C',
      );
      expect(
        referenceProblem(warm(0x80), 41.6),
        isNull,
        reason: 'offset 8.0 °C',
      );
    },
  );

  test(
    'a calibration took only when calibrated and reading the reference within 0.2 °C',
    () {
      // body 36.30 °C = 0x0e2e, calibrated (no 0x80).
      final after = warm(0, body: 0x0e2e);
      expect(calibrationTook(status(0x11), after, 36.4), isTrue);
      expect(calibrationTook(status(0x11), after, 36.5), isTrue);
      expect(calibrationTook(status(0x11), after, 36.6), isFalse);
      expect(
        calibrationTook(status(0x01), after, 36.4),
        isFalse,
        reason: 'status not calibrated',
      );
      expect(
        calibrationTook(status(0x11), warm(0x80, body: 0x0e2e), 36.4),
        isFalse,
      );
      expect(
        calibrationTook(status(0x11), warm(0x40, body: 0x0e2e), 36.4),
        isFalse,
      );
    },
  );

  test(
    'a calibration not made on this phone for this assignment is reset at connect',
    () {
      final assigned = DateTime.utc(2026, 12, 1, 8);
      final tag = calibrationTag(assigned);
      expect(
        mustResetCalibration(status(0x11), tag, assigned),
        isFalse,
        reason: 'ours',
      );
      expect(
        mustResetCalibration(status(0x11), null, assigned),
        isTrue,
        reason: 'never here',
      );
      expect(
        mustResetCalibration(status(0x11), tag, DateTime.utc(2026, 12, 20)),
        isTrue,
        reason: 'handed to someone else since',
      );
      expect(
        mustResetCalibration(status(0x01), null, assigned),
        isFalse,
        reason: 'default already',
      );
      expect(calibrationTag(DateTime.parse('2026-12-01T15:00:00+07:00')), tag);
    },
  );

  group('aggregateRecords', () {
    const start = 1761559200;
    // Row i ends 10 s after row i - 1; the first one at [start].
    BandRecord row(
      int i, {
      int hr = 70,
      int spo2 = 97,
      int conf = 95,
      int flags = 0,
      double skin = 33.0,
    }) => BandRecord(
      ts: start + i * 10,
      skin: skin,
      body: 36.5,
      hr: hr,
      spo2: spo2,
      confidence: conf,
      flags: flags,
    );

    test(
      'a cycle of rows becomes one reading, averaged, named after its last row',
      () {
        final rows = [
          for (var i = 0; i < 60; i++) row(i, hr: i.isEven ? 70 : 80),
        ];
        final readings = aggregateRecords(rows, 10, 'VITALCARE-AB12');
        expect(readings, hasLength(1));
        expect(readings.single.heartRate, 75);
        expect(readings.single.spo2, 97);
        expect(readings.single.skinTemperature, 33.0);
        expect(readings.single.bodyTemperature, 36.5);
        expect(readings.single.clientRecordId, 'VITALCARE-AB12-${start + 590}');
        expect(
          readings.single.measuredAt,
          DateTime.fromMillisecondsSinceEpoch(
            (start + 590) * 1000,
            isUtc: true,
          ),
        );
        // The same rows again give the same id: the server takes a resend as a duplicate.
        expect(
          aggregateRecords(
            rows.reversed.toList(),
            10,
            'VITALCARE-AB12',
          ).single.clientRecordId,
          readings.single.clientRecordId,
        );
      },
    );

    test(
      'a cycle runs from the first row, not from the clock: one sync, one reading',
      () {
        // 61 rows: a sync a second late brings one row more than the cycle holds.
        expect(
          aggregateRecords([for (var i = 0; i < 61; i++) row(i)], 10, 'B'),
          hasLength(1),
        );
        // A backlog of 20 minutes: two cycles.
        expect(
          aggregateRecords([for (var i = 0; i < 120; i++) row(i)], 10, 'B'),
          hasLength(2),
        );
        expect(
          aggregateRecords([for (var i = 0; i < 120; i++) row(i)], 30, 'B'),
          hasLength(1),
        );
        expect(
          aggregateRecords([for (var i = 0; i < 6; i++) row(i)], 1, 'B'),
          hasLength(1),
        );
        expect(
          aggregateRecords([for (var i = 0; i < 14; i++) row(i)], 1, 'B'),
          hasLength(2),
        );
      },
    );

    test(
      'a row the band flagged ALERT goes up as it is, with a CRITICAL alert dated when measured',
      () {
        final flagged = parseBandCsv(
          '1761550000,3417,0,135,88,95,${0x10}',
        ).single;
        final reading = flagged.toReading('B')!;
        expect(reading.clientRecordId, 'B-1761550000');
        expect(reading.measuredAt, DateTime.utc(2025, 10, 27, 7, 26, 40));
        expect(reading.toJson()['alerts'], [
          {
            'metric': 'SPO2',
            'severity': 'CRITICAL',
            'operator': 'BELOW',
            'threshold': 96,
          },
          {
            'metric': 'HEART_RATE',
            'severity': 'CRITICAL',
            'operator': 'ABOVE',
            'threshold': 90,
          },
        ]);
        // Averages back in the normal band: the measure is still named, without a threshold.
        expect(
          parseBandCsv('1761550000,3417,0,70,98,95,${0x10}').single.bandAlerts,
          [
            {'metric': 'SPO2', 'severity': 'CRITICAL'},
          ],
        );
        final readings = aggregateRecords([row(0), flagged, row(2)], 10, 'B');
        expect(readings.where((r) => r.alerts.isNotEmpty).single.spo2, 88);
      },
    );

    test('a row without the ALERT flag carries no alert', () {
      final plain = parseBandCsv('1761550000,3417,0,135,88,95,0').single;
      expect(plain.bandAlerts, isEmpty);
      expect(plain.toReading('B')!.toJson().containsKey('alerts'), isFalse);
      expect(
        aggregateRecords(
          [row(0), row(1), row(2)],
          10,
          'B',
        ).every((r) => r.alerts.isEmpty),
        isTrue,
      );
    });

    test('an abnormal row is sent as it is and stays out of the average', () {
      final rows = [row(0), row(1, spo2: 85, hr: 130, flags: 0x10), row(2)];
      final readings = aggregateRecords(rows, 10, 'B');
      expect(readings, hasLength(2));
      final abnormal = readings.firstWhere((r) => r.spo2 == 85);
      expect(abnormal.heartRate, 130);
      expect(abnormal.clientRecordId, 'B-${start + 10}');
      final average = readings.firstWhere((r) => r.spo2 != 85);
      expect(average.spo2, 97);
      expect(average.heartRate, 70);
    });

    test(
      'a row breaking one of the server rules is kept, whatever the app thresholds say',
      () {
        const rules = [
          AlertThreshold('HEART_RATE', true, 50),
          AlertThreshold('SPO2', true, 94),
          AlertThreshold('SKIN_TEMPERATURE', false, 37.5),
        ];
        final rows = [
          row(0),
          row(
            1,
            hr: 45,
          ), // slow heart: not abnormal by the fallback rules, a rule to the server
          row(2, spo2: 92, conf: 40), // too unsure to raise anything: averaged
          row(3, skin: 38.0),
          row(4, hr: 45, flags: BandFlag.bioInvalid), // not a heart rate at all
          row(5),
        ];
        // Without the rules everything is averaged away: that is what must not happen.
        expect(aggregateRecords(rows, 10, 'B'), hasLength(1));
        final readings = aggregateRecords(rows, 10, 'B', rules: rules);
        expect(readings, hasLength(3));
        expect(readings.where((r) => r.heartRate == 45), hasLength(1));
        expect(readings.where((r) => r.skinTemperature == 38.0), hasLength(1));
        final average = readings.firstWhere(
          (r) => r.clientRecordId == 'B-${start + 50}',
        );
        expect(average.heartRate, 70);
        expect(average.spo2, 95.8);
      },
    );

    test('at most one abnormal row a minute for each measure, the gravest', () {
      const rules = [
        AlertThreshold('SPO2', true, 94),
        AlertThreshold('HEART_RATE', false, 120),
      ];
      // start is on a minute: rows 0-5 are its first minute, 6-11 the next.
      final rows = [
        row(0, spo2: 93),
        row(1, spo2: 88),
        row(2, spo2: 91, hr: 130),
        row(3, spo2: 90),
        row(6, spo2: 92),
        row(7, spo2: 92),
        row(8),
      ];
      final readings = aggregateRecords(rows, 10, 'B', rules: rules);
      final kept = readings
          .where((r) => r.clientRecordId != 'B-${start + 80}')
          .toList();
      expect(
        [for (final r in kept) r.clientRecordId],
        [
          'B-${start + 10}', // SpO₂ 88, the lowest of the first minute
          'B-${start + 20}', // the only fast heart rate of the first minute
          'B-${start + 60}', // SpO₂ 92, the first of two equal ones in the next
        ],
      );
      final average = readings.last;
      expect(average.clientRecordId, 'B-${start + 80}');
      expect(
        average.spo2,
        93,
        reason: 'the rows not kept are averaged: 93, 90, 92, 97',
      );
    });

    test(
      'a settling body temperature is not abnormal in a stored row either',
      () {
        const rules = [AlertThreshold('BODY_TEMPERATURE', false, 38.5)];
        final hot = BandRecord(
          ts: start,
          skin: 33,
          body: 39.2,
          hr: 70,
          spo2: 97,
          confidence: 95,
        );
        expect(hot.abnormal(rules), isTrue);
        final settling = BandRecord(
          ts: start,
          skin: 33,
          body: 39.2,
          hr: 70,
          spo2: 97,
          confidence: 95,
          flags: BandFlag.tempUnstable,
        );
        expect(settling.abnormal(rules), isFalse);
      },
    );

    test(
      'a low-confidence low value is not abnormal to the app alone: it is averaged',
      () {
        final readings = aggregateRecords(
          [row(0), row(1, spo2: 85, conf: 40)],
          10,
          'B',
        );
        expect(readings.single.spo2, 91);
      },
    );

    test('a measure is averaged only over the rows where it is valid', () {
      final rows = [
        row(0, hr: 60),
        row(1, hr: 200, flags: BandFlag.bioInvalid),
      ];
      final reading = aggregateRecords(rows, 10, 'B').single;
      expect(reading.heartRate, 60);
      expect(reading.spo2, 97);
    });

    test('rows without a valid time or any value are dropped', () {
      final rows = [
        row(0, flags: BandFlag.timeInvalid),
        const BandRecord(ts: start + 10),
      ];
      expect(aggregateRecords(rows, 10, 'B'), isEmpty);
    });
  });
}
