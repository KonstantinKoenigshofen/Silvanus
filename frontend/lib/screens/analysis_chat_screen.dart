// Baut die Oberfläche für Chatfragen, Verlauf und Quellenhinweise auf.

import 'package:flutter/material.dart';

import '../controllers/chat_controller.dart';
import '../services/chat_api.dart';
import '../theme/silvanus_theme.dart';
import '../widgets/chat_exchange_card.dart';

/// Zeigt den Analysechat mit Frageeingabe, Beispielen und sichtbarem Verlauf.
class AnalysisChatScreen extends StatefulWidget {
  final ChatApi? api;

  /// Erstellt die Chatansicht mit ihrem optionalen Zugang zur Backend-API.
  const AnalysisChatScreen({super.key, this.api});

  /// Erzeugt den Zustand für Eingabefeld, Verlauf und Scrollposition des Chats.
  @override
  State<AnalysisChatScreen> createState() => _AnalysisChatScreenState();
}

/// Verbindet den Chat-Controller mit Entwurf, Eingabefokus und Scrollposition.
class _AnalysisChatScreenState extends State<AnalysisChatScreen> {
  final _draft = TextEditingController();
  final _focus = FocusNode();
  final _historyScroll = ScrollController();
  ChatController? _controller;
  int _draftRevision = 0;
  int _exchangeCount = 0;
  String _lastDraft = '';

  /// Richtet beim Öffnen die Beobachtung des Entwurfs und den Chatcontroller ein.
  @override
  void initState() {
    super.initState();
    _draft.addListener(_draftChanged);
    _attachController();
  }

