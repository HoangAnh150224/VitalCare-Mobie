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
  test(
    'an abnormal live reading goes up after 5 in a row, then every 5 seconds',
    () {
      LiveSample sample(int spo2, int hr) => LiveSample.fromBytes([
        0, 0, 0, 0, 0x44, 0x0e, hr, 0, spo2, 99, 3, 0, 1, 0, 0, 0x80, //
      ]);
      final detector = LiveAlertDetector();
      final t0 = DateTime.utc(2026, 11, 18);
      DeviceReading? at(int second, int spo2, [int hr = 70]) => detector.check(
        sample(spo2, hr),
        'VC-1',
        t0.add(Duration(seconds: second)),
      );

      for (var i = 0; i < 4; i++) {
        expect(at(i, 85), isNull);
      }
      final sent = at(4, 85, 128)!;
      expect(sent.spo2, 85);
      expect(sent.toJson()['alerts'], [
        {
          'metric': 'SPO2',
          'severity': 'CRITICAL',
          'operator': 'BELOW',
          'threshold': 90,
        },
        {
          'metric': 'HEART_RATE',
          'severity': 'WARNING',
          'operator': 'ABOVE',
          'threshold': 120,
        },
      ]);
      expect(at(7, 85), isNull, reason: 'not again within 5 seconds');
      expect(at(9, 85), isNotNull);
      expect(at(65, 97), isNull);
      expect(detector.abnormal, isFalse);
      expect(
        at(66, 85),
        isNull,
        reason: 'a new episode waits for 5 in a row again',
      );
      // A normal reading carries no alerts key at all.
      expect(
        DeviceReading(
          clientRecordId: 'a',
          measuredAt: t0,
        ).toJson().containsKey('alerts'),
        isFalse,
      );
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
      final rows = [row(0), row(1, spo2: 85, hr: 130), row(2)];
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
          ), // slow heart: not abnormal to the app, a rule to the server
          row(2, spo2: 92, conf: 40), // the server does not weigh confidence
          row(3, skin: 38.0),
          row(4, hr: 45, flags: BandFlag.bioInvalid), // not a heart rate at all
          row(5),
        ];
        // Without the rules everything is averaged away: that is what must not happen.
        expect(aggregateRecords(rows, 10, 'B'), hasLength(1));
        final readings = aggregateRecords(rows, 10, 'B', rules: rules);
        expect(readings, hasLength(4));
        expect(readings.where((r) => r.heartRate == 45), hasLength(1));
        expect(readings.where((r) => r.spo2 == 92), hasLength(1));
        expect(readings.where((r) => r.skinTemperature == 38.0), hasLength(1));
        final average = readings.firstWhere(
          (r) => r.clientRecordId == 'B-${start + 50}',
        );
        expect(average.heartRate, 70);
        expect(average.spo2, 97);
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
