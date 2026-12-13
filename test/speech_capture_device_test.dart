import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:lang/core/services/audio_capture.dart';
import 'package:lang/core/services/speech_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('speech_device_test');
  });

  tearDown(() async {
    await tempDir.delete(recursive: true);
  });

  void mockRecorder({void Function(MethodCall call)? onStart}) {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      const MethodChannel('com.llfbandit.record/messages'),
      (call) async {
        switch (call.method) {
          case 'hasPermission':
            return true;
          case 'start':
            onStart?.call(call);
            return null;
          case 'create':
          case 'stop':
          case 'dispose':
          case 'listInputDevices':
            return null;
          default:
            return null;
        }
      },
    );
    addTearDown(
      () => messenger.setMockMethodCallHandler(
        const MethodChannel('com.llfbandit.record/messages'),
        null,
      ),
    );
  }

  /// A `pactl list sources` sample with a real microphone and a sink
  /// monitor, which is how a second application's playback is captured.
  const pactlSources = '''
Source #0
	Driver: module-alsa-card.c
	Source #0
		Name: alsa_input.pci-0000_00_1f.3.analog-stereo
		Description: Built-in Audio Analog Stereo
		Sample Specification: 44100Hz, 16-bit, stereo
		Channel Map: front-left,front-right
		Properties:
			alsa.resolution_bits = "16"
			device.api = "alsa"
			device.description = "Built-in Audio Analog Stereo"
			device.product.name = "Built-in Audio Analog Stereo"
			media.class = "Audio/Source"
			media.name = "Built-in Audio Analog Stereo"
			node.description = "Built-in Audio Analog Stereo"
			node.name = "alsa_input.pci-0000_00_1f.3.analog-stereo"
			node.nick = "Built-in Audio Analog Stereo"
Source #1
	Driver: module-alsa-card.c
	Source #1
		Name: alsa_output.pci-0000_00_1f.3.analog-stereo.monitor
		Description: Monitor of Built-in Audio Analog Stereo
		Sample Specification: 44100Hz, 16-bit, stereo
		Channel Map: front-left,front-right
		Properties:
			media.class = "Stream/Input/Audio"
			media.name = "Monitor of Built-in Audio Analog Stereo"
			media.supported_formats = "{ s16le, s32le }"
			node.description = "Monitor of Built-in Audio Analog Stereo"
			node.name = "alsa_output.pci-0000_00_1f.3.analog-stereo.monitor"
			node.nick = "Monitor of Built-in Audio Analog Stereo"
''';

  group('capture device enumeration', () {
    test('parses devices and keeps monitor sources', () {
      final devices = SpeechService.parsePactlSources(pactlSources);

      expect(devices, hasLength(2));

      final mic = devices.first;
      // the id is the PulseAudio source name, which is what
      // `parecord --device=` expects
      expect(mic.id, 'alsa_input.pci-0000_00_1f.3.analog-stereo');
      expect(mic.label, 'Built-in Audio Analog Stereo');
      expect(mic.isMonitor, isFalse);

      // the monitor is the loopback source: recording it captures
      // whatever plays on that output device
      final monitor = devices.last;
      expect(monitor.id, 'alsa_output.pci-0000_00_1f.3.analog-stereo.monitor');
      expect(monitor.label, 'Monitor of Built-in Audio Analog Stereo');
      expect(monitor.isMonitor, isTrue);
    });

    test('a monitor id is the source name, not the node name', () {
      // The regression: node.name for the monitor is the *sink* name
      // ("auto_null"), but the source is "auto_null.monitor".
      // `parecord --device=auto_null` records silence.
      const output = '''
Source #51
	Name: auto_null.monitor
	Description: Monitor of Dummy Output
	Properties:
		node.name = "auto_null"
		node.description = "Monitor of Dummy Output"
''';

      final devices = SpeechService.parsePactlSources(output);

      expect(devices, hasLength(1));
      expect(devices.single.id, 'auto_null.monitor');
      expect(devices.single.isMonitor, isTrue);
    });

    test('returns an empty list for empty output', () {
      expect(SpeechService.parsePactlSources(''), isEmpty);
    });

    test('refreshCaptureDevices populates the device list', () async {
      final service = SpeechService();
      service.runCommand = (executable, arguments) async {
        if (executable == 'pactl') return (0, pactlSources, '');
        return (1, '', 'not found');
      };

      final devices = await service.refreshCaptureDevices();

      expect(devices, hasLength(2));
      expect(service.captureDevices, hasLength(2));
      expect(service.captureDevices.any((d) => d.isMonitor), isTrue);
    });

    test('a failed pactl probe yields no devices', () async {
      final service = SpeechService();
      service.runCommand = (executable, arguments) async =>
          (1, '', 'no server');

      final devices = await service.refreshCaptureDevices();

      expect(devices, isEmpty);
      expect(service.captureDevices, isEmpty);
    });

    test('a vanished selected device is dropped', () async {
      final service = SpeechService();
      service.runCommand = (executable, arguments) async {
        if (executable == 'pactl') return (0, pactlSources, '');
        return (1, '', 'not found');
      };
      service.selectedDeviceId = 'alsa_input.pci-0000_00_1f.3.analog-stereo';

      // the microphone is unplugged: only the monitor remains
      service.runCommand = (executable, arguments) async {
        if (executable == 'pactl') {
          return (0, pactlSources.split('Source #1').last, '');
        }
        return (1, '', 'not found');
      };
      await service.refreshCaptureDevices();

      expect(service.selectedDeviceId, isNull);
    });
  });

  group('app stream capture', () {
    test('parses the playing applications', () {
      const output = '''
Sink Input #3
	Driver: protocol-native.c
	Owner Module: 12
	Client: 25
	Sink: 0
	Sample Specification: float32le 2ch 48000Hz
	Channel Map: front-left,front-right
	Properties:
		media.name = "Test Tone"
		application.name = "Firefox"
		application.process.binary = "firefox"
		media.class = "Stream/Input/Audio"
Sink Input #4
	Driver: protocol-native.c
	Properties:
		application.name = "code"
		application.process.binary = "code"
''';

      final streams = SpeechService.parsePactlSinkInputs(output);

      expect(streams, hasLength(2));
      expect(streams.first.index, 3);
      expect(streams.first.name, 'Firefox');
      expect(streams.first.binary, 'firefox');
      expect(streams.last.index, 4);
      expect(streams.last.name, 'code');
    });

    test('startAppCapture routes the stream into the capture sink', () async {
      final service = SpeechService();
      final calls = <String>[];
      service.runCommand = (executable, arguments) async {
        calls.add('$executable ${arguments.join(' ')}');
        if (executable == 'pactl' &&
            arguments.contains('list') &&
            arguments.contains('short')) {
          return (0, '', '');
        }
        return (0, '', '');
      };

      final monitor = await service.startAppCapture(7);

      expect(monitor, SpeechService.captureSinkMonitor);
      expect(
        calls.any(
          (c) =>
              c.startsWith('pactl move-sink-input 7') &&
              c.contains(SpeechService.captureSinkName),
        ),
        isTrue,
      );
      expect(service.capturedAppIndex, 7);
    });

    test('the capture sink remaps the default sink', () async {
      // The regression: a null sink swallows the audio, so the captured
      // application goes silent while it is being recorded.
      final service = SpeechService();
      final calls = <String>[];
      service.runCommand = (executable, arguments) async {
        calls.add('$executable ${arguments.join(' ')}');
        return (0, '', '');
      };

      await service.startAppCapture(1);

      final load = calls.firstWhere((c) => c.contains('load-module'));
      expect(load, contains('module-remap-sink'));
      expect(load, contains('master=@DEFAULT_SINK@'));
    });

    test('the stream returns to the sink it came from', () async {
      // The regression: an app playing to a headset was moved to the
      // default sink on stop, so it jumped to the speakers.
      final service = SpeechService();
      final calls = <String>[];
      service.runCommand = (executable, arguments) async {
        final call = '$executable ${arguments.join(' ')}';
        calls.add(call);
        if (executable == 'pactl' &&
            arguments.contains('list') &&
            arguments.contains('sink-inputs')) {
          return (
            0,
            'Sink Input #5\n\tSink: 147\n\tProperties:\n'
                '\t\tapplication.name = "Firefox"\n',
            '',
          );
        }
        if (executable == 'pactl' &&
            arguments.contains('list') &&
            arguments.contains('short') &&
            arguments.contains('sinks')) {
          return (0, '147\tauto_null\tPipeWire\tfloat32le 2ch 48000Hz\n', '');
        }
        return (0, '', '');
      };

      await service.startAppCapture(5);
      calls.clear();

      await service.stopAppCapture();

      expect(
        calls.any(
          (c) =>
              c.startsWith('pactl move-sink-input 5') &&
              c.contains('auto_null'),
        ),
        isTrue,
      );
    });

    test('a failed move leaves nothing captured', () async {
      final service = SpeechService();
      service.runCommand = (executable, arguments) async {
        if (executable == 'pactl' && arguments.contains('move-sink-input')) {
          return (1, '', 'no such stream');
        }
        return (0, '', '');
      };

      final monitor = await service.startAppCapture(9);

      expect(monitor, isNull);
      expect(service.capturedAppIndex, isNull);
    });

    test('stopAppCapture moves the stream back', () async {
      final service = SpeechService();
      final calls = <String>[];
      service.runCommand = (executable, arguments) async {
        calls.add('$executable ${arguments.join(' ')}');
        return (0, '', '');
      };
      await service.startAppCapture(5);

      await service.stopAppCapture();

      expect(
        calls.any(
          (c) =>
              c.startsWith('pactl move-sink-input 5') &&
              c.contains('@DEFAULT_SINK@'),
        ),
        isTrue,
      );
      expect(service.capturedAppIndex, isNull);
    });

    test('wine and proton duplicates are folded into one entry', () async {
      // The regression: a wine game opens one sink-input per process,
      // so the picker listed the same game three times.
      const output = '''
Sink Input #11
	Properties:
		application.name = "Game.exe"
		application.process.binary = "Game.exe"
Sink Input #12
	Properties:
		application.name = "Game.exe"
		application.process.binary = "Game.exe"
Sink Input #13
	Properties:
		application.name = "Game.exe"
		application.process.binary = "Game.exe"
Sink Input #14
	Properties:
		application.name = "Firefox"
		application.process.binary = "firefox"
''';
      final service = SpeechService();
      service.runCommand = (executable, arguments) async {
        if (executable == 'pactl' &&
            arguments.contains('list') &&
            arguments.contains('sink-inputs')) {
          return (0, output, '');
        }
        return (1, '', 'not found');
      };

      await service.refreshAppStreams();

      expect(service.appStreams, hasLength(2));
      // the lowest index of the folded group is the one that is routed
      expect(service.appStreams.first.index, 11);
      expect(service.appStreams.first.name, 'Game.exe');
      expect(service.appStreams.last.name, 'Firefox');
    });

    test('a failed sink load aborts the capture instead of moving', () async {
      // The regression: _ensureCaptureSink swallowed a failed
      // load-module, so startAppCapture ran move-sink-input against a
      // sink that did not exist and reported a generic failure.
      final service = SpeechService();
      final calls = <String>[];
      service.runCommand = (executable, arguments) async {
        final call = '$executable ${arguments.join(' ')}';
        calls.add(call);
        if (executable == 'pactl' &&
            arguments.contains('list') &&
            arguments.contains('short') &&
            arguments.contains('sinks')) {
          return (0, '', '');
        }
        if (executable == 'pactl' && arguments.contains('load-module')) {
          return (1, '', 'module-remap-sink not available');
        }
        return (0, '', '');
      };

      final monitor = await service.startAppCapture(4);

      expect(monitor, isNull);
      expect(service.capturedAppIndex, isNull);
      // the stream was never moved into a sink that does not exist
      expect(calls.any((c) => c.contains('move-sink-input')), isFalse);
      // and the UI reports the real cause
      expect(service.lastCaptureError, contains('sink'));
    });

    group('automatic source picker', () {
      /// A sink-input list with one application playing.
      const pactlOneApp = '''
Sink Input #7
	Properties:
		application.name = "Firefox"
		application.process.binary = "firefox"
''';

      /// A sink-input list with nothing playing: only system streams,
      /// which are not applications the user picked.
      const pactlSilence = '';

      test('the pick follows the application that is playing', () async {
        final service = SpeechService();
        service.runCommand = (executable, arguments) async {
          if (executable == 'pactl' &&
              arguments.contains('list') &&
              arguments.contains('sink-inputs')) {
            return (0, pactlOneApp, '');
          }
          return (1, '', 'not found');
        };

        service.setAutoCapture(true);
        expect(service.autoCapture, isTrue);
        // let the first probe run
        await pumpEventQueue();

        expect(service.autoPickLabel, 'Firefox');
      });

      test('silence falls back to the microphone', () async {
        final service = SpeechService();
        service.runCommand = (executable, arguments) async {
          if (executable == 'pactl' &&
              arguments.contains('list') &&
              arguments.contains('sink-inputs')) {
            return (0, pactlSilence, '');
          }
          return (1, '', 'not found');
        };

        service.setAutoCapture(true);
        await pumpEventQueue();

        expect(
          service.autoPickLabel,
          AudioCaptureSource.defaultMicrophone.label,
        );
      });

      test('the poll keeps probing so a later start is picked up', () async {
        final service = SpeechService();
        var playing = false;
        service.runCommand = (executable, arguments) async {
          if (executable == 'pactl' &&
              arguments.contains('list') &&
              arguments.contains('sink-inputs')) {
            return (0, playing ? pactlOneApp : pactlSilence, '');
          }
          return (1, '', 'not found');
        };

        service.setAutoCapture(true);
        await pumpEventQueue();
        expect(
          service.autoPickLabel,
          AudioCaptureSource.defaultMicrophone.label,
        );

        // the application starts playing while the picker is idle
        playing = true;
        await service.refreshAutoPick();

        expect(service.autoPickLabel, 'Firefox');
      });

      test(
        'resolving routes the playing app and records its monitor',
        () async {
          final service = SpeechService();
          final calls = <String>[];
          service.runCommand = (executable, arguments) async {
            calls.add('$executable ${arguments.join(' ')}');
            if (executable == 'pactl' &&
                arguments.contains('list') &&
                arguments.contains('sink-inputs')) {
              return (0, pactlOneApp, '');
            }
            if (executable == 'pactl' &&
                arguments.contains('list') &&
                arguments.contains('short') &&
                arguments.contains('sinks')) {
              return (0, '', '');
            }
            return (0, '', '');
          };

          final source = await service.resolveAutoSource();

          expect(source.kind, AudioSourceKind.application);
          expect(source.deviceId, SpeechService.captureSinkMonitor);
          expect(source.appIndex, 7);
          expect(
            calls.any(
              (c) =>
                  c.startsWith('pactl move-sink-input 7') &&
                  c.contains(SpeechService.captureSinkName),
            ),
            isTrue,
          );
        },
      );

      test('resolving on silence records the microphone', () async {
        final service = SpeechService();
        service.runCommand = (executable, arguments) async {
          if (executable == 'pactl' &&
              arguments.contains('list') &&
              arguments.contains('sink-inputs')) {
            return (0, pactlSilence, '');
          }
          return (1, '', 'not found');
        };

        final source = await service.resolveAutoSource();

        expect(source.kind, AudioSourceKind.microphone);
        expect(source.deviceId, isEmpty);
      });

      test('the idle poll never routes an application', () async {
        // The regression: probing while nothing was recording moved the
        // application into the capture sink, so an idle screen owned the
        // app's audio for no reason.
        final service = SpeechService();
        final calls = <String>[];
        service.runCommand = (executable, arguments) async {
          calls.add('$executable ${arguments.join(' ')}');
          if (executable == 'pactl' &&
              arguments.contains('list') &&
              arguments.contains('sink-inputs')) {
            return (0, pactlOneApp, '');
          }
          return (0, '', '');
        };

        service.setAutoCapture(true);
        await pumpEventQueue();
        await service.refreshAutoPick();

        expect(service.capturedAppIndex, isNull);
        expect(calls.any((c) => c.contains('move-sink-input')), isFalse);
        expect(calls.any((c) => c.contains('load-module')), isFalse);
      });
    });

    test('a stale capture sink is recovered on startup', () async {
      // The regression: a crashed session left the application's audio
      // stranded in the capture sink, with nothing to move it back.
      final service = SpeechService();
      final calls = <String>[];
      service.runCommand = (executable, arguments) async {
        final call = '$executable ${arguments.join(' ')}';
        calls.add(call);
        if (executable == 'pactl' &&
            arguments.contains('list') &&
            arguments.contains('short') &&
            arguments.contains('sinks')) {
          // <index> <name> <driver> <format>
          return (
            0,
            '147\tauto_null\tPipeWire\tfloat32le 2ch 48000Hz\n'
                '148\t${SpeechService.captureSinkName}\tPipeWire\tfloat32le\n',
            '',
          );
        }
        if (executable == 'pactl' &&
            arguments.contains('list') &&
            arguments.contains('short') &&
            arguments.contains('sink-inputs')) {
          // <index> <sink index> <client> <name> <format>
          // the sink column holds the sink's index
          return (0, '42\t148\t25\tFirefox\n', '');
        }
        if (executable == 'pactl' &&
            arguments.contains('short') &&
            arguments.contains('modules')) {
          return (
            0,
            '9\tmodule-remap-sink\tsink_name=${SpeechService.captureSinkName}\n',
            '',
          );
        }
        return (0, '', '');
      };

      await service.recoverStaleCapture();

      // the stranded stream is moved back out
      expect(
        calls.any(
          (c) =>
              c.startsWith('pactl move-sink-input 42') &&
              c.contains('@DEFAULT_SINK@'),
        ),
        isTrue,
      );
      // and the capture sink is removed
      expect(calls.any((c) => c.contains('unload-module')), isTrue);
    });
  });

  group('debug log', () {
    test('records nothing while disabled', () async {
      final service = SpeechService();
      service.runCommand = (executable, arguments) async => (0, '', '');

      await service.detectEngine(SpeechEngine.whisper);

      expect(service.logEntries, isEmpty);
    });

    test('records the probed command when enabled', () async {
      final service = SpeechService();
      service.debugLogging = true;
      service.runCommand = (executable, arguments) async {
        // PATH-resolved: match the name, not a hardcoded /usr/bin path
        if (executable.split('/').last == 'whisper-cli') {
          return (0, 'whisper-cli version 1.7', '');
        }
        return (1, '', 'not found');
      };

      await service.detectEngine(SpeechEngine.whisper);

      expect(service.logEntries, isNotEmpty);
      expect(
        service.logEntries.map((e) => e.message).join('\n'),
        contains('whisper-cli'),
      );
    });

    test('clearLog empties the buffer', () {
      final service = SpeechService();
      service.debugLogging = true;
      service.log('info', 'hello');
      expect(service.logEntries, hasLength(1));

      service.clearLog();

      expect(service.logEntries, isEmpty);
    });

    test('the buffer is bounded', () {
      final service = SpeechService();
      service.debugLogging = true;
      for (var i = 0; i < SpeechService.maxLogEntries + 50; i++) {
        service.log('info', 'entry $i');
      }

      expect(service.logEntries, hasLength(SpeechService.maxLogEntries));
      // the newest entries are the ones kept
      expect(
        service.logEntries.last.message,
        contains('entry ${SpeechService.maxLogEntries + 49}'),
      );
    });

    test(
      'a log entry reaches the console with print, not debugPrint',
      () async {
        // The regression: debugPrint is debugPrintThrottled, which
        // buffers a burst and flushes it a quantised 12 KB per second
        // (flutter print.dart), so a live session's log arrives late or
        // interleaved. A recording run needs the line now.
        final service = SpeechService()..debugLogging = true;
        final lines = <String>[];

        await runZoned(
          () {
            service.consoleLogging = true;
            service.log('error', 'sink load failed');
          },
          zoneSpecification: ZoneSpecification(
            print: (_, _, _, line) => lines.add(line),
          ),
        );

        expect(lines, hasLength(1));
        expect(lines.single, contains('[speech:error] sink load failed'));
      },
    );

    test('the console keeps quiet unless consoleLogging is on', () async {
      final service = SpeechService()..debugLogging = true;
      final lines = <String>[];

      await runZoned(
        () {
          service.log('error', 'sink load failed');
        },
        zoneSpecification: ZoneSpecification(
          print: (_, _, _, line) => lines.add(line),
        ),
      );

      expect(lines, isEmpty);
      // the viewer still records the entry
      expect(service.logEntries, hasLength(1));
    });
  });

  group('record configuration', () {
    test(
      'the default monitor is resolved before availability validation',
      () async {
        final service = SpeechService();
        service.selectedDeviceId =
            AudioCaptureSource.defaultSystemOutput.deviceId;
        service.runCommand = (executable, arguments) async {
          if (arguments.join(' ') == 'get-default-sink') {
            return (0, 'alsa_output.default\n', '');
          }
          if (arguments.join(' ') == 'list sources') {
            return (
              0,
              'Source #4\n'
                  '\tName: alsa_output.default.monitor\n'
                  '\tDescription: Monitor of Default Output\n',
              '',
            );
          }
          return (1, '', 'unexpected command');
        };

        expect(
          await service.sourceAvailable(AudioCaptureSource.defaultSystemOutput),
          isTrue,
        );
        // Refreshing the real source list must not discard the symbolic
        // selection the UI persists.
        expect(
          service.selectedDeviceId,
          AudioCaptureSource.defaultSystemOutput.deviceId,
        );
      },
    );

    test(
      'live capture opens the real default monitor, not the token',
      () async {
        MethodCall? recorderStart;
        final service = SpeechService();
        mockRecorder(onStart: (call) => recorderStart = call);
        service.modelsDirProvider = () async => tempDir;
        service.runCommand = (executable, arguments) async {
          expect(arguments, ['get-default-sink']);
          return (0, 'alsa_output.default\n', '');
        };

        final started = await service.startLive(
          engine: SpeechEngine.whisper,
          modelPath: 'model.bin',
          language: 'auto',
          deviceId: AudioCaptureSource.defaultSystemOutput.deviceId,
          onSegment: (_) {},
        );

        expect(started, isTrue);
        expect(
          service.currentCaptureSource?.deviceId,
          'alsa_output.default.monitor',
        );
        expect(recorderStart, isNotNull);
        expect(
          recorderStart!.arguments.toString(),
          contains('alsa_output.default.monitor'),
        );
        expect(
          recorderStart!.arguments.toString(),
          isNot(contains('@DEFAULT_MONITOR@')),
        );

        await service.stopLive(
          engine: SpeechEngine.whisper,
          modelPath: 'model.bin',
          language: 'auto',
          onSegment: (_) {},
        );
        service.dispose();
        await pumpEventQueue();
      },
    );

    test('a null mobile Whisper result reaches onError', () async {
      final service = SpeechService();
      mockRecorder();
      service.modelsDirProvider = () async => tempDir;
      service.mobilePlatformOverride = true;
      service.mobileWhisperTranscriber =
          ({
            required modelPath,
            required audioPath,
            required language,
            required suppressRepetition,
          }) async => null;
      final errors = <String>[];

      final started = await service.startLive(
        engine: SpeechEngine.whisper,
        modelPath: 'base',
        language: 'auto',
        onSegment: (_) {},
        onError: errors.add,
      );
      expect(started, isTrue);
      File('${tempDir.path}/live_chunk_0.wav').writeAsBytesSync([1, 2, 3]);

      await service.stopLive(
        engine: SpeechEngine.whisper,
        modelPath: 'base',
        language: 'auto',
        onSegment: (_) {},
        onError: errors.add,
      );

      expect(errors, ['transcription failed']);
      service.dispose();
      await pumpEventQueue();
    });

    test('an empty mobile Whisper result remains genuine no-speech', () async {
      final service = SpeechService()..mobilePlatformOverride = true;
      service.mobileWhisperTranscriber =
          ({
            required modelPath,
            required audioPath,
            required language,
            required suppressRepetition,
          }) async => '';
      final audio = File('${tempDir.path}/silence.wav')
        ..writeAsBytesSync([1, 2, 3]);

      final (text, language) = await service.transcribeFile(
        audio.path,
        engine: SpeechEngine.whisper,
        modelPath: 'base',
      );

      expect(text, isEmpty);
      expect(language, isNull);
    });

    test('the selected device reaches the recorder config', () async {
      final service = SpeechService();
      service.selectedDeviceId = 'some.monitor';

      final config = service.recordConfigForTest();

      expect(config.device?.id, 'some.monitor');
    });

    test('no device means the system default', () async {
      final service = SpeechService();

      final config = service.recordConfigForTest();

      expect(config.device, isNull);
    });
  });

  group('engine invocation', () {
    test('the executable is resolved from PATH, not just /usr/bin', () {
      // A user-installed ~/.local/bin/whisper-cli must win over the
      // system path: hardcoding /usr/bin made it invisible.
      final dir = Directory.systemTemp.createTempSync('engine_path');
      SpeechService.engineSearchPathOverride = dir.path;
      try {
        final engine = File('${dir.path}/whisper-cli');
        engine.writeAsStringSync('#!/bin/sh\n');

        expect(
          SpeechService.engineBinaryForTest('whisper-cli'),
          isNot('/usr/bin/whisper-cli'),
        );
      } finally {
        SpeechService.engineSearchPathOverride = null;
        dir.deleteSync(recursive: true);
      }
    });

    test('a rejected argument is an error, not silent audio', () async {
      // whisper-cli rejects unknown options with `error: ...` on stderr
      // and still exits 0. Treating that as success produced
      // "no text produced" on every live chunk.
      final service = SpeechService();
      final attempts = <List<String>>[];
      // the capture layer validates the input before the engine runs
      final chunk = File('${tempDir.path}/chunk.wav')
        ..writeAsBytesSync(const [1, 2, 3, 4]);
      service.runCommand = (executable, arguments) async {
        attempts.add(arguments);
        return (
          0,
          '',
          'error: unknown argument: --no-context\n\nusage: whisper-cli '
              '[options] file0.wav file1.wav ...\n',
        );
      };

      final call = service.transcribeFile(
        chunk.path,
        engine: SpeechEngine.whisper,
        modelPath: '${tempDir.path}/ggml-base.bin',
        suppressRepetition: true,
      );
      await expectLater(
        call,
        throwsA(
          isA<Exception>().having(
            (e) => e.toString(),
            'message',
            contains('engine rejected the invocation'),
          ),
        ),
      );

      // and the flags it built must not include the bogus long form
      expect(attempts.single, isNot(contains('--no-context')));
      expect(attempts.single, contains('-mc'));
      expect(attempts.single, contains('0'));
    });
  });
}
