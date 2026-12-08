import base64
import json
import subprocess
import tempfile
import unittest
from pathlib import Path

from send_synthetic_push import make_bearer, payload_for


class LabTests(unittest.TestCase):
    def test_widget_push_is_only_a_signal(self):
        for kind in ("widget", "watch-widget"):
            self.assertEqual(payload_for(kind, 1000123), {"aps": {"content-changed": True}})

    def test_activity_payload_has_only_synthetic_values(self):
        aps = payload_for("activity", 1000123)["aps"]
        slot = 1000123 // 300 * 300
        self.assertEqual(aps["content-state"], {
            "value": 100 + ((slot // 300) % 70),
            "measuredAtSeconds": slot,
        })
        self.assertEqual(aps["stale-date"], slot + 420)

    def test_neutral_activity_payload_has_no_sample_or_stale_date(self):
        aps = payload_for("activity-neutral", 1000123)["aps"]
        self.assertEqual(aps, {"timestamp": 1000123, "event": "update",
                               "content-state": {"nonce": 1000123}})

    def test_jwt_signing_uses_raw_p256_signature(self):
        with tempfile.TemporaryDirectory() as directory:
            key = Path(directory) / "synthetic.pem"
            subprocess.run(["openssl", "ecparam", "-name", "prime256v1", "-genkey", "-noout", "-out", str(key)], check=True)
            token = make_bearer(str(key), "SYNTHETIC1", "SYNTHETIC2")
            header, claims, signature = token.split(".")
            decode = lambda text: base64.urlsafe_b64decode(text + "=" * (-len(text) % 4))
            self.assertEqual(json.loads(decode(header)), {"alg": "ES256", "kid": "SYNTHETIC2"})
            self.assertEqual(json.loads(decode(claims))["iss"], "SYNTHETIC1")
            self.assertEqual(len(decode(signature)), 64)


if __name__ == "__main__":
    unittest.main()
