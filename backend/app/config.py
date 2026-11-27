# Legt die Speicherorte für SQLite und WAV-Dateien sowie das Upload-Größenlimit fest.

from pathlib import Path

from app.storage_paths import StoragePaths


# Beim Import dieses Moduls werden die Pfade einmal gesetzt. Von config.py aus führt
# parents[2] zum Projektordner, auch wenn der Server aus einem anderen Ordner startet.
PROJECT_ROOT = Path(__file__).resolve().parents[2]

STORAGE_PATHS = StoragePaths.from_environment(PROJECT_ROOT)
# Die WAV-Dateien liegen im Aufnahmeordner. DB_PATH ist der Pfad zur SQLite-Datei mit Metadaten und Treffern.
UPLOAD_DIR = STORAGE_PATHS.upload_dir
DB_PATH = STORAGE_PATHS.db_path

# Das Limit gilt pro WAV-Datei. save_recording zählt beim Schreiben die tatsächlich gelesenen Bytes.
MAX_UPLOAD_BYTES = 50 * 1024 * 1024
