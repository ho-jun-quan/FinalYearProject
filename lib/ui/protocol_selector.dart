import 'dart:async';

import 'package:flutter/material.dart';

import '../l10n/locale_controller.dart';
import '../models/vehicle_protocol_catalog.dart';
import '../models/vehicle_protocol_option.dart';

class VehicleProtocolSelector extends StatefulWidget {
  const VehicleProtocolSelector({
    super.key,
    required this.options,
    this.selectedId,
  });

  final List<VehicleProtocolOption> options;
  final String? selectedId;

  @override
  State<VehicleProtocolSelector> createState() =>
      _VehicleProtocolSelectorState();
}

class _VehicleProtocolSelectorState extends State<VehicleProtocolSelector> {
  final _profileSearch = TextEditingController();
  Timer? _searchDebounce;
  String? _brand;
  String _profileQuery = '';
  bool _applying = false;

  static List<String> _words(String query) => query
      .trim()
      .toLowerCase()
      .split(RegExp(r'\s+'))
      .where((word) => word.isNotEmpty)
      .toList();

  void _searchChanged(String value) {
    _searchDebounce?.cancel();
    setState(() {});
    _searchDebounce = Timer(const Duration(milliseconds: 500), () {
      if (!mounted) return;
      setState(() => _profileQuery = value);
    });
  }

  void _openBrand(String brand) {
    _searchDebounce?.cancel();
    FocusScope.of(context).unfocus();
    setState(() {
      _brand = brand;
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
        title: const LocalizedText('Apply selected profile?'),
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
            child: const LocalizedText('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const LocalizedText('OK'),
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
    _profileSearch.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    Localizations.localeOf(context);
    final brand = _brand;
    final universalId = VehicleProtocolCatalog.defaultOption.id;
    final universal = widget.options
        .where((option) => option.id == universalId)
        .firstOrNull;
    final brandOptions = widget.options.where(
      (option) => option.id != universalId,
    );
    return PopScope<VehicleProtocolOption>(
      canPop: brand == null || _applying,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop) _showBrands();
      },
      child: Scaffold(
        appBar: AppBar(
          leading: BackButton(
            onPressed: brand == null
                ? () => Navigator.of(context).maybePop()
                : _showBrands,
          ),
          title: Text(brand ?? 'Connection profile'),
        ),
        body: SafeArea(
          top: false,
          child: brand == null
              ? ListView(
                  children: [
                    if (universal != null) _profileTile(universal),
                    for (final brand
                        in brandOptions.map((o) => o.brand).toSet()) ...[
                      const Divider(height: 1, indent: 16),
                      ListTile(
                        key: ValueKey('protocol_brand_${brand.toLowerCase()}'),
                        title: Text(brand),
                        minVerticalPadding: 16,
                        trailing: Icon(
                          brandOptions.any(
                                (option) =>
                                    option.brand == brand &&
                                    option.id == widget.selectedId,
                              )
                              ? Icons.check_circle
                              : Icons.chevron_right,
                        ),
                        onTap: () => _openBrand(brand),
                      ),
                    ],
                  ],
                )
              : _brandProfiles(brandOptions.where((o) => o.brand == brand)),
        ),
      ),
    );
  }

  Widget _brandProfiles(Iterable<VehicleProtocolOption> brandOptions) {
    final words = _words(_profileQuery);
    final options = brandOptions.where((option) {
      final name = option.name.toLowerCase();
      final description = option.description.toLowerCase();
      return words.every(
        (word) => name.contains(word) || description.contains(word),
      );
    }).toList();
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.all(16),
          child: TextField(
            key: const ValueKey('protocol_profile_search'),
            controller: _profileSearch,
            onChanged: _searchChanged,
            decoration: InputDecoration(
              hintText: 'Search connection profiles',
              prefixIcon: const Icon(Icons.search),
              suffixIcon: _profileSearch.text.isEmpty
                  ? null
                  : IconButton(
                      tooltip: CarCareLocale.text('Clear search'),
                      icon: const Icon(Icons.clear),
                      onPressed: () {
                        _profileSearch.clear();
                        _searchChanged('');
                      },
                    ),
              border: const OutlineInputBorder(),
            ),
          ),
        ),
        const Divider(height: 1),
        Expanded(
          child: options.isEmpty
              ? const Center(child: LocalizedText('No matching profiles'))
              : ListView.separated(
                  keyboardDismissBehavior:
                      ScrollViewKeyboardDismissBehavior.onDrag,
                  itemCount: options.length,
                  separatorBuilder: (_, _) =>
                      const Divider(height: 1, indent: 16),
                  itemBuilder: (context, index) => _profileTile(options[index]),
                ),
        ),
      ],
    );
  }

  Widget _profileTile(VehicleProtocolOption option) {
    final selected = option.id == widget.selectedId;
    return ListTile(
      key: ValueKey('protocol_option_${option.id}'),
      title: Text(option.name),
      minVerticalPadding: 14,
      selected: selected,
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
            const LocalizedText('Vehicle connection unavailable'),
        ],
      ),
      trailing: Icon(selected ? Icons.check_circle : Icons.chevron_right),
      onTap: () => _showProfile(option),
    );
  }
}
