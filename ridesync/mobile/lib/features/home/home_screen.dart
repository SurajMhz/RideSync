// Home owns navigation and keeps the song choices for the next ride.
import 'package:material_ui/material_ui.dart';

import '../../core/models/playback_command.dart';
import '../../core/models/ride_snapshot.dart';
import '../../core/models/track_info.dart';
import '../../core/ride/ride_controller.dart';
import '../../core/ride/ride_server.dart';
import '../app_share/share_app_screen.dart';
import '../invites/ride_invite.dart';
import '../invites/scan_ride_screen.dart';
import '../library/library_controller.dart';
import '../library/music_library_screen.dart';
import '../ride_lobby/ride_lobby_screen.dart';
import '../solo/ride_history_screen.dart';
import '../solo/ride_recorder.dart';
import '../solo/solo_ride_screen.dart';
import 'ride_art.dart';
import 'ride_setup_sheet.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({
    super.key,
    required this.controller,
    required this.library,
    required this.recorder,
  });

  final RideController controller;
  final LibraryController library;
  final RideRecorder recorder;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  final Set<String> _selected = {};
  bool _busy = false;
  String? _progress;
  RideSetup? _retry;
  bool _newSoloSelection = false;

  @override
  void initState() {
    super.initState();
    _selected.addAll(widget.controller.localTracks.map((track) => track.id));
  }

  List<TrackInfo> get _songs => widget.controller.localTracks
      .where((track) => _selected.contains(track.id))
      .toList(growable: false);

  Future<void> _library({bool solo = false}) async {
    final library = widget.library;
    final draft = solo
        ? {
            for (final song in library.tracks)
              if (library.solo.contains(song.sha256)) song.id,
          }
        : {..._selected};
    final saved = await Navigator.of(context).push(
      MaterialPageRoute<bool>(
        builder: (_) =>
            MusicLibraryScreen(controller: widget.controller, selected: draft),
      ),
    );
    if (!mounted) return;
    setState(() {
      _selected.retainAll(library.tracks.map((t) => t.id).toSet());
      if (saved == true) {
        _selected
          ..clear()
          ..addAll(draft);
        _newSoloSelection =
            !solo && !library.solo.hasSameSongs(_songs.map((t) => t.sha256));
      }
    });
    if (saved == true && solo && !widget.recorder.recording) {
      await library.prepareSolo(_songs);
    }
  }

  @override
  Widget build(BuildContext context) => StreamBuilder<RideControllerState>(
    stream: widget.controller.events,
    initialData: widget.controller.state,
    builder: (context, _) => ListenableBuilder(
      listenable: Listenable.merge([widget.library, widget.recorder]),
      builder: (context, _) {
        final controller = widget.controller;
        final active = controller.isActive;
        final state = controller.state;
        final recording = widget.recorder.recording;
        final solo = widget.library.soloTrack;
        final theme = Theme.of(context);
        return PopScope(
          canPop: !active,
          child: Scaffold(
            body: SafeArea(
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 520),
                  child: CustomScrollView(
                    slivers: [
                      SliverFillRemaining(
                        hasScrollBody: false,
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(24, 12, 24, 24),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Row(
                                children: [
                                  const RideMark(),
                                  const SizedBox(width: 9),
                                  Expanded(
                                    child: Text(
                                      'RideSync',
                                      style: theme.textTheme.headlineSmall
                                          ?.copyWith(letterSpacing: -1),
                                      maxLines: 1,
                                      overflow: TextOverflow.fade,
                                      softWrap: false,
                                    ),
                                  ),
                                  if (!active && !recording) ...[
                                    IconButton(
                                      tooltip: 'Music library',
                                      onPressed: _busy ? null : _library,
                                      icon: const Icon(
                                        Icons.library_music_outlined,
                                      ),
                                    ),
                                    IconButton(
                                      tooltip: 'More options',
                                      onPressed: _busy ? null : _more,
                                      icon: const Icon(Icons.more_vert),
                                    ),
                                  ],
                                ],
                              ),
                              Expanded(
                                child: Padding(
                                  padding: EdgeInsets.symmetric(vertical: 16),
                                  child: ConstrainedBox(
                                    constraints: const BoxConstraints(
                                      minHeight: 120,
                                    ),
                                    child: const RideArt(),
                                  ),
                                ),
                              ),
                              if (_progress case final progress?) ...[
                                Semantics(
                                  liveRegion: true,
                                  child: Text(
                                    progress,
                                    style: theme.textTheme.titleMedium,
                                  ),
                                ),
                                const SizedBox(height: 16),
                                const LinearProgressIndicator(),
                              ] else if (active) ...[
                                Text(
                                  '${state.snapshot!.mode == RideMode.nearby ? 'Nearby' : 'Online'} ride',
                                  style: theme.textTheme.headlineSmall,
                                ),
                                const SizedBox(height: 6),
                                Text(
                                  state.isReconnecting
                                      ? 'Reconnecting to your group…'
                                      : '${state.snapshot!.participantIds.length} connected',
                                  style: theme.textTheme.bodySmall,
                                ),
                                const SizedBox(height: 20),
                                FilledButton(
                                  onPressed: () => Navigator.of(context).push(
                                    MaterialPageRoute<void>(
                                      builder: (_) => RideLobbyScreen(
                                        controller: controller,
                                      ),
                                    ),
                                  ),
                                  child: const Text('Return to ride'),
                                ),
                              ] else ...[
                                if (state.errorMessage case final message?) ...[
                                  Text(
                                    message,
                                    style: theme.textTheme.bodyMedium,
                                  ),
                                  const SizedBox(height: 12),
                                ],
                                if (controller.needsOutputCheck)
                                  TextButton.icon(
                                    onPressed: controller.interrupted
                                        ? null
                                        : controller.checkOutput,
                                    icon: const Icon(Icons.headphones_outlined),
                                    label: const Text('Confirm audio output'),
                                  ),
                                if (recording || widget.recorder.busy) ...[
                                  Text(
                                    'Finish recording before starting a group ride.',
                                    style: theme.textTheme.bodyMedium,
                                  ),
                                  const SizedBox(height: 12),
                                  FilledButton.icon(
                                    onPressed: _busy || !recording
                                        ? null
                                        : _openSolo,
                                    icon: const Icon(
                                      Icons.radio_button_checked,
                                    ),
                                    label: const Text('Back to recording'),
                                  ),
                                ] else ...[
                                  FilledButton.icon(
                                    onPressed: _busy ? null : _setup,
                                    style: FilledButton.styleFrom(
                                      minimumSize: const Size(48, 60),
                                    ),
                                    icon: const Icon(Icons.add_rounded),
                                    label: const Text('Create ride'),
                                  ),
                                  const SizedBox(height: 12),
                                  OutlinedButton.icon(
                                    onPressed:
                                        _busy || !controller.canEditRideServer
                                        ? null
                                        : _scanRide,
                                    style: OutlinedButton.styleFrom(
                                      minimumSize: const Size(48, 60),
                                    ),
                                    icon: const Icon(
                                      Icons.qr_code_scanner_rounded,
                                      size: 22,
                                    ),
                                    label: const Text('Join ride'),
                                  ),
                                  const SizedBox(height: 12),
                                  if (!_newSoloSelection &&
                                      solo != null &&
                                      (widget.library.canContinueSolo ||
                                          state.audioState.trackId == solo.id))
                                    _MiniPlayer(
                                      song: solo,
                                      playing: state.audioState.isPlaying,
                                      onOpen: _busy ? null : _openSolo,
                                      onPlay:
                                          _busy || controller.needsOutputCheck
                                          ? null
                                          : _toggleSolo,
                                    )
                                  else
                                    TextButton.icon(
                                      onPressed: _busy
                                          ? null
                                          : () => _rideSolo(_songs),
                                      icon: const Icon(
                                        Icons.headphones_rounded,
                                        size: 22,
                                      ),
                                      label: const Text('Ride solo'),
                                    ),
                                ],
                              ],
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    ),
  );

  Future<void> _more() async {
    final option = await showModalBottomSheet<_Option>(
      context: context,
      showDragHandle: true,
      useSafeArea: true,
      isScrollControlled: true,
      builder: (context) => SafeArea(
        top: false,
        child: SingleChildScrollView(
          padding: const EdgeInsets.only(bottom: 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final option in _Option.values)
                ListTile(
                  contentPadding: const EdgeInsets.symmetric(horizontal: 24),
                  leading: Icon(option.icon),
                  title: Text(option.label),
                  enabled:
                      option != _Option.server ||
                      widget.controller.canEditRideServer,
                  onTap: () => Navigator.pop(context, option),
                ),
            ],
          ),
        ),
      ),
    );
    if (!mounted || option == null) return;
    switch (option) {
      case _Option.history:
        await Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => RideHistoryScreen(recorder: widget.recorder),
          ),
        );
      case _Option.share:
        await ShareAppScreen.open(context, widget.controller.onlineServerUrl);
      case _Option.server:
        await _editRideServer();
      case _Option.backup:
        await _prepareBackup();
    }
  }

  Future<void> _setup() async {
    final setup = await showModalBottomSheet<RideSetup>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (context) => RideSetupSheet(
        controller: widget.controller,
        selectedCount: () => _songs.length,
        retry: _retry,
        onLibrary: _library,
        onServer: _editRideServer,
      ),
    );
    if (!mounted || _busy) return;
    _retry = setup;
    if (setup == null) return;
    await _create(
      setup.mode,
      _songs,
      nearbySessionId: setup.sessionId,
      nearbyBackupDescriptor: setup.descriptor,
    );
  }

  Future<void> _toggleSolo() async {
    try {
      final playing = widget.controller.state.audioState.isPlaying;
      await widget.library.submitLocalPlaybackAction(
        playing ? PlaybackAction.pause : PlaybackAction.play,
      );
    } on Object catch (error) {
      if (mounted) _showError(error);
    }
  }

  Future<void> _rideSolo(List<TrackInfo> tracks) async {
    // Coming back to a recording must not swap the playlist underneath it.
    if (!widget.recorder.recording) await widget.library.prepareSolo(tracks);
    if (mounted) setState(() => _newSoloSelection = false);
    await _openSolo();
  }

  Future<void> _openSolo() async {
    if (!mounted) return;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => SoloRideScreen(
          controller: widget.controller,
          library: widget.library,
          recorder: widget.recorder,
          onChooseSongs: () => _library(solo: true),
        ),
      ),
    );
  }

  Future<void> _editRideServer() async {
    final controller = widget.controller;
    if (_busy || !controller.canEditRideServer) return;
    var address = controller.onlineServerUrl.toString();
    final form = GlobalKey<FormState>();
    final result = await showDialog<String>(
      context: context,
      builder: (context) {
        void save() {
          if (form.currentState?.validate() == true) {
            Navigator.pop(context, address);
          }
        }

        return AlertDialog(
          title: const Text('Ride server'),
          scrollable: true,
          content: Form(
            key: form,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Use the same server on every phone for online rides. On trusted Wi-Fi, paste the link from your computer or enter its local IP.',
                ),
                const SizedBox(height: 16),
                TextFormField(
                  initialValue: address,
                  autofocus: true,
                  selectAllOnFocus: true,
                  keyboardType: TextInputType.url,
                  autocorrect: false,
                  enableSuggestions: false,
                  decoration: const InputDecoration(
                    labelText: 'Server address',
                    hintText: '192.168.1.20',
                    helperText:
                        'A local IP uses port ${RideServer.launcherPort} by default.',
                    helperMaxLines: 2,
                    errorMaxLines: 3,
                  ),
                  onChanged: (value) => address = value,
                  onFieldSubmitted: (_) => save(),
                  validator: (value) {
                    try {
                      RideServer.parse(value ?? '');
                      return null;
                    } on FormatException catch (error) {
                      return error.message;
                    }
                  },
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, ''),
              child: const Text('Reset to default'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancel'),
            ),
            FilledButton(onPressed: save, child: const Text('Save')),
          ],
        );
      },
    );
    if (!mounted || result == null) return;
    setState(() => _busy = true);
    try {
      final saved = await controller.setRideServer(
        result.isEmpty ? null : result,
      );
      if (!mounted) return;
      final host = controller.onlineServerUrl.authority;
      final message = saved
          ? 'Online rides now use $host.'
          : 'Using $host for now. This phone could not save the change.';
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(message)));
    } on Object catch (error) {
      if (mounted) _showError(error);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _create(
    RideMode mode,
    List<TrackInfo> tracks, {
    String? nearbySessionId,
    String? nearbyBackupDescriptor,
  }) async {
    setState(() {
      _busy = true;
      _progress = 'Creating ride…';
    });
    try {
      await widget.controller.createRide(
        mode,
        tracks,
        nearbySessionId: nearbySessionId,
        nearbyBackupDescriptor: nearbyBackupDescriptor,
      );
      if (!mounted) return;
      _retry = null;
      setState(() => _progress = null);
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => RideLobbyScreen(controller: widget.controller),
        ),
      );
    } on Object catch (error) {
      if (mounted) _showError(error);
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _progress = null;
        });
      }
    }
  }

  Future<void> _scanRide() async {
    final invite = await Navigator.of(context).push<RideInvite>(
      MaterialPageRoute(builder: (_) => const ScanRideScreen()),
    );
    if (invite == null || !mounted) return;
    if (invite.nearby != null) {
      await _joinNearby(invite);
    } else {
      await _joinOnline(invite);
    }
  }

  Future<void> _joinOnline(RideInvite invite) async {
    final current = widget.controller.onlineServerUrl;
    final target = invite.server ?? current;
    final change = target != current;
    var claim = '';
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Join online ride?'),
        scrollable: true,
        content: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              change
                  ? 'Joining will switch your saved ride server to'
                  : 'Ride server',
            ),
            const SizedBox(height: 6),
            Text(
              target.toString(),
              style: Theme.of(context).textTheme.titleSmall,
            ),
            if (change) const Text('Continue only if you trust this address.'),
            ExpansionTile(
              tilePadding: EdgeInsets.zero,
              title: const Text('Joining as backup'),
              children: [
                TextField(
                  onChanged: (value) => claim = value.trim(),
                  autocorrect: false,
                  enableSuggestions: false,
                  decoration: const InputDecoration(
                    labelText: 'Backup claim token',
                  ),
                ),
              ],
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(change ? 'Switch and join' : 'Join online'),
          ),
        ],
      ),
    );
    if (confirmed == true && mounted) {
      await _join(
        invite.value,
        onlineBackupClaimToken: claim,
        server: change ? target : null,
      );
    }
  }

  Future<void> _joinNearby(RideInvite invite) async {
    final nearby = invite.nearby!;
    var backup = '';
    var designated = false;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, update) => AlertDialog(
          title: const Text('Join nearby ride?'),
          scrollable: true,
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('Connect to group ${nearby.shortCode} using Bluetooth.'),
              if (nearby.backup != null) ...[
                const SizedBox(height: 16),
                TextField(
                  onChanged: (value) => backup = value.trim(),
                  autocorrect: false,
                  enableSuggestions: false,
                  minLines: 2,
                  maxLines: 4,
                  decoration: const InputDecoration(
                    labelText: 'Backup descriptor',
                  ),
                ),
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  value: designated,
                  onChanged: (v) => update(() => designated = v ?? false),
                  title: const Text('This phone is the backup'),
                ),
              ],
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Join nearby'),
            ),
          ],
        ),
      ),
    );
    if (confirmed == true && mounted) {
      await _join(
        invite.value,
        confirmedBackupDescriptor: backup,
        designatedNearbyBackup: designated,
      );
    }
  }

  Future<void> _join(
    String invite, {
    String? confirmedBackupDescriptor,
    String? onlineBackupClaimToken,
    Uri? server,
    bool designatedNearbyBackup = false,
  }) async {
    setState(() {
      _busy = true;
      _progress = 'Joining ride…';
    });
    try {
      if (server != null) {
        final saved = await widget.controller.setRideServer(server.toString());
        if (!mounted) return;
        if (!saved) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('The new server is in use but could not be saved.'),
            ),
          );
        }
      }
      await widget.controller.joinRide(
        invite,
        confirmedBackupDescriptor: confirmedBackupDescriptor,
        onlineBackupClaimToken: onlineBackupClaimToken,
        designatedNearbyBackup: designatedNearbyBackup,
      );
      if (!mounted) return;
      _retry = null;
      setState(() => _progress = null);
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => RideLobbyScreen(controller: widget.controller),
        ),
      );
    } on Object catch (error) {
      if (mounted) _showError(error);
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _progress = null;
        });
      }
    }
  }

  Future<void> _prepareBackup() async {
    final rideId = TextEditingController();
    final value = await showDialog<String?>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Prepare nearby backup'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Ask the host for the ride ID while both phones are parked.',
            ),
            const SizedBox(height: 8),
            TextField(
              controller: rideId,
              textCapitalization: TextCapitalization.none,
              autocorrect: false,
              enableSuggestions: false,
              decoration: const InputDecoration(labelText: 'Ride ID'),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, rideId.text.trim()),
            child: const Text('Create descriptor'),
          ),
        ],
      ),
    );
    rideId.dispose();
    if (value == null || value.isEmpty || !mounted) return;
    setState(() => _busy = true);
    try {
      final payload = await widget.controller.prepareNearbyBackup(value);
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Share this public descriptor'),
          content: SelectableText(payload),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Done'),
            ),
          ],
        ),
      );
    } on Object catch (error) {
      if (mounted) _showError(error);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _showError(Object error) {
    final message = error.toString().replaceFirst('Bad state: ', '');
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }
}

