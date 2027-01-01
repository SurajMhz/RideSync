// The waiting room of a group ride: who is here, who has which song, the invite
// and the Start button. Opened by home_screen.dart. It opens
// ride_player_screen.dart when the music starts.

import 'package:material_ui/material_ui.dart';

import '../../core/models/ride_snapshot.dart';
import '../../core/models/track_info.dart';
import '../../core/ride/ride_controller.dart';
import '../../core/transport/ride_transport.dart';
import '../../features/library/track_transfer_service.dart';
import '../app_share/share_app_screen.dart';
import '../invites/ride_invite.dart';
import '../invites/ride_invite_panel.dart';
import 'ride_recovery.dart';
import 'track_readiness.dart';
import '../ride_player/ride_player_screen.dart';

class RideLobbyScreen extends StatefulWidget {
  const RideLobbyScreen({super.key, required this.controller});

  final RideController controller;

  @override
  State<RideLobbyScreen> createState() => _RideLobbyScreenState();
}

class _RideLobbyScreenState extends State<RideLobbyScreen> {
  bool _working = false;

  @override
  Widget build(BuildContext context) => StreamBuilder<RideControllerState>(
    stream: widget.controller.events,
    initialData: widget.controller.state,
    builder: (context, _) {
      final state = widget.controller.state;
      final snapshot = state.snapshot;
      if (snapshot == null) {
        return Scaffold(
          appBar: AppBar(title: const Text('Ride lobby')),
          body: const Center(child: Text('No active ride on this phone.')),
        );
      }
      final controller = widget.controller;
      final receiving = controller.receivingOffer;
      final readiness = TrackReadiness(
        snapshot,
        isChecking: controller.isCheckingTrack,
      );
      final current = snapshot.currentTrack;
      final others = snapshot.queue.where((track) => track != current);
      final nearby = snapshot.mode == RideMode.nearby;
      final nearbyInvite = nearby && snapshot.epoch == 1 && state.isHost
          ? state.nearbyInvitePayload
          : null;
      final code = !nearby && state.isHost ? state.inviteCode : null;
      final connection = state.controlsConnected
          ? 'Connected'
          : state.connectionStatus == RideConnectionStatus.connecting
          ? 'Connecting'
          : 'Reconnecting';
      final needsFile =
          current == null ||
          !snapshot.isTrackReady(controller.participantId ?? '', current.id);
      final text = Theme.of(context).textTheme;
      final colors = Theme.of(context).colorScheme;

      Widget trackRow(TrackInfo track) => _SharedTrackRow(
        track: track,
        snapshot: snapshot,
        readiness: readiness,
        state: state,
        controller: controller,
      );

      final importFiles = OutlinedButton.icon(
        onPressed: _working ? null : controller.importLocalTracks,
        icon: const Icon(Icons.add),
        label: const Text('Import files'),
      );
      final outputCheck = _AudioCheck(controller: controller, busy: _working);

      return PopScope(
        canPop: false,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop && !_working) _leave(state);
        },
        child: Scaffold(
          appBar: AppBar(
            automaticallyImplyLeading: false,
            titleSpacing: 24,
            title: Text(nearby ? 'Nearby ride' : 'Online ride'),
            actions: [
              IconButton(
                tooltip: 'Share app',
                onPressed: _working
                    ? null
                    : () => ShareAppScreen.open(
                        context,
                        controller.onlineServerUrl,
                      ),
                icon: const Icon(Icons.share_outlined),
              ),
              IconButton(
                tooltip: state.isHost ? 'End ride' : 'Leave ride',
                onPressed: _working ? null : () => _leave(state),
                icon: const Icon(Icons.close),
              ),
            ],
          ),
          bottomNavigationBar: SafeArea(
            top: false,
            minimum: const EdgeInsets.fromLTRB(24, 12, 24, 16),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 52),
              child: snapshot.isPlaying
                  ? FilledButton(
                      onPressed: state.canOpenPlayer && !_working
                          ? _openPlayer
                          : null,
                      child: const Text('Open player'),
                    )
                  : FilledButton(
                      onPressed: state.canStart && !_working
                          ? _startRide
                          : null,
                      child: Text(_working ? 'Preparing…' : 'Start ride'),
                    ),
            ),
          ),
          body: SafeArea(
            bottom: false,
            child: ListView(
              padding: const EdgeInsets.fromLTRB(24, 4, 24, 24),
              children: [
                _StatusLine(text: connection, ready: state.controlsConnected),
                RideRecovery(controller: controller, busy: _working),
                if (state.backupMessage != null)
                  _StatusLine(
                    text: state.backupMessage!,
                    ready: state.backupRosterCurrent,
                  ),
                if (state.syncMessage != null)
                  _AttentionLine(text: state.syncMessage!),
                if (state.errorMessage != null)
                  _AttentionLine(text: state.errorMessage!),
                const SizedBox(height: 20),
                if (current != null)
                  trackRow(current)
                else ...[
                  Text('No track selected', style: text.headlineSmall),
                  for (final id in snapshot.participantIds)
                    _RiderReadinessRow(
                      name: controller.riderName(id),
                      status: null,
                    ),
                ],
                if (receiving != null) ...[
                  const SizedBox(height: 12),
                  Text(
                    controller.receivingBytes
                        ? 'Receiving ${receiving.track.title}'
                        : 'Waiting to receive ${receiving.track.title}',
                  ),
                  TextButton(
                    onPressed: () =>
                        controller.cancelIncomingOffer(receiving.id),
                    child: const Text('Cancel transfer'),
                  ),
                ],
                if (state.incomingOffers.isNotEmpty) ...[
                  const SizedBox(height: 16),
                  Text('Nearby file offers', style: text.titleMedium),
                  for (final offer in state.incomingOffers)
                    _IncomingOfferRow(
                      offer: offer,
                      senderName: controller.riderName(offer.senderId),
                      busy: _working || receiving != null || snapshot.isPlaying,
                      onAccept: () => controller.acceptIncomingOffer(offer.id),
                      onDecline: () =>
                          controller.declineIncomingOffer(offer.id),
                    ),
                ],
                if (current != null &&
                    readiness.status(
                          controller.participantId ?? '',
                          current.id,
                        ) ==
                        TrackReadinessState.declined) ...[
                  const _AttentionLine(
                    text: 'You declined this track. Import your own copy or leave to listen solo.',
                  ),
                  TextButton(
                    onPressed: _working ? null : () => _leave(state),
                    child: const Text('Leave synced ride'),
                  ),
                ],
                if (needsFile) ...[const SizedBox(height: 12), importFiles],
                if (controller.needsOutputCheck) outputCheck,
                if (!state.canStart &&
                    !snapshot.isPlaying &&
                    (current == null ||
                        !readiness.everyoneReady(current.id))) ...[
                  const SizedBox(height: 8),
                  Text(
                    current == null
                        ? 'Select local music before creating the ride.'
                        : 'Everyone needs the same file to start.',
                    style: text.bodyMedium,
                  ),
                ],
                if (nearbyInvite != null || code != null) ...[
                  const SizedBox(height: 20),
                  Text('Invite only your group', style: text.titleSmall),
                  if (code != null)
                    SelectableText(
                      code,
                      style: text.bodyLarge?.copyWith(
                        fontFeatures: const [FontFeature.slashedZero()],
                      ),
                    ),
                  const SizedBox(height: 8),
                  RideInvitePanel(
                    key: ValueKey(snapshot.sessionId),
                    payload:
                        nearbyInvite ??
                        RideInvite.onlinePayload(
                          code!,
                          controller.onlineServerUrl,
                        ),
                    connected: state.controlsConnected,
                    nearby: nearby,
                  ),
                  if (nearbyInvite != null && snapshot.backupHostId != null)
                    _StatusLine(
                      text:
                          'Backup host · ${controller.riderName(snapshot.backupHostId!)}',
                      ready: state.backupRosterCurrent,
                    ),
                ],
                const SizedBox(height: 16),
                if (others.isNotEmpty)
                  _Details(
                    title: 'Shared queue',
                    children: [for (final track in others) trackRow(track)],
                  ),
                _Details(
                  title: 'Ride tools',
                  children: [
                    if (!needsFile) importFiles,
                    const SizedBox(height: 12),
                    Text(
                      nearby
                          ? 'Only the host and a directly connected rider can exchange files. Other riders can import a matching copy while parked.'
                          : 'Import the same file on every phone. Online rides share track details only.',
                      style: text.bodyMedium,
                    ),
                    if (!controller.needsOutputCheck) outputCheck,
                    if (nearbyInvite != null)
                      _Details(
                        title: 'View full invite',
                        children: [
                          SelectableText(
                            nearbyInvite,
                            style: text.bodyMedium?.copyWith(
                              fontFeatures: const [FontFeature.slashedZero()],
                            ),
                          ),
                        ],
                      ),
                  ],
                ),
                const SizedBox(height: 12),
                Text(
                  'Finish setup while parked. Use earbud or lock-screen controls on the move.',
                  style: text.bodySmall?.copyWith(
                    color: colors.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    },
  );

  Future<void> _startRide() async {
    setState(() => _working = true);
    try {
      await widget.controller.start();
      if (mounted && widget.controller.state.canOpenPlayer) _openPlayer();
    } on Object catch (error) {
      if (mounted) _showError(error);
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  void _openPlayer() {
    if (!widget.controller.state.canOpenPlayer) return;
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => RidePlayerScreen(controller: widget.controller),
      ),
    );
  }

  Future<void> _leave(RideControllerState state) async {
    final confirmed = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(state.isHost ? 'End this ride?' : 'Leave this ride?'),
        content: const Text('Local music can keep playing on this phone.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Stay'),
          ),
          if (state.isHost && widget.controller.receivingOffer != null)
            TextButton(
              onPressed: () => Navigator.pop(context, 'local'),
              child: const Text('Leave this phone only'),
            ),
          FilledButton(
            onPressed: () =>
                Navigator.pop(context, state.isHost ? 'end' : 'local'),
            child: Text(state.isHost ? 'End ride' : 'Leave ride'),
          ),
        ],
      ),
    );
    if (confirmed == null || !mounted) return;
    setState(() => _working = true);
    try {
      if (confirmed == 'end') {
        await widget.controller.endRide();
      } else {
        await widget.controller.leave();
      }
      if (mounted) {
        Navigator.of(context).popUntil((route) => route.isFirst);
      }
    } on Object catch (error) {
      if (mounted) _showError(error);
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  void _showError(Object error) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(error.toString().replaceFirst('Bad state: ', ''))),
    );
  }
}

