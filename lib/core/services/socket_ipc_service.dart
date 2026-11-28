/// Unix-socket server that lets the `lang` CLI talk to the running app.
///
/// Pure Dart (no Flutter imports) so it can be unit-tested headlessly.
/// The app registers command handlers after its providers are ready;
/// each connection is one line-delimited [IpcRequest] followed by one
/// [IpcResponse]. Malformed lines get an error response instead of
/// tearing down the connection.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:lang/core/ipc/ipc.dart';

/// Handler result is serialized as the response's `result` field.
/// Throwing produces `{"ok":false,"error":"..."}`.
typedef IpcHandler = Future<Object?> Function(Map<String, dynamic> args);

class SocketIpcService {
  SocketIpcService._();

  static final SocketIpcService instance = SocketIpcService._();

  ServerSocket? _server;
  String? _socketPath;
  final Map<String, IpcHandler> _handlers = {};

  bool get isRunning => _server != null;
  String? get socketPath => _socketPath;

  /// Register or replace the handler for [cmd].
  void register(String cmd, IpcHandler handler) => _handlers[cmd] = handler;

  /// Start listening. Safe to call more than once. Returns false on
  /// platforms without Unix sockets or when binding fails.
  Future<bool> start() async {
    if (_server != null) return true;
    if (Platform.isWindows) return false;

    final path = resolveIpcSocketPath();
    try {
      // Inside Flatpak the shared location is $HOME/.lang; create it on
      // first launch instead of failing to bind.
      final parent = Directory(File(path).parent.path);
      if (!parent.existsSync()) await parent.create(recursive: true);
      await _removeStaleSocket(path);
      final address = InternetAddress(path, type: InternetAddressType.unix);
      _server = await ServerSocket.bind(address, 0);
      _socketPath = path;
      _server!.listen(
        _onConnection,
        onError: (Object e) {
          // A broken client must not bring down the server.
        },
      );
      return true;
    } catch (e) {
      _server = null;
      _socketPath = null;
      return false;
    }
  }

  Future<void> stop() async {
    await _server?.close();
    _server = null;
    final path = _socketPath;
    _socketPath = null;
    if (path != null) {
      try {
        final file = File(path);
        if (await file.exists()) await file.delete();
      } catch (_) {}
    }
  }

  /// Delete the socket only if no live server answers on it.
  Future<void> _removeStaleSocket(String path) async {
    final file = File(path);
    if (!await file.exists()) return;
    try {
      final probe = await Socket.connect(
        InternetAddress(path, type: InternetAddressType.unix),
        0,
        timeout: const Duration(milliseconds: 300),
      );
      probe.destroy();
      // Someone is already serving — do not steal their socket path.
      throw StateError('Lang IPC socket already in use: $path');
    } catch (e) {
      if (e is StateError) rethrow;
      await file.delete();
    }
  }

  Future<void> _onConnection(Socket socket) async {
    try {
      // Respond to each request as soon as it is complete. Waiting for
      // the client to close first would deadlock one-shot CLI clients.
      final lines = socket
          .cast<List<int>>()
          .transform(utf8.decoder)
          .transform(const LineSplitter());
      await for (final line in lines) {
        if (line.trim().isEmpty) continue;
        final response = await _handleLine(line);
        socket.writeln(jsonEncode(response.toJson()));
        await socket.flush();
      }
    } catch (_) {
      // Client disconnected mid-request; nothing else to do.
    }
    socket.destroy();
  }

  Future<IpcResponse> _handleLine(String line) async {
    int id = 0;
    try {
      final decoded = jsonDecode(line);
      if (decoded is! Map) {
        return IpcResponse(
          id: id,
          ok: false,
          error: 'request must be an object',
        );
      }
      final request = IpcRequest.fromJson(Map<String, dynamic>.from(decoded));
      id = request.id;
      final handler = _handlers[request.cmd];
      if (handler == null) {
        return IpcResponse(
          id: id,
          ok: false,
          error: 'unknown command: ${request.cmd}',
        );
      }
      final result = await handler(request.args);
      return IpcResponse(id: id, ok: true, result: result);
    } catch (e) {
      return IpcResponse(id: id, ok: false, error: e.toString());
    }
  }
}
