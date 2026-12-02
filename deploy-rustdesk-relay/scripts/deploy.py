"""Run the packaged installer through an interactive, host-key-checked SSH session."""
import argparse
import base64
import ipaddress
from pathlib import Path
import re
import subprocess


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("ipv4", type=ipaddress.IPv4Address)
    parser.add_argument("user")
    parser.add_argument("--port", type=int, default=22)
    parser.add_argument("--verify", action="store_true")
    args = parser.parse_args()
    if not re.fullmatch(r"[a-zA-Z_][a-zA-Z0-9_.-]*[$]?", args.user):
        parser.error("Invalid Linux login name")
    if not 1 <= args.port <= 65535:
        parser.error("Invalid SSH port")
    payload = Path(__file__).with_name("deploy.sh").read_text(encoding="utf-8")
    encoded = base64.b64encode(payload.encode("utf-8")).decode("ascii")
    mode = " --verify" if args.verify else ""
    shell = "bash" if args.user == "root" else "sudo -- bash"
    # Keep stdin connected to the terminal for SSH, sudo and package-manager prompts.
    command = (
        "umask 077; staged=$(mktemp) || exit 1; "
        "trap 'rm -f -- \"$staged\"' EXIT; "
        f"printf %s {encoded} | base64 -d > \"$staged\" && "
        f"{shell} \"$staged\"{mode}"
    )
    run = subprocess.run(["ssh", "-tt", "-o", "StrictHostKeyChecking=ask",
                          "-o", "ConnectTimeout=10", "-o", "NumberOfPasswordPrompts=1",
                          "-p", str(args.port), "-l", args.user, str(args.ipv4), command])
    return run.returncode


if __name__ == "__main__":
    raise SystemExit(main())
