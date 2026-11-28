import 'dart:io';

import 'package:record/record.dart';

/// What the audio came from. The transcription engine only ever sees the
/// resulting samples: a microphone, a sink monitor, one application routed
/// through a capture sink, a mix of microphone and playback, and a file all
/// feed the same pipeline.
enum AudioSourceKind { microphone, systemOutput, application, combined, file }

/// One capture target, independent of the STT engine.
class AudioCaptureSource {
  final AudioSourceKind kind;

  /// `parecord --device=` id, or the file path for [AudioSourceKind.file].
  /// Empty means the PulseAudio/PipeWire default source.
  final String deviceId;
  final String label;
  final int? appIndex;

  const AudioCaptureSource({
    required this.kind,
    required this.deviceId,
    required this.label,
    this.appIndex,
  });

  static const defaultMicrophone = AudioCaptureSource(
    kind: AudioSourceKind.microphone,
    deviceId: '',
    label: 'System default (microphone)',
  );

  static const defaultSystemOutput = AudioCaptureSource(
    kind: AudioSourceKind.systemOutput,
    deviceId: '@DEFAULT_MONITOR@',
    label: 'System output (all app audio)',
  );

  factory AudioCaptureSource.monitor(String deviceId, String label) =>
      AudioCaptureSource(
        kind: AudioSourceKind.systemOutput,
        deviceId: deviceId,
        label: label,
      );

  factory AudioCaptureSource.application(
    int index,
    String name,
    String monitorId,
  ) => AudioCaptureSource(
    kind: AudioSourceKind.application,
    deviceId: monitorId,
    label: name,
    appIndex: index,
  );

  factory AudioCaptureSource.combined(String monitorId, String label) =>
      AudioCaptureSource(
        kind: AudioSourceKind.combined,
        deviceId: monitorId,
        label: label,
      );

  factory AudioCaptureSource.file(String path) => AudioCaptureSource(
    kind: AudioSourceKind.file,
    deviceId: path,
    label: path.split(Platform.pathSeparator).last,
  );

  @override
  bool operator ==(Object other) =>
      other is AudioCaptureSource &&
      other.kind == kind &&
      other.deviceId == deviceId &&
      other.appIndex == appIndex;

  @override
  int get hashCode => Object.hash(kind, deviceId, appIndex);
}

/// Captures audio into a WAV file. Implementations know nothing about
/// Whisper, languages or transcript segments.
abstract class AudioCapture {
  AudioCaptureSource get source;

  /// Start writing audio to [path]. Returns false when the source is not
  /// available. For [AudioSourceKind.file], [path] is ignored: the already
  /// existing [AudioCaptureSource.deviceId] is the input.
  Future<bool> start(String path);

  /// Finish the current capture and release the source.
  Future<void> stop();

  /// Raw amplitude stream, used by the sensitivity meter.
  Stream<Amplitude> onAmplitude(Duration interval);
}

/// Live capture through `parecord`/`ffmpeg` via the `record` package.
///
/// A sink monitor is passed to `parecord --device=<source name>` exactly
/// like a microphone: the source name (not node.name) is what PulseAudio
/// expects. Nothing here assumes the device is a microphone.
class RecorderAudioCapture implements AudioCapture {
  RecorderAudioCapture(
    this.source, {
    AudioRecorder? recorder,
    this.sampleRate = 16000,
    this.numChannels = 1,
  }) : _recorder = recorder ?? AudioRecorder();

  @override
  final AudioCaptureSource source;
  final AudioRecorder _recorder;
  final int sampleRate;
  final int numChannels;

  static RecordConfig configFor(
    AudioCaptureSource source, {
    int sampleRate = 16000,
    int numChannels = 1,
  }) {
    final id = source.deviceId;
    return RecordConfig(
      encoder: AudioEncoder.wav,
      sampleRate: sampleRate,
      numChannels: numChannels,
      device: id.isEmpty
          ? null
          : InputDevice(
              id: id,
              label: source.label.isEmpty ? id : source.label,
            ),
    );
  }

  @override
  Future<bool> start(String path) async {
    await _recorder.start(configFor(source), path: path);
    return true;
  }

  @override
  Future<void> stop() => _recorder.stop();

  @override
  Stream<Amplitude> onAmplitude(Duration interval) =>
      _recorder.onAmplitudeChanged(interval);
}

/// An existing recording. It participates in the same capture interface so
/// file and live transcription share one path through the service.
class FileAudioCapture implements AudioCapture {
  FileAudioCapture(this.source);

  factory FileAudioCapture.at(String path) =>
      FileAudioCapture(AudioCaptureSource.file(path));

  @override
  final AudioCaptureSource source;

  @override
  Future<bool> start(String path) async => File(source.deviceId).existsSync();

  @override
  Future<void> stop() async {}

  @override
  Stream<Amplitude> onAmplitude(Duration interval) =>
      const Stream<Amplitude>.empty();
}

AudioCapture createAudioCapture(
  AudioCaptureSource source, {
  AudioRecorder? recorder,
}) {
  if (source.kind == AudioSourceKind.file) return FileAudioCapture(source);
  return RecorderAudioCapture(source, recorder: recorder);
}
