#!/usr/bin/env python3
"""Send only synthetic lab APNs updates. Never run against production targets."""
import argparse
import base64
import csv
import json
import os
import re
import subprocess
import time


def b64(data):
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode("ascii")


def make_bearer(key_path, team, key_id):
    header = b64(json.dumps({"alg": "ES256", "kid": key_id}).encode())
    claims = b64(json.dumps({"iss": team, "iat": int(time.time())}).encode())
    unsigned = f"{header}.{claims}"
    result = subprocess.run(["openssl", "dgst", "-sha256", "-sign", key_path],
                            input=unsigned.encode(), capture_output=True, check=False)
    if result.returncode != 0:
        raise RuntimeError("APNs token signing failed")
    # P-256 ECDSA DER SEQUENCE(INTEGER r, INTEGER s) to JOSE concatenation.
    sig = result.stdout
    if len(sig) < 8 or sig[0] != 0x30 or sig[1] != len(sig) - 2:
        raise RuntimeError("Unexpected signature format")
    offset = 2
    parts = []
    for _ in range(2):
        if sig[offset] != 2:
            raise RuntimeError("Unexpected signature format")
        length = sig[offset + 1]
        offset += 2
        value = int.from_bytes(sig[offset:offset + length], "big")
        parts.append(value.to_bytes(32, "big"))
        offset += length
    if offset != len(sig):
        raise RuntimeError("Unexpected signature format")
    return unsigned + "." + b64(b"".join(parts))


def payload_for(kind, now):
    slot = now // 300 * 300
    if kind == "activity-neutral":
        # Technical revision only; never claim a new source measurement.
        return {"aps": {"timestamp": now, "event": "update",
                        "content-state": {"nonce": now}}}
    if kind == "activity":
        return {"aps": {"timestamp": now, "event": "update", "stale-date": slot + 420,
                        "content-state": {"value": 100 + ((slot // 300) % 70),
                                          "measuredAtSeconds": slot}}}
    return {"aps": {"content-changed": True}}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("kind", choices=["widget", "watch-widget", "activity", "activity-neutral"])
    parser.add_argument("--count", type=int, default=96)
    parser.add_argument("--activity-priority", choices=[5, 10], type=int, default=5,
                        help="Separate synthetic ActivityKit trial; widgets always use priority 5")
    parser.add_argument("--output", required=True, help="CSV timestamps and HTTP status only")
    args = parser.parse_args()
    if args.kind != "activity" and args.activity_priority != 5:
        parser.error("priority 10 is only for the synthetic ActivityKit trial")
    if not 1 <= args.count <= 288:
        parser.error("count must be between 1 and 288")
    device = os.environ.get("LAB_APNS_DEVICE_TOKEN", "")
    key_path = os.environ.get("LAB_APNS_KEY_PATH", "")
    team = os.environ.get("LAB_APNS_TEAM_ID", "")
    key_id = os.environ.get("LAB_APNS_KEY_ID", "")
    if (not re.fullmatch(r"[0-9a-fA-F]{32,256}", device)
            or not os.path.isfile(key_path)
            or not re.fullmatch(r"[A-Z0-9]{10}", team)
            or not re.fullmatch(r"[A-Z0-9]{10}", key_id)):
        parser.error("provide lab device token, APNs key path, team and key IDs privately")
    bearer = ""
    issued = 0
    topic = "pl.diabeatthis.glucose-lab"
    if args.kind == "watch-widget":
        topic += ".watchkitapp"
    push_type = "liveactivity" if args.kind in ("activity", "activity-neutral") else "widgets"
    topic += ".push-type." + push_type
    # Open exclusively: never overwrite evidence.
    with open(args.output, "x", newline="") as output:
        writer = csv.writer(output)
        writer.writerow(["kind", "synthetic_slot_seconds", "sent_seconds", "finished_seconds", "http_status", "apns_priority"])
        for index in range(args.count):
            now = int(time.time())
            if now - issued >= 45 * 60:
                bearer = make_bearer(key_path, team, key_id)
                issued = now
            slot = now // 300 * 300
            payload = payload_for(args.kind, now)
            config = "\n".join([
                'url = "https://api.sandbox.push.apple.com/3/device/' + device + '"',
                'header = "authorization: bearer ' + bearer + '"',
                'header = "apns-topic: ' + topic + '"',
                'header = "apns-push-type: ' + push_type + '"',
                'header = "apns-priority: ' + str(args.activity_priority) + '"',
                'header = "apns-expiration: ' + str(slot + 300) + '"',
                'header = "content-type: application/json"',
                'data = ' + json.dumps(json.dumps(payload, separators=(",", ":"))),
                'output = "/dev/null"',
                'write-out = "%{http_code}"',
                'silent',
                'http2',
                'max-time = 30',
            ])
            result = subprocess.run(["curl", "--config", "-"], input=config, text=True,
                                    capture_output=True, check=False)
            status = result.stdout if re.fullmatch(r"\d{3}", result.stdout) else "transport_error"
            writer.writerow([args.kind, slot, now, int(time.time()), status, args.activity_priority])
            output.flush()
            if status != "200":
                # APNs bearer lifetime is limited. Stop rather than replaying failures.
                break
            if index + 1 < args.count:
                time.sleep(max(0, slot + 301 - time.time()))


if __name__ == "__main__":
    main()
