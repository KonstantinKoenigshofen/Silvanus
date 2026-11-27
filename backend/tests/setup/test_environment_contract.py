"""Installation contract; also runnable with unittest before starting the API."""
import ast
import importlib
from importlib import metadata
from pathlib import Path
import sys
import unittest

from packaging.requirements import Requirement
from packaging.utils import canonicalize_name


BACKEND = Path(__file__).resolve().parents[2]


# Die Tests lesen die festgelegten Paketversionen ein und vergleichen sie mit
# der installierten Umgebung. Das hilft, Importfehler von Fehlern im Anwendungscode zu unterscheiden.
# Liest die festgelegten Paketversionen einschließlich der eingebundenen Anforderungsdateien.
def locked_requirements(path: Path) -> dict[str, Requirement]:
    """Read our pinned requirements, including shared runtime requirements."""
    result = {}
    for raw in path.read_text(encoding="utf-8").splitlines():
        line = raw.strip()
        if not line or line.startswith("#"):
            continue
        if line.startswith("-r "):
            entries = locked_requirements(path.parent / line[3:].strip())
        else:
            requirement = Requirement(line)
            pins = list(requirement.specifier)
            if (
                requirement.url or requirement.extras or requirement.marker
                or len(pins) != 1 or pins[0].operator != "=="
                or "*" in pins[0].version
            ):
                raise AssertionError(f"An exact version is required: {line}")
            entries = {canonicalize_name(requirement.name): requirement}
        duplicates = result.keys() & entries.keys()
        if duplicates:
            raise AssertionError(f"Duplicate requirements: {duplicates}")
        result.update(entries)
    return result


# Prüft Referenzversion, vollständige Paketbindungen und die importierbare
# Audio-Laufzeit.
class EnvironmentContractTests(unittest.TestCase):
    # Vergleicht die laufende Python-Version mit der für das Projekt festgelegten Version.
    def test_python_matches_documented_reference(self):
        reference = (BACKEND / ".python-version").read_text().strip()
        actual = ".".join(map(str, sys.version_info[:3]))
        self.assertEqual(actual, reference, "Use the documented reference Python")

    # Prüft die Paketliste gegen die Importe der App und die dynamisch geladenen
    # Laufzeitkomponenten.
    def test_runtime_covers_application_imports_and_optional_runtime_features(self):
        locked = locked_requirements(BACKEND / "requirements.txt")
        distributions = metadata.packages_distributions()
        imported = set()
        for path in (BACKEND / "app").rglob("*.py"):
            for node in ast.walk(ast.parse(path.read_text(encoding="utf-8"))):
                if isinstance(node, ast.Import):
                    imported.update(alias.name.split(".")[0] for alias in node.names)
                elif isinstance(node, ast.ImportFrom) and node.module and not node.level:
                    imported.add(node.module.split(".")[0])
        for module in imported - sys.stdlib_module_names - {"app"}:
            with self.subTest(module=module):
                candidates = {canonicalize_name(name) for name in distributions.get(module, [])}
                self.assertTrue(candidates & locked.keys(), f"Unpinned import: {module}")
        # Loaded by the server/framework or selected dynamically, not normal imports.
        for name in ("uvicorn", "python-multipart", "ai-edge-litert"):
            self.assertIn(name, locked)
        self.assertNotIn("pytest", locked)

    # Prüft exakte Paketversionen und die Vollständigkeit ihrer gegenseitigen Abhängigkeiten.
    def test_environments_are_fully_pinned_and_dependency_closed(self):
        for filename in ("requirements.txt", "requirements-dev.txt"):
            locked = locked_requirements(BACKEND / filename)
            if filename == "requirements-dev.txt":
                self.assertIn("pytest", locked)
            for name, requirement in locked.items():
                with self.subTest(manifest=filename, package=name):
                    version = metadata.version(name)
                    self.assertIn(version, requirement.specifier)
                    for raw in metadata.requires(name) or []:
                        dependency = Requirement(raw)
                        if dependency.marker and not dependency.marker.evaluate({"extra": ""}):
                            continue
                        key = canonicalize_name(dependency.name)
                        self.assertIn(key, locked, f"Missing dependency of {name}: {raw}")
                        pinned = next(iter(locked[key].specifier)).version
                        self.assertIn(pinned, dependency.specifier, f"Incompatible dependency of {name}")

    # Prüft die Audio-Importe der installierten Umgebung ohne Herunterladen von Modellgewichten.
    def test_audio_runtime_imports_without_downloading_a_model(self):
        for module in ("birdnet", "ai_edge_litert.interpreter", "soundfile", "scipy"):
            with self.subTest(module=module):
                importlib.import_module(module)


if __name__ == "__main__":
    unittest.main()
