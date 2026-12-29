# Copyright 2026 XTE Industries LLC
# SPDX-License-Identifier: FSL-1.1-MIT

"""Ports for the daemon test scripts, which run side by side in CI."""
import random
import socket

# macOS gives outgoing connections a port from 49152 to 65535. A daemon binds its port some
# time after the script chose it, so a port from that range can go to another suite's
# connection first.
FIRST, LAST = 20000, 49151
given = set()


def free_port():
    """A port that nothing uses on 127.0.0.1. The same process never gets one twice."""
    for _ in range(100):
        port = random.randint(FIRST, LAST)
        if port in given:
            continue
        with socket.socket() as probe:
            try:
                probe.bind(("127.0.0.1", port))
            except OSError:
                continue
        given.add(port)
        return port
    raise RuntimeError(f"No free port from {FIRST} to {LAST}")
