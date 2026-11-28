/// Line-delimited JSON IPC shared by the Lang desktop app and the `lang`
/// CLI. Pure Dart so the CLI can import it without pulling in Flutter.
///
/// Wire format: one JSON object per line, terminated by `\n`.
/// Request:  {"id":1,"cmd":"lookup","args":{"word":"猫","lang":"ja"}}
/// Response: {"id":1,"ok":true,"result":{...}}
///       or: {"id":1,"ok":false,"error":"..."}
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

const ipcVersion = '1.0.0';

/// Commands the app understands.
class IpcCommands {
  static const ping = 'ping';
  static const lookup = 'lookup';
  static const analyze = 'analyze';
  static const show = 'show';
  static const status = 'status';
  static const quit = 'quit';
  static const screenshot = 'screenshot';
  static const navigate = 'navigate';
}

/// One request line.
class IpcRequest {
  final int id;
  final String cmd;
  final Map<String, dynamic> args;

  const IpcRequest({required this.id, required this.cmd, this.args = const {}});

  Map<String, dynamic> toJson() => {'id': id, 'cmd': cmd, 'args': args};

  factory IpcRequest.fromJson(Map<String, dynamic> json) => IpcRequest(
    id: (json['id'] as num?)?.toInt() ?? 0,
    cmd: json['cmd']?.toString() ?? '',
    args:
        (json['args'] as Map?)?.map((k, v) => MapEntry(k.toString(), v)) ??
        <String, dynamic>{},
  );
}

/// One response line.
class IpcResponse {
  final int id;
  final bool ok;
  final Object? result;
  final String? error;

  const IpcResponse({
    required this.id,
    required this.ok,
    this.result,
    this.error,
  });

  Map<String, dynamic> toJson() => {
    'id': id,
    'ok': ok,
    if (ok) 'result': result,
    if (!ok) 'error': error ?? 'unknown error',
  };

  factory IpcResponse.fromJson(Map<String, dynamic> json) => IpcResponse(
    id: (json['id'] as num?)?.toInt() ?? 0,
    ok: json['ok'] as bool? ?? false,
    result: json['result'],
    error: json['error']?.toString(),
  );
}

/// Resolve the Unix socket path used by both sides.
///
/// Prefers `$XDG_RUNTIME_DIR` (private per-user tmpfs), falls back to
/// `/tmp`. The uid suffix prevents collisions between users sharing a
/// machine.
String resolveIpcSocketPath() {
  final uid = Platform.isWindows ? 'win' : _uid();
  // Flatpak sandbox writes into a private view of XDG_RUNTIME_DIR: a
  // socket bound there is invisible to CLI clients on the host. $HOME is
  // shared (the Flatpak manifest grants --filesystem=home), so use it.
  if (Platform.environment['FLATPAK_ID']?.isNotEmpty ?? false) {
    final home = Platform.environment['HOME'];
    if (home != null && home.isNotEmpty) {
      return '$home/.lang/lang-$uid.sock';
    }
  }
  final runtimeDir = Platform.environment['XDG_RUNTIME_DIR'];
  if (runtimeDir != null && runtimeDir.isNotEmpty) {
    return '$runtimeDir/lang-$uid.sock';
  }
  if (Platform.isWindows) {
    return r'\\.\pipe\lang-ipc';
  }
  return '/tmp/lang-$uid.sock';
}

/// Every path a CLI client should try, in priority order.
///
/// The host CLI cannot see a Flatpak app's private runtime dir, so it also
/// probes the shared home-directory path used inside the sandbox.
List<String> resolveIpcSocketPaths() {
  final uid = Platform.isWindows ? 'win' : _uid();
  final candidates = <String>[resolveIpcSocketPath()];
  final runtimeDir = Platform.environment['XDG_RUNTIME_DIR'];
  if (runtimeDir != null && runtimeDir.isNotEmpty) {
    candidates.add('$runtimeDir/lang-$uid.sock');
  }
  final home = Platform.environment['HOME'];
  if (home != null && home.isNotEmpty) {
    candidates.add('$home/.lang/lang-$uid.sock');
  }
  return candidates.toSet().toList();
}

String _uid() {
  try {
    final result = Process.runSync('id', ['-u'], runInShell: false);
    if (result.exitCode == 0) return result.stdout.toString().trim();
  } catch (_) {}
  return '0';
}

/// Result of a single CLI→app round trip.
class IpcCallResult {
  final bool ok;
  final Object? result;
  final String? error;

  const IpcCallResult._({required this.ok, this.result, this.error});

  factory IpcCallResult.success(Object? result) =>
      IpcCallResult._(ok: true, result: result);
  factory IpcCallResult.failure(String error) =>
      IpcCallResult._(ok: false, error: error);
}

/// Minimal client: connect to the app socket, send one request, read one
/// response, close. Reconnects each call — the app is long-lived but
/// clients are one-shot CLI invocations.
class IpcClient {
  IpcClient({
    String? socketPath,
    List<String>? socketPaths,
    this.timeout = const Duration(seconds: 5),
  }) : socketPaths =
           socketPaths ??
           (socketPath != null ? [socketPath] : resolveIpcSocketPaths());

  /// Paths tried in order; the first is the app's primary path.
  final List<String> socketPaths;
  final Duration timeout;

  Future<IpcCallResult> call(
    String cmd, [
    Map<String, dynamic> args = const {},
  ]) async {
    Object? lastConnectError;
    for (final path in socketPaths) {
      final id = DateTime.now().microsecondsSinceEpoch;
      Socket socket;
      try {
        socket = await Socket.connect(
          InternetAddress(path, type: InternetAddressType.unix),
          0,
          timeout: timeout,
        );
      } catch (e) {
        lastConnectError = e;
        continue;
      }

      try {
        final request = IpcRequest(id: id, cmd: cmd, args: args);
        socket.writeln(jsonEncode(request.toJson()));

        final responseCompleter = Completer<IpcResponse>();
        socket
            .cast<List<int>>()
            .transform(utf8.decoder)
            .transform(const LineSplitter())
            .listen(
              (line) {
                if (!responseCompleter.isCompleted && line.isNotEmpty) {
                  try {
                    responseCompleter.complete(
                      IpcResponse.fromJson(
                        jsonDecode(line) as Map<String, dynamic>,
                      ),
                    );
                  } catch (e) {
                    responseCompleter.completeError(e);
                  }
                }
              },
              onError: (Object e, StackTrace s) {
                if (!responseCompleter.isCompleted) {
                  responseCompleter.completeError(e);
                }
              },
              onDone: () {
                if (!responseCompleter.isCompleted) {
                  responseCompleter.completeError(
                    StateError('app closed the connection without a response'),
                  );
                }
              },
            );

        final response = await responseCompleter.future.timeout(timeout);
        if (response.id != id) {
          return IpcCallResult.failure('response id mismatch');
        }
        return response.ok
            ? IpcCallResult.success(response.result)
            : IpcCallResult.failure(response.error ?? 'app returned an error');
      } catch (e) {
        return IpcCallResult.failure('IPC call failed: $e');
      } finally {
        socket.destroy();
      }
    }
    return IpcCallResult.failure(
      'cannot connect to Lang app at ${socketPaths.join(', ')}: '
      '$lastConnectError',
    );
  }
}