  /// Bindet den Chat an die neue API, wenn der übergeordnete Screen den Dienst austauscht.
  @override
  void didUpdateWidget(covariant AnalysisChatScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.api, widget.api)) {
      _detachController();
      _attachController();
    }
  }

  /// Erstellt bei verfügbarer API den Controller und meldet die Ansicht als Listener an.
  void _attachController() {
    final api = widget.api;
    _exchangeCount = 0;
    // Der Controller verwaltet Fragen und Antworten. Entwurf, Fokus und Scrollposition
    // gehören diesem Bildschirm und lassen sich unabhängig vom HTTP-Aufruf ändern.
    _controller = api == null ? null : ChatController(api: api);
    _controller?.addListener(_chatChanged);
  }

  /// Löst die Verbindung zum bisherigen Controller und gibt ihn frei.
  void _detachController() {
    _controller?.removeListener(_chatChanged);
    _controller?.dispose();
    _controller = null;
  }

  /// Merkt Änderungen am Entwurf, damit eine späte Antwort neu getippten Text stehen lässt.
  void _draftChanged() {
    if (_lastDraft == _draft.text) return;
    _lastDraft = _draft.text;
    _draftRevision++;
    if (mounted) setState(() {});
  }

  /// Aktualisiert den sichtbaren Verlauf und scrollt bei Bedarf zum neuesten Eintrag.
  void _chatChanged() {
    if (!mounted) return;
    final count = _controller!.exchanges.length;
    final nearBottom =
        !_historyScroll.hasClients ||
        _historyScroll.position.maxScrollExtent - _historyScroll.offset < 120;
    final added = count > _exchangeCount;
    _exchangeCount = count;
    setState(() {});
    if (added || nearBottom) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _historyScroll.hasClients) {
          _historyScroll.jumpTo(_historyScroll.position.maxScrollExtent);
        }
      });
    }
  }

  /// Sendet den Entwurf und leert das Eingabefeld nach Erfolg, sofern der Text noch derselbe
  /// ist.
  Future<void> _send() async {
    final controller = _controller;
    if (controller == null || controller.isSending) return;
    // Die Revision merkt sich den abgesendeten Textstand. Tippt jemand während der
    // Anfrage weiter, bleibt der neuere Entwurf bei der Rückkehr der Antwort erhalten.
    final revision = _draftRevision;
    final succeeded = await controller.send(_draft.text);
    if (!mounted || !identical(controller, _controller)) return;
    if (succeeded && revision == _draftRevision) _draft.clear();
  }

  /// Übernimmt die Beispielfrage als bearbeitbaren Entwurf und fokussiert das Eingabefeld.
  void _useExample(String question) {
    _draft.text = question;
    _draft.selection = TextSelection.collapsed(offset: question.length);
    _focus.requestFocus();
  }

  /// Entfernt Listener und gibt die Eingabe-, Fokus-, Scroll- und Chatressourcen frei.
  @override
  void dispose() {
    _detachController();
    _draft.removeListener(_draftChanged);
    _draft.dispose();
    _focus.dispose();
    _historyScroll.dispose();
    super.dispose();
  }

  /// Baut den Chatbereich passend zur Verfügbarkeit der API und zum bisherigen Verlauf auf.
  @override
  Widget build(BuildContext context) {
    final controller = _controller;
    if (controller == null) return const _UnavailableChat();
    return LayoutBuilder(
      builder: (context, constraints) {
        final narrow = constraints.maxWidth < 600;
        final padding = narrow ? 16.0 : 32.0;
        return Padding(
          padding: EdgeInsets.fromLTRB(
            padding,
            narrow ? 16 : 24,
            padding,
            narrow ? 12 : 24,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: Scrollbar(
                  controller: _historyScroll,
                  child: ListView(
                    key: const ValueKey('chat-history'),
                    controller: _historyScroll,
                    primary: false,
                    cacheExtent: 2000,
                    padding: const EdgeInsets.only(bottom: 8),
                    children: [
                      _header(context),
                      if (controller.exchanges.isEmpty) _welcome(context),
                      for (final exchange in controller.exchanges)
                        ChatExchangeCard(
                          key: ValueKey('chat-exchange-${exchange.id}'),
                          exchange: exchange,
                        ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 12),
              ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: constraints.maxHeight * 0.65,
                ),
                child: SingleChildScrollView(
                  child: _composer(context, controller),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  /// Zeichnet die Überschrift und die Einführung des Chatbereichs.
  Widget _header(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Chat',
            style: text.headlineMedium?.copyWith(fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 8),
          Text(
            'Fragen zu allen Gebieten und verfügbaren Daten.',
            style: text.bodyLarge?.copyWith(color: SilvanusTheme.muted),
          ),
          const SizedBox(height: 12),
          Text(
            'Aktuell: gespeicherte Audioanalysen. Jede Frage wird einzeln beantwortet.',
            style: text.bodySmall?.copyWith(color: SilvanusTheme.muted),
          ),
        ],
      ),
    );
  }

  /// Zeigt bei leerem Verlauf den Einstieg mit auswählbaren Beispielfragen.
  Widget _welcome(BuildContext context) => Card(
    child: Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(Icons.eco_outlined, size: 40, color: SilvanusTheme.leaf),
          const SizedBox(height: 18),
          Text(
            'Was möchtest du über deine Aufnahmen wissen?',
            style: Theme.of(
              context,
            ).textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 12),
          const Text(
            'Erkunde deinen Datenbestand und die gespeicherten BirdNET-Hinweise. Die Antworten können ihre Quellen direkt mitliefern.',
          ),
          const SizedBox(height: 24),
          LayoutBuilder(
            builder: (context, constraints) {
              const examples = [
                'Welche Aufnahmen sind gespeichert?',
                'Welche Vogelarten wurden erkannt?',
                'Welche Analysen haben keine Treffer?',
              ];
              return Wrap(
                spacing: 12,
                runSpacing: 12,
                children: [
                  for (var index = 0; index < examples.length; index++)
                    SizedBox(
                      width: constraints.maxWidth < 340
                          ? constraints.maxWidth
                          : 340,
                      child: OutlinedButton(
                        key: ValueKey('chat-example-$index'),
                        onPressed: () => _useExample(examples[index]),
                        child: Text(
                          examples[index],
                          textAlign: TextAlign.start,
                        ),
                      ),
                    ),
                ],
              );
            },
          ),
        ],
      ),
    ),
  );

  /// Baut das Fragefeld mit Sendeaktion und den Hinweisen zur Eingabe auf.
  Widget _composer(BuildContext context, ChatController controller) {
    final count = _draft.text.runes.length;
    final errorColor = Theme.of(context).colorScheme.error;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              key: const ValueKey('chat-question'),
              controller: _draft,
              focusNode: _focus,
              keyboardType: TextInputType.multiline,
              textInputAction: TextInputAction.newline,
              minLines: 1,
              maxLines: 3,
              decoration: InputDecoration(
                labelText: 'Frage an Silvanus',
                hintText: 'Was möchtest du wissen?',
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(10),
                ),
              ),
            ),
            if (controller.validationMessage case final validation?)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Semantics(
                  liveRegion: true,
                  child: Text(validation, style: TextStyle(color: errorColor)),
                ),
              ),
            const SizedBox(height: 12),
            Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 12,
              runSpacing: 8,
              children: [
                Text(
                  '$count / 4000 Zeichen',
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: count > 4000 ? errorColor : SilvanusTheme.muted,
                  ),
                ),
                FilledButton.icon(
                  key: const ValueKey('chat-send'),
                  onPressed: controller.isSending ? null : _send,
                  icon: const Icon(Icons.send_outlined, size: 18),
                  label: const Text('Senden'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// Zeigt einen Hinweis an, wenn der Ansicht keine Chat-API zur Verfügung steht.
class _UnavailableChat extends StatelessWidget {
  /// Erstellt den Platzhalter für einen Chat ohne angeschlossene API.
  const _UnavailableChat();

  /// Zeigt den Hinweis zur fehlenden Chat-Anbindung an.
  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    return LayoutBuilder(
      builder: (context, constraints) {
        final narrow = constraints.maxWidth < 600;
        final padding = narrow ? 16.0 : 32.0;
        return SingleChildScrollView(
          primary: false,
          padding: EdgeInsets.all(padding),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Chat',
                style: textTheme.headlineMedium?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                'Fragen zu allen Gebieten und verfügbaren Daten.',
                style: textTheme.bodyLarge?.copyWith(
                  color: SilvanusTheme.muted,
                ),
              ),
              const SizedBox(height: 28),
              Container(
                width: double.infinity,
                padding: EdgeInsets.symmetric(
                  horizontal: narrow ? 20 : 40,
                  vertical: narrow ? 32 : 56,
                ),
                decoration: BoxDecoration(
                  color: SilvanusTheme.paper,
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(color: SilvanusTheme.stone),
                ),
                child: Column(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(18),
                      decoration: const BoxDecoration(
                        color: SilvanusTheme.canvas,
                        shape: BoxShape.circle,
                      ),
                      child: const Icon(
                        Icons.forum_outlined,
                        size: 36,
                        color: SilvanusTheme.primary,
                      ),
                    ),
                    const SizedBox(height: 24),
                    Text(
                      'Der Chat ist noch nicht verfügbar.',
                      textAlign: TextAlign.center,
                      style: textTheme.titleLarge?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 12),
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 520),
                      child: Text(
                        'Hier entsteht eine gemeinsame Sicht auf deine '
                        'Aufnahmen und Analyseergebnisse. Eine Unterhaltung '
                        'kann hier noch nicht gestartet werden.',
                        textAlign: TextAlign.center,
                        style: textTheme.bodyLarge?.copyWith(
                          color: SilvanusTheme.muted,
                          height: 1.5,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}
