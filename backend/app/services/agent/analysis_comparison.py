"""Vergleicht ausschließlich die gespeicherte Herkunft erfolgreicher Ergebnisse."""

from collections.abc import Iterable


MODEL_FIELDS = {
    "model_id": "Modellkennung", "model_version": "Modellversion",
    "package_version": "Paketversion", "model_format": "Modellformat", "runtime": "Laufzeit",
}
SETTING_LABELS = {
    "default_confidence_threshold": "Konfidenzschwelle",
    "custom_confidence_thresholds": "artspezifische Konfidenzschwellen",
    "custom_species_list": "Artenliste", "segment_duration_s": "Segmentlänge",
    "overlap_duration_s": "Segmentüberlappung", "top_k": "Trefferlimit pro Segment",
}


# Prüft, ob Modell und Einstellungen für einen Vergleich ausreichend dokumentiert sind.
def _documented(profile: dict | None) -> bool:
    return (
        isinstance(profile, dict)
        and all(isinstance(profile.get(key), str) and profile[key].strip() for key in MODEL_FIELDS)
        and isinstance(profile.get("settings"), dict) and bool(profile["settings"])
    )


# Ermittelt, welche Modellangaben oder Einstellungen sich zwischen den Aufnahmen unterscheiden.
def _differences(rows: list[dict], keys: Iterable[str], labels: dict[str, str]) -> list[str]:
    missing = object()
    differences = []
    for key in keys:
        values = [row.get(key, missing) for row in rows]
        if all(value == values[0] for value in values[1:]):
            continue
        label = labels.get(key, key)
        # Kurze skalare Werte lassen sich direkt in der Antwort gegenüberstellen.
        if all(type(value) in (str, int, float) and len(str(value)) <= 32 for value in values):
            texts = sorted({str(v).replace(".", ",") if isinstance(v, float) else str(v) for v in values})
            if len(texts) <= 4:
                label += " (" + " / ".join(texts) + ")"
        differences.append(label)
    return differences


# Der Hinweis für die Chatansicht wird aus den gespeicherten Analysebedingungen
# der zitierten Aufnahmen gebildet. So ist er auch später an den gelesenen Stand gebunden.
def comparison_note(recordings: Iterable[dict]) -> str | None:
    profiles = [row["analysis_provenance"] for row in recordings if row["results_state"] != "none"]
    if len(profiles) < 2:
        return None

    known = [profile for profile in profiles if _documented(profile)]
    notes = []
    if len(known) >= 2:
        differences = _differences(known, MODEL_FIELDS, MODEL_FIELDS)
        settings = [profile["settings"] for profile in known]
        differences.extend(_differences(settings, sorted(set().union(*settings)), SETTING_LABELS))
        if differences:
            notes.append("Die Analysebedingungen der zitierten Aufnahmen unterscheiden sich bei "
                         + ", ".join(differences) + ". Das kann die Trefferzahlen beeinflussen.")
    if len(known) < len(profiles):
        notes.append(f"Bei {len(profiles) - len(known)} von {len(profiles)} zitierten Aufnahmen "
                     "mit Ergebnissen ist die Herkunft der Analyse unvollständig oder unbekannt.")
    return " ".join(notes) or None
