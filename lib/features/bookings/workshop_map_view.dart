import 'package:carcare_mobileapp/l10n/locale_controller.dart';
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/widgets/common.dart';
import 'bookings.dart';

/// Presentation only: directory, filters, favourites and booking selection stay
/// owned by the shared appointment picker.
class WorkshopMapView extends StatefulWidget {
  const WorkshopMapView({
    super.key,
    required this.workshops,
    required this.onWorkshopTap,
    required this.onShowList,
    required this.unmappedCount,
    this.latitude,
    this.longitude,
    this.selectedWorkshopId,
    this.selectedWorkshopDetails,
  });

  // The picker supplies only workshops with finite, in-range coordinates.
  final List<Workshop> workshops;
  final ValueChanged<Workshop> onWorkshopTap;
  final VoidCallback onShowList;
  final int unmappedCount;
  final double? latitude;
  final double? longitude;
  final String? selectedWorkshopId;
  final Widget? selectedWorkshopDetails;

  @override
  State<WorkshopMapView> createState() => _WorkshopMapViewState();
}

class _WorkshopMapViewState extends State<WorkshopMapView> {
  final _controller = MapController();
  NetworkTileProvider? _tileProvider;
  Timer? _loadingTimer;
  bool _ready = false;
  bool _loading = true;
  bool _tileError = false;
  int _tileGeneration = 0;
  bool _tileStatusPending = false;
  bool _pendingTileError = false;

  LatLng? get _userLocation =>
      widget.latitude == null || widget.longitude == null
      ? null
      : LatLng(widget.latitude!, widget.longitude!);

  bool get _hasMap => widget.workshops.isNotEmpty || _userLocation != null;

  LatLng _point(Workshop workshop) =>
      LatLng(workshop.latitude!, workshop.longitude!);

  Workshop? get _selected => widget.workshops
      .where((w) => w.id == widget.selectedWorkshopId)
      .firstOrNull;

  List<LatLng> get _nearbyPoints => [
    ?_userLocation,
    // Distances have already been sorted by the picker. Avoid fitting a whole
    // country when GPS is available; every filtered pin is still on the map.
    for (final workshop
        in _userLocation == null ? widget.workshops : widget.workshops.take(8))
      _point(workshop),
  ];

  @override
  void initState() {
    super.initState();
    if (_hasMap) _startLoadingTimer();
  }

  NetworkTileProvider _newTileProvider() => NetworkTileProvider(
    // Native requests identify the actual app. Browsers retain their own
    // User-Agent and Referer. The built-in disk cache honours HTTP freshness
    // and revalidation headers; do not override it or add no-cache headers.
    headers: kIsWeb
        ? {}
        : {'User-Agent': 'CarCare/1.0 (com.example.carcare_mobileapp)'},
  );

  void _startLoadingTimer() {
    _loadingTimer?.cancel();
    _loadingTimer = Timer(const Duration(seconds: 20), () {
      if (mounted && _loading) {
        setState(() {
          _loading = false;
          _tileError = true;
        });
      }
    });
  }

