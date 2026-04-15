from __future__ import annotations

import argparse
import threading
import time
from dataclasses import dataclass
from pathlib import Path
import sys

import requests
import uvicorn
import webview

PROJECT_ROOT = Path(__file__).resolve().parents[1]
if str(PROJECT_ROOT) not in sys.path:
    sys.path.insert(0, str(PROJECT_ROOT))

from api.app import app


@dataclass
class DesktopConfig:
    host: str
    port: int
    title: str
    width: int
    height: int
    debug: bool

    @property
    def base_url(self) -> str:
        return f"http://{self.host}:{self.port}"


class APIServerThread(threading.Thread):
    def __init__(self, host: str, port: int) -> None:
        super().__init__(daemon=True)
        config = uvicorn.Config(
            app=app,
            host=host,
            port=port,
            log_level="warning",
            access_log=False,
        )
        self._server = uvicorn.Server(config=config)

    def run(self) -> None:
        self._server.run()

    def stop(self) -> None:
        self._server.should_exit = True


def wait_for_server(base_url: str, timeout_seconds: float = 30.0) -> None:
    deadline = time.time() + timeout_seconds
    last_error = ""
    while time.time() < deadline:
        try:
            response = requests.get(f"{base_url}/health", timeout=1.5)
            if response.ok:
                return
            last_error = f"HTTP {response.status_code}"
        except Exception as exc:  # pragma: no cover - best effort startup polling
            last_error = str(exc)
        time.sleep(0.25)
    raise RuntimeError(f"Desktop API did not start in time ({last_error}).")


def parse_args() -> DesktopConfig:
    parser = argparse.ArgumentParser(description="CITL Academic Advisor Desktop GUI")
    parser.add_argument("--host", default="127.0.0.1")
    parser.add_argument("--port", type=int, default=8765)
    parser.add_argument("--title", default="CITL Academic Advisor")
    parser.add_argument("--width", type=int, default=1520)
    parser.add_argument("--height", type=int, default=960)
    parser.add_argument("--debug", action="store_true")
    args = parser.parse_args()
    return DesktopConfig(
        host=args.host,
        port=args.port,
        title=args.title,
        width=args.width,
        height=args.height,
        debug=args.debug,
    )


def main() -> None:
    cfg = parse_args()
    server = APIServerThread(host=cfg.host, port=cfg.port)
    server.start()
    wait_for_server(cfg.base_url, timeout_seconds=35.0)

    try:
        webview.create_window(
            title=cfg.title,
            url=cfg.base_url,
            width=cfg.width,
            height=cfg.height,
            min_size=(1100, 720),
            confirm_close=True,
        )
        webview.start(debug=cfg.debug)
    finally:
        server.stop()
        server.join(timeout=6.0)


if __name__ == "__main__":
    main()
