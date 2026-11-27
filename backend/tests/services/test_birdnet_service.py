# Prüft die Auswertung des BirdNET-CSV-Formats und die Ergebnisaufbereitung bei einer
# Analyse.


import pytest
from app.services.birdnet.birdnet_parser import BirdNETCsvError, parse_birdnet_csv

from pathlib import Path
from unittest.mock import Mock

from app.services.birdnet.birdnet_service import BirdNETService


# Eine kleine CSV steht für den Export des Modells. Art, Zeitfenster und
# Konfidenz lassen sich damit unabhängig von einer echten Audioberechnung prüfen.
def test_parse_birdnet_csv(tmp_path):
    # Arrange: Simulierte BirdNET-Ergebnisse
    csv_file = tmp_path / "predictions.csv"

    csv_file.write_text(
        "input,start_time,end_time,species_name,confidence\n"
        "birds.wav,00:00:00.00,00:00:03.00,"
        "Turdus merula_Common Blackbird,0.92\n"
        "birds.wav,00:00:03.00,00:00:06.00,"
        "Parus major_Great Tit,0.78\n",
        encoding="utf-8",
    )

    # Act: Ergebnisse einlesen
    detections = parse_birdnet_csv(csv_file)

    # Assert: Einheitliches Datenformat
    assert detections == [
        {
            "species_name": "Turdus merula_Common Blackbird",
            "start_seconds": 0.0,
            "end_seconds": 3.0,
            "confidence": 0.92,
        },
        {
            "species_name": "Parus major_Great Tit",
            "start_seconds": 3.0,
            "end_seconds": 6.0,
            "confidence": 0.78,
        },
    ]


# Prüft, dass ein CSV-Export ohne Ergebniszeilen eine leere Trefferliste ergibt.
def test_parse_empty_birdnet_csv(tmp_path):
    csv_file = tmp_path / "empty.csv"

    # CSV enthält nur die Kopfzeile
    csv_file.write_text(
        "input,start_time,end_time,species_name,confidence\n",
        encoding="utf-8",
    )

    detections = parse_birdnet_csv(csv_file)

    assert detections == []


# Prüft die Fehlermeldung bei einer fehlenden Pflichtspalte im BirdNET-Export.
def test_parse_csv_missing_required_column(tmp_path):
    csv_file = tmp_path / "invalid.csv"

    # Die Spalte "confidence" fehlt
    csv_file.write_text(
        "input,start_time,end_time,species_name\n"
        "birds.wav,00:00:00.00,00:00:03.00,"
        "Turdus merula_Common Blackbird\n",
        encoding="utf-8",
    )

    with pytest.raises(
        ValueError,
        match="Fehlende Pflichtspalten",
    ):
        parse_birdnet_csv(csv_file)


# Prüft die Ablehnung eines ungültigen Konfidenzwerts in einer Trefferzeile.
def test_parse_csv_invalid_confidence(tmp_path):
    csv_file = tmp_path / "invalid_confidence.csv"

    csv_file.write_text(
        "input,start_time,end_time,species_name,confidence\n"
        "birds.wav,00:00:00.00,00:00:03.00,"
        "Turdus merula_Common Blackbird,invalid\n",
        encoding="utf-8",
    )

    with pytest.raises(
        ValueError,
        match="Zeile 2",
    ):
        parse_birdnet_csv(csv_file)


# Prüft, dass ein Treffer mit ungültigem Zeitfenster nicht übernommen wird.
def test_parse_csv_invalid_time_interval(tmp_path):
    csv_file = tmp_path / "invalid_time.csv"

    csv_file.write_text(
        "input,start_time,end_time,species_name,confidence\n"
        "birds.wav,00:00:06.00,00:00:03.00,"
        "Turdus merula_Common Blackbird,0.92\n",
        encoding="utf-8",
    )

    with pytest.raises(
        ValueError,
        match="Zeile 2.*Ungültiges Zeitintervall",
    ):
        parse_birdnet_csv(csv_file)


# Prüft die Ablehnung fehlerhafter Werte in den verschiedenen Feldern einer CSV-Zeile.
@pytest.mark.parametrize(
    "confidence,start_time,error_message",
    [
        ("-0.2", "00:00:00.00", "confidence"),
        ("1.5", "00:00:00.00", "confidence"),
        ("nan", "00:00:00.00", "confidence"),
        ("inf", "00:00:00.00", "confidence"),
        ("0.92", "00:00:-01.00", "Ungültiger Zeitwert"),
    ],
)
def test_parse_rejects_invalid_values(
    tmp_path,
    confidence,
    start_time,
    error_message,
):
    # Arrange
    csv_file = tmp_path / "invalid_values.csv"

    csv_file.write_text(
        "input,start_time,end_time,species_name,confidence\n"
        f"birds.wav,{start_time},00:00:03.00,"
        f"Turdus merula_Common Blackbird,{confidence}\n",
        encoding="utf-8",
    )

    # Act & Assert
    with pytest.raises(ValueError, match=f"Zeile 2.*{error_message}"):
        parse_birdnet_csv(csv_file)


@pytest.mark.parametrize("species_name", ["", "   ", " \t\ufeff "])
def test_parse_rejects_blank_species_names(tmp_path, species_name):
    csv_file = tmp_path / "blank_species.csv"
    csv_file.write_text(
        "start_time,end_time,species_name,confidence\n"
        "00:00:00.00,00:00:03.00,Turdus merula_Common Blackbird,0.92\n"
        "\n"
        f"00:00:03.00,00:00:06.00,{species_name},0.78\n",
        encoding="utf-8",
    )

    with pytest.raises(BirdNETCsvError, match="Zeile 4.*species_name.*Artname"):
        parse_birdnet_csv(csv_file)


# Prüft den Weg von der simulierten Modellvorhersage bis zu Treffern und Herkunftsangaben.
def test_birdnet_service_analyzes_audio(tmp_path):
    # Arrange: Simulierte Audiodatei
    audio_path = tmp_path / "birds.wav"
    audio_path.write_bytes(b"FAKE_AUDIO")

    # Simulierte BirdNET-CSV-Ausgabe
    def write_csv(csv_path):
        Path(csv_path).write_text(
            "input,start_time,end_time,"
            "species_name,confidence\n"
            "birds.wav,00:00:00.00,00:00:03.00,"
            "Turdus merula_Common Blackbird,0.92\n",
            encoding="utf-8",
        )

    # BirdNET-Ergebnis simulieren
    predictions = Mock(model_version="2.4", segment_duration_s=3.0)
    predictions.to_csv.side_effect = write_csv

    # ML-Modell simulieren
    model = Mock()
    model.predict.return_value = predictions

    service = BirdNETService(model=model)

    # Act: Audio analysieren
    result = service.analyze(audio_path)
    detections = result["detections"]

    # Assert: Ergebnisse prüfen
    assert detections == [
        {
            "species_name": "Turdus merula_Common Blackbird",
            "start_seconds": 0.0,
            "end_seconds": 3.0,
            "confidence": 0.92,
        }
    ]

    # Wurde das Modell korrekt aufgerufen?
    settings = dict(result["provenance"]["settings"])
    assert settings.pop("segment_duration_s") == 3.0
    assert settings["n_workers"] == 1
    model.predict.assert_called_once_with(str(audio_path), **settings)

    # Wurde die CSV-Ausgabe erzeugt?
    predictions.to_csv.assert_called_once()