class _Details extends StatelessWidget {
  const _Details({required this.title, required this.children});

  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final border = Border(top: BorderSide(color: colors.outlineVariant));
    return ExpansionTile(
      key: PageStorageKey(title),
      tilePadding: EdgeInsets.zero,
      childrenPadding: const EdgeInsets.only(bottom: 12),
      expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
      expansionAnimationStyle: MediaQuery.disableAnimationsOf(context)
          ? AnimationStyle.noAnimation
          : null,
      shape: border,
      collapsedShape: border,
      textColor: colors.onSurface,
      iconColor: colors.onSurface,
      title: Text(title),
      children: children,
    );
  }
}

class _AudioCheck extends StatelessWidget {
  const _AudioCheck({required this.controller, required this.busy});

  final RideController controller;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    final state = controller.state;
    final playing = state.snapshot?.isPlaying == true;
    final output = state.audioState.outputRouteName;
    final text = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(output ?? 'Earphones', style: text.titleSmall),
          const SizedBox(height: 4),
          Text(
            playing
                ? 'Check the audio output in phone settings before rejoining.'
                : 'Check your earphones while parked. Play a 3-second sample on this phone.',
            style: text.bodyMedium,
          ),
          if (!playing || controller.needsOutputCheck) ...[
            const SizedBox(height: 8),
            OutlinedButton.icon(
              onPressed:
                  busy ||
                      controller.interrupted ||
                      controller.checkingOutput ||
                      !state.controlsConnected
                  ? null
                  : controller.checkOutput,
              icon: const Icon(Icons.headphones),
              label: Text(playing ? 'Rejoin playback' : 'Play sample'),
            ),
          ],
        ],
      ),
    );
  }
}

