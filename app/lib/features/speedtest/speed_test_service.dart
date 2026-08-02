import 'dart:async';
import 'dart:math';
import 'package:http/http.dart' as http;

class SpeedTestResult {
  final double downloadMbps;
  final double uploadMbps;
  final double pingMs;
  final double jitterMs;
  SpeedTestResult({
    required this.downloadMbps,
    required this.uploadMbps,
    required this.pingMs,
    required this.jitterMs,
  });
}

/// Talks directly to a self-hosted LibreSpeed backend's raw endpoints
/// (backend/garbage.php for download, backend/empty.php for upload/ping) —
/// the same endpoints LibreSpeed's own web UI uses internally. This gives a
/// real, automatic, in-app speed test with no manual entry and no new tab.
class SpeedTestService {
  final String baseUrl;
  SpeedTestService(this.baseUrl);

  Future<List<double>> _measurePings({int samples = 6}) async {
    final results = <double>[];
    final client = http.Client();
    try {
      for (var i = 0; i < samples; i++) {
        final sw = Stopwatch()..start();
        await client.get(Uri.parse('$baseUrl/backend/empty.php'));
        sw.stop();
        results.add(sw.elapsedMicroseconds / 1000.0);
      }
    } finally {
      client.close();
    }
    return results;
  }

  Future<double> _measureDownload({Duration maxDuration = const Duration(seconds: 8)}) async {
    final client = http.Client();
    final request = http.Request('GET', Uri.parse('$baseUrl/backend/garbage.php?ckSize=100'));
    final sw = Stopwatch()..start();
    var bytes = 0;
    try {
      final streamed = await client.send(request);
      final completer = Completer<void>();
      late StreamSubscription sub;
      sub = streamed.stream.listen(
        (chunk) {
          bytes += chunk.length;
          if (sw.elapsed >= maxDuration) {
            sub.cancel();
            if (!completer.isCompleted) completer.complete();
          }
        },
        onDone: () {
          if (!completer.isCompleted) completer.complete();
        },
        onError: (e) {
          if (!completer.isCompleted) completer.completeError(e);
        },
        cancelOnError: true,
      );
      await completer.future;
    } finally {
      sw.stop();
      client.close();
    }
    final seconds = sw.elapsedMicroseconds / 1e6;
    if (seconds <= 0 || bytes == 0) return 0;
    return (bytes * 8) / seconds / 1e6; // Mbps
  }

  Future<double> _measureUpload({int sizeBytes = 2 * 1024 * 1024}) async {
    final rand = Random();
    final data = List<int>.generate(sizeBytes, (_) => rand.nextInt(256));
    final sw = Stopwatch()..start();
    await http.post(Uri.parse('$baseUrl/backend/empty.php'), body: data);
    sw.stop();
    final seconds = sw.elapsedMicroseconds / 1e6;
    if (seconds <= 0) return 0;
    return (sizeBytes * 8) / seconds / 1e6;
  }

  Future<SpeedTestResult> run({void Function(String phase)? onPhase}) async {
    onPhase?.call('ping');
    final pings = await _measurePings();
    pings.sort();
    final medianPing = pings[pings.length ~/ 2];
    var jitterSum = 0.0;
    for (var i = 1; i < pings.length; i++) {
      jitterSum += (pings[i] - pings[i - 1]).abs();
    }
    final jitter = pings.length > 1 ? jitterSum / (pings.length - 1) : 0.0;

    onPhase?.call('download');
    final download = await _measureDownload();

    onPhase?.call('upload');
    final upload = await _measureUpload();

    onPhase?.call('done');
    return SpeedTestResult(
      downloadMbps: download,
      uploadMbps: upload,
      pingMs: medianPing,
      jitterMs: jitter,
    );
  }
}
