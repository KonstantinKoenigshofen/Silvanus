// Bindet das Silvanus-Wortbildlogo in den gemeinsamen Kopfbereich der App ein.

import 'package:flutter/material.dart';

/// Wortbildlogo im Kopfbereich der App.
class AppBrand extends StatelessWidget {
  static const logoAsset = 'assets/branding/silvanus_logo.png';

  /// Erstellt das Logo-Widget für den gemeinsamen Kopfbereich.
  const AppBrand({super.key});

  /// Zeigt das Silvanus-Logo und bei einem Bildfehler seine Ersatzdarstellung.
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    // Ein Screenreader liest den Namen einmal vor. Bild und Ersatzdarstellung
    // bleiben innerhalb derselben beschrifteten Gruppe.
    return Semantics(
      label: 'Silvanus',
      image: true,
      child: ExcludeSemantics(
        child: SizedBox(
          width: 180,
          height: 48,
          child: Image.asset(
            logoAsset,
            fit: BoxFit.contain,
            alignment: Alignment.centerLeft,
            errorBuilder: (context, error, stackTrace) => FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.eco_outlined,
                    size: 26,
                    color: theme.appBarTheme.foregroundColor,
                  ),
                  const SizedBox(width: 8),
                  Text(
                    'Silvanus',
                    style: theme.textTheme.titleLarge?.copyWith(
                      color: theme.appBarTheme.foregroundColor,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
