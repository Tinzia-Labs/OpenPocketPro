"""Verify hybrid preference at the Pocket TLS terminator. Requires OpenSSL 3.5+."""
import argparse
import re
import subprocess
import sys


def check(host, address, cafile, alpn, groups, expected):
    # Supply both shares in a single ClientHello. A hybrid-only offer cannot
    # demonstrate preference. Do not send credentials or HTTP data.
    cmd = ["openssl", "s_client", "-connect", address, "-servername", host,
           "-verify_hostname", host, "-verify_return_error", "-alpn", alpn,
           "-groups", groups, "-no_ticket"]
    if cafile:
        cmd.extend(["-CAfile", cafile])
    result = subprocess.run(cmd, input="", capture_output=True, encoding="utf-8", errors="replace", timeout=12)
    if result.returncode:
        raise ValueError(next((line for line in result.stderr.splitlines()
                               if "error" in line.lower()), "TLS handshake failed"))
    lines = result.stdout.splitlines()
    group = re.search(r"^Negotiated TLS1\.3 group: (\S+)", result.stdout, re.M)
    if not group and "Protocol: TLSv1.3" in lines:
        group = re.search(r"^Peer Temp Key: (X25519),", result.stdout, re.M)
    if "Verify return code: 0 (ok)" not in lines:
        raise ValueError("certificate verification missing")
    if "ALPN protocol: " + alpn.split(",")[0] not in lines:
        raise ValueError("unexpected ALPN")
    if not group or group[1] != expected:
        raise ValueError("expected " + expected + ", received " +
                         (group[1] if group else "no verified TLS 1.3 group"))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--host", default="pocket.tinzia.com", help="SNI and certificate DNS name")
    parser.add_argument("--connect", help="override destination host:port, keeping SNI")
    parser.add_argument("--cafile", help="additional trust anchors for a private CA")
    args = parser.parse_args()
    failed = False
    for alpn in ("h2,http/1.1", "http/1.1"):
        for groups, expected in (("*X25519:*X25519MLKEM768", "X25519MLKEM768"),
                                 ("*X25519MLKEM768:*X25519", "X25519MLKEM768"),
                                 ("X25519", "X25519")):
            try:
                check(args.host, args.connect or args.host + ":443", args.cafile,
                      alpn, groups, expected)
                print("PASS", alpn, groups, "->", expected)
            except (OSError, ValueError, subprocess.TimeoutExpired) as error:
                print("FAIL", alpn, groups, error, file=sys.stderr)
                failed = True
    return int(failed)


if __name__ == "__main__":
    sys.exit(main())
