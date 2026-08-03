import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:latlong2/latlong.dart';

/// Fetches a real walking path between two points using the free public
/// OSRM routing API — no API key needed. Falls back to a straight line if
/// the routing request fails for any reason (offline, rate limit, etc.)
/// so the guide arrow never just disappears.
class RoutingService {
  static Future<List<LatLng>> walkingRoute(LatLng from, LatLng to) async {
    final uri = Uri.parse(
      'https://router.project-osrm.org/route/v1/foot/'
      '${from.longitude},${from.latitude};${to.longitude},${to.latitude}'
      '?overview=full&geometries=geojson',
    );
    try {
      final res = await http.get(uri).timeout(const Duration(seconds: 5));
      if (res.statusCode != 200) return [from, to];
      final json = jsonDecode(res.body) as Map<String, dynamic>;
      final routes = json['routes'] as List<dynamic>?;
      if (routes == null || routes.isEmpty) return [from, to];
      final coords = (routes[0]['geometry']['coordinates'] as List<dynamic>);
      return coords.map((c) => LatLng((c as List)[1] as double, c[0] as double)).toList();
    } catch (_) {
      return [from, to];
    }
  }
}