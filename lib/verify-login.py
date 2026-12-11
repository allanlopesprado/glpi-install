#!/usr/bin/env python3
"""Check a newly provisioned GLPI login without exposing its credential.

Private JSON arrives on stdin: server_name, password, glpi_version, optional ca_file.
HTTPS uses the real virtual-host name and SNI; only its DNS resolution is
replaced with loopback. Requests and redirects are restricted to that origin.
"""

import http.cookiejar
import ipaddress
import json
import re
import socket
import ssl
import sys
import urllib.error
import urllib.parse
import urllib.request
from html.parser import HTMLParser


class VerificationError(Exception):
    """A diagnostic that contains no response body or supplied credential."""


class LoginForms(HTMLParser):
    def __init__(self):
        super().__init__(convert_charrefs=True)
        self.forms = []
        self.current = None
        self.logout = False

    def handle_starttag(self, tag, attrs):
        attrs = dict(attrs)
        if tag == "form":
            self.current = {
                "action": attrs.get("action", ""),
                "method": attrs.get("method", "get").lower(),
                "inputs": [],
            }
            self.forms.append(self.current)
        elif tag == "input" and self.current is not None:
            if "disabled" not in attrs and attrs.get("name"):
                self.current["inputs"].append(attrs)
        elif tag == "a":
            path = urllib.parse.urlsplit(attrs.get("href", "")).path
            if path.endswith("/logout.php"):
                self.logout = True

    def handle_endtag(self, tag):
        if tag == "form":
            self.current = None

    def password_forms(self):
        return [
            form for form in self.forms
            if any(field.get("type", "text").lower() == "password" for field in form["inputs"])
        ]


def validate_server_name(server):
    if not isinstance(server, str) or not server or len(server) > 253:
        raise VerificationError("Nome de acesso inválido.")
    try:
        address = ipaddress.ip_address(server)
        if address.version != 4:
            raise VerificationError("O verificador exige DNS ou IPv4.")
        return
    except ValueError:
        pass
    if re.fullmatch(r"[0-9.]+", server) or any(
        not re.fullmatch(r"[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?", label)
        for label in server.split(".")
    ):
        raise VerificationError("Nome de acesso inválido.")


def origin_url(server, url):
    parsed = urllib.parse.urlsplit(url)
    try:
        port = parsed.port
    except ValueError as error:
        raise VerificationError("URL de autenticação inválida.") from error
    if (
        parsed.scheme.lower() != "https"
        or parsed.hostname is None
        or parsed.hostname.lower() != server.lower()
        or port not in (None, 443)
        or parsed.username is not None
        or parsed.password is not None
    ):
        raise VerificationError("A aplicação tentou sair da origem HTTPS configurada.")
    return urllib.parse.urlunsplit(parsed._replace(fragment=""))


class OriginRedirect(urllib.request.HTTPRedirectHandler):
    def __init__(self, server):
        self.server = server

    def redirect_request(self, req, fp, code, msg, headers, newurl):
        safe_url = origin_url(self.server, newurl)
        return super().redirect_request(req, fp, code, msg, headers, safe_url)


def read_page(opener, server, url, data=None, headers=None):
    url = origin_url(server, url)
    request = urllib.request.Request(
        url, data=data,
        headers={"User-Agent": "glpi-installer-login-check", "Accept": "text/html", **(headers or {})},
    )
    with opener.open(request, timeout=30) as response:
        origin_url(server, response.geturl())
        if response.status != 200:
            raise VerificationError("A aplicação não retornou uma página válida.")
        raw = response.read(2 * 1024 * 1024 + 1)
        if len(raw) > 2 * 1024 * 1024:
            raise VerificationError("Resposta de autenticação excessivamente grande.")
        encoding = response.headers.get_content_charset() or "utf-8"
        page = LoginForms()
        page.feed(raw.decode(encoding, errors="replace"))
        return page, response.geturl()


