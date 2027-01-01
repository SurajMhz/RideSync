// The screen for riding alone. Music comes from LibraryController, GPS numbers
// from RideRecorder. Both keep going when this screen is closed or locked.
import 'package:geolocator/geolocator.dart';
import 'package:material_ui/material_ui.dart';
import 'package:share_plus/share_plus.dart';

import '../../core/models/playback_command.dart';
import '../../core/ride/ride_controller.dart';
import '../home/ride_art.dart';
import '../library/library_controller.dart';
import '../library/solo_queue.dart';
import 'ride_history_screen.dart';
import 'ride_log.dart';
import 'ride_recorder.dart';

const _smooth = Duration(milliseconds: 200);

class SoloRideScreen extends StatefulWidget {
  const SoloRideScreen({
    super.key,
    required this.controller,
    required this.library,
    required this.recorder,
    required this.onChooseSongs,
  });

  final RideController controller;
  final LibraryController library;
  final RideRecorder recorder;
  final Future<void> Function() onChooseSongs;

  @override
  State<SoloRideScreen> createState() => _SoloRideScreenState();
}

class _SoloRideScreenState extends State<SoloRideScreen> {
  double? _drag;
  bool _locating = false;

  LibraryController get _library => widget.library;
  RideRecorder get _recorder => widget.recorder;