class _SharedTrackRow extends StatelessWidget {
  const _SharedTrackRow({
    required this.track,
    required this.snapshot,
    required this.readiness,
    required this.state,
    required this.controller,
  });

  final TrackInfo track;
  final RideSnapshot snapshot;
  final TrackReadiness readiness;
  final RideControllerState state;
  final RideController controller;

  @override
  Widget build(BuildContext context) {
    final current = track.id == snapshot.currentTrackId;
    final text = Theme.of(context).textTheme;
    final canShare = !snapshot.isPlaying && state.controlsConnected;
    final riders = snapshot.participantIds;
    final ready = riders
        .where(
          (id) => readiness.status(id, track.id) == TrackReadinessState.ready,
        )
        .length;
    final recipients = state.directNearbyPeerIds.where(
      (id) => !snapshot.isTrackReady(id, track.id),
    );
    final missingNames = riders
        .where(
          (id) => readiness.status(id, track.id) != TrackReadinessState.ready,
        )
        .map(controller.riderName)
        .join(', ');
    final checking = riders.any(
      (id) => readiness.status(id, track.id) == TrackReadinessState.checking,
    );
    final count = '$ready of ${riders.length} ready';
    return Padding(
      padding: current
          ? EdgeInsets.zero
          : const EdgeInsets.symmetric(vertical: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            track.title,
            style: current ? text.headlineMedium : text.titleSmall,
          ),
          if (current) ...[
            if (track.artist.isNotEmpty)
              Text(track.artist, style: text.bodyLarge),
            const SizedBox(height: 20),
            Text(count, style: text.titleSmall),
            for (final id in riders)
              _RiderReadinessRow(
                name: controller.riderName(id),
                status: readiness.status(id, track.id),
              ),
          ] else
            Text(
              missingNames.isEmpty
                  ? count
                  : '$count · Waiting for $missingNames',
              style: text.bodyMedium,
            ),
          if (canShare &&
              !checking &&
              !snapshot.isTrackReady(controller.participantId!, track.id) &&
              (controller.damagedTracks.contains(track.sha256) ||
                  controller.localTracks.any(
                    (local) => local.sha256 == track.sha256,
                  )))
            TextButton(
              onPressed: () => _removeDamaged(context),
              child: const Text('Check local copy'),
            ),
          for (final peer in recipients)
            Row(
              children: [
                Expanded(child: Text(controller.riderName(peer))),
                TextButton(
                  onPressed: canShare
                      ? () => controller.offerTrack(track.id, [peer])
                      : null,
                  child: const Text('Offer file'),
                ),
              ],
            ),
          if (state.isHost &&
              !snapshot.isPlaying &&
              !current &&
              !checking &&
              ready < riders.length)
            TextButton(
              onPressed: canShare ? () => _removeFromQueue(context) : null,
              child: const Text('Remove track'),
            ),
          if (snapshot.mode == RideMode.nearby &&
              recipients.isNotEmpty &&
              !canShare)
            Text(
              'File sharing waits until the ride is paused.',
              style: text.bodyMedium,
            ),
        ],
      ),
    );
  }

  Future<void> _removeDamaged(BuildContext context) async {
    final remove = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Remove damaged RideSync copy?'),
        content: Text(
          'If “${track.title}” fails verification, remove only its RideSync copy. Import the original again to repair it.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Check and remove'),
          ),
        ],
      ),
    );
    if (remove == true && context.mounted) {
      await controller.removeLocalCopy(track.sha256);
    }
  }

  Future<void> _removeFromQueue(BuildContext context) async {
    final remove = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Remove from the shared queue?'),
        content: Text(
          'Remove “${track.title}” while parked? Everyone keeps their local files. The current playhead stays in place.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Wait'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Remove track'),
          ),
        ],
      ),
    );
    if (remove != true || !context.mounted) return;
    try {
      await controller.removeQueueTrack(track.id);
    } on Object {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Queue changed or disconnected. Check the ride and retry while parked.',
            ),
          ),
        );
      }
    }
  }
}

