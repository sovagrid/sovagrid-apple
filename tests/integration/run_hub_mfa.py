#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
# SovaGrid — Copyright (C) 2026 Jigokuraku01
"""Exercise native TOTP, recovery-code and cancellation UI on a fresh Simulator."""

import argparse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import threading
import uuid

from run_hub_identity import Fixture, handler as identity_handler
from run_key_import import HERE, capture, run_logged, simulator_type


def handler(fixture: Fixture, methods: list[str]) -> type[BaseHTTPRequestHandler]:
    class Handler(identity_handler(fixture)):
        def do_POST(self) -> None:
            fixture.record("POST", self.path)
            body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", "0"))))
            if self.path == "/api/v1/session" and body == {
                "username": "fixture-phone", "password": "local-fixture-password",
            }:
                self.send_json(202, {"challenge": {"id": "a" * 43, "expires_at": 2000000000,
                    "methods": ["totp", "recovery_code"]}})
            elif self.path == "/api/v1/session/challenge" and body.get("id") == "a" * 43:
                methods.append(body.get("method", ""))
                if ((body.get("method"), body.get("code")) in
                        (("totp", "123456"), ("recovery_code", "a" * 32))):
                    self.send_json(200, {"token": "local-fixture-session", "user": fixture.user()})
                else:
                    self.send_json(401, {"error": "Invalid second factor"})
            else:
                self.send_json(401, {"error": "Invalid fixture credentials"})

        def do_DELETE(self) -> None:
            fixture.record("DELETE", self.path)
            self.send_json(200, {"logged_out": True})

    return Handler


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", required=True, type=Path, help="Ad hoc signed iOS Simulator app")
    args = parser.parse_args()
    os.umask(0o077)
    output = Path(tempfile.mkdtemp(prefix="sovagrid-hub-mfa-"))
    fixture = Fixture()
    methods: list[str] = []
    server = ThreadingHTTPServer(("127.0.0.1", 0), handler(fixture, methods))
    thread = threading.Thread(target=server.serve_forever, daemon=True)
    thread.start()
    simulator = None
    try:
        runtime, device_type = simulator_type()
        simulator = capture("xcrun", "simctl", "create", f"SovaGrid MFA {uuid.uuid4().hex[:8]}", device_type, runtime)
        capture("xcrun", "simctl", "boot", simulator)
        run_logged(["xcrun", "simctl", "bootstatus", simulator, "-b"], output / "boot.log")
        capture("xcrun", "simctl", "install", simulator, str(args.app.resolve()))
        project = output / "Smoke.xcodeproj"
        shutil.copytree(HERE / "Smoke.xcodeproj", project)
        (output / "SmokeTests").mkdir()
        source = (HERE / "HubMfaUITests.swift").read_text().replace('"__FIXTURE_ADDRESS__"',
            json.dumps(f"http://127.0.0.1:{server.server_port}"))
        (output / "SmokeTests/SmokeTests.swift").write_text(source)
        run_logged(["xcodebuild", "test", "-project", str(project), "-scheme", "SmokeTests",
            "-configuration", "Debug", "-destination", f"platform=iOS Simulator,id={simulator}",
            "-derivedDataPath", str(output / "test-build"), "-resultBundlePath", str(output / "mfa.xcresult"),
            "-parallel-testing-enabled", "NO", "-collect-test-diagnostics", "never",
            "-only-testing:SmokeTests/HubMfaUITests/testNativeSecondFactorAndRecoveryCode",
            "CODE_SIGNING_ALLOWED=YES", "CODE_SIGN_IDENTITY=-"], output / "mfa.log")
        assert methods == ["totp", "totp", "recovery_code"], "Unexpected second-factor requests"
        (output / "result.json").write_text(json.dumps({"passed": True, "methods": methods,
            "cancelled_without_authentication": True, "no_real_accounts": True}, indent=2) + "\n")
        print("PASS native TOTP, invalid-code retry, recovery code and cancellation", flush=True)
    finally:
        (output / "fixture-calls.json").write_text(json.dumps(fixture.calls, indent=2) + "\n")
        server.shutdown()
        server.server_close()
        thread.join(timeout=5)
        if simulator:
            subprocess.run(["xcrun", "simctl", "terminate", simulator, "com.sovagrid.app"], capture_output=True)
            subprocess.run(["xcrun", "simctl", "shutdown", simulator], capture_output=True)
            subprocess.run(["xcrun", "simctl", "delete", simulator], capture_output=True, check=True)
        print(f"Diagnostic logs: {output}", flush=True)


if __name__ == "__main__":
    main()
