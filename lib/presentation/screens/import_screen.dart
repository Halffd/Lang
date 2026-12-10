import 'dart:io';
import 'package:flutter/material.dart';
import 'package:lang/core/services/file_picker_service.dart';
import 'package:lang/data/repositories/import_service.dart';
import 'package:lang/utils/font_scale.dart';

class ImportScreen extends StatefulWidget {
  const ImportScreen({super.key});

  @override
  State<ImportScreen> createState() => _ImportScreenState();
}

class _ImportScreenState extends State<ImportScreen> {
  final ImportService _importService = ImportService();
  ImportProgress? _currentProgress;
  bool _isImporting = false;

  @override
  void initState() {
    super.initState();
    _importService.progressStream.listen((progress) {
      setState(() {
        _currentProgress = progress;
      });

      if (progress.status == ImportStatus.complete) {
        _showSuccessDialog();
      } else if (progress.status == ImportStatus.error) {
        _showErrorDialog(progress.message);
      }
    });
  }

  @override
  void dispose() {
    _importService.dispose();
    super.dispose();
  }

  Future<void> _pickAndImportFile() async {
    // FilePickerService, not FilePicker.platform directly: the platform
    // goes through the XDG portal on Linux, and without a portal session
    // the dialog never appears — this button would silently do nothing,
    // which is the only reason a dictionary could not be installed.
    final pickedPath = await FilePickerService.pickFile(
      // ignore: use_build_context_synchronously
      context,
      title: 'Select Yomichan dictionary',
      extensions: const ['zip'],
      rememberKey: 'dictionary-import',
    );

    if (pickedPath == null || pickedPath.isEmpty) return;

    final file = File(pickedPath);

    setState(() {
      _isImporting = true;
      _currentProgress = null;
    });

    try {
      await _importService.importDictionary(file);
    } catch (e) {
      final message = e.toString();
      final isCollision = message.contains('already exists');
      if (mounted && isCollision) {
        final update = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('Dictionary exists'),
            content: const Text(
              'A dictionary with this title is already installed. '
              'Update it from this archive? (Existing entries will be '
              'replaced.)',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('Update'),
              ),
            ],
          ),
        );
        if (update == true) {
          setState(() => _isImporting = true);
          try {
            await _importService.importDictionary(file, replace: true);
            if (mounted) {
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(content: Text('dictionary updated')),
              );
            }
          } catch (retryError) {
            if (mounted) _showErrorDialog(retryError.toString());
          }
        } else {
          _showErrorDialog(message);
        }
      } else if (mounted) {
        _showErrorDialog(e.toString());
      }
    } finally {
      if (mounted) {
        setState(() {
          _isImporting = false;
        });
      }
    }
  }

  void _cancelImport() {
    _importService.cancel();
    setState(() {
      _isImporting = false;
      _currentProgress = null;
    });
  }

  void _showSuccessDialog() {
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Import Complete'),
        content: const Text('Dictionary imported successfully!'),
        actions: [
          TextButton(
            onPressed: () {
              Navigator.pop(context);
              Navigator.pop(context, true); // Return to previous screen
            },
            child: const Text('OK'),
          ),
        ],
      ),
    );
  }

  void _showErrorDialog(String error) {
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Import Failed'),
        content: Text(error),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('OK'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Import Dictionary')),
      body: Center(
        child: _isImporting ? _buildImportingView() : _buildIdleView(),
      ),
    );
  }

  Widget _buildIdleView() {
    return Padding(
      padding: const EdgeInsets.all(24.0),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          const Icon(Icons.file_upload, size: 80, color: Colors.blue),
          const SizedBox(height: 24),
          Text(
            'Import Yomichan Dictionary',
            style: TextStyle(
              fontSize: fs(context, 24, 'headers'),
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: 16),
          Text(
            'Select a Yomichan dictionary ZIP file to import',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: fs(context, 16), color: Colors.grey),
          ),
          const SizedBox(height: 32),
          ElevatedButton.icon(
            onPressed: _pickAndImportFile,
            icon: const Icon(Icons.folder_open),
            label: const Text('Select File'),
            style: ElevatedButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 16),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildImportingView() {
    final progress = _currentProgress;

    return Padding(
      padding: const EdgeInsets.all(24.0),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          // Progress indicator
          SizedBox(
            width: 80,
            height: 80,
            child: CircularProgressIndicator(
              value: progress?.progress,
              strokeWidth: 6,
              backgroundColor: Colors.grey[300],
            ),
          ),
          const SizedBox(height: 32),

          // Status message
          Text(
            progress?.message ?? 'Starting import...',
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: fs(context, 18, 'headers'),
              fontWeight: FontWeight.w500,
            ),
          ),
          const SizedBox(height: 16),

          // Progress details
          if (progress != null && progress.itemsProcessed != null)
            Text(
              progress.totalItems != null
                  ? '${progress.itemsProcessed} / ${progress.totalItems}'
                  : '${progress.itemsProcessed} items',
              style: TextStyle(
                fontSize: fs(context, 14),
                color: Theme.of(
                  context,
                ).colorScheme.onSurface.withValues(alpha: 0.7),
              ),
            ),

          const SizedBox(height: 8),

          // Percentage
          if (progress != null)
            Text(
              '${(progress.progress * 100).toStringAsFixed(1)}%',
              style: TextStyle(
                fontSize: fs(context, 14),
                color: Theme.of(context).colorScheme.onSurface,
                fontWeight: FontWeight.bold,
              ),
            ),

          const SizedBox(height: 32),

          // Linear progress bar
          if (progress != null)
            LinearProgressIndicator(
              value: progress.progress,
              minHeight: 8,
              backgroundColor: Colors.grey[300],
            ),

          const SizedBox(height: 32),

          // Cancel button
          OutlinedButton.icon(
            onPressed: _cancelImport,
            icon: const Icon(Icons.cancel),
            label: const Text('Cancel'),
            style: OutlinedButton.styleFrom(
              foregroundColor: Colors.red,
              padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
            ),
          ),
        ],
      ),
    );
  }
}
