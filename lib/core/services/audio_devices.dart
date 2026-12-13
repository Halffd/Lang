import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'package:lang/core/services/speech_service.dart';

/// Command execution for tests: (exit code, stdout, stderr).
typedef DeviceCommandRunner =
    Future<(int, String, String)> Function(String, List<String>);

Future<(int, String, String)> _defaultRunner(
  String executable,
  List<String> arguments,
) async {
  final result = await Process.run(executable, arguments);
  return (
    result.exitCode,
    (result.stdout as String?) ?? '',
    (result.stderr as String?) ?? '',
  );
}

/// One PulseAudio sink, with the volume the server reports for it.
class AudioSink {
  const AudioSink({
    required this.index,
    required this.name,
    required this.label,
    required this.volumePercent,
    required this.muted,
  });

  final int index;
  final String name;
  final String label;

  /// Master volume across the sink's channels, 0..100.
  final int volumePercent;
  final bool muted;

  @override
  bool operator ==(Object other) =>
      other is AudioSink &&
      other.index == index &&
      other.name == name &&
      other.label == label &&
      other.volumePercent == volumePercent &&
      other.muted == muted;

  @override
  int get hashCode => Object.hash(index, name, label, volumePercent, muted);
}

/// One application currently playing into a sink.
class AudioSinkInput {
  const AudioSinkInput({
    required this.index,
    required this.name,
    required this.sinkName,
  });

  final int index;
  final String name;

  /// The sink the stream is currently routed to.
  final String sinkName;

  @override
  bool operator ==(Object other) =>
      other is AudioSinkInput &&
      other.index == index &&
      other.name == name &&
      other.sinkName == sinkName;

  @override
  int get hashCode => Object.hash(index, name, sinkName);
}

/// What the microphone test should actually record from.
enum MicTestOutcome { running, noDevice, unavailable }

/// PulseAudio sink and stream management for the speech screen.
///
/// The device list the recorder sees is not enough to manage audio:
/// `record`'s Linux implementation deliberately drops monitor sources,
/// and the capture sink the speech service routes applications through
/// is a real sink the user has to be able to see, rename and remove.
/// This service talks to `pactl` directly, so volumes, sinks and
/// per-application routing are all first-class.
///
/// Every command runs through [runner], which tests replace.
class AudioDeviceService with ChangeNotifier {
  AudioDeviceService({DeviceCommandRunner? runner})
    : _run = runner ?? _defaultRunner;

  final DeviceCommandRunner _run;

  static const int _maxVolume = 100;

  List<AudioSink> _sinks = const [];
  List<AudioSinkInput> _sinkInputs = const [];

  /// Sinks with their current volume, refreshed by [refresh].
  List<AudioSink> get sinks => _sinks;

  /// Applications playing audio, refreshed by [refresh].
  List<AudioSinkInput> get sinkInputs => _sinkInputs;