  @override
  Widget build(BuildContext context) => Scaffold(
    body: SafeArea(
      child: ListenableBuilder(
        listenable: Listenable.merge([widget.controller, _recorder, _library]),
        builder: (context, _) => ListView(
          padding: const EdgeInsets.all(24),
          children: [
            _header(context),
            const SizedBox(height: 24),
            if (_library.soloTrack == null)
              if (_recorder.recording)
                const Text('Recording without music.')
              else
                OutlinedButton.icon(
                  icon: const Icon(Icons.library_music_outlined),
                  onPressed: () => _run(widget.onChooseSongs),
                  label: const Text('Choose songs'),
                )
            else
              ..._player(context),
            if (widget.controller.needsOutputCheck)
              TextButton(
                onPressed: widget.controller.checkOutput,
                child: const Text('I checked my earphones while parked'),
              ),
            const SizedBox(height: 24),
            AnimatedSize(
              duration: MediaQuery.disableAnimationsOf(context)
                  ? Duration.zero
                  : _smooth,
              curve: Curves.easeOut,
              alignment: Alignment.topCenter,
              child: _recorder.recording
                  ? _numbers(context)
                  : _recordButton(context),
            ),
            const SizedBox(height: 12),
            ExpansionTile(
              title: const Text('Ride tools'),
              tilePadding: EdgeInsets.zero,
              expandedCrossAxisAlignment: CrossAxisAlignment.start,
              expansionAnimationStyle: MediaQuery.disableAnimationsOf(context)
                  ? AnimationStyle.noAnimation
                  : null,
              children: [
                TextButton.icon(
                  onPressed: _directions,
                  icon: const Icon(Icons.directions_outlined, size: 20),
                  label: const Text('Directions'),
                ),
                TextButton.icon(
                  onPressed: _locating ? null : _shareLocation,
                  icon: const Icon(Icons.my_location, size: 20),
                  label: Text(_locating ? 'Finding you…' : 'Share my location'),
                ),
                TextButton.icon(
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => RideHistoryScreen(recorder: _recorder),
                    ),
                  ),
                  icon: const Icon(Icons.history, size: 20),
                  label: const Text('Ride history'),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              'Set up while parked. Use earbud controls on the move.',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
        ),
      ),
    ),
  );

  Widget _header(BuildContext context) => Row(
    children: [
      Expanded(
        child: Text(
          _library.solo.length == 0
              ? 'Solo ride'
              : 'Solo ride · ${_library.solo.position} of ${_library.solo.length}',
          style: Theme.of(context).textTheme.labelMedium?.copyWith(
            color: Theme.of(context).colorScheme.secondary,
            letterSpacing: 0.4,
          ),
        ),
      ),
      if (!_recorder.recording && _library.soloTrack != null)
        IconButton(
          tooltip: 'Choose songs',
          onPressed: () => _run(widget.onChooseSongs),
          icon: const Icon(Icons.library_music_outlined),
        ),
      IconButton(
        tooltip: 'Back. Music and recording continue',
        onPressed: () => Navigator.pop(context),
        icon: const Icon(Icons.keyboard_arrow_down),
        constraints: const BoxConstraints.tightFor(width: 48, height: 48),
      ),
    ],
  );

  List<Widget> _player(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final track = _library.soloTrack!;
    final solo = _library.solo;
    final playing = widget.controller.state.audioState.isPlaying;
    final duration = track.durationMs.toDouble();
    final position = (_drag ?? _library.soloPositionMs.toDouble()).clamp(
      0.0,
      duration,
    );
    return [
      SongHeading(title: track.title, artist: track.artist, id: track.id),
      const SizedBox(height: 16),
      Slider(
        value: position,
        max: duration > 0 ? duration : 1,
        onChanged: duration > 0
            ? (value) => setState(() => _drag = value)
            : null,
        onChangeEnd: (value) async {
          await _run(
            () => _library.submitLocalPlaybackAction(
              PlaybackAction.seek,
              positionMs: value.round(),
            ),
          );
          if (mounted) setState(() => _drag = null);
        },
      ),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(_clock(position), style: text.bodySmall),
            Text(_clock(duration), style: text.bodySmall),
          ],
        ),
      ),
      const SizedBox(height: 20),
      // Tall enough to hit with gloves on.
      SizedBox(
        height: 84,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _skip('Previous song', Icons.skip_previous, _library.previous),
            const SizedBox(width: 10),
            Expanded(
              flex: 2,
              child: FilledButton(
                onPressed: () => _run(
                  () => _library.submitLocalPlaybackAction(
                    playing ? PlaybackAction.pause : PlaybackAction.play,
                  ),
                ),
                child: Icon(
                  playing ? Icons.pause : Icons.play_arrow,
                  size: 44,
                  semanticLabel: playing ? 'Pause' : 'Play',
                ),
              ),
            ),
            const SizedBox(width: 10),
            _skip(
              'Next song',
              Icons.skip_next,
              () => _library.submitLocalPlaybackAction(PlaybackAction.next),
            ),
          ],
        ),
      ),
      const SizedBox(height: 8),
      Wrap(
        spacing: 8,
        children: [
          TextButton.icon(
            onPressed: () => _library.setShuffle(!solo.shuffle),
            icon: const Icon(Icons.shuffle, size: 20),
            label: Text(solo.shuffle ? 'Shuffle: on' : 'Shuffle: off'),
          ),
          TextButton.icon(
            onPressed: () => _library.setRepeat(
              SoloRepeat.values[(solo.repeat.index + 1) % 3],
            ),
            icon: Icon(
              solo.repeat == SoloRepeat.one ? Icons.repeat_one : Icons.repeat,
              size: 20,
            ),
            label: Text('Repeat: ${solo.repeat.name}'),
          ),
        ],
      ),
    ];
  }

  Widget _skip(String label, IconData icon, Future<void> Function() action) =>
      Expanded(
        child: OutlinedButton(
          onPressed: () => _run(action),
          child: Icon(icon, size: 34, semanticLabel: label),
        ),
      );

  Widget _recordButton(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      OutlinedButton.icon(
        onPressed: _recorder.busy ? null : () => _run(_recorder.start),
        icon: const Icon(Icons.fiber_manual_record, size: 18),
        label: const Text('Record this ride'),
      ),
      const SizedBox(height: 6),
      Text(
        'GPS records distance and speed on this phone.',
        style: Theme.of(context).textTheme.bodySmall,
      ),
    ],
  );

  Widget _numbers(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final stats = _recorder.stats;
    final speed = _recorder.speed;
    Widget number(String label, String value) => Expanded(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(value, style: text.titleMedium),
          Text(label, style: text.bodySmall),
        ],
      ),
    );
    return DecoratedBox(
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surface,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              speed == null ? '– km/h' : kmPerHour(speed),
              style: text.headlineMedium?.copyWith(fontSize: 44),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                number('Distance', kilometers(stats.meters)),
                number('Moving', rideTime(stats.movingMs)),
              ],
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                number('Average', kmPerHour(stats.averageSpeed)),
                number('Top', kmPerHour(stats.topSpeed)),
              ],
            ),
            if (_recorder.problem case final problem?) ...[
              const SizedBox(height: 12),
              Text(problem, style: text.bodySmall),
            ],
            const SizedBox(height: 16),
            OutlinedButton(
              onPressed: _finish,
              child: const Text('Finish recording'),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _finish() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Finish recording?'),
        content: const Text('Your ride is saved to history. Music continues.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Keep recording'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Finish'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await _run(() async {
      final saved = await _recorder.finish();
      _message(
        saved
            ? 'Ride saved · ${kilometers(_recorder.stats.meters)}'
            : _recorder.problem ??
                  'No movement was recorded, so nothing was saved.',
      );
    });
  }

  Future<void> _directions() async {
    var place = '';
    final destination = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Where to?'),
        scrollable: true,
        content: TextField(
          autofocus: true,
          textInputAction: TextInputAction.go,
          decoration: const InputDecoration(
            labelText: 'Place or address',
            helperText: 'Opens your maps app. Music keeps playing.',
            helperMaxLines: 2,
          ),
          onChanged: (value) => place = value,
          onSubmitted: (value) => Navigator.pop(context, value),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, place),
            child: const Text('Open maps'),
          ),
        ],
      ),
    );
    if (destination == null || destination.trim().isEmpty) return;
    await _run(() => openMaps('dir', {'destination': destination.trim()}));
  }

  Future<void> _shareLocation() async {
    final box = context.findRenderObject() as RenderBox;
    final anchor = box.localToGlobal(Offset.zero) & box.size;
    setState(() => _locating = true);
    await _run(() async {
      final here = await currentPosition();
      await SharePlus.instance.share(
        ShareParams(
          text:
              'I’m here: https://www.google.com/maps/search/?api=1&query=${here.latitude},${here.longitude}',
          sharePositionOrigin: anchor,
        ),
      );
    });
    if (mounted) setState(() => _locating = false);
  }

  Future<void> _run(Future<void> Function() action) async {
    try {
      await action();
    } on LocationBlocked catch (error) {
      _message(error.message, settings: true);
    } on StateError catch (error) {
      _message(error.message);
    } on Object {
      _message('That did not work. Try again while parked.');
    }
  }

  void _message(String text, {bool settings = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(text),
        action: settings
            ? const SnackBarAction(
                label: 'Settings',
                onPressed: Geolocator.openAppSettings,
              )
            : null,
      ),
    );
  }

  static String _clock(double milliseconds) {
    final seconds = milliseconds ~/ 1000;
    return '${seconds ~/ 60}:${(seconds % 60).toString().padLeft(2, '0')}';
  }
}
