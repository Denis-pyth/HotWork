import 'dart:convert';
import 'package:http/http.dart' as http;

class CoverageTile {
  final String geohash;
  final double south, west, north, east;
  final String carrier;
  final double avgDownloadMbps;
  final int sampleCount;
  CoverageTile({
    required this.geohash,
    required this.south,
    required this.west,
    required this.north,
    required this.east,
    required this.carrier,
    required this.avgDownloadMbps,
    required this.sampleCount,
  });
  factory CoverageTile.fromJson(Map<String, dynamic> json) {
    final bounds = json['bounds'] as Map<String, dynamic>;
    return CoverageTile(
      geohash: json['geohash'] as String,
      south: (bounds['south'] as num).toDouble(),
      west: (bounds['west'] as num).toDouble(),
      north: (bounds['north'] as num).toDouble(),
      east: (bounds['east'] as num).toDouble(),
      carrier: json['carrier'] as String,
      avgDownloadMbps: (json['avgDownloadMbps'] as num).toDouble(),
      sampleCount: json['sampleCount'] as int,
    );
  }
}

class TileRepository {
  final String baseUrl;
  final http.Client _client;
  TileRepository({required this.baseUrl, http.Client? client})
      : _client = client ?? http.Client();

  /// Picks a geohash precision matched to the current map zoom level.
  /// Coarser cells at low zoom keep the response small; finer cells at
  /// high zoom give street-level accuracy. Matches PRECISIONS in
  /// TileService on the backend — keep these two lists in sync.
  static int precisionForZoom(double zoom) {
    if (zoom < 11) return 5; // city-wide
    if (zoom < 15) return 6; // district
    if (zoom < 17) return 7; // street level
    return 8; // close-up — building level
  }

  Future<List<CoverageTile>> fetchTiles({
    required double south,
    required double west,
    required double north,
    required double east,
    required double zoom,
  }) async {
    final precision = precisionForZoom(zoom);
    final uri = Uri.parse('$baseUrl/api/ranking/tiles').replace(
      queryParameters: {
        'precision': '$precision',
        'south': '$south',
        'west': '$west',
        'north': '$north',
        'east': '$east',
      },
    );
    final response = await _client.get(uri);
    if (response.statusCode != 200) {
      throw Exception('Failed to load coverage tiles: ${response.statusCode}');
    }
    final List<dynamic> body = jsonDecode(response.body) as List<dynamic>;
    return body
        .map((e) => CoverageTile.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  /// True spatial radius lookup — not tied to the fixed geohash grid — so
  /// a nearby faster reading is findable regardless of tile boundaries.
  Future<Map<String, dynamic>?> fetchNearbyBest({
    required double lat,
    required double lng,
    required double currentMbps,
    double radius = 700,
  }) async {
    final uri = Uri.parse('$baseUrl/api/ranking/nearby-best').replace(
      queryParameters: {
        'lat': '$lat',
        'lng': '$lng',
        'currentMbps': '$currentMbps',
        'radius': '$radius',
      },
    );
    final response = await _client.get(uri).timeout(const Duration(seconds: 6));
    if (response.statusCode != 200) return null;
    final body = jsonDecode(response.body);
    if (body == null) return null;
    return body as Map<String, dynamic>;
  }
}