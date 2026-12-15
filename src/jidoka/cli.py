import os
import sys
from pathlib import Path

SCRIPTS = Path(__file__).parent / "scripts"


def header(script: Path) -> list[str]:
    """Leading `# ` comment lines of a script; they are its help text."""
    lines = []
    for line in script.read_text().splitlines()[1:]:
        if not line.startswith("# "):
            break
        lines.append(line[2:])
    return lines


def main() -> None:
    scripts = {p.stem: p for p in sorted(SCRIPTS.glob("*.sh"))}
    cmd = sys.argv[1] if len(sys.argv) > 1 else None
    if cmd in (None, "-h", "--help") or cmd not in scripts:
        text = "Usage: jidoka <command> [args]\nCommands:\n" + "\n".join(
            f"  {name:<10} {header(p)[0]}" for name, p in scripts.items()
        )
        if cmd in ("-h", "--help"):
            print(text)
            return
        sys.exit(text)
    if {"-h", "--help"} & set(sys.argv[2:]):
        print("\n".join(header(scripts[cmd])))
        return
    # exec keeps the terminal, signals and exit code of the script
    os.execv("/bin/bash", ["bash", str(scripts[cmd]), *sys.argv[2:]])
