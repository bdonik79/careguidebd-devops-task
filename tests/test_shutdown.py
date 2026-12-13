"""Run the real server process and check that SIGTERM stops it cleanly."""

import json
import os
import signal
import socket
import subprocess
import sys
import time
import urllib.request


def free_port():
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        return sock.getsockname()[1]


def test_sigterm_shuts_down_gracefully():
    port = free_port()
    process = subprocess.Popen(
        [sys.executable, "-m", "app"],
        env={**os.environ, "PORT": str(port), "LOG_LEVEL": "INFO"},
        stdout=subprocess.PIPE,
        text=True,
    )
    try:
        deadline = time.monotonic() + 10
        while True:
            try:
                urllib.request.urlopen(f"http://127.0.0.1:{port}/health", timeout=1)
                break
            except OSError:
                assert time.monotonic() < deadline, "server did not start"
                time.sleep(0.1)

        process.send_signal(signal.SIGTERM)
        output, _ = process.communicate(timeout=15)
    finally:
        process.kill()

    messages = [json.loads(line)["message"] for line in output.splitlines()]
    assert "application shutdown complete" in messages
    # Uvicorn re-raises the signal after cleanup, so outside a container
    # the process reports -SIGTERM instead of 0.
    assert process.returncode in (0, -signal.SIGTERM)
