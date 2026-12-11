#!/usr/bin/env python3
"""Exercise the web login verifier against a real local HTTPS service."""

import http.server
import importlib.util
from pathlib import Path
import shutil
import socket
import ssl
import subprocess
import sys
import tempfile
import threading
import unittest
from unittest import mock
import urllib.error
import urllib.parse


ROOT = Path(__file__).resolve().parents[1]
SPEC = importlib.util.spec_from_file_location("glpi_verify_login", ROOT / "lib/verify-login.py")
LOGIN = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(LOGIN)
HOST = "glpi.example.test"
TEST_PASSWORD = "local-test-password-12345"
LEGACY_FORM = """<form action="/front/login.php" method="post">
<input type="hidden" name="_glpi_csrf_token" value="local-csrf-token">
<input type="hidden" name="noAUTO" value="1">
<input type="hidden" name="redirect" value="">
<input name="login_name" type="text">
<input type="password" name="login_password"></form>"""
MODERN_FORM = LEGACY_FORM.replace(
    '<input type="hidden" name="_glpi_csrf_token" value="local-csrf-token">', ""
)


class LoginHandler(http.server.BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_GET(self):
        self.send_response(200)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        if self.path == "/":
            self.send_header("Set-Cookie", "SID=initial; Path=/; Secure; HttpOnly")
        self.end_headers()
        if self.path == "/front/central.php" and "SID=authenticated" in self.headers.get("Cookie", ""):
            self.wfile.write(b'<a href="/front/logout.php">Logout</a>')
        else:
            page = LEGACY_FORM if self.server.mode == "legacy" else MODERN_FORM
            self.wfile.write(page.encode())

    def do_POST(self):
        body = self.rfile.read(int(self.headers["Content-Length"])).decode()
        fields = urllib.parse.parse_qs(body)
        self.server.requests.append((self.path, fields, dict(self.headers)))
        if (
            (self.server.mode != "legacy" or fields.get("_glpi_csrf_token") == ["local-csrf-token"])
            and self.headers.get("Origin") == "https://" + HOST
            and self.headers.get("Sec-Fetch-Site") == "same-origin"
            and self.headers.get("Referer") == "https://" + HOST + "/"
            and fields.get("login_name") == ["glpi"]
            and fields.get("login_password") == [TEST_PASSWORD]
            and "SID=initial" in self.headers.get("Cookie", "")
        ):
            self.send_response(303)
            target = (
                "https://external.example.test/"
                if self.server.mode == "external-redirect"
                else "/front/central.php"
            )
            self.send_header("Location", target)
            self.send_header("Set-Cookie", "SID=authenticated; Path=/; Secure; HttpOnly")
            self.end_headers()
        else:
            self.send_response(200)
            self.end_headers()
            page = LEGACY_FORM if self.server.mode == "legacy" else MODERN_FORM
            self.wfile.write(page.encode())


@unittest.skipUnless(shutil.which("openssl"), "openssl is required for the local TLS fixture")
class HTTPSLoginTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.directory = tempfile.TemporaryDirectory(prefix="glpi-login-test-")
        root = Path(cls.directory.name)
        cls.cert = root / "cert.pem"
        key = root / "key.pem"
        subprocess.run(
            [
                "openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "1",
                "-keyout", str(key), "-out", str(cls.cert), "-subj", "/CN=" + HOST,
                "-addext", "subjectAltName=DNS:" + HOST,
            ],
            check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=30,
        )
        cls.server = http.server.HTTPServer(("127.0.0.1", 0), LoginHandler)
        context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        context.load_cert_chain(cls.cert, key)
        cls.server.socket = context.wrap_socket(cls.server.socket, server_side=True)
        cls.worker = threading.Thread(target=cls.server.serve_forever, daemon=True)
        cls.worker.start()

    @classmethod
    def tearDownClass(cls):
        cls.server.shutdown()
        cls.server.server_close()
        cls.worker.join(timeout=5)
        cls.directory.cleanup()

    def setUp(self):
        self.server.mode = "normal"
        self.server.requests = []
        self.payload = {
            "server_name": HOST, "password": TEST_PASSWORD, "ca_file": str(self.cert),
            "glpi_version": "12.0.3",
        }
        real_getaddrinfo = socket.getaddrinfo

        def ephemeral_port(host, port, *args, **kwargs):
            # The production verifier still requests HTTPS port 443. The test
            # needs no root privileges and maps that connection to its fixture.
            if host == "127.0.0.1" and port == 443:
                port = self.server.server_port
            return real_getaddrinfo(host, port, *args, **kwargs)

        patcher = mock.patch.object(socket, "getaddrinfo", side_effect=ephemeral_port)
        patcher.start()
        self.addCleanup(patcher.stop)

    def test_modern_glpi_without_token_uses_origin_headers_and_session(self):
        LOGIN.verify_login(self.payload)
        self.assertEqual(len(self.server.requests), 1)
        path, fields, headers = self.server.requests[0]
        self.assertEqual(path, "/front/login.php")
        self.assertNotIn("_glpi_csrf_token", fields)
        self.assertEqual(fields["noAUTO"], ["1"])
        self.assertIn("SID=initial", headers["Cookie"])
        self.assertEqual(headers["Origin"], "https://" + HOST)
        self.assertEqual(headers["Sec-Fetch-Site"], "same-origin")

    def test_legacy_glpi_replays_hidden_csrf_token(self):
        self.server.mode = "legacy"
        LOGIN.verify_login({**self.payload, "glpi_version": "11.0.14"})
        self.assertEqual(len(self.server.requests), 1)
        self.assertEqual(self.server.requests[0][1]["_glpi_csrf_token"], ["local-csrf-token"])

    def test_incorrect_password_cannot_create_authenticated_session(self):
        with self.assertRaises(LOGIN.VerificationError) as raised:
            LOGIN.verify_login({**self.payload, "password": "incorrect-test-password"})
        self.assertNotIn(TEST_PASSWORD, str(raised.exception))
        self.assertNotIn("incorrect-test-password", str(raised.exception))

    def test_external_redirect_is_rejected_before_a_followup_request(self):
        self.server.mode = "external-redirect"
        with self.assertRaisesRegex(LOGIN.VerificationError, "origem HTTPS"):
            LOGIN.verify_login(self.payload)

    def test_legacy_glpi_requires_csrf_token_before_posting_credential(self):
        with self.assertRaisesRegex(LOGIN.VerificationError, "Token"):
            LOGIN.verify_login({**self.payload, "glpi_version": "11.0.14"})
        self.assertEqual(self.server.requests, [])

    def test_unspecified_glpi_version_does_not_relax_token_requirement(self):
        payload = {key: value for key, value in self.payload.items() if key != "glpi_version"}
        with self.assertRaisesRegex(LOGIN.VerificationError, "Token"):
            LOGIN.verify_login(payload)
        self.assertEqual(self.server.requests, [])

    def test_self_signed_certificate_requires_explicit_trust(self):
        without_ca = {key: value for key, value in self.payload.items() if key != "ca_file"}
        with self.assertRaises(urllib.error.URLError):
            LOGIN.verify_login(without_ca)
        self.assertEqual(self.server.requests, [])


class OriginValidationTests(unittest.TestCase):
    def test_unsafe_redirect_destinations_are_rejected(self):
        for target in (
            "http://glpi.example.test/", "https://external.example.test/",
            "https://user@glpi.example.test/", "https://glpi.example.test:444/",
            "https://glpi.example.test.evil.test/",
        ):
            with self.subTest(target=target), self.assertRaises(LOGIN.VerificationError):
                LOGIN.origin_url(HOST, target)

    def test_cli_errors_do_not_print_supplied_credential(self):
        result = subprocess.run(
            [sys.executable, str(ROOT / "lib/verify-login.py")],
            input='{"server_name":"invalid/name","password":"private-test-secret"}',
            text=True, capture_output=True, timeout=5,
        )
        self.assertNotEqual(result.returncode, 0)
        self.assertNotIn("private-test-secret", result.stdout + result.stderr)
        self.assertNotIn("Traceback", result.stderr)


if __name__ == "__main__":
    unittest.main(verbosity=2)
