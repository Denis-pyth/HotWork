import 'dart:async';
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
  bool _loadingDirections = false;
  int _consecutiveTileFailures = 0;
  Timer? _debounce;
  StreamSubscription<MapEvent>? _mapEventSub;
  StreamSubscription<Position>? _positionSub;

  LatLng? _myPosition;
  LatLng? _bestNearbyPoint;
  String? _bestNearbyCarrier;
  double? _bestNearbySpeed;
  double? _bestNearbyDistanceMeters;
  String? _bestNearbyDirection;

  // Location permission state, surfaced directly in the UI instead of
  // failing silently — this is what was missing on iOS Safari.
  String _locationStatus = 'checking'; // checking | granted | denied | serviceOff

  @override
  void initState() {
    super.initState();
    _mapEventSub = _mapController.mapEventStream.listen((_) {
      _debounce?.cancel();
      _debounce = Timer(const Duration(milliseconds: 300), _loadTiles);
    });
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      unawaited(_loadTiles());
      await _requestLocation();
    });
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _mapEventSub?.cancel();
    _positionSub?.cancel();
    super.dispose();
  }

  /// Explicitly requests location every time it's called — including on a
  /// manual button tap — so the permission prompt actually has a chance to
  /// appear on strict mobile browsers (iOS Safari in particular only shows
  /// its dialog reliably in direct response to a user gesture).
  Future<void> _requestLocation() async {
    setState(() => _locationStatus = 'checking');
    try {
      final enabled = await Geolocator.isLocationServiceEnabled();
      if (!enabled) {
        setState(() => _locationStatus = 'serviceOff');
        return;
      }
      var permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied) {
        permission = await Geolocator.requestPermission();
      }
      if (permission == LocationPermission.denied || permission == LocationPermission.deniedForever) {
        setState(() => _locationStatus = 'denied');
        return;
      }

      final initial = await Geolocator.getCurrentPosition();
      if (!mounted) return;
      setState(() {
        _locationStatus = 'granted';
        _myPosition = LatLng(initial.latitude, initial.longitude);
      });
      _mapController.move(_myPosition!, 19);
      unawaited(_computeBestNearby());

      _positionSub?.cancel();
      _positionSub = Geolocator.getPositionStream(
        locationSettings: const LocationSettings(accuracy: LocationAccuracy.high, distanceFilter: 3),
      ).listen((pos) {
        if (!mounted) return;
        setState(() => _myPosition = LatLng(pos.latitude, pos.longitude));
        unawaited(_computeBestNearby());
      });
    } catch (_) {
      if (mounted) setState(() => _locationStatus = 'denied');
    }
  }

  void _recenterOnMe() {
    if (_myPosition != null) {
      _mapController.move(_myPosition!, 19);
    } else {
      _requestLocation();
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

  /// Uses the real spatial radius endpoint — not the fixed geohash grid —
  /// so a test from yesterday even 5m away is findable. Runs the "find
  /// best nearby" lookup and route fetch in parallel where possible to
  /// minimize perceived load time.
  Future<void> _computeBestNearby() async {
    if (_myPosition == null) return;
    final me = _myPosition!;

    setState(() => _loadingDirections = true);
    try {
      final result = await _repo.fetchNearbyBest(
        lat: me.latitude,
        lng: me.longitude,
        currentMbps: 0, // server tries meaningful-then-any improvement regardless
      );

      if (result == null) {
        if (mounted) {
          setState(() {
            _bestNearbyPoint = null;
            _bestNearbyCarrier = null;
            _bestNearbySpeed = null;
            _bestNearbyDistanceMeters = null;
            _bestNearbyDirection = null;
            _routePoints = [];
            _routeSteps = [];
          });
        }
        return;
      }

      final target = LatLng((result['lat'] as num).toDouble(), (result['lng'] as num).toDouble());
      final speed = (result['downloadMbps'] as num).toDouble();
      final carrier = result['carrier'] as String;
      final dist = (result['distanceMeters'] as num).toDouble();
      final bearing = _distance.bearing(me, target);

      if (!mounted) return;
      setState(() {
        _bestNearbyPoint = target;
        _bestNearbyCarrier = carrier;
        _bestNearbySpeed = speed;
        _bestNearbyDistanceMeters = dist;
        _bestNearbyDirection = _compassDirection(bearing);
      });

      // Route fetch happens after the banner is already visible, so the
      // headline info shows instantly and the walking path fills in
      // moments later rather than blocking the whole update.
      final route = await RoutingService.walkingRoute(me, target);
      if (mounted) {
        setState(() {
          _routePoints = route.points;
          _routeSteps = route.steps;
          _routeDistanceMeters = route.totalDistanceMeters;
        });
      }
    } catch (_) {
      // stay quiet — banner just won't show this cycle
    } finally {
      if (mounted) setState(() => _loadingDirections = false);
    }
  }

  void _showTileInfo(CoverageTile tile) {
    showModalBottomSheet(
      context: context,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(16))),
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
    if (_bestNearbyPoint == null) return;
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(16))),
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
                    '${_formatDistance(_routeDistanceMeters > 0 ? _routeDistanceMeters : (_bestNearbyDistanceMeters ?? 0))} walk to faster internet',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Text(
                '${_bestNearbySpeed?.toStringAsFixed(0)} Mbps (${_bestNearbyCarrier})',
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
                            trailing: step.distanceMeters > 0 ? Text(_formatDistance(step.distanceMeters)) : null,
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
    final showGuide = _myPosition != null && _bestNearbyPoint != null;

    return Scaffold(
      appBar: AppBar(
        leading: Navigator.of(context).canPop()
            ? IconButton(icon: const Icon(Icons.arrow_back), onPressed: () => Navigator.of(context).pop())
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
                    Polyline(points: _routePoints, strokeWidth: 5, color: Colors.blueAccent.withOpacity(0.9)),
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
                  if (showGuide)
                    Marker(
                      point: _routePoints.length > 1 ? _routePoints.last : _bestNearbyPoint!,
                      width: 44,
                      height: 44,
                      child: const Icon(Icons.bolt, color: Color(0xFF2E7D32), size: 36),
                    ),
                ],
              ),
              const RichAttributionWidget(attributions: [TextSourceAttribution('OpenStreetMap contributors')]),
            ],
          ),
          if (_loading) const Positioned(top: 12, right: 12, child: CircularProgressIndicator(strokeWidth: 2)),

          // Location permission banner — surfaced clearly instead of a
          // silent failure, with a direct retry button (important on iOS
          // Safari, which only reliably re-prompts on a fresh user tap).
          if (_locationStatus == 'denied' || _locationStatus == 'serviceOff')
            Positioned(
              top: 12,
              left: 16,
              right: 16,
              child: Card(
                color: const Color(0xFFFFF3E0),
                elevation: 3,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Row(
                        children: [
                          const Icon(Icons.location_off, color: Color(0xFFE65100)),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              _locationStatus == 'serviceOff'
                                  ? 'Turn on location services to see your position.'
                                  : 'Location access is needed to guide you to faster internet.',
                              style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          ElevatedButton(onPressed: _requestLocation, child: const Text('Try again')),
                          const SizedBox(width: 10),
                          if (_locationStatus == 'denied')
                            const Expanded(
                              child: Text(
                                'If nothing happens, enable it in your browser\'s site settings.',
                                style: TextStyle(fontSize: 11, color: Colors.black54),
                              ),
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),

          Positioned(
            left: 16,
            bottom: 96,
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

          if (showGuide && _locationStatus == 'granted')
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
                          if (_loadingDirections)
                            const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                          else
                            Transform.rotate(
                              angle: _bearingRadians(),
                              child: const Icon(Icons.navigation, color: Color(0xFF2E7D32)),
                            ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              'Faster internet ${_formatDistance(_bestNearbyDistanceMeters ?? 0)} '
                              '${_bestNearbyDirection ?? ''} away — '
                              '${_bestNearbySpeed?.toStringAsFixed(0)} Mbps (${_bestNearbyCarrier ?? ''})',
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
          FloatingActionButton(heroTag: 'locate', onPressed: _recenterOnMe, child: const Icon(Icons.my_location)),
        ],
      ),
    );
  }

  double _bearingRadians() {
    if (_myPosition == null || _bestNearbyPoint == null) return 0;
    final bearing = _distance.bearing(_myPosition!, _bestNearbyPoint!);
    return bearing * (3.14159265 / 180);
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