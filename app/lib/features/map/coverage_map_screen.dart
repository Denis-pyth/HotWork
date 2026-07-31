import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import 'tile_repository.dart';

/// One flat color per carrier. Swap for exact brand colors later if you
/// want, but keep them visually distinct — that's what actually matters
/// for a glanceable "who controls this area" map.
const Map<String, Color> kCarrierColors = {
  'MTN': Color(0xFFF2B705),
  'Airtel': Color(0xFFE53935),
  'Glo': Color(0xFF2E7D32),
  'T2': Color(0xFF1565C0), // 9mobile
};

Color _colorFor(String carrier) =>
    kCarrierColors[carrier] ?? const Color(0xFF9E9E9E);

/// No API key, no billing account, no Google Cloud project needed — this
/// uses OpenStreetMap's free tile server. Swap the TileLayer's urlTemplate
/// for a Google/Mapbox tile URL later if you want a different base map;
/// nothing else in this file or the backend needs to change.
class CoverageMapScreen extends StatefulWidget {
  final String backendBaseUrl;
  final LatLng initialCenter;

  const CoverageMapScreen({
    super.key,
    required this.backendBaseUrl,
    // Defaults to Ile-Ife.
    this.initialCenter = const LatLng(7.5183, 4.5561),
  });

  @override
  State<CoverageMapScreen> createState() => _CoverageMapScreenState();
}

class _CoverageMapScreenState extends State<CoverageMapScreen> {
  late final TileRepository _repo =
      TileRepository(baseUrl: widget.backendBaseUrl);
  final MapController _mapController = MapController();

  List<Polygon> _polygons = [];
  bool _loading = false;
  Timer? _debounce;
  StreamSubscription<MapEvent>? _mapEventSub;

  @override
  void initState() {
    super.initState();
    // Debounced on ANY map event (pan, zoom, fling) rather than filtering
    // for a specific "move end" event type — more robust to flutter_map
    // API changes across versions, and the effect is the same: fetch once
    // things settle, not once per frame.
    _mapEventSub = _mapController.mapEventStream.listen((_) {
      _debounce?.cancel();
      _debounce = Timer(const Duration(milliseconds: 300), _loadTiles);
    });
    WidgetsBinding.instance.addPostFrameCallback((_) => _loadTiles());
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _mapEventSub?.cancel();
    super.dispose();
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
          final color = _colorFor(tile.carrier);
          return Polygon(
            points: [
              LatLng(tile.south, tile.west),
              LatLng(tile.south, tile.east),
              LatLng(tile.north, tile.east),
              LatLng(tile.north, tile.west),
            ],
            color: color.withOpacity(0.35),
            borderColor: color.withOpacity(0.8),
            borderStrokeWidth: 1,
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
                Container(
                  width: 14,
                  height: 14,
                  decoration: BoxDecoration(
                    color: _colorFor(tile.carrier),
                    shape: BoxShape.circle,
                  ),
                ),
                const SizedBox(width: 8),
                Text(tile.carrier,
                    style: Theme.of(context).textTheme.titleMedium),
              ],
            ),
            const SizedBox(height: 8),
            Text('${tile.avgDownloadMbps.toStringAsFixed(1)} Mbps avg download'),
            Text('${tile.sampleCount} test${tile.sampleCount == 1 ? '' : 's'} in this area'),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        FlutterMap(
          mapController: _mapController,
          options: MapOptions(
            initialCenter: widget.initialCenter,
            initialZoom: 14,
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
            ),
            PolygonLayer(polygons: _polygons),
            const RichAttributionWidget(
              attributions: [
                TextSourceAttribution('OpenStreetMap contributors'),
              ],
            ),
          ],
        ),
        if (_loading)
          const Positioned(
            top: 12,
            right: 12,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
      ],
    );
  }
}
