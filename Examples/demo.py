"""Show the queue protocol in this clone. No Unity process is started."""

import fcntl
import json
from pathlib import Path
import tempfile
import time


def main():
    root = Path(__file__).resolve().parents[1]
    if not (root / ".git").is_dir():
        raise SystemExit("Run the demo from a Git clone of Queue Monitor.")

    queue = root / ".git" / "turns" / "tests"
    queue.mkdir(parents=True, exist_ok=True)
    print(f"Select this folder in Queue Monitor: {root}", flush=True)

    # Keep the same open file and exclusive lock until the job ends.
    with tempfile.NamedTemporaryFile(mode="w", dir=queue, suffix=".ticket") as ticket:
        fcntl.flock(ticket, fcntl.LOCK_EX)
        for running in (False, True):
            ticket.seek(0)
            ticket.truncate()
            json.dump({
                "who": root.name,
                "folder": str(root),
                "what": "edit-mode tests, only Game.Tests.InventoryTests.AddItem",
                "since": time.time(),
                "running": running,
            }, ticket)
            ticket.flush()
            print("Running" if running else "Queued", flush=True)
            time.sleep(8)
    print("Finished. No Unity result was generated.")


if __name__ == "__main__":
    main()
