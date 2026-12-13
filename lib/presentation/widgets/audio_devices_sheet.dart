import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'package:lang/core/services/audio_devices.dart';
import 'package:lang/core/services/speech_service.dart';

/// Device and sink panel for the speech screen.
///
/// Three things the capture-source menu cannot express: the current
/// volume of each device, sinks the user made themselves, and which
/// application plays into which sink. All three need Pactl, not the
/// recorder's device list.
///
/// Rebuilds through [AudioDeviceService] so a volume moved in another
/// application still shows up here.
class AudioDevicesSheet extends StatelessWidget {
  const AudioDevicesSheet({super.key});

  @override
  Widget build(BuildContext context) {
    // The provider must be above the stateful content: its post-frame
    // refresh and create button both read the service through context.
    return ChangeNotifierProvider<AudioDeviceService>(
      create: (_) => AudioDeviceService(),
      child: const _AudioDevicesSheetContent(),
    );
  }
}

class _AudioDevicesSheetContent extends StatefulWidget {
  const _AudioDevicesSheetContent();

  @override
  State<_AudioDevicesSheetContent> createState() =>
      _AudioDevicesSheetContentState();
}

class _AudioDevicesSheetContentState extends State<_AudioDevicesSheetContent> {
  final _nameController = TextEditingController();
  bool _creating = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      context.read<AudioDeviceService>().refresh();
    });
  }

  @override
  void dispose() {
    _nameController.dispose();
    super.dispose();
  }

  Future<void> _createSink() async {
    final name = _nameController.text.trim();
    if (name.isEmpty) return;
    setState(() => _creating = true);
    final service = context.read<AudioDeviceService>();
    final created = await service.createSink(name: name);
    if (!mounted) return;
    setState(() => _creating = false);
    if (created != null) _nameController.clear();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          created == null
              ? 'Could not create the sink "$name"'
              : 'Created sink "$name"',
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Consumer<AudioDeviceService>(
      builder: (context, service, _) {
        return DraggableScrollableSheet(
          expand: false,
          initialChildSize: 0.8,
          maxChildSize: 0.95,
          builder: (context, scrollController) {
            return Column(
              children: [
                Padding(
                  padding: const EdgeInsets.all(12),
                  child: Row(
                    children: [
                      const Icon(Icons.speaker_group),
                      const SizedBox(width: 8),
                      Text(
                        'Audio devices & sinks',
                        style: theme.textTheme.titleMedium,
                      ),
                      const Spacer(),
                      IconButton(
                        icon: const Icon(Icons.refresh),
                        tooltip: 'Refresh',
                        onPressed: service.refresh,
                      ),
                      IconButton(
                        icon: const Icon(Icons.close),
                        tooltip: 'Close',
                        onPressed: () => Navigator.pop(context),
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: ListView(
                    controller: scrollController,
                    children: [
                      _SinkVolumeSection(service: service),
                      const Divider(),
                      _AppBindingSection(service: service),
                      const Divider(),
                      _CreateSinkSection(
                        service: service,
                        controller: _nameController,
                        busy: _creating,
                        onCreate: _createSink,
                      ),
                    ],
                  ),
                ),
              ],
            );
          },
        );
      },
    );
  }
}

/// Each sink with its live volume and a mute toggle.
class _SinkVolumeSection extends StatelessWidget {
  const _SinkVolumeSection({required this.service});

  final AudioDeviceService service;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    if (service.sinks.isEmpty) {
      return const Padding(
        padding: EdgeInsets.all(16),
        child: Text('No output devices'),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
          child: Text(
            'Devices',
            style: theme.textTheme.labelLarge?.copyWith(
              color: theme.colorScheme.primary,
            ),
          ),
        ),
        for (final sink in service.sinks)
          ListTile(
            leading: Icon(
              sink.muted ? Icons.volume_off : Icons.volume_up,
              color: sink.muted ? theme.colorScheme.error : null,
            ),
            title: Text(sink.label),
            subtitle: Text('${sink.volumePercent}%  ·  ${sink.name}'),
            trailing: SizedBox(
              width: 160,
              child: Row(
                children: [
                  Expanded(
                    child: Slider(
                      value: sink.volumePercent.clamp(0, 100).toDouble(),
                      max: 100,
                      divisions: 20,
                      label: '${sink.volumePercent}%',
                      onChanged: (value) =>
                          service.setSinkVolume(sink.name, value.round()),
                    ),
                  ),
                  IconButton(
                    icon: Icon(sink.muted ? Icons.volume_off : Icons.volume_up),
                    tooltip: sink.muted ? 'Unmute' : 'Mute',
                    onPressed: () =>
                        service.setSinkMuted(sink.name, !sink.muted),
                  ),
                  IconButton(
                    icon: const Icon(Icons.delete_outline),
                    tooltip: 'Remove',
                    // The capture sink belongs to Lang: removing it from
                    // under a running recording would break the session,
                    // so it offers no delete. Everything else is the
                    // user's own and can go.
                    onPressed: sink.name == SpeechService.captureSinkName
                        ? null
                        : () async {
                            final removed = await service.removeSink(sink.name);
                            if (!context.mounted) return;
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(
                                content: Text(
                                  removed
                                      ? 'Removed ${sink.label}'
                                      : 'Could not remove ${sink.label}',
                                ),
                              ),
                            );
                          },
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }
}

/// Every playing application with the sink it goes to, and a way to move
/// it or put it back.
class _AppBindingSection extends StatelessWidget {
  const _AppBindingSection({required this.service});

  final AudioDeviceService service;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
          child: Text(
            'Applications',
            style: theme.textTheme.labelLarge?.copyWith(
              color: theme.colorScheme.primary,
            ),
          ),
        ),
        if (service.sinkInputs.isEmpty)
          const Padding(
            padding: EdgeInsets.all(16),
            child: Text('No application is playing audio'),
          )
        else
          for (final input in service.sinkInputs)
            ListTile(
              leading: const Icon(Icons.apps),
              title: Text(input.name),
              subtitle: Text(
                'playing into ${input.sinkName.isEmpty ? "the default sink" : input.sinkName}',
              ),
              trailing: PopupMenuButton<String>(
                tooltip: 'Move to',
                icon: const Icon(Icons.swap_horiz),
                onSelected: (sinkName) async {
                  if (sinkName == '__default') {
                    await service.unbindApp(input.index);
                  } else {
                    await service.bindApp(input.index, sinkName);
                  }
                },
                itemBuilder: (_) => [
                  const PopupMenuItem(
                    value: '__default',
                    child: Text('Default sink'),
                  ),
                  for (final sink in service.sinks)
                    PopupMenuItem(value: sink.name, child: Text(sink.label)),
                ],
              ),
            ),
      ],
    );
  }
}

/// Make a new sink. A remap sink keeps playing through the master, so
/// audio does not disappear into a dead end.
class _CreateSinkSection extends StatelessWidget {
  const _CreateSinkSection({
    required this.service,
    required this.controller,
    required this.busy,
    required this.onCreate,
  });

  final AudioDeviceService service;
  final TextEditingController controller;
  final bool busy;
  final Future<void> Function() onCreate;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Create a sink', style: Theme.of(context).textTheme.labelLarge),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: controller,
                  decoration: const InputDecoration(
                    labelText: 'Sink name',
                    hintText: 'my_speakers',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                  onSubmitted: (_) => busy ? null : onCreate(),
                ),
              ),
              const SizedBox(width: 8),
              FilledButton.icon(
                icon: const Icon(Icons.add),
                label: const Text('Create'),
                onPressed: busy ? null : onCreate,
              ),
            ],
          ),
          if (service.sinks.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                'A new sink mirrors the default one, so sound keeps playing.',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
        ],
      ),
    );
  }
}
