import 'package:carcare_mobileapp/l10n/locale_controller.dart';
import 'package:flutter/material.dart';

import '../../app/app_controller.dart';
import '../auth/account_gate.dart';
import '../../core/widgets/common.dart';

class CloudSyncScreen extends StatelessWidget {
  const CloudSyncScreen({super.key, required this.app});
  final AppController app;
  @override
  Widget build(BuildContext context) => AccountGate(
    app: app,
    builder: (_) => _CloudSyncScreenContent(app: app),
  );
}

class _CloudSyncScreenContent extends StatefulWidget {
  const _CloudSyncScreenContent({required this.app});
  final AppController app;
  @override
  State<_CloudSyncScreenContent> createState() => _CloudSyncScreenState();
}

class _CloudSyncScreenState extends State<_CloudSyncScreenContent> {
  late Future<List<Map<String, Object?>>> _pending = _load();
  late Future<List<Map<String, Object?>>> _archived = _loadArchived();
  bool _wasBusy = false;
  @override
  void initState() {
    super.initState();
    _wasBusy = widget.app.cloudSync!.busy;
    widget.app.cloudSync!.addListener(_syncChanged);
  }

  void _syncChanged() {
    if (mounted && widget.app.user != null && !widget.app.cloudSync!.busy) {
      setState(() {
        _pending = _load();
        if (_wasBusy) _archived = _loadArchived();
      });
    }
    _wasBusy = widget.app.cloudSync!.busy;
  }

  @override
  void dispose() {
    widget.app.cloudSync!.removeListener(_syncChanged);
    super.dispose();
  }

  Future<List<Map<String, Object?>>> _load() =>
      widget.app.cloudSync!.pending(widget.app.ownerId);
  Future<List<Map<String, Object?>>> _loadArchived() =>
      widget.app.cloudSync!.archivedVehicles(widget.app.ownerId);
  Future<void> _refresh() async {
    try {
      await widget.app.syncCloud();
    } finally {
      if (mounted && widget.app.user != null) {
        setState(() {
          _pending = _load();
          _archived = _loadArchived();
        });
      }
    }
  }

  Future<void> _resolve(Map<String, Object?> row, bool cloud) async {
    if (!await confirmAction(
      context,
      cloud ? 'Use cloud record?' : 'Use saved device changes?',
      cloud
          ? 'Replace the pending device change with the cloud record? If the cloud vehicle was removed, its saved records on this device will also be removed.'
          : 'Replace the cloud record with your saved device changes? This includes any mileage or service baseline in the pending change.',
    )) {
      return;
    }
    try {
      await widget.app.cloudSync!.resolve(
        widget.app.ownerId,
        row['id'] as String,
        useCloud: cloud,
      );
    } finally {
      if (mounted && widget.app.user != null) {
        setState(() => _pending = _load());
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    Localizations.localeOf(context);
    final sync = widget.app.cloudSync!;
    return Scaffold(
      appBar: AppBar(title: const LocalizedText('Cloud sync')),
      body: ListenableBuilder(
        listenable: sync,
        builder: (context, _) => ContentList(
          children: [
            MessageCard(sync.status, icon: Icons.cloud_outlined),
            const LocalizedText(
              'Vehicles, service intervals, completed services and recorded diagnostics sync with your account. Scanner pairing, preferences and chats stay on this device. Booking drafts are sent only when you submit them.',
            ),
            if (sync.lastSyncedAt != null)
              Text('Last synced: ${dateText(sync.lastSyncedAt!)}'),
            AsyncAction(label: 'Sync now', action: _refresh),
            FutureBuilder<List<Map<String, Object?>>>(
              future: _pending,
              builder: (context, snapshot) {
                if (snapshot.hasError) return MessageCard('${snapshot.error}');
                if (!snapshot.hasData) return const LinearProgressIndicator();
                final rows = snapshot.data!;
                if (rows.isEmpty) {
                  return const MessageCard('No changes waiting to upload.');
                }
                return Column(
                  children: [for (final row in rows) _record(row, sync.busy)],
                );
              },
            ),
            const SectionTitle('Archived vehicles'),
            FutureBuilder<List<Map<String, Object?>>>(
              future: _archived,
              builder: (context, snapshot) {
                if (snapshot.hasError) {
                  return const MessageCard(
                    'Connect to Supabase to load archived vehicles.',
                  );
                }
                if (!snapshot.hasData) return const LinearProgressIndicator();
                if (snapshot.data!.isEmpty) {
                  return const LocalizedText('No archived vehicles.');
                }
                return Column(
                  children: [
                    for (final row in snapshot.data!)
                      Card(
                        child: ListTile(
                          title: Text('${(row['data'] as Map)['plate']}'),
                          subtitle: Text(
                            '${(row['data'] as Map)['make']} ${(row['data'] as Map)['model']}',
                          ),
                          trailing: TextButton(
                            onPressed: sync.busy
                                ? null
                                : () async {
                                    try {
                                      await sync.restoreVehicle(
                                        widget.app.ownerId,
                                        row,
                                      );
                                      if (mounted) await _refresh();
                                    } catch (error) {
                                      if (context.mounted) {
                                        showError(context, error);
                                      }
                                    }
                                  },
                            child: const LocalizedText('Restore'),
                          ),
                        ),
                      ),
                  ],
                );
              },
            ),
          ],
        ),
      ),
    );
  }

  Widget _record(Map<String, Object?> row, bool busy) {
    final record = Map<String, Object?>.from(row['record'] as Map);
    final data = record['data'] is Map
        ? Map<String, Object?>.from(record['data'] as Map)
        : const <String, Object?>{};
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '${record['kind']} · ${data['plate'] ?? data['name'] ?? data['metric'] ?? record['vehicleId']}',
              style: Theme.of(context).textTheme.titleSmall,
            ),
            Text(
              record['deleted'] == true
                  ? 'Removal waiting to sync'
                  : 'Saved device change',
            ),
            if (row['error'] != null) ...[
              Text('${row['error']}'),
              if (!busy) ...[
                AsyncAction(
                  label: 'Use cloud record',
                  action: () => _resolve(row, true),
                ),
                if (row['errorCode'] == 'data_conflict')
                  AsyncAction(
                    label: 'Use saved device changes',
                    action: () => _resolve(row, false),
                  ),
              ],
            ],
          ],
        ),
      ),
    );
  }
}
