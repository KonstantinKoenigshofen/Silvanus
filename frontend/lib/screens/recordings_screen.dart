import 'package:flutter/material.dart';

import '../services/analysis_api.dart';
import '../services/recordings_api.dart';
import '../services/chat_api.dart';
import 'analysis_chat_screen.dart';
import 'recordings_view.dart';

export 'recordings_view.dart' show PickAudioFile;

enum _AppSection { analysisChat, data }

/// Das App-Gerüst: Navigation und gemeinsame Oberfläche.
class RecordingsScreen extends StatefulWidget {
  final RecordingsApi api;
  final PickAudioFile? pickAudioFile;
  final AnalysisApi? analysisApi;
  final ChatApi? chatApi;

  const RecordingsScreen({
    super.key,
    required this.api,
    this.pickAudioFile,
    this.analysisApi,
    this.chatApi,
  });

  @override
  State<RecordingsScreen> createState() => _RecordingsScreenState();
}

class _RecordingsScreenState extends State<RecordingsScreen> {
  // Der Datenbestand ist der bereits nutzbare Teil des Prototyps.
  _AppSection _section = _AppSection.data;

  @override
  Widget build(BuildContext context) {
    final compact = MediaQuery.sizeOf(context).width < 600;
    final theme = Theme.of(context);
    final brand = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        const Icon(Icons.eco_outlined, size: 26),
        const SizedBox(width: 8),
        Text(
          'Silvanus',
          style: theme.textTheme.titleLarge?.copyWith(
            color: theme.appBarTheme.foregroundColor,
            fontWeight: FontWeight.w600,
          ),
        ),
      ],
    );
    final chatButton = _navigationButton(
      section: _AppSection.analysisChat,
      label: 'Chat',
      icon: Icons.chat_bubble_outline,
      compact: compact,
    );
    final dataButton = _navigationButton(
      section: _AppSection.data,
      label: 'Datenbestand',
      icon: Icons.folder_open_outlined,
      compact: compact,
    );
    final navigation = Row(
      mainAxisSize: compact ? MainAxisSize.max : MainAxisSize.min,
      children: [
        if (compact) Expanded(child: chatButton) else chatButton,
        const SizedBox(width: 8),
        if (compact) Expanded(child: dataButton) else dataButton,
      ],
    );

    return Scaffold(
      appBar: AppBar(
        automaticallyImplyLeading: false,
        toolbarHeight: compact ? 124 : 80,
        titleSpacing: compact ? 16 : 24,
        title: compact
            ? Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [brand, const SizedBox(height: 12), navigation],
              )
            : Row(children: [brand, const SizedBox(width: 32), navigation]),
      ),
      // Die Datenansicht wird beim Wechsel nur unsichtbar, nicht entfernt.
      body: IndexedStack(
        index: _section.index,
        children: [
          ExcludeFocus(
            excluding: _section != _AppSection.analysisChat,
            child: TickerMode(
              enabled: _section == _AppSection.analysisChat,
              child: AnalysisChatScreen(api: widget.chatApi),
            ),
          ),
          TickerMode(
            enabled: _section == _AppSection.data,
            child: RecordingsView(
              api: widget.api,
              pickAudioFile: widget.pickAudioFile,
              analysisApi: widget.analysisApi,
            ),
          ),
        ],
      ),
    );
  }

  Widget _navigationButton({
    required _AppSection section,
    required String label,
    required IconData icon,
    required bool compact,
  }) {
    final theme = Theme.of(context);
    final selected = _section == section;
    return Semantics(
      selected: selected,
      child: TextButton(
        key: ValueKey(
          'navigation-${section == _AppSection.data ? 'data' : 'chat'}',
        ),
        style: TextButton.styleFrom(
          foregroundColor: selected
              ? theme.colorScheme.onSecondary
              : theme.appBarTheme.foregroundColor,
          backgroundColor: selected
              ? theme.colorScheme.secondary
              : Colors.transparent,
          padding: EdgeInsets.symmetric(
            horizontal: compact ? 10 : 14,
            vertical: 12,
          ),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
        ),
        onPressed: () {
          if (_section == section) return;
          FocusManager.instance.primaryFocus?.unfocus();
          setState(() => _section = section);
        },
        child: compact
            ? Text(label, textAlign: TextAlign.center)
            : Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(icon, size: 18),
                  const SizedBox(width: 8),
                  Text(label),
                ],
              ),
      ),
    );
  }
}
