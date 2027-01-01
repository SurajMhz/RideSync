// Home and ride setup share the selection. Previewing music never selects it.
import 'package:material_ui/material_ui.dart';

import '../../core/models/track_info.dart';
import '../../core/ride/ride_controller.dart';

class MusicLibraryScreen extends StatefulWidget {
  const MusicLibraryScreen({
    super.key,
    required this.controller,
    required this.selected,
  });
  final RideController controller;
  final Set<String> selected;

  @override
  State<MusicLibraryScreen> createState() => _MusicLibraryScreenState();
}

class _MusicLibraryScreenState extends State<MusicLibraryScreen> {
  bool _busy = false;
  RideController get controller => widget.controller;
  Set<String> get selected => widget.selected;

  Future<void> _add() async {
    setState(() => _busy = true);
    final existing = controller.localTracks.map((t) => t.id).toSet();
    try {
      final added = await controller.importLocalTracks();
      if (!mounted) return;
      selected.addAll(
        added.map((t) => t.id).where((id) => !existing.contains(id)),
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _remove(String id, String title) async {
    if (_busy || controller.isActive) return;
    final remove = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Remove RideSync copy?'),
        scrollable: true,
        content: Text(
          'Remove “$title” from this library? The original file stays on your phone.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Remove copy'),
          ),
        ],
      ),
    );
    if (!mounted || remove != true || controller.isActive) return;
    setState(() => _busy = true);
    try {
      await controller.removeLocalCopy(id);
      if (mounted && !controller.localTracks.any((t) => t.id == id)) {
        selected.remove(id);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => StreamBuilder<RideControllerState>(
    stream: controller.events,
    initialData: controller.state,
    builder: (context, _) {
      final tracks = controller.localTracks;
      final text = Theme.of(context).textTheme;
      final chosen = tracks.where((t) => selected.contains(t.id)).length;
      final all = chosen == tracks.length;
      return PopScope(
        canPop: !_busy,
        child: Scaffold(
          appBar: AppBar(
            title: const Text('Music library'),
            actions: [
              if (tracks.isNotEmpty)
                IconButton(
                  onPressed: _busy ? null : _add,
                  tooltip: 'Add songs',
                  icon: const Icon(Icons.add_rounded),
                ),
              const SizedBox(width: 8),
            ],
          ),
          bottomNavigationBar: SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(24, 12, 24, 20),
              child: FilledButton(
                onPressed: _busy ? null : () => Navigator.pop(context, true),
                child: const Text('Done'),
              ),
            ),
          ),
          body: SafeArea(
            bottom: false,
            child: CustomScrollView(
              slivers: [
                SliverPadding(
                  padding: const EdgeInsets.fromLTRB(24, 12, 24, 6),
                  sliver: SliverList.list(
                    children: [
                      if (tracks.isEmpty) ...[
                        const SizedBox(height: 32),
                        Text('Add your first song', style: text.headlineSmall),
                        const SizedBox(height: 12),
                        const Text(
                          'Select MP3, AAC or M4A files. RideSync keeps a private copy on this phone.',
                        ),
                        const SizedBox(height: 24),
                        OutlinedButton.icon(
                          onPressed: _busy ? null : _add,
                          icon: const Icon(Icons.add),
                          label: const Text('Add songs'),
                        ),
                      ] else ...[
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                '$chosen of ${tracks.length} selected',
                                style: text.bodySmall,
                              ),
                            ),
                            TextButton(
                              onPressed: _busy
                                  ? null
                                  : () => setState(() {
                                      if (all) {
                                        selected.clear();
                                      } else {
                                        selected.addAll(
                                          tracks.map((t) => t.id),
                                        );
                                      }
                                    }),
                              child: Text(all ? 'Clear' : 'Select all'),
                            ),
                          ],
                        ),
                        if (chosen == 0)
                          const Text('Choose a song to create a group ride.'),
                      ],
                      if (_busy) const LinearProgressIndicator(),
                      if (controller.state.errorMessage case final message?)
                        Text(message),
                      if (controller.needsOutputCheck)
                        TextButton(
                          onPressed: controller.checkOutput,
                          child: const Text('Confirm audio output'),
                        ),
                    ],
                  ),
                ),
                SliverList.builder(
                  itemCount: tracks.length,
                  itemBuilder: (context, index) => _track(tracks[index]),
                ),
                SliverPadding(
                  padding: const EdgeInsets.all(24),
                  sliver: SliverList.list(
                    children: [
                      for (final id in controller.damagedTracks)
                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          title: Text(
                            'Unreadable copy · ${id.substring(0, 10)}',
                          ),
                          subtitle: const Text(
                            'Remove this copy and import the original again.',
                          ),
                          trailing: IconButton(
                            tooltip: 'Remove damaged copy',
                            icon: const Icon(Icons.delete_outline),
                            onPressed: _busy
                                ? null
                                : () => _remove(
                                    id,
                                    'Unreadable copy ${id.substring(0, 10)}',
                                  ),
                          ),
                        ),
                      if (tracks.isNotEmpty)
                        Text(
                          'Only share music you have permission to send.',
                          style: text.bodySmall,
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    },
  );

  Widget _track(TrackInfo track) {
    final text = Theme.of(context).textTheme;
    final audio = controller.state.audioState;
    final playing = audio.isPlaying && audio.trackId == track.id;
    final chosen = selected.contains(track.id);
    final seconds = track.durationMs ~/ 1000;
    void toggle() => setState(() {
      if (chosen) {
        selected.remove(track.id);
      } else {
        selected.add(track.id);
      }
    });
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: Row(
        children: [
          Expanded(
            child: MergeSemantics(
              child: InkWell(
                borderRadius: BorderRadius.circular(14),
                onTap: _busy ? null : toggle,
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 9),
                  child: Row(
                    children: [
                      Checkbox(
                        value: chosen,
                        onChanged: _busy ? null : (_) => toggle(),
                      ),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              track.title,
                              style: text.titleSmall,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                            if (track.artist.isNotEmpty || seconds > 0)
                              Text(
                                [
                                  if (track.artist.isNotEmpty) track.artist,
                                  if (seconds > 0)
                                    '${seconds ~/ 60}:${(seconds % 60).toString().padLeft(2, '0')}',
                                ].join(' · '),
                                style: text.bodySmall,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          IconButton(
            onPressed: _busy ? null : () => controller.playLocalTrack(track.id),
            tooltip: playing ? 'Pause on this phone' : 'Play on this phone',
            icon: Icon(
              playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
            ),
          ),
          PopupMenuButton<String>(
            enabled: !_busy,
            tooltip: 'Song options',
            itemBuilder: (_) => const [
              PopupMenuItem(
                value: 'remove',
                child: Text('Remove RideSync copy'),
              ),
            ],
            onSelected: (_) => _remove(track.id, track.title),
          ),
        ],
      ),
    );
  }
}
