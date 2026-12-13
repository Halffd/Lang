import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

/// File picking that does not need an XDG desktop portal.
///
/// `FilePicker.platform` on Linux goes through the portal: without a
/// portal session the native dialog simply never appears, and every
/// import/export button in the app silently does nothing. This service
/// tries the same API first, then falls back to a GTK dialog through
/// `zenity` (or `kdialog`/`yad` when installed), and finally to an
/// in-app dialog with a path edit box — so the buttons work on
/// portal-less systems, over plain SSH, and on minimal WMs.
class FilePickerService {
  const FilePickerService._();

  /// Last path used per purpose, so the fallback dialog opens where
  /// the user was last time instead of an empty box.
  static final Map<String, String> _lastPaths = {};

  /// Pick an existing file. Returns null when the user cancels.
  /// True while a picker is open. The second tap on an import/export
  /// button used to open a second native dialog on top of the first,
  /// leaving the user with a stack of pickers.
  static bool _pickerOpen = false;

  /// Native and process seams keep cancellation and fallback behavior
  /// deterministic in tests without opening a real desktop dialog.
  @visibleForTesting
  static Future<FilePickerResult?> Function()? nativePickFileOverride;

  @visibleForTesting
  static Future<String?> Function()? nativeSaveFileOverride;

  @visibleForTesting
  static Future<String?> Function()? nativePickDirectoryOverride;

  @visibleForTesting
  static Future<(int, String, String)> Function(String, List<String>)?
  shellCommandOverride;

  static const _shellCancelled = Object();

  static Future<String?> pickFile(
    BuildContext context, {
    String title = 'Select a file',
    List<String> extensions = const [],
    String rememberKey = 'file',
    String? initialPath,
  }) async {
    // One picker at a time. Without this guard a second tap while a
    // dialog is already up stacked another dialog on top of it, and the
    // title shown belonged to the first call while the buttons answered
    // to the second — which is how "Open file" ended up showing a dialog
    // titled "Pick a manga folder".
    if (_pickerOpen) return null;
    _pickerOpen = true;
    // The flag is cleared in a finally, so a throw from the plugin or
    // from the fallback dialog cannot leave it stuck true — with it
    // stuck, every later pick in the session would silently no-op.
    try {
      try {
        final result =
            await (nativePickFileOverride?.call() ??
                FilePicker.platform.pickFiles(
                  dialogTitle: title,
                  type: extensions.isEmpty ? FileType.any : FileType.custom,
                  allowedExtensions: extensions,
                  initialDirectory: _lastPaths[rememberKey],
                ));
        final picked = result?.files.single.path;
        if (picked != null) {
          _lastPaths[rememberKey] = File(picked).parent.path;
          return picked;
        }
        // A native null is an explicit cancellation. Opening another
        // picker here would make Cancel appear not to work.
        return null;
      } catch (_) {
        // A missing/broken native implementation falls through to the
        // desktop shell and then to the in-app dialog.
      }

      final shellPath = await _viaZenity(
        _zenityArgs(title: title, extensions: extensions),
      );
      if (identical(shellPath, _shellCancelled)) return null;
      if (shellPath is String) {
        _lastPaths[rememberKey] = File(shellPath).parent.path;
        return shellPath;
      }

      // await: inside a try with a finally that clears the open
      // flag, returning the future unawaited would clear the flag while
      // the dialog is still up.
      return await _viaDialog(
        // ignore: use_build_context_synchronously
        context,
        title: title,
        hint: initialPath ?? _lastPaths[rememberKey] ?? '',
        hintOfExtensions: extensions,
      );
    } finally {
      _pickerOpen = false;
    }
  }

  /// Choose where to write a file. Returns null when the user cancels.
  static Future<String?> saveFile(
    BuildContext context, {
    String title = 'Save file',
    required String fileName,
    List<String> extensions = const [],
    String rememberKey = 'file',
  }) async {
    if (_pickerOpen) return null;
    _pickerOpen = true;
    try {
      try {
        final saved =
            await (nativeSaveFileOverride?.call() ??
                FilePicker.platform.saveFile(
                  dialogTitle: title,
                  fileName: fileName,
                  type: extensions.isEmpty ? FileType.any : FileType.custom,
                  allowedExtensions: extensions,
                ));
        if (saved != null) {
          _lastPaths[rememberKey] = File(saved).parent.path;
          return saved;
        }
        return null;
      } catch (_) {
        // Fall back only when the native picker failed, not on Cancel.
      }

      final shellPath = await _viaZenity(
        _zenityArgs(
          title: title,
          extensions: extensions,
          save: true,
          fileName: fileName,
        ),
      );
      if (identical(shellPath, _shellCancelled)) return null;
      if (shellPath is String) {
        _lastPaths[rememberKey] = File(shellPath).parent.path;
        return shellPath;
      }

      return await _viaDialog(
        // ignore: use_build_context_synchronously
        context,
        title: title,
        hint: _lastPaths[rememberKey] != null
            ? '${_lastPaths[rememberKey]}/$fileName'
            : fileName,
        hintOfExtensions: extensions,
      );
    } finally {
      _pickerOpen = false;
    }
  }

