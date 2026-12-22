import 'dart:async';

import 'package:flutter/material.dart';

import '../ble/band_link.dart';
import '../ble/band_protocol.dart';
import 'common.dart';

/// Calibrates the band's body temperature to an oral thermometer (control 0x07). The band only
/// takes it once its reading has settled, so the screen shows that first.
class TemperatureCalibrationScreen extends StatefulWidget {
  const TemperatureCalibrationScreen({super.key, required this.link});

  final BandLink link;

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
  }

  @override
  void dispose() {
    _samples.cancel();
    widget.link.status.removeListener(_refresh);
    _reference.dispose();
    super.dispose();
  }

  void _refresh() {
    if (mounted) setState(() {});
  }

  bool get _calibrated =>
      widget.link.status.value?.temperatureCalibrated ?? false;

  String get _reading {
    final last = _last;
    if (last == null || !last.hasFinger) {
      return 'Chưa nhận được số đo. Hãy đeo thiết bị sát cổ tay.';
    }
    final skin = last.skinTemperatureValid
        ? 'Nhiệt độ da ${last.skinTemperature!.toStringAsFixed(1)} °C. '
        : '';
    return last.bodyTemperatureValid
        ? '$skinĐã ổn định nhiệt, có thể hiệu chuẩn.'
        : '$skinĐang chờ ổn định nhiệt...';
  }

  Future<void> _calibrate() async {
    final reference = double.tryParse(
      _reference.text.trim().replaceAll(',', '.'),
    );
    final problem = calibrationProblem(_last, reference);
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
              'Thiết bị từ chối hiệu chuẩn: nhiệt độ chưa ổn định hoặc số tham chiếu không hợp lý. '
              'Hãy đeo thêm vài phút rồi thử lại.',
        );
        return;
      }
      showNotice(context, 'Đã hiệu chuẩn nhiệt độ cho thiết bị.');
      Navigator.pop(context);
    } catch (e) {
      if (mounted) setState(() => _error = errorText(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final ready = _last?.bodyTemperatureValid ?? false;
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
              onPressed: _busy ? null : _calibrate,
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
          ],
        ),
      ),
    );
  }
}
