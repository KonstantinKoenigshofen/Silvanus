# Prüft Modellladen und BirdNET-Analyse manuell mit einer WAV-Beispieldatei.


from pathlib import Path

import birdnet

from app.services.birdnet.birdnet_service import BirdNETService
from app.services.birdnet.birdnet_model_provider import BirdNETModelProvider


# Manueller Durchlauf mit einer echten WAV-Datei. So lassen sich Modellladen,
# Vorhersage und Einlesen des Ergebnisses unabhängig vom HTTP-Server nachvollziehen.
def main():
    project_root = Path(__file__).resolve().parents[2]

    audio_path = (
        project_root / "data" / "samples" / "birds.wav"
    )

    if not audio_path.is_file():
        raise FileNotFoundError(
            f"Audiodatei nicht gefunden: {audio_path}"
        )

    # 1. Echtes BirdNET-Modell laden
    def load_model():
        print("Lade BirdNET-Modell...")
        return birdnet.load(
            "acoustic",
            "2.4",
            "tf",
            library="litert",
        )


    provider = BirdNETModelProvider(loader=load_model)

    # Erster Aufruf lädt das Modell
    model = provider.get_model()

    # Zweiter Aufruf verwendet dieselbe Instanz
    cached_model = provider.get_model()

    assert model is cached_model

    print("Modell wird erfolgreich wiederverwendet!")

    # 2. Unseren Service erstellen
    service = BirdNETService(model=model)

    # 3. Audiodatei analysieren
    print("Analysiere Audiodatei...")

    result = service.analyze(audio_path)
    detections = result["detections"]
    provenance = result["provenance"]

    # 4. Ergebnisse überprüfen
    print(f"\nAnalyse erfolgreich mit {provenance['model_id']} {provenance['model_version']}")
    print(f"Konfidenzschwelle: {provenance['settings']['default_confidence_threshold']}")
    print(f"Anzahl Erkennungen: {len(detections)}")

    for detection in detections[:5]:
        print(
            f"{detection['species_name']} | "
            f"{detection['start_seconds']:.1f} - "
            f"{detection['end_seconds']:.1f} s | "
            f"Score: {detection['confidence']:.3f}"
        )


if __name__ == "__main__":
    main()

