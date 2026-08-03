import 'dart:async';
import 'dart:math';
import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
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
  bool _loading = false;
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

  /// Gets an initial fix immediately, then keeps the blue dot moving live
  /// as the user walks — updates every ~3 meters of movement.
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
      _mapController.move(_myPosition!, 17);
    } else {
      _startLiveLocation();
    }
  }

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
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Could not refresh coverage data')),
        );
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  /// Searches a fixed ~700m radius around the user for a meaningfully
  /// faster spot, independent of the current map viewport/zoom — this is
  /// what lets us suggest "8m north" even if the visible screen is all one
  /// color. Includes compass direction for Google-Maps-style guidance.
  Future<void> _computeBestNearby() async {
    if (_myPosition == null) {
      setState(() {
        _bestNearbyTile = null;
        _bestNearbyDistanceMeters = null;
        _bestNearbyDirection = null;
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

    CoverageTile? best;
    double? bestDist;
    const improvementMargin = 1.0;
    for (final t in searchTiles) {
      if (t.avgDownloadMbps < myCurrentSpeed + improvementMargin) continue;
      final center = LatLng((t.south + t.north) / 2, (t.west + t.east) / 2);
      final d = _distance.as(LengthUnit.Meter, me, center);
      if (bestDist == null || d < bestDist) {
        bestDist = d;
        best = t;
      }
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
  }

  void _showTileInfo(CoverageTile tile) {
    showModalBottomSheet(
      context: context,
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

  @override
  Widget build(BuildContext context) {
    final showGuide = _myPosition != null && _bestNearbyTile != null;
    final guideTarget = showGuide
        ? LatLng(
            (_bestNearbyTile!.south + _bestNearbyTile!.north) / 2,
            (_bestNearbyTile!.west + _bestNearbyTile!.east) / 2,
          )
        : null;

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
              initialZoom: 16,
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
              if (showGuide && guideTarget != null)
                PolylineLayer(
                  polylines: [
                    Polyline(
                      points: [_myPosition!, guideTarget],
                      strokeWidth: 3,
                      color: Colors.blueAccent.withOpacity(0.8),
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
                  if (showGuide && guideTarget != null)
                    Marker(
                      point: guideTarget,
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
            bottom: 16,
            child: Card(
              elevation: 3,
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
              child: Card(
                color: const Color(0xFFE8F5E9),
                elevation: 3,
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
                    ],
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
}