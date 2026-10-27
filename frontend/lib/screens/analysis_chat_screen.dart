import 'package:flutter/material.dart';

import '../theme/silvanus_theme.dart';

class AnalysisChatScreen extends StatelessWidget {
  const AnalysisChatScreen({super.key});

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
                'Analyse-Chat',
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
                      'Der Analyse-Chat ist noch nicht verfügbar.',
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