  bool get _isMobile =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS);

  /// Re-read sinks and sink inputs from the server.
  Future<void> refresh() async {
    if (_isMobile) {
      _sinks = const [];
      _sinkInputs = const [];
      notifyListeners();
      return;
    }
    final sinks = await _listSinks();
    final inputs = await _listSinkInputs();
    var changed = !_sameList(sinks, _sinks) || !_sameList(inputs, _sinkInputs);
    _sinks = sinks;
    _sinkInputs = inputs;
    if (changed) notifyListeners();
  }

  static bool _sameList<T>(List<T> a, List<T> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  Future<List<AudioSink>> _listSinks() async {
    try {
      final (code, stdout, stderr) = await _run('pactl', ['list', 'sinks']);
      if (code != 0) {
        debugPrint('pactl list sinks failed ($code): $stderr');
        return const [];
      }
      return parsePactlSinks(stdout);
    } catch (e) {
      debugPrint('sink enumeration failed: $e');
      return const [];
    }
  }

  Future<List<AudioSinkInput>> _listSinkInputs() async {
    try {
      final (code, stdout, stderr) = await _run('pactl', [
        'list',
        'sink-inputs',
      ]);
      if (code != 0) {
        debugPrint('pactl list sink-inputs failed ($code): $stderr');
        return const [];
      }
      return parsePactlSinkInputsBinding(stdout);
    } catch (e) {
      debugPrint('sink-input enumeration failed: $e');
      return const [];
    }
  }

  /// Parse `pactl list sinks` into sinks carrying their volume.
  ///
  /// Exposed for tests: the volume lives in a `Volume:` line whose
  /// front-left/front-right percentages are averaged, and the state
  /// word `MUTED`/`SUSPENDED` distinguishes a muted sink from a
  /// running one.
  @visibleForTesting
  static List<AudioSink> parsePactlSinks(String output) {
    final sinks = <AudioSink>[];
    int? index;
    String? name;
    String? description;
    int volume = 0;
    var muted = false;

    int parseVolume(String line) {
      final values = RegExp(
        r'(\d+)%',
      ).allMatches(line).map((m) => int.tryParse(m.group(1)!) ?? 0).toList();
      if (values.isEmpty) return 0;
      return values.reduce((a, b) => a + b) ~/ values.length;
    }

    void flush() {
      final sinkName = name;
      if (sinkName == null || sinkName.isEmpty) return;
      sinks.add(
        AudioSink(
          index: index ?? 0,
          name: sinkName,
          label: description ?? sinkName,
          volumePercent: volume.clamp(0, _maxVolume),
          muted: muted,
        ),
      );
      index = null;
      name = null;
      description = null;
      volume = 0;
      muted = false;
    }

    for (final raw in output.split('\n')) {
      final line = raw.trim();
      if (line.startsWith('Sink #')) {
        flush();
        index = int.tryParse(line.substring('Sink #'.length).trim());
      } else if (line.startsWith('Name:')) {
        name = line.substring('Name:'.length).trim();
      } else if (line.startsWith('Description:')) {
        description = line.substring('Description:'.length).trim();
      } else if (line.startsWith('Volume:')) {
        volume = parseVolume(line);
      } else if (line.startsWith('Mute:')) {
        muted = line.substring('Mute:'.length).trim() == 'yes';
      }
    }
    flush();
    return sinks;
  }

  /// Parse `pactl list sink-inputs` into the streams and their sinks.
  ///
  /// Kept separate from [SpeechService.parsePactlSinkInputs] because
  /// that one answers "what is playing" and drops the sink a stream is
  /// routed to; binding a stream to another sink needs exactly that.
  @visibleForTesting
  static List<AudioSinkInput> parsePactlSinkInputsBinding(String output) {
    final inputs = <AudioSinkInput>[];
    int? index;
    String? name;
    String? sink;

    void flush() {
      if (index == null) return;
      inputs.add(
        AudioSinkInput(
          index: index!,
          name: name ?? 'application ${index!}',
          sinkName: sink ?? '',
        ),
      );
      index = null;
      name = null;
      sink = null;
    }

    for (final raw in output.split('\n')) {
      final line = raw.trim();
      if (line.startsWith('Sink Input #')) {
        flush();
        index = int.tryParse(line.substring('Sink Input #'.length).trim());
      } else if (line.startsWith('application.name = ')) {
        name = line
            .substring('application.name = '.length)
            .trim()
            .replaceAll('"', '');
      } else if (line.startsWith('Sink:')) {
        sink = line.substring('Sink:'.length).trim();
      }
    }
    flush();
    return inputs;
  }

  /// Create a sink. Returns the new sink's name, or null on failure.
  Future<String?> createSink({
    required String name,
    String? description,
    String? master,
  }) async {
    final args = <String>[
      'load-module',
      'module-remap-sink',
      'sink_name=$name',
      'master=${master ?? '@DEFAULT_SINK@'}',
    ];
    final shown = description ?? name;
    args.add('sink_properties=device.description=$shown');
    try {
      final (code, _, stderr) = await _run('pactl', args);
      if (code != 0) {
        debugPrint('could not create the sink: $stderr');
        return null;
      }
      await refresh();
      return name;
    } catch (e) {
      debugPrint('sink creation failed: $e');
      return null;
    }
  }

  /// Remove a sink. Applications playing into it fall back to the
  /// server's default sink, which is what a user expects.
  Future<bool> removeSink(String name) async {
    try {
      final moduleId = await _moduleIdForSink(name);
      if (moduleId.isEmpty) return false;
      final (code, _, stderr) = await _run('pactl', [
        'unload-module',
        moduleId,
      ]);
      if (code != 0) {
        debugPrint('could not remove the sink: $stderr');
        return false;
      }
      await refresh();
      return true;
    } catch (e) {
      debugPrint('sink removal failed: $e');
      return false;
    }
  }

  Future<String> _moduleIdForSink(String name) async {
    final (code, stdout, _) = await _run('pactl', ['list', 'short', 'modules']);
    if (code != 0) return '';
    for (final line in stdout.split('\n')) {
      final columns = line.trim().split(RegExp(r'\s+'));
      if (columns.length < 3) continue;
      if (columns.skip(2).any((argument) => argument == 'sink_name=$name')) {
        return columns.first;
      }
    }
    return '';
  }

  /// Move an application's stream to [sinkName]. Returns false when the
  /// stream index or sink does not exist any more.
  Future<bool> bindApp(int sinkInputIndex, String sinkName) async {
    try {
      final (code, _, stderr) = await _run('pactl', [
        'move-sink-input',
        '$sinkInputIndex',
        sinkName,
      ]);
      if (code != 0) {
        debugPrint('could not move the stream: $stderr');
        return false;
      }
      await refresh();
      return true;
    } catch (e) {
      debugPrint('binding failed: $e');
      return false;
    }
  }

  /// Return an application's stream to the default sink.
  Future<bool> unbindApp(int sinkInputIndex) async {
    try {
      final (code, _, stderr) = await _run('pactl', [
        'move-sink-input',
        '$sinkInputIndex',
        '@DEFAULT_SINK@',
      ]);
      if (code != 0) {
        debugPrint('could not unbind the stream: $stderr');
        return false;
      }
      await refresh();
      return true;
    } catch (e) {
      debugPrint('unbinding failed: $e');
      return false;
    }
  }

  /// Set a sink's volume, 0..100. Clamped, so an out-of-range request
  /// never reaches the server.
  Future<bool> setSinkVolume(String sinkName, int percent) async {
    final value = percent.clamp(0, _maxVolume);
    try {
      final (code, _, stderr) = await _run('pactl', [
        'set-sink-volume',
        sinkName,
        '$value%',
      ]);
      if (code != 0) {
        debugPrint('could not set the volume: $stderr');
        return false;
      }
      await refresh();
      return true;
    } catch (e) {
      debugPrint('volume change failed: $e');
      return false;
    }
  }

  /// Mute or unmute a sink.
  Future<bool> setSinkMuted(String sinkName, bool muted) async {
    try {
      final (code, _, stderr) = await _run('pactl', [
        'set-sink-mute',
        sinkName,
        muted ? '1' : '0',
      ]);
      if (code != 0) {
        debugPrint('could not change the mute state: $stderr');
        return false;
      }
      await refresh();
      return true;
    } catch (e) {
      debugPrint('mute change failed: $e');
      return false;
    }
  }
}
