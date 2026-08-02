import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';
import '../map/coverage_map_screen.dart';
import 'speed_test_service.dart';

/// Loads, auto-runs a real speed test against your own LibreSpeed server,
/// shows the numbers, then automatically saves the result (with real GPS
/// location) to the coverage map — the fast.com experience, self-hosted.
class SpeedTestScreen extends StatefulWidget {
  final String backendBaseUrl;
  const SpeedTestScreen({super.key, required this.backendBaseUrl});

  @override
  State<SpeedTestScreen> createState() => _SpeedTestScreenState();
}

class _SpeedTestScreenState extends State<SpeedTestScreen> {
  static const carriers = ['MTN', 'Airtel', 'Glo', 'T2'];
  String _carrier = 'MTN';

  String? _libreSpeedUrl;
  String _phase = 'loading';
  SpeedTestResult? _result;
  String? _errorMessage;
  String? _saveMessage;
  LatLng? _lastPosition;

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    setState(() {
      _phase = 'loading';
      _errorMessage = null;
    });
    try {
      final res = await http.get(Uri.parse('${widget.backendBaseUrl}/api/speedtest/config'));
      final json = jsonDecode(res.body) as Map<String, dynamic>;
      final url = json['libreSpeedUrl'] as String?;
      if (url == null) throw Exception('No speed test server configured');
      _libreSpeedUrl = url;
      await _runTest();
    } catch (e) {
      setState(() {
        _phase = 'error';
        _errorMessage = 'Could not reach the speed test server: $e';
      });
    }
  }

  Future<void> _runTest() async {
    setState(() {
      _phase = 'ping';
      _result = null;
      _errorMessage = null;
      _saveMessage = null;
    });
    try {
      final service = SpeedTestService('${widget.backendBaseUrl}/api');
      final result = await service.run(onPhase: (phase) {
        if (mounted) setState(() => _phase = phase);
      });
      setState(() {
        _phase = 'done';
        _result = result;
      });
      await _saveReading(result);
    } catch (e) {
      setState(() {
        _phase = 'error';
        _errorMessage = 'Speed test failed: $e';
      });
    }
  }

  Future<void> _saveReading(SpeedTestResult result) async {
    try {
      final enabled = await Geolocator.isLocationServiceEnabled();
      if (!enabled) {
        setState(() => _saveMessage = 'Turn on location to add this to the map.');
        return;
      }
      var permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied) {
        permission = await Geolocator.requestPermission();
      }
      if (permission == LocationPermission.denied || permission == LocationPermission.deniedForever) {
        setState(() => _saveMessage = 'Location permission denied — result not added to the map.');
        return;
      }

      final position = await Geolocator.getCurrentPosition();

      final res = await http.post(
        Uri.parse('${widget.backendBaseUrl}/api/readings'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({
          'carrier': _carrier,
          'networkGeneration': '4G',
          'downloadMbps': result.downloadMbps,
          'uploadMbps': result.uploadMbps,
          'pingMs': result.pingMs,
          'jitterMs': result.jitterMs,
          'lat': position.latitude,
          'lng': position.longitude,
        }),
      );

      if (res.statusCode == 201) {
        setState(() {
          _saveMessage = 'Added to the coverage map.';
          _lastPosition = LatLng(position.latitude, position.longitude);
        });
      } else {
        setState(() => _saveMessage = 'Could not save this result to the map.');
      }
    } catch (e) {
      setState(() => _saveMessage = 'Could not save this result to the map.');
    }
  }

  String get _phaseLabel {
    switch (_phase) {
      case 'loading':
        return 'Connecting…';
      case 'ping':
        return 'Measuring ping…';
      case 'download':
        return 'Measuring download speed…';
      case 'upload':
        return 'Measuring upload speed…';
      case 'done':
        return 'Done';
      case 'error':
        return 'Something went wrong';
      default:
        return '';
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Hotwork')),
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Wrap(
                spacing: 8,
                children: carriers.map((c) {
                  final selected = c == _carrier;
                  return ChoiceChip(
                    label: Text(c),
                    selected: selected,
                    onSelected: (_) => setState(() => _carrier = c),
                  );
                }).toList(),
              ),
              const SizedBox(height: 32),
              if (_phase != 'done' && _phase != 'error') const CircularProgressIndicator(),
              const SizedBox(height: 16),
              Text(_phaseLabel, style: Theme.of(context).textTheme.titleMedium),
              const SizedBox(height: 24),
              if (_result != null) ...[
                _StatRow(label: 'Download', value: '${_result!.downloadMbps.toStringAsFixed(1)} Mbps'),
                _StatRow(label: 'Upload', value: '${_result!.uploadMbps.toStringAsFixed(1)} Mbps'),
                _StatRow(label: 'Ping', value: '${_result!.pingMs.toStringAsFixed(0)} ms'),
                _StatRow(label: 'Jitter', value: '${_result!.jitterMs.toStringAsFixed(0)} ms'),
                const SizedBox(height: 16),
                if (_saveMessage != null)
                  Text(_saveMessage!, style: const TextStyle(color: Colors.grey)),
                const SizedBox(height: 24),
                ElevatedButton(onPressed: _runTest, child: const Text('Test again')),
                const SizedBox(height: 12),
              ],
              if (_errorMessage != null) ...[
                Text(_errorMessage!, style: const TextStyle(color: Colors.red)),
                const SizedBox(height: 12),
                ElevatedButton(onPressed: _init, child: const Text('Retry')),
                const SizedBox(height: 12),
              ],
              TextButton(
                onPressed: () => Navigator.of(context).push(MaterialPageRoute(
                  builder: (_) => CoverageMapScreen(
                    backendBaseUrl: widget.backendBaseUrl,
                    initialCenter: _lastPosition ?? const LatLng(7.5183, 4.5561),
                  ),
                )),
                child: const Text('View live coverage map'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _StatRow extends StatelessWidget {
  final String label;
  final String value;
  const _StatRow({required this.label, required this.value});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(width: 100, child: Text(label)),
          Text(value, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 18)),
        ],
      ),
    );
  }
}
