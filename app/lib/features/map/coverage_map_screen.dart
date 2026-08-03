import 'dart:async';
import 'dart:math';
import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'routing_service.dart';
import 'package:latlong2/latlong.dart';
import 'package:geolocator/geolocator.dart';
import 'tile_repository.dart';

const Map<String, Color> kCarrierColors = {
  'MTN': Color(0xFFF2B705),
  'Airtel': Color(0xFFE53935),
  'Glo': Color(0xFF2E7D32),
  'T2': Color(0xFF1565C0),
};

Color _carrierColor(String carrier) => kCarrierColors[carrier] ?? const Color(0xFF9E9E9E);

Color _speedColor(double mbps) {
  if (mbps >= 10) return const Color(0xFF2E7D32);
  if (mbps >= 5) return const Color(0xFFF9A825);
  if (mbps >= 2) return const Color(0xFFEF6C00);
  return const Color(0xFFC62828);
}

String _speedLabel(double mbps) {
  if (mbps >= 10) return 'Fast';
  if (mbps >= 5) return 'Moderate';
  if (mbps >= 2) return 'Slow';
  return 'Very slow';
}

String _compassDirection(double bearingDegrees) {
  const directions = ['N', 'NE', 'E', 'SE', 'S', 'SW', 'W', 'NW'];
  final normalized = (bearingDegrees + 360) % 360;
  final index = ((normalized + 22.5) / 45).floor() % 8;
  return directions[index];
}

class CoverageMapScreen extends StatefulWidget {
  final String backendBaseUrl;
  final LatLng initialCenter;

  const CoverageMapScreen({
    super.key,
    required this.backendBaseUrl,
    this.initialCenter = const LatLng(7.5183, 4.5561),
  });

  @override
  State<CoverageMapScreen> createState() => _CoverageMapScreenState();
}

class _CoverageMapScreenState extends State<CoverageMapScreen> {
  late final TileRepository _repo = TileRepository(baseUrl: widget.backendBaseUrl);
  final MapController _mapController = MapController();
  final Distance _distance = const Distance();

  List<Polygon> _polygons = [];
  List<LatLng> _routePoints = [];
  List<RouteStep> _routeSteps = [];
  double _routeDistanceMeters = 0;
  bool _loading = false;
  int _consecutiveTileFailures = 0;
  Timer? _debounce;
  StreamSubscription<MapEvent>? _mapEventSub;
  StreamSubscription<Position>? _positionSub;

  LatLng? _myPosition;
  CoverageTile? _bestNearbyTile;
  double? _bestNearbyDistanceMeters;
  String? _bestNearbyDirection;

