import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:lang/core/services/audio_capture.dart';
import 'package:lang/core/services/speech_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('audio_capture_test');
  });

  tearDown(() async {
    await tempDir.delete(recursive: true);
  });

  group('capture sources', () {
    test('sink monitors are passed to parecord by source name', () {
      final config = RecorderAudioCapture.configFor(
        AudioCaptureSource.monitor(
          'alsa_output.usb-HECATE.monitor',
          'Monitor of HECATE',
        ),
      );

      expect(config.device?.id, 'alsa_output.usb-HECATE.monitor');
      expect(config.device?.label, 'Monitor of HECATE');
      expect(config.sampleRate, 16000);
    });

    test('the default monitor shortcut is a system output source', () {
      expect(
        AudioCaptureSource.defaultSystemOutput.kind,
        AudioSourceKind.systemOutput,
      );
      expect(
        AudioCaptureSource.defaultSystemOutput.deviceId,
        '@DEFAULT_MONITOR@',
      );
      expect(
        RecorderAudioCapture.configFor(
          AudioCaptureSource.defaultSystemOutput,
        ).device?.id,
        '@DEFAULT_MONITOR@',
      );
    });

    test('file capture validates the input before transcription', () async {
      final file = File('${tempDir.path}/clip.wav')..writeAsBytesSync([1, 2]);
      final missing = FileAudioCapture.at('${tempDir.path}/gone.wav');

      expect(await missing.start('ignored'), isFalse);
      expect(await FileAudioCapture.at(file.path).start('ignored'), isTrue);
    });

    test(
      'the service resolves a persisted monitor id to a capture source',
      () async {
        final service = SpeechService();
        service.runCommand = (executable, arguments) async => (
          0,
          'Source #1\n\tName: auto_null.monitor\n'
              '\tDescription: Renamed Output\n'
              '\tProperties:\n\t\tMonitor of Sink: auto_null\n',
          '',
        );

        // enum + parser see the same monitor; the service then maps the id
        // back to a system-output capture rather than a microphone.
        await service.refreshCaptureDevices();
        final source = RecorderAudioCapture.configFor(
          AudioCaptureSource.monitor('auto_null.monitor', 'Renamed Output'),
        );
        expect(
          source.device?.id,
          service.recordConfigForTest('auto_null.monitor').device?.id,
        );
        expect(service.captureDevices.single.isMonitor, isTrue);
      },
    );
  });

  group('combined microphone and system audio', () {
    test(
      'routes playback and loops the microphone into the capture sink',
      () async {
        final service = SpeechService();
        final calls = <String>[];
        service.runCommand = (executable, arguments) async {
          calls.add('$executable ${arguments.join(' ')}');
          if (executable == 'pactl' &&
              arguments.contains('list') &&
              arguments.contains('short') &&
              arguments.contains('sinks')) {
            return (
              0,
              '0\tauto_null\tPipeWire\tfloat32le 2ch\n'
                  '2\tlang_capture\tmodule-remap-sink\tfloat32le 2ch\n',
              '',
            );
          }
          if (executable == 'pactl' &&
              arguments.contains('list') &&
              arguments.contains('short') &&
              arguments.contains('sink-inputs')) {
            return (0, '9\t0\t25\tFirefox\tfloat32le 2ch\n', '');
          }
          if (executable == 'pactl' && arguments.contains('load-module')) {
            return (0, '42\n', '');
          }
          return (0, '', '');
        };

        final monitor = await service.startCombinedCapture(
          microphoneId: 'usb_mic',
        );

        expect(monitor, SpeechService.captureSinkMonitor);
        expect(
          calls.any(
            (c) =>
                c.startsWith('pactl move-sink-input 9') &&
                c.contains(SpeechService.captureSinkName),
          ),
          isTrue,
        );
        expect(
          calls.any(
            (c) =>
                c.contains('module-loopback') &&
                c.contains('source=usb_mic') &&
                c.contains('sink=${SpeechService.captureSinkName}'),
          ),
          isTrue,
        );
        expect(service.isCombinedCapture, isTrue);

        calls.clear();
        await service.stopCombinedCapture();

        expect(calls.any((c) => c == 'pactl unload-module 42'), isTrue);
        expect(service.isCombinedCapture, isFalse);
      },
    );

    test('a monitor source is recognised from Monitor of Sink alone', () {
      const output = '''
Source #7
	Name: renamed.monitor
	Description: HECATE Output
	Properties:
		node.name = "renamed"
		media.class = "Audio/Source"
		Monitor of Sink: alsa_output.usb-HECATE
''';
      final devices = SpeechService.parsePactlSources(output);
      expect(devices.single.isMonitor, isTrue);
    });
  });
}
