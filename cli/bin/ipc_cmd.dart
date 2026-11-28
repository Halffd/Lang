/// CLI client for the running Lang desktop app's Unix-socket bridge.
///
/// Usage: lang ipc <ping|lookup|analyze|show|status|quit|screenshot|navigate> [args]
/// Add --json anywhere to print the raw result object.
library;

import 'dart:convert';
import 'dart:io';

import 'package:lang/core/ipc/ipc.dart';

Future<void> handleIpc(List<String> args) async {
  final jsonOutput = args.contains('--json');
  args.removeWhere((a) => a == '--json');
  if (args.isEmpty || args.first == 'help' || args.first == '-h') {
    _printUsage();
    return;
  }

  final cmd = args.first;
  final rest = args.sublist(1);
  // Analysis can hit dictionaries and translation services; other
  // commands should fail fast when the app is not running.
  final client = IpcClient(
    timeout: switch (cmd) {
      IpcCommands.analyze => const Duration(seconds: 120),
      IpcCommands.screenshot => const Duration(seconds: 20),
      _ => const Duration(seconds: 5),
    },
  );

  late Map<String, dynamic> callArgs;
  String effectiveCmd = cmd;

  switch (cmd) {
    case IpcCommands.ping:
      callArgs = {};
    case IpcCommands.lookup:
      final word = _positional(rest);
      if (word.isEmpty) {
        stderr.writeln('Error: ipc lookup needs a word');
        exit(2);
      }
      callArgs = {'word': word, 'lang': _flag(rest, 'lang')};
    case IpcCommands.analyze:
      final text = _positional(rest);
      if (text.isEmpty) {
        stderr.writeln('Error: ipc analyze needs text');
        exit(2);
      }
      callArgs = {'text': text, 'lang': _flag(rest, 'lang')};
    case IpcCommands.show:
    case IpcCommands.status:
    case IpcCommands.quit:
      callArgs = {};
    case IpcCommands.screenshot:
      final path = _positional(rest);
      if (path.isEmpty) {
        stderr.writeln('Error: ipc screenshot needs an output path');
        exit(2);
      }
      callArgs = {
        'path': path,
        'kind': _flag(rest, 'kind') ?? 'window',
        'monitor': int.tryParse(_flag(rest, 'monitor') ?? '') ?? 0,
      };
    case IpcCommands.navigate:
      final route = _positional(rest);
      if (route.isEmpty) {
        stderr.writeln('Error: ipc navigate needs a route');
        exit(2);
      }
      callArgs = {'route': route, 'action': _flag(rest, 'action')};
    default:
      stderr.writeln('Unknown ipc command: $cmd');
      _printUsage();
      exit(1);
  }

  final result = await client.call(effectiveCmd, callArgs);
  if (!result.ok) {
    stderr.writeln('IPC error: ${result.error}');
    exit(1);
  }

  if (jsonOutput) {
    stdout.writeln(jsonEncode(result.result));
    return;
  }
  _printHuman(effectiveCmd, result.result);
}

/// First non-flag argument.
String _positional(List<String> args) {
  for (final a in args) {
    if (!a.startsWith('-')) return a;
  }
  return '';
}

/// Read --flag=value or --flag value.
String? _flag(List<String> args, String name) {
  for (var i = 0; i < args.length; i++) {
    final a = args[i];
    if (a == '--$name' && i + 1 < args.length) return args[i + 1];
    if (a.startsWith('--$name=')) return a.substring(name.length + 3);
  }
  return null;
}

void _printHuman(String cmd, Object? result) {
  switch (cmd) {
    case IpcCommands.ping:
      final m = result as Map? ?? const {};
      stdout.writeln(
        'pong (Lang ${m['version'] ?? '?'}): ${m['pong'] ?? false}',
      );
    case IpcCommands.status:
      final m = result as Map? ?? const {};
      stdout.writeln('Lang ${m['version'] ?? '?'} — ${m['language'] ?? '?'}');
      stdout.writeln('route: ${m['route'] ?? '?'}');
      stdout.writeln('loading: ${m['loading'] ?? false}');
      stdout.writeln('sentences: ${m['sentences'] ?? 0}');
      stdout.writeln('words: ${m['words'] ?? 0}');
    case IpcCommands.lookup:
      final list = (result as List?) ?? const [];
      if (list.isEmpty) {
        stdout.writeln('No results.');
        return;
      }
      for (final entry in list) {
        final m = entry as Map;
        stdout.writeln('${m['term']} [${m['reading']}] — ${m['dictionary']}');
        final defs = (m['definitions'] as List?) ?? const [];
        for (final d in defs.take(3)) {
          stdout.writeln('  · $d');
        }
      }
    case IpcCommands.analyze:
      final m = result as Map? ?? const {};
      stdout.writeln(
        'Analyzed: ${m['tokens'] ?? 0} tokens, '
        '${m['unique'] ?? 0} unique, '
        '${m['words'] ?? 0} cards in ${m['sentences'] ?? 0} sentences.',
      );
    case IpcCommands.screenshot:
      final m = result as Map? ?? const {};
      stdout.writeln(
        'Screenshot saved: ${m['path'] ?? '?'} (${m['bytes'] ?? '?'} bytes)',
      );
    case IpcCommands.navigate:
      final m = result as Map? ?? const {};
      stdout.writeln('Navigated to ${m['route'] ?? '?'}.');
    case IpcCommands.show:
      stdout.writeln('Window shown.');
    case IpcCommands.quit:
      stdout.writeln('Lang is quitting.');
    default:
      stdout.writeln(jsonEncode(result));
  }
}

void _printUsage() {
  stdout.writeln('''
Lang IPC — talk to the running desktop app

Usage:
  lang ipc ping                    Check the app is reachable
  lang ipc lookup <word> [--lang=L] Lookup in the app's dictionaries
  lang ipc analyze <text> [--lang=L] Analyze text in the open app
  lang ipc status                  App / analysis status
  lang ipc show                    Bring the app window to front
  lang ipc screenshot PATH [--kind=window|fullscreen|monitor|region]
                                   Capture a frame through the app
  lang ipc navigate ROUTE [--action=add-card]
                                   Switch the visible screen
  lang ipc quit                    Quit the app
  lang ipc help                    Show this help

Add --json to print raw JSON. Requires the desktop app to be running.
''');
}
