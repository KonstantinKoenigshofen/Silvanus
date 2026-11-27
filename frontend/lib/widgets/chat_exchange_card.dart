// Stellt eine Chatfrage mit Warteanzeige, Antwort und Quellen oder
// Fehlermeldung dar.

import 'package:flutter/material.dart';

import '../models/chat_exchange.dart';
import '../theme/silvanus_theme.dart';
import 'chat_sources.dart';

/// Rendert die passende Darstellung für den aktuellen Zustand einer Chatfrage.
class ChatExchangeCard extends StatelessWidget {
  final ChatExchange exchange;

  /// Ordnet der Karte genau einen Eintrag aus dem lokalen Chatverlauf zu.
  const ChatExchangeCard({super.key, required this.exchange});

  /// Zeigt die Frage mit Wartezustand, Antwort oder Fehler und den zugehörigen Quellen.
  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.all(18),
            decoration: BoxDecoration(
              color: SilvanusTheme.sage.withValues(alpha: 0.25),
              borderRadius: BorderRadius.circular(16),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Du',
                  style: text.labelLarge?.copyWith(
                    color: SilvanusTheme.primary,
                  ),
                ),
                const SizedBox(height: 8),
                SelectableText(
                  exchange.question,
                  style: text.bodyLarge?.copyWith(height: 1.5),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(18),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Image.asset(
                        'assets/branding/silvanus_icon.png',
                        width: 32,
                        height: 32,
                        fit: BoxFit.contain,
                        excludeFromSemantics: true,
                        errorBuilder: (context, error, stackTrace) =>
                            const Icon(
                              Icons.eco_outlined,
                              size: 32,
                              color: SilvanusTheme.primary,
                            ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(child: Text('Silvanus', style: text.titleSmall)),
                    ],
                  ),
                  const SizedBox(height: 12),
                  // Der Controller aktualisiert denselben Verlaufseintrag, sobald die Anfrage
                  // beendet ist. Beim Neuaufbau erscheint hier die passende Antwort oder Fehlermeldung.
                  if (exchange.status == ChatExchangeStatus.sending)
                    const Row(
                      children: [
                        SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        ),
                        SizedBox(width: 12),
                        Expanded(child: Text('Antwort wird erstellt...')),
                      ],
                    ),
                  if (exchange.response case final response?) ...[
                    SelectableText(
                      response.answer,
                      style: text.bodyLarge?.copyWith(height: 1.6),
                    ),
                    if (response.comparisonNote case final note?) ...[
                      const SizedBox(height: 12),
                      Text(
                        'Vergleich der Analysebedingungen',
                        style: text.titleSmall,
                      ),
                      const SizedBox(height: 4),
                      SelectableText(note),
                    ],
                    const SizedBox(height: 18),
                    ChatSources(
                      exchangeId: exchange.id,
                      sources: response.sources,
                    ),
                  ],
                  if (exchange.failure case final failure?)
                    DecoratedBox(
                      decoration: BoxDecoration(
                        color: Theme.of(context).colorScheme.errorContainer,
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.all(12),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Frage konnte nicht beantwortet werden',
                              style: text.titleSmall,
                            ),
                            const SizedBox(height: 8),
                            SelectableText(failure.message),
                            const SizedBox(height: 8),
                            const Text(
                              'Du kannst den Entwurf bearbeiten und erneut senden.',
                            ),
                          ],
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