  /// Pick a directory. Returns null when the user cancels.
  static Future<String?> pickDirectory(
    BuildContext context, {
    String title = 'Select a folder',
    String rememberKey = 'folder',
  }) async {
    if (_pickerOpen) return null;
    _pickerOpen = true;
    try {
      try {
        final picked =
            await (nativePickDirectoryOverride?.call() ??
                FilePicker.platform.getDirectoryPath(
                  dialogTitle: title,
                  initialDirectory: _lastPaths[rememberKey],
                ));
        if (picked != null) {
          _lastPaths[rememberKey] = picked;
          return picked;
        }
        return null;
      } catch (_) {
        // Fall back only when the native picker failed, not on Cancel.
      }

      final shellPath = await _viaZenity([
        '--file-selection',
        '--directory',
        '--title=$title',
        ...?_initialDirectory(),
      ]);
      if (identical(shellPath, _shellCancelled)) return null;
      if (shellPath is String) {
        _lastPaths[rememberKey] = shellPath;
        return shellPath;
      }

      return await _viaDialog(
        // ignore: use_build_context_synchronously
        context,
        title: title,
        hint: _lastPaths[rememberKey] ?? '',
        hintOfExtensions: const [],
      );
    } finally {
      _pickerOpen = false;
    }
  }

  static List<String> _zenityArgs({
    required String title,
    required List<String> extensions,
    bool save = false,
    String fileName = '',
  }) {
    final args = <String>['--file-selection'];
    if (save) {
      args.add('--save');
      args.add('--confirm-overwrite');
      args.add('--filename=$fileName');
    }
    args.add('--title=$title');
    final dir = _lastPaths['file'];
    if (dir != null && dir.isNotEmpty) args.add('--filename=$dir/');
    // Without --file-filter zenity opens in the current directory and
    // lists nothing at all on some GTK setups, which reads as "the
    // picker shows no files". The first filter is also what zenity
    // selects on open, so a values list makes the supported formats
    // visible immediately; the trailing "all files" entry keeps a file
    // with an unlisted extension reachable.
    args.addAll(zenityFilters(extensions));
    return args;
  }

  /// `--file-filter` arguments for [extensions], plus an all-files
  /// fallback. Empty when no formats are requested.
  @visibleForTesting
  static List<String> zenityFilters(List<String> extensions) {
    if (extensions.isEmpty) return const [];
    final named = extensions
        .map((ext) => normalizeExtensions(ext).toUpperCase())
        .join(', ');
    final patterns = extensions
        .map((ext) => '*.${normalizeExtensions(ext)}')
        .join(' ');
    return ['--file-filter=$named | $patterns', '--file-filter=All files | *'];
  }

  /// Extension without a leading dot, lowercased, so `'.JSON'`, `'json'`
  /// and `'*.json'` all produce the same filter pattern.
  @visibleForTesting
  static String normalizeExtensions(String extension) {
    return extension
        .trim()
        .toLowerCase()
        .split('.')
        .where((part) => part.isNotEmpty)
        .last;
  }

  static List<String>? _initialDirectory() {
    final dir = _lastPaths['folder'];
    if (dir == null || dir.isEmpty) return null;
    return ['--filename=$dir/'];
  }

  /// Run a GTK dialog outside the portal. A string is a selected path,
  /// [_shellCancelled] is an explicit Cancel, and null means no usable
  /// shell dialog exists so the in-app fallback should open.
  static Future<Object?> _viaZenity(List<String> args) async {
    for (final tool in const ['zenity', 'yad', 'qarma', 'kdialog']) {
      try {
        final (code, stdout, _) =
            await (shellCommandOverride?.call(tool, args) ??
                _runShell(tool, args));
        if (code == 0) {
          final path = stdout.trim();
          if (path.isNotEmpty) return path;
        } else if (code == 1) {
          // Do not cascade into another native or in-app picker after
          // the user has explicitly dismissed this one.
          return _shellCancelled;
        }
        // Other failures allow the next installed dialog tool to try.
      } catch (_) {
        // tool missing or not runnable in this session
      }
    }
    return null;
  }

  static Future<(int, String, String)> _runShell(
    String executable,
    List<String> arguments,
  ) async {
    final result = await Process.run(executable, arguments);
    return (
      result.exitCode,
      result.stdout.toString(),
      result.stderr.toString(),
    );
  }

  /// In-app fallback: a plain dialog with a path edit box. Works on
  /// every platform, needs no dialog tool and no portal.
  static Future<String?> _viaDialog(
    BuildContext context, {
    required String title,
    required String hint,
    required List<String> hintOfExtensions,
  }) async {
    final controller = TextEditingController(text: hint);
    final value = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(title),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: InputDecoration(
            labelText: 'Path',
            hintText: hint.isEmpty ? '/path/to/file' : hint,
            helperText: hintOfExtensions.isEmpty
                ? null
                : 'Allowed: ${hintOfExtensions.join(', ')}',
          ),
          onSubmitted: (v) => Navigator.pop(dialogContext, v.trim()),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () =>
                Navigator.pop(dialogContext, controller.text.trim()),
            child: const Text('Use'),
          ),
        ],
      ),
    );
    controller.dispose();
    _pickerOpen = false;
    if (value == null || value.isEmpty) return null;
    return value;
  }
}