  @override
  void didUpdateWidget(covariant WorkshopMapView oldWidget) {
    super.didUpdateWidget(oldWidget);
    final hadMap =
        oldWidget.workshops.isNotEmpty ||
        (oldWidget.latitude != null && oldWidget.longitude != null);
    if (_hasMap != hadMap) {
      _tileGeneration++;
      _ready = false;
      _tileProvider = null;
      _loading = true;
      _tileError = false;
      _tileStatusPending = false;
      _pendingTileError = false;
      _loadingTimer?.cancel();
      if (_hasMap) _startLoadingTimer();
    }
    if (!_hasMap) return;
    final coordinatesChanged = !listEquals(
      oldWidget.workshops.map((w) => (w.id, w.latitude, w.longitude)).toList(),
      widget.workshops.map((w) => (w.id, w.latitude, w.longitude)).toList(),
    );
    if (coordinatesChanged ||
        oldWidget.latitude != widget.latitude ||
        oldWidget.longitude != widget.longitude ||
        oldWidget.selectedWorkshopId != widget.selectedWorkshopId) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_ready) return;
        final selected = _selected;
        if (selected != null) {
          _controller.move(_point(selected), _controller.camera.zoom);
        } else {
          _showNearby();
        }
      });
    }
  }

  void _showNearby() {
    if (!_ready) return;
    final points = _nearbyPoints;
    if (points.isEmpty) return;
    _controller.fitCamera(
      CameraFit.bounds(
        bounds: LatLngBounds.fromPoints(points),
        padding: const EdgeInsets.all(40),
        minZoom: 2,
        maxZoom: 14,
      ),
    );
  }

  void _zoom(double change) {
    if (!_ready) return;
    final camera = _controller.camera;
    _controller.move(camera.center, (camera.zoom + change).clamp(2.0, 19.0));
  }

  void _tileFinished(bool failed, int generation) {
    if (generation != _tileGeneration ||
        (!_loading && (!failed || _tileError))) {
      return;
    }
    _pendingTileError |= failed;
    if (_tileStatusPending) return;
    _tileStatusPending = true;
    // Tile builders run during layout. Coalesce their notifications and update
    // the surrounding loading/error UI after the current frame.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || generation != _tileGeneration) return;
      _loadingTimer?.cancel();
      setState(() {
        _loading = false;
        _tileError |= _pendingTileError;
        _tileStatusPending = false;
        _pendingTileError = false;
      });
    });
  }

  void _retryTiles() {
    setState(() {
      _tileGeneration++;
      // Replacing the layer disposes its old provider and cancels requests.
      // Successful cached tiles remain available; there is no cache purge.
      _tileProvider = _newTileProvider();
      _loading = true;
      _tileError = false;
      _tileStatusPending = false;
      _pendingTileError = false;
    });
    _startLoadingTimer();
  }

  Future<void> _openAttribution() async {
    const copyrightUrl = 'https://www.openstreetmap.org/copyright';
    try {
      if (await launchUrl(
        Uri.parse(copyrightUrl),
        mode: LaunchMode.externalApplication,
      )) {
        return;
      }
    } catch (_) {
      // A missing browser does not prevent workshop selection.
    }
    if (mounted) {
      showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          title: const LocalizedText('OpenStreetMap attribution'),
          content: const SelectableText(
            '\u00a9 OpenStreetMap contributors\n$copyrightUrl',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const LocalizedText('Close'),
            ),
          ],
        ),
      );
    }
  }

  @override
  void dispose() {
    _loadingTimer?.cancel();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    Localizations.localeOf(context);
    final colors = Theme.of(context).colorScheme;
    if (!_hasMap) {
      return ContentList(
        children: [
          MessageCard(
            'No workshops with valid map locations match your filters. '
            'Workshops without coordinates can still be selected in List.',
            action: TextButton(
              onPressed: widget.onShowList,
              child: const LocalizedText('Show List'),
            ),
          ),
        ],
      );
    }
    final points = _nearbyPoints;
    final selected = _selected;
    final generation = _tileGeneration;
    return LayoutBuilder(
      builder: (context, constraints) => Column(
        children: [
          ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: constraints.maxHeight * 0.25,
            ),
            child: SingleChildScrollView(
              child: Column(
                children: [
                  if (widget.unmappedCount > 0 || widget.workshops.isEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 20,
                        vertical: 4,
                      ),
                      child: Text(
                        widget.workshops.isEmpty
                            ? 'No workshops with map locations match your filters. Try List.'
                            : '${widget.unmappedCount} workshop(s) without map locations are available in List.',
                      ),
                    ),
                  if (_loading)
                    const LinearProgressIndicator(
                      semanticsLabel: 'Loading map',
                    ),
                  if (_tileError)
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      child: Row(
                        children: [
                          const Expanded(
                            child: LocalizedText(
                              'Some map tiles could not load. Check your connection or use List.',
                            ),
                          ),
                          TextButton(
                            onPressed: _retryTiles,
                            child: const LocalizedText('Retry map'),
                          ),
                          TextButton(
                            onPressed: widget.onShowList,
                            child: const LocalizedText('List'),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
          ),
          Expanded(
            child: Stack(
              children: [
                FlutterMap(
                  mapController: _controller,
                  options: MapOptions(
                    initialCenter: selected == null
                        ? points.first
                        : _point(selected),
                    initialZoom: 14,
                    initialCameraFit: selected != null
                        ? null
                        : CameraFit.bounds(
                            bounds: LatLngBounds.fromPoints(points),
                            padding: const EdgeInsets.all(40),
                            minZoom: 2,
                            maxZoom: 14,
                          ),
                    minZoom: 2,
                    maxZoom: 19,
                    onMapReady: () => _ready = true,
                    interactionOptions: const InteractionOptions(
                      flags: InteractiveFlag.all & ~InteractiveFlag.rotate,
                    ),
                  ),
                  children: [
                    TileLayer(
                      key: ValueKey(generation),
                      urlTemplate:
                          'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                      userAgentPackageName: 'com.example.carcare_mobileapp',
                      tileProvider: _tileProvider ??= _newTileProvider(),
                      // Only request tiles the user is viewing. No bulk, offline,
                      // retina-simulation or background prefetch requests.
                      panBuffer: 0,
                      maxNativeZoom: 19,
                      evictErrorTileStrategy: EvictErrorTileStrategy.notVisible,
                      errorTileCallback: (_, _, _) =>
                          _tileFinished(true, generation),
                      tileBuilder: (context, tileWidget, tile) {
                        if (tile.loadFinishedAt != null) {
                          _tileFinished(tile.loadError, generation);
                        }
                        return tileWidget;
                      },
                    ),
                    MarkerLayer(
                      markers: [
                        for (final workshop in widget.workshops)
                          Marker(
                            key: ValueKey(workshop.id),
                            point: _point(workshop),
                            width: 48,
                            height: 48,
                            alignment: Alignment.topCenter,
                            child: Semantics(
                              selected:
                                  workshop.id == widget.selectedWorkshopId,
                              child: IconButton(
                                tooltip:
                                    '${workshop.name}${workshop.isFavourite ? ', favourite' : ''}',
                                padding: EdgeInsets.zero,
                                onPressed: () => widget.onWorkshopTap(workshop),
                                icon: Stack(
                                  children: [
                                    Icon(
                                      Icons.location_on,
                                      size: 44,
                                      color:
                                          workshop.id ==
                                              widget.selectedWorkshopId
                                          ? colors.secondary
                                          : colors.primary,
                                    ),
                                    if (workshop.isFavourite)
                                      Positioned(
                                        right: 0,
                                        top: 0,
                                        child: Icon(
                                          Icons.favorite,
                                          size: 16,
                                          color: colors.onPrimaryContainer,
                                        ),
                                      ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        if (_userLocation case final location?)
                          Marker(
                            point: location,
                            width: 24,
                            height: 24,
                            child: Tooltip(
                              message: 'Your current location',
                              child: Semantics(
                                label: 'Your current location',
                                child: Container(
                                  decoration: BoxDecoration(
                                    color: Colors.blue,
                                    shape: BoxShape.circle,
                                    border: Border.all(
                                      color: Colors.white,
                                      width: 3,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ],
                ),
                Positioned(
                  top: 8,
                  right: 8,
                  child: Material(
                    color: colors.surface,
                    borderRadius: BorderRadius.circular(12),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        IconButton(
                          tooltip: CarCareLocale.text('Zoom in'),
                          onPressed: () => _zoom(1),
                          icon: const Icon(Icons.add),
                        ),
                        IconButton(
                          tooltip: CarCareLocale.text('Zoom out'),
                          onPressed: () => _zoom(-1),
                          icon: const Icon(Icons.remove),
                        ),
                        IconButton(
                          tooltip: CarCareLocale.text('Show nearby workshops'),
                          onPressed: _showNearby,
                          icon: const Icon(Icons.center_focus_strong),
                        ),
                        if (_userLocation != null)
                          IconButton(
                            tooltip: CarCareLocale.text('Show my location'),
                            onPressed: () {
                              if (_ready) _controller.move(_userLocation!, 14);
                            },
                            icon: const Icon(Icons.my_location),
                          ),
                      ],
                    ),
                  ),
                ),
                // Always visible, including during loading and tile errors. Details
                // sit below the map and cannot obscure the attribution.
                Positioned(
                  bottom: 0,
                  right: 0,
                  left: 0,
                  child: Align(
                    alignment: Alignment.bottomRight,
                    child: Material(
                      color: colors.surface,
                      child: TextButton(
                        onPressed: _openAttribution,
                        child: const Text('\u00a9 OpenStreetMap contributors'),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          if (widget.selectedWorkshopDetails case final details?)
            ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: constraints.maxHeight * 0.45,
              ),
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(8),
                child: details,
              ),
            ),
        ],
      ),
    );
  }
}
