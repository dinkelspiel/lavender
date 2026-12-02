#!/usr/bin/env python3
"""Minimal QMP client: qmp.py SOCKET COMMAND [JSON_ARGUMENTS]

Prints the "return" value as JSON; exits non-zero on error.
"""
import json
import socket
import sys


def main() -> int:
    if len(sys.argv) < 3:
        print(__doc__, file=sys.stderr)
        return 2
    sock_path, command = sys.argv[1], sys.argv[2]
    args = json.loads(sys.argv[3]) if len(sys.argv) > 3 else None

    s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    s.settimeout(30)
    s.connect(sock_path)
    f = s.makefile("rw", encoding="utf-8", newline="\n")

    def send(cmd, arguments=None):
        msg = {"execute": cmd}
        if arguments is not None:
            msg["arguments"] = arguments
        f.write(json.dumps(msg) + "\n")
        f.flush()
        while True:
            line = f.readline()
            if not line:
                raise RuntimeError("QMP connection closed")
            resp = json.loads(line)
            if "event" in resp:
                continue
            return resp

    f.readline()  # greeting
    send("qmp_capabilities")
    resp = send(command, args)
    if "error" in resp:
        print(json.dumps(resp["error"]), file=sys.stderr)
        return 1
    print(json.dumps(resp.get("return", {})))
    return 0


if __name__ == "__main__":
    sys.exit(main())
