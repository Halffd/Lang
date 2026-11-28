import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:lang/l10n/app_localizations.dart';
import 'package:lang/presentation/providers/ai_provider.dart';
import 'package:lang/presentation/widgets/bounded_input.dart';
import 'package:lang/presentation/widgets/submit_text_field.dart';
import 'package:lang/utils/screen_size.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

import 'package:lang/domain/entities/ai_message.dart';

class AiScreen extends StatefulWidget {
  const AiScreen({super.key});

  @override
  State<AiScreen> createState() => _AiScreenState();
}

class _AiScreenState extends State<AiScreen> {
  static const _targetLanguages = <String>[
    'English',
    'Japanese',
    'Spanish',
    'Chinese',
    'German',
    'French',
  ];

  final TextEditingController _controller = TextEditingController();
  final ScrollController _scrollController = ScrollController();
  String _targetLanguage = 'English';

  String get _input => _controller.text.trim();

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scrollController.hasClients) {
        _scrollController.animateTo(
          _scrollController.position.maxScrollExtent,
          duration: const Duration(milliseconds: 300),
          curve: Curves.easeOut,
        );
      }
    });
  }

  void _showMessage(String text) {
    final messenger = ScaffoldMessenger.maybeOf(context);
    messenger?.showSnackBar(SnackBar(content: Text(text)));
  }

  void _runWithInput(
    Future<void> Function(String text) action, {
    bool clearInput = false,
  }) {
    final text = _input;
    if (text.isEmpty) {
      _showMessage(AppLocalizations.of(context)!.aiTypeFirst);
      return;
    }
    action(text);
    if (clearInput) _controller.clear();
    _scrollToBottom();
  }

  Future<void> _openGoogleSearch({required bool images}) async {
    final query = _input;
    if (query.isEmpty) {
      _showMessage(AppLocalizations.of(context)!.aiTypeFirst);
      return;
    }
    final uri = Uri.https('www.google.com', '/search', {
      if (images) 'tbm': 'isch',
      'q': query,
    });
    final opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
    if (!opened && mounted) {
      _showMessage(AppLocalizations.of(context)!.aiOpenBrowserFailed);
    }
  }

  @override
  Widget build(BuildContext context) {
    final provider = Provider.of<AiProvider>(context);
    final theme = Theme.of(context);
    final l10n = AppLocalizations.of(context)!;

    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.aiAssistant),
        actions: [
          DropdownButton<String>(
            value: provider.selectedProvider,
            items: [
              const DropdownMenuItem(value: 'Gemini', child: Text('Gemini')),
              DropdownMenuItem(value: 'ChatGPT', child: Text(l10n.chatGptMock)),
            ],
            onChanged: (val) => provider.setProvider(val!),
          ),
          IconButton(
            icon: const Icon(Icons.delete_sweep),
            tooltip: l10n.clearHistory,
            onPressed: () => provider.clearHistory(),
          ),
        ],
      ),
      body: Column(
        children: [
          // Quick actions for the tasks learners use most.
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
            child: Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                _QuickAction(
                  icon: Icons.image_outlined,
                  label: l10n.aiWordImage,
                  onPressed: () => _runWithInput(
                    (text) => provider.generateImage(
                      'Create a simple, clear flashcard illustration for the '
                      'word or phrase "$text". Do not draw any text.',
                    ),
                    clearInput: true,
                  ),
                ),
                _QuickAction(
                  icon: Icons.school_outlined,
                  label: l10n.aiLearning,
                  onPressed: () => _runWithInput(
                    (text) => provider.sendMessage(
                      'Create a short beginner-friendly lesson about "$text" '
                      'with an explanation, three examples and one practice '
                      'question.',
                    ),
                    clearInput: true,
                  ),
                ),
                _QuickAction(
                  icon: Icons.text_fields,
                  label: l10n.aiGrammar,
                  onPressed: () => _runWithInput(
                    (text) => provider.sendMessage(
                      'Analyze the grammar of this text: "$text". Explain each '
                      'particle and verb form, then give a natural English '
                      'translation.',
                    ),
                    clearInput: true,
                  ),
                ),
                _QuickAction(
                  icon: Icons.translate,
                  label: l10n.translate,
                  onPressed: () => _runWithInput(
                    (text) => provider.runTranslate(text, _targetLanguage),
                  ),
                ),
                _QuickAction(
                  icon: Icons.image_search,
                  label: l10n.aiGoogleImages,
                  onPressed: () => _openGoogleSearch(images: true),
                ),
                _QuickAction(
                  icon: Icons.search,
                  label: l10n.aiGoogleSearch,
                  onPressed: () => _openGoogleSearch(images: false),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
            child: Row(
              children: [
                Text(l10n.aiTargetLanguage, style: theme.textTheme.labelMedium),
                const SizedBox(width: 12),
                DropdownButton<String>(
                  value: _targetLanguage,
                  isDense: true,
                  items: [
                    for (final language in _targetLanguages)
                      DropdownMenuItem(value: language, child: Text(language)),
                  ],
                  onChanged: (value) {
                    if (value != null) {
                      setState(() => _targetLanguage = value);
                    }
                  },
                ),
              ],
            ),
          ),
          // Prompt templates
          SizedBox(
            height: ScreenSize.isCompact(context) ? 40 : 50,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 8),
              children: [
                ...provider.allPrompts.map((t) {
                  return Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 4.0),
                    child: ActionChip(
                      label: Text(t['name']!),
                      onPressed: () {
                        _controller.text = t['prompt']!;
                        _controller.selection = TextSelection.fromPosition(
                          TextPosition(offset: _controller.text.length),
                        );
                      },
                    ),
                  );
                }),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4.0),
                  child: ActionChip(
                    avatar: const Icon(Icons.summarize, size: 16),
                    label: Text(l10n.summarize),
                    onPressed: () => _runWithInput(provider.runSummarize),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4.0),
                  child: ActionChip(
                    avatar: const Icon(Icons.reorder, size: 16),
                    label: Text(l10n.breakdown),
                    onPressed: () => _runWithInput(provider.runBreakdown),
                  ),
                ),
              ],
            ),
          ),
          // Breakdown Results
          if (provider.lastBreakdown.isNotEmpty)
            Container(
              padding: const EdgeInsets.all(12),
              margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              decoration: BoxDecoration(
                color: theme.colorScheme.surfaceContainerHighest.withValues(
                  alpha: 0.3,
                ),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: theme.colorScheme.primary.withValues(alpha: 0.5),
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        l10n.aiBreakdown,
                        style: theme.textTheme.titleSmall?.copyWith(
                          color: theme.colorScheme.primary,
                        ),
                      ),
                      IconButton(
                        icon: const Icon(Icons.close, size: 16),
                        tooltip: MaterialLocalizations.of(
                          context,
                        ).closeButtonTooltip,
                        onPressed: provider.clearBreakdown,
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: provider.lastBreakdown.map((item) {
                      return Container(
                        padding: const EdgeInsets.all(8),
                        decoration: BoxDecoration(
                          color: theme.colorScheme.primary.withValues(
                            alpha: 0.1,
                          ),
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(
                            color: theme.colorScheme.primary.withValues(
                              alpha: 0.2,
                            ),
                          ),
                        ),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              item['term']!,
                              style: const TextStyle(
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                            Text(
                              item['meaning']!,
                              style: theme.textTheme.bodySmall,
                            ),
                          ],
                        ),
                      );
                    }).toList(),
                  ),
                ],
              ),
            ),
          // Chat Messages
          Expanded(
            child: ListView.builder(
              controller: _scrollController,
              padding: const EdgeInsets.all(16),
              itemCount: provider.messages.length,
              itemBuilder: (context, index) {
                final msg = provider.messages[index];
                final isUser = msg.sender == AiSender.user;
                return Align(
                  alignment: isUser
                      ? Alignment.centerRight
                      : Alignment.centerLeft,
                  child: Container(
                    margin: const EdgeInsets.only(bottom: 12),
                    padding: const EdgeInsets.all(12),
                    constraints: BoxConstraints(
                      maxWidth: ScreenSize.isCompact(context)
                          ? MediaQuery.of(context).size.width * 0.9
                          : MediaQuery.of(context).size.width * 0.8,
                    ),
                    decoration: BoxDecoration(
                      color: isUser
                          ? theme.colorScheme.primaryContainer
                          : theme.colorScheme.secondaryContainer,
                      borderRadius: BorderRadius.circular(16).copyWith(
                        bottomRight: isUser ? const Radius.circular(0) : null,
                        bottomLeft: !isUser ? const Radius.circular(0) : null,
                      ),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (msg.imageUrl != null)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 8.0),
                            child: ConstrainedBox(
                              constraints: const BoxConstraints(maxHeight: 260),
                              child: ClipRRect(
                                borderRadius: BorderRadius.circular(8),
                                child: Image.memory(
                                  base64Decode(msg.imageUrl!),
                                  fit: BoxFit.contain,
                                  cacheWidth: 800,
                                ),
                              ),
                            ),
                          ),
                        Text(
                          msg.text,
                          style: TextStyle(
                            color: isUser
                                ? theme.colorScheme.onPrimaryContainer
                                : theme.colorScheme.onSecondaryContainer,
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
          if (provider.isLoading)
            const Padding(
              padding: EdgeInsets.all(8.0),
              child: LinearProgressIndicator(),
            ),
          // Input Area
          Padding(
            padding: ScreenSize.adaptivePadding(context),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Expanded(
                  child: BoundedInput(
                    child: SubmitTextField(
                      controller: _controller,
                      maxLines: null,
                      decoration: InputDecoration(
                        hintText: l10n.askAnything,
                        border: const OutlineInputBorder(),
                      ),
                      // Enter sends the message; Ctrl+Enter breaks the line
                      // (chat convention).
                      onSubmitted: provider.isLoading
                          ? null
                          : (text) {
                              provider.sendMessage(text);
                              _controller.clear();
                              _scrollToBottom();
                            },
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Column(
                  children: [
                    IconButton.filled(
                      onPressed: provider.isLoading
                          ? null
                          : () {
                              provider.sendMessage(_controller.text);
                              _controller.clear();
                              _scrollToBottom();
                            },
                      icon: const Icon(Icons.send),
                      tooltip: l10n.chatWithAI,
                    ),
                    IconButton(
                      onPressed: provider.isLoading
                          ? null
                          : () => _runWithInput(
                              (text) => provider.generateImage(text),
                              clearInput: true,
                            ),
                      icon: const Icon(Icons.image),
                      tooltip: l10n.generateImage,
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _QuickAction extends StatelessWidget {
  const _QuickAction({
    required this.icon,
    required this.label,
    required this.onPressed,
  });

  final IconData icon;
  final String label;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return ActionChip(
      visualDensity: VisualDensity.compact,
      avatar: Icon(icon, size: 16),
      label: Text(label),
      onPressed: onPressed,
    );
  }
}
