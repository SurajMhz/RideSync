// The extra buttons for when a ride has trouble: search again, or leave on this
// phone only. Shown in ride_lobby_screen.dart and ride_player_screen.dart.

import 'package:material_ui/material_ui.dart';

import '../../core/models/ride_snapshot.dart';
import '../../core/ride/ride_controller.dart';
import '../../core/transport/offline_ble_transport.dart';

/// Keep the same explicit escape route in setup and in the player.
class RideRecovery extends StatelessWidget {
  const RideRecovery({super.key, required this.controller, required this.busy});

  final RideController controller;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    final state = controller.state;
    final nearby = state.snapshot?.mode == RideMode.nearby;
    final retry =
        nearby &&
        state.isReconnecting &&
        state.nearbyStatus?.state != NearbyState.staleSuccessor;
    final localExit =
        state.isHost &&
        (!state.controlsConnected ||
            controller.ending ||
            state.errorMessage != null);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (nearby && state.nearbyStatus?.recoveryMessage != null)
          Text(state.nearbyStatus!.recoveryMessage!),
        if (controller.ending)
          const Text(
            'Waiting for confirmation. Retry End ride while everyone is nearby.',
          ),
        if (retry)
          TextButton(
            onPressed: busy ? null : controller.retryNearby,
            child: const Text('Retry discovery while parked'),
          ),
        if (localExit)
          TextButton(
            onPressed: busy ? null : () => _leaveLocally(context),
            child: const Text('Leave on this phone only'),
          ),
      ],
    );
  }

  Future<void> _leaveLocally(BuildContext context) async {
    final leave = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Leave on this phone only?'),
        content: const Text(
          'Other riders may keep playing or switch to the backup host. This does not confirm a group end.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Stay'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Leave locally'),
          ),
        ],
      ),
    );
    if (leave != true || !context.mounted) return;
    await controller.leave();
    if (context.mounted) {
      Navigator.of(context).popUntil((route) => route.isFirst);
    }
  }
}
