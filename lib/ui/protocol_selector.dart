import 'dart:async';

import 'package:flutter/material.dart';

import '../models/vehicle_protocol_option.dart';

class VehicleProtocolSelector extends StatefulWidget {
  const VehicleProtocolSelector({
    super.key,
    required this.options,
    this.selectedId,
    this.showAllObdProtocols = false,
  });

  final List<VehicleProtocolOption> options;
  final String? selectedId;
  final bool showAllObdProtocols;

  @override
  State<VehicleProtocolSelector> createState() =>
      _VehicleProtocolSelectorState();
}

class _VehicleProtocolSelectorState extends State<VehicleProtocolSelector>
    with SingleTickerProviderStateMixin {
  static const _brands = ['Proton', 'Toyota'];
  static const _toyotaHint =
      "If you can't find a profile for your model, choose a profile by years:\n"
      'OBD-II / EOBD ~1999-2008 K-Line/KWP + extra sensors\n'
      'OBD-II / EOBD ~2006-2009 CAN + extra sensors\n'
      'OBD-II / EOBD ~2010-2022 CAN + extra sensors\n'
      'OBD-II / EOBD ~2016 - n.d. CAN + extra sensors\n'
      'Periods are not exact and overlap.\n'
      'If you have a Japanese domestic market car with a CAN bus, use JOBD JDM CAN.\n'
      "If you don't know what to choose - select OBDII/EOBD (the very first item in the list).\n\n"
      'CarCare provides standard OBD readings only. Extra sensors and custom '
      'readers, including JOBD, are not included.';
  final _brandSearch = TextEditingController();
  final _profileSearch = TextEditingController();
  late final TabController _toyotaTabs;
  int _lastToyotaTabIndex = 0;
  Timer? _searchDebounce;
  String? _brand;
  String _brandQuery = '';
  String _profileQuery = '';
  bool _applying = false;

  bool get _showObdProtocols => _brand == 'Toyota' && _toyotaTabs.index == 1;

  @override
  void initState() {
    super.initState();
    _toyotaTabs = TabController(length: 2, vsync: this)
      ..addListener(_toyotaTabChanged);
  }

  VehicleProtocolOption? get _selectedOption {
    for (final option in widget.options) {
      if (option.id == widget.selectedId) return option;
    }
    return null;
  }

  static List<String> _words(String query) => query
      .trim()
      .toLowerCase()
      .split(RegExp(r'\s+'))
      .where((word) => word.isNotEmpty)
      .toList();

  void _searchChanged(String value, {required bool profiles}) {
    _searchDebounce?.cancel();
    setState(() {});
    _searchDebounce = Timer(const Duration(milliseconds: 500), () {
      if (!mounted) return;
      setState(() {
        if (profiles) {
          _profileQuery = value;
        } else {
          _brandQuery = value;
        }
      });
    });
  }

  void _openBrand(String brand) {
    _searchDebounce?.cancel();
    FocusScope.of(context).unfocus();
    if (brand == 'Toyota') {
      final selected = _selectedOption;
      _lastToyotaTabIndex =
          selected != null &&
              selected.brand == 'Toyota' &&
              selected.isObdProtocol
          ? 1
          : 0;
      _toyotaTabs.index = _lastToyotaTabIndex;
    }
    setState(() {
      _brand = brand;
      _brandQuery = _brandSearch.text;
      _profileQuery = '';
      _profileSearch.clear();
    });
  }

  void _toyotaTabChanged() {
    if (_toyotaTabs.index == _lastToyotaTabIndex) return;
    _lastToyotaTabIndex = _toyotaTabs.index;
    if (_brand != 'Toyota') return;
    _searchDebounce?.cancel();
    FocusScope.of(context).unfocus();
    setState(() {
      _profileQuery = '';
      _profileSearch.clear();
    });
  }

  void _showBrands() {
    _searchDebounce?.cancel();
    FocusScope.of(context).unfocus();
    setState(() => _brand = null);
  }

  Future<void> _showProfile(VehicleProtocolOption option) async {
    FocusScope.of(context).unfocus();
    final apply = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Apply selected profile?'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(option.brand),
              const SizedBox(height: 8),
              Text(option.name, style: Theme.of(context).textTheme.titleMedium),
              if (option.description.isNotEmpty) ...[
                const SizedBox(height: 12),
                Text(option.description),
              ],
              const SizedBox(height: 16),
              Text(option.availability),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('OK'),
          ),
        ],
      ),
    );
    if (apply == true && mounted) {
      // Allow the selected result through PopScope; system back still returns
      // from the profile list to the brand list without applying anything.
      setState(() => _applying = true);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) Navigator.of(context).pop<VehicleProtocolOption>(option);
      });
    }
  }

  @override
  void dispose() {
    _searchDebounce?.cancel();
    _toyotaTabs.dispose();
    _brandSearch.dispose();
    _profileSearch.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final profiles = _brand != null;
    final search = profiles ? _profileSearch : _brandSearch;
    final words = _words(profiles ? _profileQuery : _brandQuery);
    final brands = _brands
        .where(
          (brand) => words.every((word) => brand.toLowerCase().contains(word)),
        )
        .toList();
    final options = widget.options
        .where(
          (option) =>
              option.brand == _brand &&
              (_brand != 'Toyota' ||
                  option.isObdProtocol == _showObdProtocols) &&
              (!_showObdProtocols || widget.showAllObdProtocols ||
                  option.elmProtocolNumber == 4) &&
              words.every(
                (word) =>
                    option.name.toLowerCase().contains(word) ||
                    option.description.toLowerCase().contains(word),
              ),
        )
        .toList();
    if (_showObdProtocols) {
      options.sort(
        (a, b) => (a.elmProtocolNumber ?? 10).compareTo(
          b.elmProtocolNumber ?? 10,
        ),
      );
    }
    final count = profiles ? options.length : brands.length;
    return PopScope<VehicleProtocolOption>(
      canPop: !profiles || _applying,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop) _showBrands();
      },
      child: Scaffold(
        appBar: AppBar(
          leading: BackButton(
            onPressed: profiles
                ? _showBrands
                : () => Navigator.of(context).maybePop(),
          ),
          title: Text(_brand ?? 'Connection profile'),
          actions: [
            if (_brand == 'Toyota' && !_showObdProtocols)
              IconButton(
                tooltip: 'Toyota profile guide',
                icon: const Icon(Icons.info_outline),
                onPressed: () => showDialog<void>(
                  context: context,
                  builder: (dialogContext) => AlertDialog(
                    title: const Text('Toyota profile guide'),
                    content: const SingleChildScrollView(
                      child: Text(_toyotaHint),
                    ),
                    actions: [
                      TextButton(
                        onPressed: () => Navigator.pop(dialogContext),
                        child: const Text('Close'),
                      ),
                    ],
                  ),
                ),
              ),
          ],
          bottom: _brand == 'Toyota'
              ? TabBar(
                  controller: _toyotaTabs,
                  tabs: const [
                    Tab(
                      key: ValueKey('toyota_vehicle_profiles_tab'),
                      text: 'Vehicle profiles',
                    ),
                    Tab(
                      key: ValueKey('toyota_obd_protocols_tab'),
                      text: 'OBD protocols',
                    ),
                  ],
                )
              : null,
        ),
        body: SafeArea(
          top: false,
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.all(16),
                child: TextField(
                  key: ValueKey(
                    profiles
                        ? 'protocol_profile_search'
                        : 'protocol_brand_search',
                  ),
                  controller: search,
                  onChanged: (value) =>
                      _searchChanged(value, profiles: profiles),
                  decoration: InputDecoration(
                    hintText: _showObdProtocols
                        ? 'Search OBD protocols'
                        : profiles
                        ? 'Search connection profiles'
                        : 'Search brand',
                    prefixIcon: const Icon(Icons.search),
                    suffixIcon: search.text.isEmpty
                        ? null
                        : IconButton(
                            tooltip: 'Clear search',
                            icon: const Icon(Icons.clear),
                            onPressed: () {
                              search.clear();
                              _searchChanged('', profiles: profiles);
                            },
                          ),
                    border: const OutlineInputBorder(),
                  ),
                ),
              ),
              const Divider(height: 1),
              Expanded(
                child: count == 0
                    ? Center(
                        child: Text(
                          _showObdProtocols
                              ? 'No matching protocols'
                              : profiles
                              ? 'No matching profiles'
                              : 'No matching brands',
                        ),
                      )
                    : ListView.separated(
                        keyboardDismissBehavior:
                            ScrollViewKeyboardDismissBehavior.onDrag,
                        itemCount: count,
                        separatorBuilder: (_, _) =>
                            const Divider(height: 1, indent: 16),
                        itemBuilder: (context, index) {
                          if (!profiles) {
                            final brand = brands[index];
                            return ListTile(
                              key: ValueKey(
                                'protocol_brand_${brand.toLowerCase()}',
                              ),
                              title: Text(brand),
                              minVerticalPadding: 16,
                              trailing: Icon(
                                brand == _selectedOption?.brand
                                    ? Icons.check_circle
                                    : Icons.chevron_right,
                              ),
                              onTap: () => _openBrand(brand),
                            );
                          }
                          final option = options[index];
                          return ListTile(
                            key: ValueKey('protocol_option_${option.id}'),
                            title: Text(option.name),
                            minVerticalPadding: 14,
                            subtitle: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                if (option.description.isNotEmpty)
                                  Text(
                                    option.description,
                                    maxLines: 3,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                if (!option.supported)
                                  const Text('Vehicle connection unavailable'),
                              ],
                            ),
                            trailing: Icon(
                              option.id == widget.selectedId
                                  ? Icons.check_circle
                                  : Icons.chevron_right,
                            ),
                            onTap: () => _showProfile(option),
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
}
