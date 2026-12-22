import 'dart:async';

import 'package:flutter/material.dart';

import '../api/models.dart';
import '../ble/band_link.dart';
import '../ble/band_protocol.dart';
import '../ble/band_watch.dart';
import 'common.dart';

/// Calibrates the band's body temperature to an oral thermometer (control 0x07), or puts it back
/// to the default (0x06). The band only takes a calibration once its reading has settled, so the
/// button waits for that and says why.
class TemperatureCalibrationScreen extends StatefulWidget {
  const TemperatureCalibrationScreen({
    super.key,
    required this.link,
    required this.device,
  });

  final BandLink link;
  final MyDevice device;

  @override
  State<TemperatureCalibrationScreen> createState() =>
      _TemperatureCalibrationScreenState();
}

class _TemperatureCalibrationScreenState
    extends State<TemperatureCalibrationScreen> {
  static const _primary = Color(0xFF00777C);
  static const _ink = Color(0xFF164E50);
  static const _muted = Color(0xFF3E5658);

  final _reference = TextEditingController();
  late final StreamSubscription<LiveSample> _samples;
  LiveSample? _last;
  String? _error;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _samples = widget.link.live.listen((s) => setState(() => _last = s));
    widget.link.status.addListener(_refresh);
    widget.link.connected.addListener(_refresh);
  }

  @override
  void dispose() {
    _samples.cancel();
    widget.link.status.removeListener(_refresh);
    widget.link.connected.removeListener(_refresh);
    _reference.dispose();
    super.dispose();
  }

  void _refresh() {
    if (mounted) setState(() {});
  }

  bool get _calibrated =>
      widget.link.status.value?.temperatureCalibrated ?? false;

  bool get _linked => widget.link.connected.value;

  String? get _blocker => calibrationBlocker(_last, connected: _linked);

  String get _reading {
    final blocker = _blocker;
    if (blocker != null) return blocker;
    return 'Nhiệt độ da ${_last!.skinTemperature!.toStringAsFixed(1)} °C. '
        'Đã ổn định nhiệt, có thể hiệu chuẩn.';
  }

  Future<void> _calibrate() async {
    final last = _last;
    if (_blocker != null || last == null) return;
    final reference = double.tryParse(
      _reference.text.trim().replaceAll(',', '.'),
    );
    final problem = referenceProblem(last, reference);
    if (problem != null) {
      setState(() => _error = problem);
      return;
    }
    setState(() {
      _error = null;
      _busy = true;
    });
    try {
      final ok = await widget.link.calibrateTemperature(reference!);
      if (!mounted) return;
      if (!ok) {
        setState(
          () => _error =
              'Hiệu chuẩn chưa thành công: sau 10 giây thiết bị chưa nhận số mới '
              '(có thể nhiệt độ chưa ổn định). Hãy đeo thêm vài phút rồi thử lại.',
        );
        return;
      }
      await Calibrations.save(
        widget.device.deviceCode,
        widget.device.assignedAt,
      );
      if (!mounted) return;
      showNotice(context, 'Đã hiệu chuẩn nhiệt độ cho thiết bị.');
      Navigator.pop(context);
    } catch (e) {
      if (mounted) setState(() => _error = errorText(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _reset() async {
    setState(() {
      _error = null;
      _busy = true;
    });
    try {
      await widget.link.resetTemperature();
      await Calibrations.forget(widget.device.deviceCode);
      if (mounted) showNotice(context, 'Đã đưa nhiệt độ về mặc định.');
    } catch (e) {
      if (mounted) setState(() => _error = errorText(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final ready = _blocker == null;
    return Scaffold(
      backgroundColor: Colors.white,
      appBar: AppBar(
        title: const Text('Hiệu chuẩn nhiệt độ'),
        backgroundColor: Colors.white,
        foregroundColor: _ink,
        surfaceTintColor: Colors.transparent,
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(20),
          children: [
            Row(
              children: [
                Icon(
                  _calibrated
                      ? Icons.verified_rounded
                      : Icons.info_outline_rounded,
                  color: _calibrated ? _primary : const Color(0xFFB26A00),
                ),
                const SizedBox(width: 8),
                Text(
                  _calibrated ? 'Đã hiệu chuẩn' : 'Chưa hiệu chuẩn',
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                    color: _ink,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
            const Text(
              '1. Đeo thiết bị sát mặt trong cổ tay ít nhất 15 phút, ngồi yên trong phòng.\n'
              '2. Đo nhiệt độ ở miệng bằng nhiệt kế.\n'
              '3. Nhập số trên nhiệt kế rồi bấm Hiệu chuẩn.',
              style: TextStyle(fontSize: 15, height: 1.5, color: _muted),
            ),
            const SizedBox(height: 16),
            Row(
              children: [
                Icon(
                  ready ? Icons.check_circle_rounded : Icons.hourglass_top,
                  size: 20,
                  color: ready ? _primary : _muted,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    _reading,
                    style: const TextStyle(fontSize: 14, color: _ink),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 20),
            TextField(
              controller: _reference,
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              onChanged: (_) {
                if (_error != null) setState(() => _error = null);
              },
              decoration: InputDecoration(
                labelText: 'Nhiệt độ trên nhiệt kế (°C)',
                hintText: 'Ví dụ 36,5',
                errorText: _error,
                errorMaxLines: 4,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(14),
                ),
              ),
            ),
            const SizedBox(height: 20),
            FilledButton(
              onPressed: _busy || !ready ? null : _calibrate,
              style: FilledButton.styleFrom(
                backgroundColor: _primary,
                minimumSize: const Size.fromHeight(54),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                ),
              ),
              child: _busy
                  ? const SizedBox.square(
                      dimension: 20,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: Colors.white,
                      ),
                    )
                  : const Text(
                      'Hiệu chuẩn',
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
            ),
            const SizedBox(height: 8),
            TextButton(
              onPressed: _busy || !_linked ? null : _reset,
              style: TextButton.styleFrom(foregroundColor: _primary),
              child: const Text('Đưa về mặc định'),
            ),
          ],
        ),
      ),
    );
  }
}