  @override
  void initState() {
    super.initState();
    _mapEventSub = _mapController.mapEventStream.listen((_) {
      _debounce?.cancel();
      _debounce = Timer(const Duration(milliseconds: 300), _loadTiles);
    });
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      await _startLiveLocation();
      await _loadTiles();
    });
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _mapEventSub?.cancel();
    _positionSub?.cancel();
    super.dispose();
  }

  Future<void> _startLiveLocation() async {
    try {
      final enabled = await Geolocator.isLocationServiceEnabled();
      if (!enabled) return;
      var permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied) {
        permission = await Geolocator.requestPermission();
      }
      if (permission == LocationPermission.denied || permission == LocationPermission.deniedForever) return;

      final initial = await Geolocator.getCurrentPosition();
      if (!mounted) return;
      setState(() => _myPosition = LatLng(initial.latitude, initial.longitude));
      _mapController.move(_myPosition!, 19); // building-level zoom immediately
      unawaited(_computeBestNearby());

      _positionSub?.cancel();
      _positionSub = Geolocator.getPositionStream(
        locationSettings: const LocationSettings(accuracy: LocationAccuracy.high, distanceFilter: 3),
      ).listen((pos) {
        if (!mounted) return;
        setState(() => _myPosition = LatLng(pos.latitude, pos.longitude));
        unawaited(_computeBestNearby());
      });
    } catch (_) {}
  }

  void _recenterOnMe() {
    if (_myPosition != null) {
      _mapController.move(_myPosition!, 19);
    } else {
      _startLiveLocation();
    }
  }

  /// Loads coverage polygons for the current viewport. Stays quiet on the
  /// first failure (usually a transient mobile-data blip that self-resolves
  /// on the next pan/zoom); only surfaces a small, calm inline notice if
  /// failures persist, instead of a jarring error snackbar.
  Future<void> _loadTiles() async {
    final bounds = _mapController.camera.visibleBounds;
    final zoom = _mapController.camera.zoom;

    setState(() => _loading = true);
    try {
      final tiles = await _repo.fetchTiles(
        south: bounds.south,
        west: bounds.west,
        north: bounds.north,
        east: bounds.east,
        zoom: zoom,
      );

      _consecutiveTileFailures = 0;
      setState(() {
        _polygons = tiles.map((tile) {
          final color = _speedColor(tile.avgDownloadMbps);
          return Polygon(
            points: [
              LatLng(tile.south, tile.west),
              LatLng(tile.south, tile.east),
              LatLng(tile.north, tile.east),
              LatLng(tile.north, tile.west),
            ],
            color: color.withOpacity(0.4),
            borderColor: color.withOpacity(0.9),
            borderStrokeWidth: 1.5,
            hitValue: tile,
          );
        }).toList();
      });
    } catch (e) {
      _consecutiveTileFailures++;
      if (_consecutiveTileFailures >= 2 && mounted) {
        ScaffoldMessenger.of(context).clearSnackBars();
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            behavior: SnackBarBehavior.floating,
            backgroundColor: Colors.grey.shade900,
            margin: const EdgeInsets.only(bottom: 90, left: 16, right: 16),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
            content: const Row(
              children: [
                Icon(Icons.wifi_off, color: Colors.white70, size: 18),
                SizedBox(width: 10),
                Expanded(child: Text('Map data is taking a moment to load…', style: TextStyle(fontSize: 13))),
              ],
            ),
            duration: const Duration(seconds: 2),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  /// Searches a fixed ~700m radius for a better spot. First tries a
  /// meaningful (1 Mbps+) improvement; if none exists, falls back to ANY
  /// improvement at all, so the app never goes silent just because the
  /// only better option nearby is a small one — that's still useful info.
  Future<void> _computeBestNearby() async {
    if (_myPosition == null) {
      setState(() {
        _bestNearbyTile = null;
        _bestNearbyDistanceMeters = null;
        _bestNearbyDirection = null;
        _routePoints = [];
        _routeSteps = [];
      });
      return;
    }

    final me = _myPosition!;
    const radiusDeg = 0.0065; // ~700m
    List<CoverageTile> searchTiles;
    try {
      searchTiles = await _repo.fetchTiles(
        south: me.latitude - radiusDeg,
        north: me.latitude + radiusDeg,
        west: me.longitude - radiusDeg,
        east: me.longitude + radiusDeg,
        zoom: 16,
      );
    } catch (_) {
      return;
    }

    double myCurrentSpeed = 0;
    for (final t in searchTiles) {
      if (me.latitude >= t.south && me.latitude <= t.north && me.longitude >= t.west && me.longitude <= t.east) {
        myCurrentSpeed = max(myCurrentSpeed, t.avgDownloadMbps);
      }
    }

    CoverageTile? _findBest(double margin) {
      CoverageTile? best;
      double? bestDist;
      for (final t in searchTiles) {
        if (t.avgDownloadMbps < myCurrentSpeed + margin) continue;
        final center = LatLng((t.south + t.north) / 2, (t.west + t.east) / 2);
        final d = _distance.as(LengthUnit.Meter, me, center);
        if (bestDist == null || d < bestDist) {
          bestDist = d;
          best = t;
        }
      }
      return best;
    }

    var best = _findBest(1.0); // prefer a meaningfully better spot
    best ??= _findBest(0.1); // fall back to any improvement at all

    double? bestDist;
    if (best != null) {
      final center = LatLng((best.south + best.north) / 2, (best.west + best.east) / 2);
      bestDist = _distance.as(LengthUnit.Meter, me, center);
    }

    if (!mounted) return;
    setState(() {
      _bestNearbyTile = best;
      _bestNearbyDistanceMeters = bestDist;
      _bestNearbyDirection = best != null
          ? _compassDirection(_distance.bearing(
              me,
              LatLng((best.south + best.north) / 2, (best.west + best.east) / 2),
            ))
          : null;
    });

    if (best != null) {
      final target = LatLng((best.south + best.north) / 2, (best.west + best.east) / 2);
      final route = await RoutingService.walkingRoute(me, target);
      if (mounted) {
        setState(() {
          _routePoints = route.points;
          _routeSteps = route.steps;
          _routeDistanceMeters = route.totalDistanceMeters;
        });
      }
    } else {
      if (mounted) {
        setState(() {
          _routePoints = [];
          _routeSteps = [];
        });
      }
    }
  }

  void _showTileInfo(CoverageTile tile) {
    showModalBottomSheet(
      context: context,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (_) => Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(width: 14, height: 14, decoration: BoxDecoration(color: _speedColor(tile.avgDownloadMbps), shape: BoxShape.circle)),
                const SizedBox(width: 8),
                Text(_speedLabel(tile.avgDownloadMbps), style: Theme.of(context).textTheme.titleMedium),
              ],
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Container(width: 10, height: 10, decoration: BoxDecoration(color: _carrierColor(tile.carrier), shape: BoxShape.circle)),
                const SizedBox(width: 6),
                Text(tile.carrier, style: const TextStyle(fontWeight: FontWeight.w600)),
              ],
            ),
            const SizedBox(height: 6),
            Text('${tile.avgDownloadMbps.toStringAsFixed(1)} Mbps avg download'),
            Text('${tile.sampleCount} test${tile.sampleCount == 1 ? '' : 's'} in this area'),
          ],
        ),
      ),
    );
  }

  void _showDirections() {
    if (_bestNearbyTile == null) return;
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (_) => DraggableScrollableSheet(
        initialChildSize: 0.5,
        minChildSize: 0.3,
        maxChildSize: 0.85,
        expand: false,
        builder: (context, scrollController) => Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Icon(Icons.directions_walk, color: Color(0xFF2E7D32)),
                  const SizedBox(width: 8),
                  Text(
                    '${_formatDistance(_routeDistanceMeters)} walk to faster internet',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Text(
                '${_bestNearbyTile!.avgDownloadMbps.toStringAsFixed(0)} Mbps (${_bestNearbyTile!.carrier})',
                style: TextStyle(color: Colors.grey.shade600),
              ),
              const Divider(height: 24),
              Expanded(
                child: _routeSteps.isEmpty
                    ? const Center(child: Text('Walk in the marked direction on the map.'))
                    : ListView.separated(
                        controller: scrollController,
                        itemCount: _routeSteps.length,
                        separatorBuilder: (_, __) => const Divider(height: 1),
                        itemBuilder: (context, i) {
                          final step = _routeSteps[i];
                          return ListTile(
                            leading: const Icon(Icons.arrow_right_alt),
                            title: Text(step.instruction),
                            trailing: step.distanceMeters > 0
                                ? Text(_formatDistance(step.distanceMeters))
                                : null,
                          );
                        },
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final showGuide = _myPosition != null && _bestNearbyTile != null;

    return Scaffold(
      appBar: AppBar(
        leading: Navigator.of(context).canPop()
            ? IconButton(
                icon: const Icon(Icons.arrow_back),
                onPressed: () => Navigator.of(context).pop(),
              )
            : null,
        title: Row(
          mainAxisSize: MainAxisSize.min,
          children: const [
            Icon(Icons.network_check, size: 22),
            SizedBox(width: 8),
            Text('Hotwork — Live Coverage'),
          ],
        ),
      ),
      body: Stack(
        children: [
          FlutterMap(
            mapController: _mapController,
            options: MapOptions(
              initialCenter: widget.initialCenter,
              initialZoom: 18,
              minZoom: 3,
              maxZoom: 19,
              interactionOptions: const InteractionOptions(flags: InteractiveFlag.all),
              onTap: (tapPosition, point) {
                for (final polygon in _polygons) {
                  final tile = polygon.hitValue as CoverageTile?;
                  if (tile == null) continue;
                  final inLat = point.latitude >= tile.south && point.latitude <= tile.north;
                  final inLng = point.longitude >= tile.west && point.longitude <= tile.east;
                  if (inLat && inLng) {
                    _showTileInfo(tile);
                    break;
                  }
                }
              },
            ),
            children: [
              TileLayer(
                urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                userAgentPackageName: 'ng.hotwork.app',
                maxNativeZoom: 19,
                maxZoom: 19,
              ),
              PolygonLayer(polygons: _polygons),
              if (_routePoints.length > 1)
                PolylineLayer(
                  polylines: [
                    Polyline(
                      points: _routePoints,
                      strokeWidth: 5,
                      color: Colors.blueAccent.withOpacity(0.9),
                    ),
                  ],
                ),
              MarkerLayer(
                markers: [
                  if (_myPosition != null)
                    Marker(
                      point: _myPosition!,
                      width: 40,
                      height: 40,
                      child: const Icon(Icons.my_location, color: Colors.blueAccent, size: 32),
                    ),
                  if (showGuide && _routePoints.isNotEmpty)
                    Marker(
                      point: _routePoints.last,
                      width: 44,
                      height: 44,
                      child: const Icon(Icons.bolt, color: Color(0xFF2E7D32), size: 36),
                    ),
                ],
              ),
              const RichAttributionWidget(
                attributions: [TextSourceAttribution('OpenStreetMap contributors')],
              ),
            ],
          ),
          if (_loading)
            const Positioned(top: 12, right: 12, child: CircularProgressIndicator(strokeWidth: 2)),

          Positioned(
            left: 16,
            bottom: 96, // clears the phone's own zoom/nav chrome + our FABs
            child: Card(
              elevation: 3,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Text('Speed here', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12)),
                    const SizedBox(height: 6),
                    _legendRow(_speedColor(12), 'Fast (10+ Mbps)'),
                    _legendRow(_speedColor(6), 'Moderate (5–10)'),
                    _legendRow(_speedColor(3), 'Slow (2–5)'),
                    _legendRow(_speedColor(0), 'Very slow (<2)'),
                  ],
                ),
              ),
            ),
          ),

          if (showGuide)
            Positioned(
              top: 12,
              left: 16,
              right: 16,
              child: Material(
                color: Colors.transparent,
                child: InkWell(
                  borderRadius: BorderRadius.circular(12),
                  onTap: _showDirections,
                  child: Card(
                    color: const Color(0xFFE8F5E9),
                    elevation: 3,
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                      child: Row(
                        children: [
                          const Icon(Icons.bolt, color: Color(0xFF2E7D32)),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              'Faster internet ${_formatDistance(_bestNearbyDistanceMeters!)} '
                              '${_bestNearbyDirection ?? ''} away — '
                              '${_bestNearbyTile!.avgDownloadMbps.toStringAsFixed(0)} Mbps (${_bestNearbyTile!.carrier})',
                              style: const TextStyle(fontWeight: FontWeight.w600),
                            ),
                          ),
                          const Icon(Icons.chevron_right, color: Color(0xFF2E7D32)),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
      floatingActionButton: Column(
        mainAxisAlignment: MainAxisAlignment.end,
        children: [
          FloatingActionButton.small(
            heroTag: 'zoomIn',
            onPressed: () => _mapController.move(_mapController.camera.center, _mapController.camera.zoom + 1),
            child: const Icon(Icons.add),
          ),
          const SizedBox(height: 8),
          FloatingActionButton.small(
            heroTag: 'zoomOut',
            onPressed: () => _mapController.move(_mapController.camera.center, _mapController.camera.zoom - 1),
            child: const Icon(Icons.remove),
          ),
          const SizedBox(height: 8),
          FloatingActionButton(
            heroTag: 'locate',
            onPressed: _recenterOnMe,
            child: const Icon(Icons.my_location),
          ),
        ],
      ),
    );
  }

  Widget _legendRow(Color color, String label) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 2),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(width: 12, height: 12, decoration: BoxDecoration(color: color, shape: BoxShape.circle)),
            const SizedBox(width: 6),
            Text(label, style: const TextStyle(fontSize: 12)),
          ],
        ),
      );

  String _formatDistance(double meters) {
    if (meters < 1000) return '${meters.round()}m';
    return '${(meters / 1000).toStringAsFixed(1)}km';
  }
}s