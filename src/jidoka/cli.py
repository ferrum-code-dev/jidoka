import os
import sys
from pathlib import Path

SCRIPTS = Path(__file__).parent / "scripts"


def main() -> None:
    names = sorted(p.stem for p in SCRIPTS.glob("*.sh"))
    cmd = sys.argv[1] if len(sys.argv) > 1 else None
    if cmd in ("-h", "--help"):
        print("Usage: jidoka <command> [args]\nCommands: " + ", ".join(names))
        return
    if cmd not in names:
        sys.exit(f"Usage: jidoka <command> [args]\nCommands: {', '.join(names)}")
    # exec keeps the terminal, signals and exit code of the script
    os.execv("/bin/bash", ["bash", str(SCRIPTS / f"{cmd}.sh"), *sys.argv[2:]])
