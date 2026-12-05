"""Regression checks for the Claude gateway app (Tailscale Funnel + nginx)."""
import json
import os
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
APP = ROOT / "ha_mcp_claude_gateway"

PUB_A = "a" * 40
PUB_B = "b" * 40
UP = "u" * 40


class ClaudeGatewayMetadataTests(unittest.TestCase):
    def test_version_and_slug(self):
        config = (APP / "config.yaml").read_text()
        docker = (APP / "Dockerfile").read_text()
        self.assertIn('slug: "ha_mcp_claude_gateway"', config)
        self.assertIn('version: "1.0.1"', config)
        self.assertIn("ARG BUILD_VERSION=1.0.1", docker)

    def test_isolation(self):
        config = (APP / "config.yaml").read_text()
        for item in ("host_network: false", "homeassistant_api: false",
                     "hassio_api: false", "auth_api: false",
                     "docker_api: false", "ports: {}", "boot: manual"):
            with self.subTest(item=item):
                self.assertIn(item, config)
        self.assertNotIn("map:", config)
        self.assertNotIn("privileged", config)
        self.assertNotIn("devices", config)

    def test_fixed_upstreams_and_no_secret_logging(self):
        script = (APP / "run.sh").read_text()
        for host in ("81f33d0f-ha-mcp:9583", "9cf2e9bf-ha-mcp-permissions:8765",
                     "9cf2e9bf-ha-mcp-config-reader:8766"):
            with self.subTest(host=host):
                self.assertIn(host, script)
        self.assertNotIn("8123", script)
        self.assertNotIn("set -x", script)
        self.assertIn("userspace-networking", script)
        self.assertIn("--auth-key=file:", script)
        self.assertIn("log_format safe", script)
        self.assertNotIn("$request_uri", script)
        self.assertIn("location / { return 404; }", script)


@unittest.skipUnless(shutil.which("sh") and shutil.which("jq"), "needs sh and jq")
class ClaudeGatewayScriptTests(unittest.TestCase):
    """Run run.sh up to the point where tailscaled would start."""

    def _run(self, options):
        tmp = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, tmp, ignore_errors=True)
        (tmp / "data").mkdir()
        (tmp / "run").mkdir()
        (tmp / "bin").mkdir()
        for name, body in (("nginx", "exit 0"), ("chown", "exit 0"),
                           ("tailscaled", f"touch {tmp}/reached; kill -9 $PPID")):
            stub = tmp / "bin" / name
            stub.write_text(f"#!/bin/sh\n{body}\n")
            stub.chmod(0o755)
        script = (APP / "run.sh").read_text()
        script = script.replace("/data/", f"{tmp}/data/").replace("/run/gateway", f"{tmp}/run")
        script = script.replace("/var/run/tailscale", f"{tmp}/ts")
        (tmp / "t.sh").write_text(script)
        (tmp / "data" / "options.json").write_text(json.dumps(options))
        env = dict(os.environ, PATH=f"{tmp}/bin:{os.environ['PATH']}")
        proc = subprocess.run(["sh", str(tmp / "t.sh")], capture_output=True,
                              text=True, env=env, timeout=30)
        conf = tmp / "run" / "nginx.conf"
        out = proc.stdout + proc.stderr
        if (tmp / "reached").exists():
            out += "REACHED_TAILSCALE"
        return out, conf.read_text() if conf.exists() else ""

    def test_read_only_route(self):
        out, conf = self._run({"tailscale_hostname": "ha-mcp-claude",
                               "read_public_secret": PUB_A,
                               "read_upstream": f"http://81f33d0f-ha-mcp:9583/{UP}"})
        self.assertIn("REACHED_TAILSCALE", out)
        self.assertIn(f"location = /{PUB_A}", conf)
        self.assertNotIn(PUB_A, out)
        self.assertNotIn(UP, out)

    def test_rejections(self):
        cases = {
            "foreign host": {"read_public_secret": PUB_A,
                             "read_upstream": f"http://homeassistant:8123/{UP}"},
            "short secret": {"read_public_secret": "short",
                             "read_upstream": f"http://81f33d0f-ha-mcp:9583/{UP}"},
            "injection": {"read_public_secret": PUB_A + ";}",
                          "read_upstream": f"http://81f33d0f-ha-mcp:9583/{UP}"},
            "upstream injection": {"read_public_secret": PUB_A,
                                   "read_upstream": f"http://81f33d0f-ha-mcp:9583/{UP};"},
            "half configured": {"read_public_secret": PUB_A},
            "reused secret": {"read_public_secret": PUB_A,
                              "read_upstream": f"http://81f33d0f-ha-mcp:9583/{UP}",
                              "write_public_secret": PUB_A,
                              "write_upstream": f"http://9cf2e9bf-ha-mcp-permissions:8765/{UP}/mcp"},
            "public equals upstream": {"read_public_secret": UP,
                                       "read_upstream": f"http://81f33d0f-ha-mcp:9583/{UP}"},
            "wrong app for write": {"write_public_secret": PUB_B,
                                    "write_upstream": f"http://81f33d0f-ha-mcp:9583/{UP}"},
            "nothing": {},
        }
        for name, opts in cases.items():
            with self.subTest(case=name):
                out, _ = self._run({"tailscale_hostname": "x", **opts})
                self.assertIn("ERROR", out)
                self.assertNotIn("REACHED_TAILSCALE", out)


if __name__ == "__main__":
    unittest.main()
