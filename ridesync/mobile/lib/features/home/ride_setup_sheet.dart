// Collect choices before creating a room. No permissions or connections until Create.
import 'package:material_ui/material_ui.dart';

import '../../core/models/ride_snapshot.dart';
import '../../core/ride/ride_controller.dart';

typedef RideSetup = ({RideMode mode, String? sessionId, String? descriptor});

class RideSetupSheet extends StatefulWidget {
  const RideSetupSheet({
    super.key,
    required this.controller,
    required this.selectedCount,
    required this.onLibrary,
    required this.onServer,
    this.retry,
  });
  final RideSetup? retry;
  final RideController controller;
  final int Function() selectedCount;
  final Future<void> Function() onLibrary;
  final Future<void> Function() onServer;

  @override
  State<RideSetupSheet> createState() => _RideSetupSheetState();
}

class _RideSetupSheetState extends State<RideSetupSheet> {
  late RideMode _mode = widget.retry?.mode ?? RideMode.nearby;
  late final _sessionId =
      widget.retry?.sessionId ?? widget.controller.newNearbySessionId();
  late final _descriptor = TextEditingController(
    text: widget.retry?.descriptor,
  );

  @override
  void dispose() {
    _descriptor.dispose();
    super.dispose();
  }

  Future<void> _edit(Future<void> Function() open) async {
    await open();
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final text = theme.textTheme;
    final count = widget.selectedCount();
    final nearby = _mode == RideMode.nearby;
    return SafeArea(
      top: false,
      child: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(
          24,
          0,
          24,
          24 + MediaQuery.viewInsetsOf(context).bottom,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('Create ride', style: text.headlineSmall),
            const SizedBox(height: 20),
            SegmentedButton<RideMode>(
              showSelectedIcon: false,
              segments: const [
                ButtonSegment(value: RideMode.nearby, label: Text('Nearby')),
                ButtonSegment(value: RideMode.online, label: Text('Online')),
              ],
              style: SegmentedButton.styleFrom(
                minimumSize: const Size(48, 48),
                selectedBackgroundColor: theme.colorScheme.onSurface,
                selectedForegroundColor: theme.colorScheme.surface,
              ),
              selected: {_mode},
              onSelectionChanged: (choice) =>
                  setState(() => _mode = choice.first),
            ),
            const SizedBox(height: 12),
            Text(
              nearby
                  ? 'Bluetooth · Works offline'
                  : 'Everyone uses the same ride server.',
              style: text.bodySmall,
            ),
            const SizedBox(height: 12),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.library_music_outlined),
              title: Text(
                count == 0
                    ? 'Choose songs'
                    : count == 1
                    ? '1 song'
                    : '$count songs',
              ),
              trailing: const Icon(Icons.chevron_right_rounded),
              onTap: () => _edit(widget.onLibrary),
            ),
            const Divider(),
            if (nearby)
              ExpansionTile(
                initiallyExpanded: widget.retry?.descriptor != null,
                tilePadding: EdgeInsets.zero,
                leading: const Icon(Icons.phonelink_setup_rounded),
                title: const Text('Backup host'),
                expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    'Optional. Give this ID to a rider using More options → Prepare backup.',
                    style: text.bodySmall,
                  ),
                  const SizedBox(height: 8),
                  SelectableText(_sessionId),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _descriptor,
                    autocorrect: false,
                    enableSuggestions: false,
                    minLines: 2,
                    maxLines: 4,
                    decoration: const InputDecoration(
                      labelText: 'Backup descriptor',
                      hintText: 'Paste the text from their phone',
                    ),
                  ),
                  const SizedBox(height: 12),
                ],
              )
            else
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.dns_outlined),
                title: const Text('Ride server'),
                subtitle: Text(
                  widget.controller.onlineServerUrl.authority,
                  style: text.bodySmall,
                ),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: widget.controller.canEditRideServer
                    ? () => _edit(widget.onServer)
                    : null,
              ),
            const SizedBox(height: 20),
            FilledButton(
              style: FilledButton.styleFrom(minimumSize: const Size(48, 56)),
              onPressed: count == 0
                  ? null
                  : () {
                      final value = _descriptor.text.trim();
                      Navigator.pop<RideSetup>(context, (
                        mode: _mode,
                        sessionId: nearby ? _sessionId : null,
                        descriptor: nearby && value.isNotEmpty ? value : null,
                      ));
                    },
              child: Text(nearby ? 'Create nearby ride' : 'Create online ride'),
            ),
          ],
        ),
      ),
    );
  }
}