enum _Option {
  history('Ride history', Icons.history_rounded),
  share('Share app', Icons.ios_share_rounded),
  server('Ride server', Icons.dns_outlined),
  backup('Prepare backup', Icons.phonelink_setup_rounded);

  const _Option(this.label, this.icon);
  final String label;
  final IconData icon;
}

class _MiniPlayer extends StatelessWidget {
  const _MiniPlayer({
    required this.song,
    required this.playing,
    required this.onOpen,
    required this.onPlay,
  });
  final TrackInfo song;
  final bool playing;
  final VoidCallback? onOpen;
  final VoidCallback? onPlay;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Material(
      clipBehavior: Clip.antiAlias,
      color: theme.colorScheme.surfaceContainerHighest,
      borderRadius: BorderRadius.circular(18),
      child: ListTile(
        onTap: onOpen,
        leading: const Icon(Icons.graphic_eq_rounded),
        title: Text(
          song.title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: theme.textTheme.titleSmall,
        ),
        subtitle: Text(
          playing ? 'Playing solo' : 'Ride solo',
          style: theme.textTheme.bodySmall,
        ),
        trailing: IconButton(
          onPressed: onPlay,
          tooltip: playing ? 'Pause' : 'Resume',
          icon: Icon(playing ? Icons.pause_rounded : Icons.play_arrow_rounded),
        ),
      ),
    );
  }
}
