import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lang/core/ipc/ipc.dart';
import 'package:lang/core/services/socket_ipc_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('socket IPC bridge', () {
    late SocketIpcService server;
    late String socketPath;

    setUp(() async {
      server = SocketIpcService.instance;
      await server.stop();
      server.register(
        IpcCommands.ping,
        (_) async => {'pong': true, 'version': ipcVersion},
      );
      server.register(IpcCommands.lookup, (args) async {
        final word = args['word'] as String? ?? '';
        return [
          {'term': word, 'reading': 'ねこ'},
        ];
      });
      server.register(
        IpcCommands.screenshot,
        (args) async => {
          'path': args['path'],
          'kind': args['kind'],
          'monitor': args['monitor'],
        },
      );
      server.register(
        IpcCommands.navigate,
        (args) async => {
          'route': args['route'],
          'action': args['action'] ?? '',
        },
      );
      final started = await server.start();
      expect(started, isTrue, reason: 'IPC server should bind');
      socketPath = server.socketPath!;
    });

    tearDown(() async {
      await server.stop();
      if (await File(socketPath).exists()) await File(socketPath).delete();
    });

    test('ping returns pong', () async {
      final result = await IpcClient(
        socketPath: socketPath,
      ).call(IpcCommands.ping);
      expect(result.ok, isTrue, reason: result.error);
      expect((result.result as Map)['pong'], isTrue);
    });

    test('client falls back to the next socket path', () async {
      final result = await IpcClient(
        socketPaths: ['${socketPath}.missing', socketPath],
      ).call(IpcCommands.ping);
      expect(result.ok, isTrue, reason: result.error);
      expect((result.result as Map)['pong'], isTrue);
    });

    test('lookup passes args', () async {
      final result = await IpcClient(
        socketPath: socketPath,
      ).call(IpcCommands.lookup, {'word': '猫'});
      expect(result.ok, isTrue, reason: result.error);
      final list = result.result as List;
      expect(list.first['term'], '猫');
    });

    test('screenshot passes path and capture options', () async {
      final result = await IpcClient(socketPath: socketPath).call(
        IpcCommands.screenshot,
        {'path': '/tmp/opencode/lang.png', 'kind': 'window', 'monitor': 1},
      );
      expect(result.ok, isTrue, reason: result.error);
      final map = result.result as Map;
      expect(map['path'], '/tmp/opencode/lang.png');
      expect(map['kind'], 'window');
      expect(map['monitor'], 1);
    });

    test('navigate passes route and action', () async {
      final result = await IpcClient(
        socketPath: socketPath,
      ).call(IpcCommands.navigate, {'route': 'srs', 'action': 'add-card'});
      expect(result.ok, isTrue, reason: result.error);
      final map = result.result as Map;
      expect(map['route'], 'srs');
      expect(map['action'], 'add-card');
    });

    test('unknown command returns error', () async {
      final result = await IpcClient(socketPath: socketPath).call('nope');
      expect(result.ok, isFalse);
      expect(result.error, contains('unknown command'));
    });

    test('client handles absent app gracefully', () async {
      final result = await IpcClient(
        socketPath: '${socketPath}.missing',
        timeout: const Duration(milliseconds: 200),
      ).call(IpcCommands.ping);
      expect(result.ok, isFalse);
      expect(result.error, contains('cannot connect'));
    });
  });
}
