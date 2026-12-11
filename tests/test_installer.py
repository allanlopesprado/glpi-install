#!/usr/bin/env python3
"""Offline regression tests for validation and untrusted release archives."""

import io
import json
import os
from pathlib import Path
import subprocess
import tarfile
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / "glpi-install.sh"


def bash(body, *args):
    # Arguments are positional parameters, never interpolated into shell code.
    return subprocess.run(
        ["bash", "-c", 'source "$1"; shift; ' + body, "test", str(SCRIPT), *args],
        text=True,
        capture_output=True,
        env={**os.environ, "LC_ALL": "C.UTF-8"},
        timeout=15,
    )


def release(**changes):
    value = {
        "tag_name": "12.0.3",
        "draft": False,
        "prerelease": False,
        "assets": [{
            "name": "glpi-12.0.3.tgz",
            "browser_download_url": (
                "https://github.com/glpi-project/glpi/releases/download/"
                "12.0.3/glpi-12.0.3.tgz"
            ),
            "digest": "sha256:" + "a" * 64,
        }],
    }
    value.update(changes)
    return value


class ValidationTests(unittest.TestCase):
    def assert_call(self, expected, function, *args):
        result = bash(function + ' "$@"', *args)
        self.assertEqual(result.returncode == 0, expected, result.stdout + result.stderr)

    def test_source_does_not_start_installation(self):
        result = bash("printf source-safe")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout, "source-safe")

    def test_help_without_root(self):
        result = subprocess.run(
            ["bash", str(SCRIPT), "--help"], text=True, capture_output=True, timeout=15
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("--non-interactive", result.stdout)
        self.assertIn("--check", result.stdout)
        self.assertIn("--verify", result.stdout)

    def test_unknown_option_is_rejected(self):
        result = subprocess.run(
            ["bash", str(SCRIPT), "--not-a-real-option"],
            text=True, capture_output=True, timeout=15,
        )
        self.assertNotEqual(result.returncode, 0)

    def test_database_identifiers(self):
        for name in ("glpi", "glpi_12", "supportdb"):
            with self.subTest(name=name):
                self.assert_call(True, "validate_identifier", name, "database")
        for name in ("", "glpi'; DROP DATABASE mysql; --", "glpi-db", "../glpi", "glpi\n"):
            with self.subTest(name=name):
                self.assert_call(False, "validate_identifier", name, "database")

    def test_server_name_prevents_config_injection(self):
        for name in ("glpi.example.test", "192.0.2.10"):
            with self.subTest(name=name):
                self.assert_call(True, "validate_server_name", name)
        for name in ("", "https://glpi.example.test", "host:443", "-bad.example",
                     "bad..example", "host\nServerAlias *", "host;id", "a/b"):
            with self.subTest(name=name):
                self.assert_call(False, "validate_server_name", name)

    def test_paths_prevent_shell_and_php_injection(self):
        for value in ("/var/www/glpi", "/etc/glpi", "/var/lib/glpi/files"):
            with self.subTest(value=value):
                self.assert_call(True, "validate_path", value)
        for value in ("", "/", "relative/path", "/var/www/../glpi",
                      "/var/www/glpi space", "/var/www/glpi'", "/var/www/$(id)"):
            with self.subTest(value=value):
                self.assert_call(False, "validate_path", value)

    def test_supported_operating_systems(self):
        for os_id, version in (("debian", "12"), ("debian", "13"), ("ubuntu", "24.04")):
            self.assert_call(True, "validate_os", os_id, version)
        for os_id, version in (("debian", "10"), ("debian", "11"),
                               ("ubuntu", "22.04"), ("fedora", "43")):
            self.assert_call(False, "validate_os", os_id, version)


class ReleaseTests(unittest.TestCase):
    def parse(self, value):
        return bash(
            'parse_release_metadata "$1"; printf "\\nRESULT:%s|%s|%s\\n" '
            '"$GLPI_VERSION" "${GLPI_DOWNLOAD_URL:-${DOWNLOAD_URL:-}}" '
            '"${GLPI_SHA256:-${SHA256:-}}"',
            json.dumps(value),
        )

    def test_stable_archive_with_official_digest(self):
        result = self.parse(release())
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("RESULT:12.0.3|https://github.com/glpi-project/glpi/", result.stdout)
        self.assertIn("|" + "a" * 64, result.stdout)

    def test_draft_and_prerelease_rejected(self):
        for changes in ({"draft": True}, {"prerelease": True}, {"tag_name": "12.1.0-rc1"}):
            self.assertNotEqual(self.parse(release(**changes)).returncode, 0)

    def test_bad_tag_and_missing_archive_rejected(self):
        for changes in ({"tag_name": "../../tmp/glpi"}, {"assets": []}, {"tag_name": ""}):
            self.assertNotEqual(self.parse(release(**changes)).returncode, 0)

    def test_download_url_cannot_leave_official_repository(self):
        for url in ("https://attacker.example/glpi.tgz",
                    "http://github.com/glpi-project/glpi/releases/download/12.0.3/glpi-12.0.3.tgz",
                    "https://github.com/attacker/glpi/releases/download/12.0.3/glpi-12.0.3.tgz"):
            value = release()
            value["assets"][0]["browser_download_url"] = url
            self.assertNotEqual(self.parse(value).returncode, 0)

    def test_missing_or_malformed_digest_rejected(self):
        for digest in (None, "sha256:1234", "sha512:" + "a" * 64, "sha256:" + "z" * 64):
            value = release()
            value["assets"][0]["digest"] = digest
            self.assertNotEqual(self.parse(value).returncode, 0)


class ArchiveTests(unittest.TestCase):
    def extract(self, members):
        with tempfile.TemporaryDirectory() as temp:
            base = Path(temp)
            archive = base / "release.tgz"
            output = base / "extracted"
            output.mkdir()
            with tarfile.open(archive, "w:gz") as handle:
                for member in members:
                    if isinstance(member, str):
                        info = tarfile.TarInfo(member)
                        info.size = 4
                        handle.addfile(info, io.BytesIO(b"test"))
                    else:
                        handle.addfile(member)
            result = bash('extract_archive "$1" "$2"', str(archive), str(output))
            files = sorted(str(p.relative_to(output)) for p in output.rglob("*"))
            return result, files

    def test_regular_release_is_extracted(self):
        result, files = self.extract(["glpi/bin/console", "glpi/composer.json"])
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("glpi/bin/console", files)

    def test_paths_cannot_escape_extraction_directory(self):
        for name in ("../escape", "/tmp/glpi-test-escape", "glpi/../../escape"):
            result, _ = self.extract([name])
            self.assertNotEqual(result.returncode, 0, name)

    def test_links_and_special_files_are_rejected(self):
        for kind in (tarfile.SYMTYPE, tarfile.LNKTYPE, tarfile.FIFOTYPE, tarfile.CHRTYPE):
            info = tarfile.TarInfo("glpi/unsafe")
            info.type = kind
            info.linkname = "../../etc/passwd"
            result, _ = self.extract([info])
            self.assertNotEqual(result.returncode, 0, repr(kind))


class RuntimePlanningTests(unittest.TestCase):
    """Use actual upstream requirement snippets with local APT responses."""

    def plan(self, release="12.0.3", php="8.4", database="1:10.11.14-0+deb12u2",
             os_id="debian", os_version="13", release_dir=None):
        fixture = release_dir or (ROOT / "tests" / "fixtures" / "releases" / release)
        return bash(
            '''
            RELEASE_DIR=$1; GLPI_VERSION=$2; ID=$3; VERSION_ID=$4
            TEST_PHP=$5; TEST_DB=$6
            apt-cache() {
                case "$1:$2" in
                    depends:php-fpm)
                        printf 'php-fpm\\n  Depends: php%s-fpm\\n' "$TEST_PHP";;
                    policy:mariadb-server)
                        printf 'mariadb-server:\\n  Installed: (none)\\n  Candidate: %s\\n' "$TEST_DB";;
                    *) return 2;;
                esac
            }
            plan_runtime
            printf 'RESULT:%s|%s|%s|%s\\n' "$PHP_VERSION" "$PHP_MIN" "$PHP_MAX" "$DB_MIN"
            ''',
            str(fixture), release, os_id, os_version, php, database,
        )

    def test_glpi12_reads_actual_php_and_mariadb_requirements(self):
        result = self.plan()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("RESULT:8.4|8.3|8.6|10.11", result.stdout)

    def test_glpi12_php_minimum_and_maximum_are_inclusive(self):
        for php in ("8.3", "8.6"):
            with self.subTest(php=php):
                result = self.plan(php=php)
                self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_debian12_php82_cannot_install_glpi12(self):
        result = self.plan(php="8.2", os_version="12")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("requer PHP", result.stderr)
        self.assertIn("8.2", result.stderr)

    def test_php_newer_than_the_release_supports_is_rejected(self):
        result = self.plan(php="8.7")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("requer PHP", result.stderr)

    def test_glpi12_rejects_old_mariadb_even_with_compatible_php(self):
        result = self.plan(database="1:10.6.24-0ubuntu0.22.04.1")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("MariaDB", result.stderr)
        self.assertIn("10.11", result.stderr)

    def test_glpi11_accepts_debian12_native_runtime(self):
        result = self.plan(release="11.0.14", php="8.2", database="1:10.11.14-0+deb12u2",
                           os_version="12")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("RESULT:8.2|8.2|8.6|10.6", result.stdout)

    def test_glpi11_mariadb_minimum_is_read_from_its_own_release(self):
        result = self.plan(release="11.0.14", php="8.2", database="1:10.6.24-0ubuntu0.22.04.1")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        result = self.plan(release="11.0.14", php="8.2", database="10.5.29-MariaDB")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("10.6", result.stderr)

    def test_missing_mariadb_candidate_is_rejected(self):
        result = self.plan(database="(none)")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("MariaDB", result.stderr)

    def test_unknown_upstream_layout_stops_instead_of_guessing(self):
        with tempfile.TemporaryDirectory() as unknown_release:
            result = self.plan(release_dir=unknown_release)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Layout de requisitos desconhecido", result.stderr)


if __name__ == "__main__":
    unittest.main(verbosity=2)
