# Bündelt die Warteschlange und den Worker für Audioanalysen im Hintergrund.

# Die Queue nimmt Analyseaufträge entgegen. Der Worker verarbeitet jeweils
# einen Versuch und hält dessen Status in SQLite fest.
