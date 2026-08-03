import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:latlong2/latlong.dart';

class RouteStep {
  final String instruction;
  final double distanceMeters;
  RouteStep({required this.instruction, required this.distanceMeters});
}

class RouteResult {
  final List<LatLng> points;
  final List<RouteStep> steps;
  final double totalDistanceMeters;
  RouteResult({required this.points, required this.steps, required this.totalDistanceMeters});
}

/// Fetches a real walking path + turn-by-turn steps using the free public
/// OSRM API — no API key needed. Falls back to a straight line with no
/// steps if the request fails, so the guide never just disappears.
class RoutingService {
  static Future<RouteResult> walkingRoute(LatLng from, LatLng to) async {
    final uri = Uri.parse(
      'https://router.project-osrm.org/route/v1/foot/'
      '${from.longitude},${from.latitude};${to.longitude},${to.latitude}'
      '?overview=full&geometries=geojson&steps=true',
    );
    try {
      final res = await http.get(uri).timeout(const Duration(seconds: 6));
      if (res.statusCode != 200) {
        return RouteResult(points: [from, to], steps: [], totalDistanceMeters: 0);
      }
      final json = jsonDecode(res.body) as Map<String, dynamic>;
      final routes = json['routes'] as List<dynamic>?;
      if (routes == null || routes.isEmpty) {
        return RouteResult(points: [from, to], steps: [], totalDistanceMeters: 0);
      }
      final route = routes[0] as Map<String, dynamic>;
      final coords = route['geometry']['coordinates'] as List<dynamic>;
      final points = coords.map((c) => LatLng((c as List)[1] as double, c[0] as double)).toList();

      final steps = <RouteStep>[];
      final legs = route['legs'] as List<dynamic>? ?? [];
      for (final leg in legs) {
        final legSteps = leg['steps'] as List<dynamic>? ?? [];
        for (final step in legSteps) {
          final maneuver = step['maneuver'] as Map<String, dynamic>;
          final type = maneuver['type'] as String? ?? 'continue';
          final modifier = maneuver['modifier'] as String?;
          final name = step['name'] as String? ?? '';
          final dist = (step['distance'] as num?)?.toDouble() ?? 0;
          if (dist < 2 && type != 'arrive') continue; // skip near-zero noise steps
          steps.add(RouteStep(instruction: _humanize(type, modifier, name), distanceMeters: dist));
        }
      }

      final totalDist = (route['distance'] as num?)?.toDouble() ?? 0;
      return RouteResult(points: points, steps: steps, totalDistanceMeters: totalDist);
    } catch (_) {
      return RouteResult(points: [from, to], steps: [], totalDistanceMeters: 0);
    }
  }

  static String _humanize(String type, String? modifier, String roadName) {
    final road = roadName.isNotEmpty ? ' onto $roadName' : '';
    switch (type) {
      case 'depart':
        return 'Head ${modifier ?? 'forward'}$road';
      case 'arrive':
        return 'You have arrived — better internet here';
      case 'turn':
        return 'Turn ${modifier ?? ''}$road'.trim();
      default:
        return 'Continue$road'.trim();
    }
  }
}