def verify_login(data):
    server = data.get("server_name")
    password = data.get("password")
    ca_file = data.get("ca_file")
    version = data.get("glpi_version", "11.0.0")
    validate_server_name(server)
    if not isinstance(version, str) or not re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", version):
        raise VerificationError("Versão GLPI inválida para a autenticação.")
    major = int(version.split(".")[0])
    if not isinstance(password, str) or not password:
        raise VerificationError("Credencial administrativa ausente.")
    if ca_file is not None and (not isinstance(ca_file, str) or not ca_file.startswith("/")):
        raise VerificationError("Arquivo de confiança inválido.")
    context = ssl.create_default_context(cafile=ca_file)
    cookies = http.cookiejar.CookieJar()
    opener = urllib.request.build_opener(
        urllib.request.ProxyHandler({}),
        urllib.request.HTTPSHandler(context=context),
        urllib.request.HTTPCookieProcessor(cookies),
        OriginRedirect(server),
    )
    real_getaddrinfo = socket.getaddrinfo

    def loopback_address(host, port, family=0, type=0, proto=0, flags=0):
        if isinstance(host, str) and host.lower() == server.lower():
            return real_getaddrinfo("127.0.0.1", port, socket.AF_INET, type, proto, flags)
        raise VerificationError("Conexão fora do servidor de destino recusada.")

    socket.getaddrinfo = loopback_address
    try:
        base = "https://" + server + "/"
        login, final_url = read_page(opener, server, base)
        forms = login.password_forms()
        if len(forms) != 1:
            raise VerificationError("Formulário de autenticação GLPI não encontrado.")
        form = forms[0]
        target = origin_url(server, urllib.parse.urljoin(final_url, form["action"]))
        if form["method"] != "post" or urllib.parse.urlsplit(target).path != "/front/login.php":
            raise VerificationError("Destino do formulário de autenticação inesperado.")
        fields = form["inputs"]
        hidden = {
            field["name"]: field.get("value", "")
            for field in fields if field.get("type", "text").lower() == "hidden"
        }
        # GLPI 11 requires its synchronizer token. GLPI 12 deliberately removed
        # tokens and checks the browser's Origin/Sec-Fetch-Site headers instead
        # (src/Glpi/Http/CsrfChecker.php). Preserve any hidden fields in both.
        if major < 12 and not hidden.get("_glpi_csrf_token"):
            raise VerificationError("Token de proteção do login ausente.")
        password_fields = [field for field in fields if field.get("type", "text").lower() == "password"]
        name_fields = [field for field in fields if field["name"] == "login_name"]
        if len(password_fields) != 1 or len(name_fields) != 1:
            raise VerificationError("Campos de autenticação GLPI inesperados.")
        hidden[name_fields[0]["name"]] = "glpi"
        hidden[password_fields[0]["name"]] = password
        encoded = urllib.parse.urlencode(hidden).encode("utf-8")
        del hidden
        read_page(opener, server, target, encoded, headers={
            "Origin": base.rstrip("/"),
            "Sec-Fetch-Site": "same-origin",
            "Referer": final_url,
        })
        del encoded
        central, _ = read_page(opener, server, urllib.parse.urljoin(base, "front/central.php"))
        if central.password_forms() or not central.logout:
            raise VerificationError("A sessão administrativa não foi autenticada.")
    finally:
        socket.getaddrinfo = real_getaddrinfo


def main():
    try:
        raw = sys.stdin.buffer.read(65537)
        if len(raw) > 65536:
            raise VerificationError("Entrada de autenticação excessivamente grande.")
        data = json.loads(raw)
        if not isinstance(data, dict):
            raise VerificationError("Entrada de autenticação inválida.")
        verify_login(data)
        print("[OK] Autenticação HTTPS da conta administrativa confirmada.")
        return 0
    except VerificationError as error:
        print("[ERRO] " + str(error), file=sys.stderr)
    except (ValueError, OSError, urllib.error.URLError, ssl.SSLError, LookupError):
        print("[ERRO] Não foi possível confirmar a autenticação HTTPS administrativa.", file=sys.stderr)
    return 1


if __name__ == "__main__":
    sys.exit(main())
