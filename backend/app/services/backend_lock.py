"""Prevent two processes from recovering jobs in the same database."""
from contextlib import contextmanager
import os
from pathlib import Path
from threading import Thread


# Reserviert die Datenbank für eine Backend-Instanz, solange ihr Worker darauf schreiben kann.
@contextmanager
def backend_instance_lock(db_path: Path, *, release_after=None):
    # Neben der Datenbank hält jede laufende Instanz eine Sperrdatei geöffnet.
    # Entscheidend ist die Betriebssystem-Sperre auf der Datei, nicht ihre Existenz.
    lock_path = db_path.with_name(db_path.name + ".lock")
    lock_path.parent.mkdir(parents=True, exist_ok=True)
    stream = lock_path.open("a+b")
    locked = False
    try:
        stream.seek(0, 2)
        if stream.tell() == 0:
            stream.write(b"0")
            stream.flush()
        stream.seek(0)
        try:
            if os.name == "nt":
                import msvcrt
                msvcrt.locking(stream.fileno(), msvcrt.LK_NBLCK, 1)
            else:
                import fcntl
                fcntl.flock(stream.fileno(), fcntl.LOCK_EX | fcntl.LOCK_NB)
            locked = True
        except OSError as exc:
            raise RuntimeError(
                "Für diese Datenbank läuft bereits eine Backend-Instanz"
            ) from exc
        # Solange lifespan innerhalb dieses with-Blocks arbeitet, gehört die Datenbank dieser Instanz.
        yield
    finally:
        # Hebt die Betriebssystem-Sperre auf und schließt die zugehörige Datei.
        def unlock_and_close():
            try:
                if locked:
                    stream.seek(0)
                    if os.name == "nt":
                        import msvcrt
                        msvcrt.locking(stream.fileno(), msvcrt.LK_UNLCK, 1)
                    else:
                        import fcntl
                        fcntl.flock(stream.fileno(), fcntl.LOCK_UN)
            finally:
                stream.close()

        # A bounded shutdown may report a failure while a database writer is
        # still alive. Do not allow a second backend to recover its jobs yet.
        barrier = release_after() if locked and release_after is not None else None
        if isinstance(barrier, Thread) and barrier.is_alive():
            # Wartet auf das Ende des Workers und gibt die Datenbanksperre anschließend frei.
            def release_when_stopped():
                barrier.join()
                unlock_and_close()

            Thread(target=release_when_stopped, name="silvanus-lock-release", daemon=True).start()
        else:
            unlock_and_close()
