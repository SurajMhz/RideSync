// The full-screen player during a group ride. Opened by ride_lobby_screen.dart.
// It only shows RideController's state and calls its methods. It never touches the
// music itself, because every button works for the whole group.

import 'package:material_ui/material_ui.dart';

import '../../core/models/ride_snapshot.dart';
import '../../core/models/playback_command.dart';
import '../../core/ride/ride_controller.dart';
import '../home/ride_art.dart';
import '../ride_lobby/ride_recovery.dart';

class RidePlayerScreen extends StatefulWidget {
  const RidePlayerScreen({super.key, required this.controller});

  final RideController controller;

  @override
  State<RidePlayerScreen> createState() => _RidePlayerScreenState();
}

class _RidePlayerScreenState extends State<RidePlayerScreen> {
  double? _dragPosition;
  bool _leaving = false;

  @override
  Widget build(BuildContext context) => StreamBuilder<RideControllerState>(
    stream: widget.controller.events,
    initialData: widget.controller.state,
    builder: (context, _) {
      final state = widget.controller.state;
      final snapshot = state.snapshot;
      if (snapshot == null) {
        return Scaffold(
          body: SafeArea(
            child: Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Text('No active ride on this phone.'),
                    const SizedBox(height: 12),
                    OutlinedButton(
                      onPressed: () => Navigator.pop(context),
                      child: const Text('Back to RideSync'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      }
      final track = snapshot.currentTrack;
      final duration = (track?.durationMs ?? state.audioState.durationMs ?? 0)
          .toDouble();
      final position = (_dragPosition ?? state.audioState.positionMs.toDouble())
          .clamp(0, duration > 0 ? duration : 1)
          .toDouble();
      final connected = state.controlsConnected;
      final colors = Theme.of(context).colorScheme;
      final mode = snapshot.mode == RideMode.online ? 'Online' : 'Nearby';
      final riderCount = snapshot.participantIds.length;
      final status = connected
          ? 'Connected · $mode · $riderCount ${riderCount == 1 ? 'rider' : 'riders'}'
          : 'Group controls unavailable';
      final isPlaying = snapshot.isPlaying;
      return Scaffold(
        body: SafeArea(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(24, 24, 24, 24),
            children: [
              Row(
                children: [
                  Icon(
                    Icons.circle,
                    size: 10,
                    color: connected ? colors.secondary : colors.tertiary,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      status,
                      style: Theme.of(context).textTheme.labelMedium?.copyWith(
                        color: connected ? colors.secondary : colors.primary,
                        letterSpacing: 0.4,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: state.isHost ? 'End ride' : 'Leave ride',
                    onPressed: _leaving ? null : () => _leave(state),
                    icon: const Icon(Icons.close),
                    constraints: const BoxConstraints.tightFor(
                      width: 48,
                      height: 48,
                    ),
                  ),
                ],
              ),
              RideRecovery(controller: widget.controller, busy: _leaving),
              const SizedBox(height: 24),
              SongHeading(
                title: track?.title ?? 'Current track unavailable',
                artist: track?.artist ?? '',
                id: track?.id ?? '',
              ),
              if (state.syncMessage != null) ...[
                const SizedBox(height: 12),
                Text(
                  state.syncMessage!,
                  style: Theme.of(context).textTheme.bodyMedium,
                ),
              ],
              const SizedBox(height: 24),
              Slider(
                value: duration <= 0 ? 0 : position,
                min: 0,
                max: duration <= 0 ? 1 : duration,
                onChangeStart: connected && duration > 0
                    ? (value) => setState(() => _dragPosition = value)
                    : null,
                onChanged: connected && duration > 0
                    ? (value) => setState(() => _dragPosition = value)
                    : null,
                onChangeEnd: connected && duration > 0
                    ? (value) async {
                        setState(() => _dragPosition = null);
                        await widget.controller.submitPlaybackAction(
                          PlaybackAction.seek,
                          positionMs: value.round(),
                        );
                      }
                    : null,
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      _time(position.round()),
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                    Text(
                      _time(duration.round()),
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 20),
              Text(
                'Group controls',
                style: Theme.of(context).textTheme.titleSmall,
              ),
              const SizedBox(height: 12),
              LayoutBuilder(
                builder: (context, constraints) {
                  const gap = 12.0;
                  final half = (constraints.maxWidth - gap) / 2;
                  // Allow for the icon, padding and the longer Pause label.
                  final fontSize = Theme.of(context)
                      .textTheme
                      .titleSmall!
                      .fontSize!;
                  final minWidth =
                      44 + 5 * MediaQuery.textScalerOf(context).scale(fontSize);
                  final width = half >= minWidth ? half : constraints.maxWidth;
                  return Wrap(
                    spacing: gap,
                    runSpacing: gap,
                    children: [
                      SizedBox(
                        width: width,
                        child: FilledButton.icon(
                          style: FilledButton.styleFrom(
                            minimumSize: const Size(48, 64),
                            padding: const EdgeInsets.symmetric(horizontal: 6),
                          ),
                          onPressed: connected
                              ? () => widget.controller.submitPlaybackAction(
                                  isPlaying
                                      ? PlaybackAction.pause
                                      : PlaybackAction.play,
                                )
                              : null,
                          icon: Icon(
                            isPlaying
                                ? Icons.pause_rounded
                                : Icons.play_arrow_rounded,
                          ),
                          label: Text(
                            isPlaying ? 'Pause' : 'Play',
                            semanticsLabel: isPlaying
                                ? 'Pause for everyone'
                                : 'Play for everyone',
                          ),
                        ),
                      ),
                      SizedBox(
                        width: width,
                        child: OutlinedButton.icon(
                          style: OutlinedButton.styleFrom(
                            minimumSize: const Size(48, 64),
                            padding: const EdgeInsets.symmetric(horizontal: 6),
                          ),
                          onPressed: connected && snapshot.queue.length > 1
                              ? () => widget.controller.submitPlaybackAction(
                                  PlaybackAction.next,
                                )
                              : null,
                          icon: const Icon(Icons.skip_next_rounded),
                          label: const Text(
                            'Next',
                            semanticsLabel: 'Next song for everyone',
                          ),
                        ),
                      ),
                    ],
                  );
                },
              ),
              const SizedBox(height: 30),
              Text(
                'Your volume',
                style: Theme.of(context).textTheme.titleSmall,
              ),
              Row(
                children: [
                  const Icon(Icons.volume_down, size: 20),
                  Expanded(
                    child: Slider(
                      value: state.localVolume,
                      min: 0,
                      max: 1,
                      onChanged: (value) =>
                          widget.controller.setLocalVolume(value),
                    ),
                  ),
                  const Icon(Icons.volume_up, size: 20),
                ],
              ),
              const SizedBox(height: 14),
              Row(
                children: [
                  const Icon(Icons.headphones, size: 20),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      state.audioState.outputRouteName ?? 'Phone audio route',
                      style: Theme.of(context).textTheme.bodyMedium,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Text(
                'Use earbud or lock-screen controls while moving.',
                style: Theme.of(context).textTheme.bodySmall,
              ),
              TextButton(
                onPressed: _leaving ? null : () => Navigator.of(context).pop(),
                child: const Text('Return to parked setup'),
              ),
              if (!connected) ...[
                const SizedBox(height: 12),
                _ReconnectNote(
                  text: 'Group controls are unavailable. Check the connection while parked.',
                ),
              ],
              if (state.errorMessage != null) ...[
                const SizedBox(height: 12),
                _ReconnectNote(text: state.errorMessage!),
              ],
              if (state.backupMessage != null) ...[
                const SizedBox(height: 12),
                Text(
                  state.backupMessage!,
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ],
            ],
          ),
        ),
      );
    },
  );

  String _time(int milliseconds) {
    final totalSeconds = milliseconds ~/ 1000;
    final minutes = totalSeconds ~/ 60;
    final seconds = (totalSeconds % 60).toString().padLeft(2, '0');
    return '$minutes:$seconds';
  }

  Future<void> _leave(RideControllerState state) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(state.isHost ? 'End this ride?' : 'Leave this ride?'),
        content: const Text('Your phone can keep playing local music.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Stay'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(state.isHost ? 'End ride' : 'Leave ride'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _leaving = true);
    try {
      if (state.isHost) {
        await widget.controller.endRide();
      } else {
        await widget.controller.leave();
      }
      if (mounted) Navigator.of(context).popUntil((route) => route.isFirst);
    } on Object catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(error.toString())));
      }
    } finally {
      if (mounted) setState(() => _leaving = false);
    }
  }
}

class _ReconnectNote extends StatelessWidget {
  const _ReconnectNote({required this.text});
  final String text;
  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.all(12),
    decoration: BoxDecoration(
      color: Theme.of(context).colorScheme.surfaceContainerHighest,
      borderRadius: BorderRadius.circular(8),
    ),
    child: Text(text, style: Theme.of(context).textTheme.bodyMedium),
  );
}