class _RiderReadinessRow extends StatelessWidget {
  const _RiderReadinessRow({required this.name, required this.status});

  final String name;
  final TrackReadinessState? status;

  @override
  Widget build(BuildContext context) {
    final ready = status == TrackReadinessState.ready;
    final label = status == null
        ? 'Waiting for a track'
        : switch (status!) {
            TrackReadinessState.ready => 'Ready',
            TrackReadinessState.checking => 'Checking files…',
            TrackReadinessState.missing => 'Missing track',
            TrackReadinessState.transferring => 'Receiving file',
            TrackReadinessState.declined => 'Declined',
          };
    final theme = Theme.of(context);
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 48),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Row(
          children: [
            Icon(
              ready ? Icons.check_circle_outline : Icons.schedule,
              size: 20,
              color: ready
                  ? theme.colorScheme.secondary
                  : theme.colorScheme.onSurfaceVariant,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 8,
                children: [
                  Text(
                    name,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      fontFeatures: const [FontFeature.slashedZero()],
                    ),
                  ),
                  Text(
                    label,
                    style: theme.textTheme.labelLarge?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _IncomingOfferRow extends StatelessWidget {
  const _IncomingOfferRow({
    required this.offer,
    required this.senderName,
    required this.busy,
    required this.onAccept,
    required this.onDecline,
  });

  final TrackTransferOffer offer;
  final String senderName;
  final bool busy;
  final VoidCallback onAccept;
  final VoidCallback onDecline;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 12),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          '${offer.track.title} · ${_fileSize(offer.track.fileSizeBytes)}',
          style: Theme.of(context).textTheme.titleSmall,
        ),
        const SizedBox(height: 4),
        Text('From $senderName. Accept only if you want this local file.'),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            OutlinedButton(
              onPressed: busy ? null : onAccept,
              child: const Text('Accept file'),
            ),
            TextButton(
              onPressed: busy ? null : onDecline,
              child: const Text('Decline'),
            ),
          ],
        ),
      ],
    ),
  );

  String _fileSize(int bytes) => bytes < 1024 * 1024
      ? '${(bytes / 1024).ceil()} KB'
      : '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
}

class _StatusLine extends StatelessWidget {
  const _StatusLine({required this.text, required this.ready});

  final String text;
  final bool ready;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Row(
      children: [
        Icon(
          ready ? Icons.check_circle_outline : Icons.schedule,
          size: 16,
          color: ready
              ? theme.colorScheme.secondary
              : theme.colorScheme.onSurfaceVariant,
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            text,
            style: theme.textTheme.labelLarge?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ),
      ],
    );
  }
}

class _AttentionLine extends StatelessWidget {
  const _AttentionLine({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Semantics(
      liveRegion: true,
      child: Padding(
        padding: const EdgeInsets.only(top: 12),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(Icons.info_outline, color: theme.colorScheme.onSurfaceVariant),
            const SizedBox(width: 8),
            Expanded(child: Text(text, style: theme.textTheme.bodyMedium)),
          ],
        ),
      ),
    );
  }
}
