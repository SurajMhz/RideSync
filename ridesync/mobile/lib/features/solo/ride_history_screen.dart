// Finished solo rides from RideLog. Opened from the home and solo screens.
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import 'ride_log.dart';
import 'ride_recorder.dart';

enum _RideAction { parked, share, delete }

class RideHistoryScreen extends StatefulWidget {
  const RideHistoryScreen({super.key, required this.recorder});

  final RideRecorder recorder;

  @override
  State<RideHistoryScreen> createState() => _RideHistoryScreenState();
}

class _RideHistoryScreenState extends State<RideHistoryScreen> {
  late Future<List<SavedRide>> _rides = _load();

  Future<List<SavedRide>> _load() =>
      widget.recorder.log.list(recording: widget.recorder.file);

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Ride history')),
    body: SafeArea(
      child: FutureBuilder<List<SavedRide>>(
        future: _rides,
        builder: (context, result) {
          final rides = result.data;
          return AnimatedSwitcher(
            duration: const Duration(milliseconds: 200),
            child: result.hasError
                ? const _Note('Your rides could not be opened. Try again.')
                : rides == null
                ? const SizedBox.expand()
                : rides.isEmpty
                ? const _Note(
                    'No rides yet. Start a solo ride and tap Record this ride.',
                  )
                : _list(context, rides),
          );
        },
      ),
    ),
  );

  Widget _list(BuildContext context, List<SavedRide> rides) {
    final text = Theme.of(context).textTheme;
    final dates = MaterialLocalizations.of(context);
    final total = rides.fold(0.0, (sum, ride) => sum + ride.stats.meters);
    return ListView(
      padding: const EdgeInsets.fromLTRB(24, 8, 24, 24),
      children: [
        Text(kilometers(total), style: text.headlineMedium),
        Text(
          'across ${rides.length} ${rides.length == 1 ? 'ride' : 'rides'}',
          style: text.bodySmall,
        ),
        const SizedBox(height: 16),
        for (final ride in rides)
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(
              '${dates.formatMediumDate(ride.startedAt)} · '
              '${dates.formatTimeOfDay(TimeOfDay.fromDateTime(ride.startedAt))}',
              style: text.titleSmall,
            ),
            subtitle: Text(
              '${kilometers(ride.stats.meters)} · '
              '${rideTime(ride.stats.movingMs)} moving\n'
              'Average ${kmPerHour(ride.stats.averageSpeed)} · '
              'Top ${kmPerHour(ride.stats.topSpeed)}',
              style: text.bodySmall,
            ),
            isThreeLine: true,
            trailing: PopupMenuButton<_RideAction>(
              tooltip: 'Ride options',
              onSelected: (action) => _act(action, ride),
              itemBuilder: (_) => const [
                PopupMenuItem(
                  value: _RideAction.parked,
                  child: Text('Show where I parked'),
                ),
                PopupMenuItem(
                  value: _RideAction.share,
                  child: Text('Share route (GPX)'),
                ),
                PopupMenuItem(
                  value: _RideAction.delete,
                  child: Text('Delete ride'),
                ),
              ],
            ),
          ),
      ],
    );
  }

  Future<void> _act(_RideAction action, SavedRide ride) async {
    try {
      switch (action) {
        case _RideAction.parked:
          final end = ride.stats.last!;
          await openMaps('search', {
            'query': '${end.latitude},${end.longitude}',
          });
        case _RideAction.share:
          await _share(ride);
        case _RideAction.delete:
          await _delete(ride);
      }
    } on Object {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('That did not work. Try again.')),
      );
    }
  }

  Future<void> _share(SavedRide ride) async {
    final box = context.findRenderObject() as RenderBox;
    final anchor = box.localToGlobal(Offset.zero) & box.size;
    final folder = await (await getTemporaryDirectory()).createTemp(
      'ridesync-gpx-',
    );
    try {
      final day = ride.startedAt.toIso8601String().substring(0, 10);
      final file = await File('${folder.path}/RideSync-$day.gpx')
          .writeAsString(gpx(readPoints(ride.file)));
      await SharePlus.instance.share(
        ShareParams(
          files: [XFile(file.path, mimeType: 'application/gpx+xml')],
          sharePositionOrigin: anchor,
        ),
      );
    } finally {
      await folder.delete(recursive: true);
    }
  }

  Future<void> _delete(SavedRide ride) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete this ride?'),
        content: const Text('Its route and numbers are removed for good.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Keep'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Delete ride'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await widget.recorder.log.delete(ride);
    if (mounted) setState(() => _rides = _load());
  }
}

/// Opens the phone's maps app, or a browser when there is none.
Future<void> openMaps(String page, Map<String, String> query) async {
  final link = Uri.https('www.google.com', '/maps/$page/', {
    'api': '1',
    ...query,
  });
  if (!await launchUrl(link, mode: LaunchMode.externalApplication)) {
    throw StateError('No maps app could be opened.');
  }
}

class _Note extends StatelessWidget {
  const _Note(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Center(
    child: Padding(
      padding: const EdgeInsets.all(24),
      child: Text(text, textAlign: TextAlign.center),
    ),
  );
}
