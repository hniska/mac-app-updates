#!/usr/bin/env python3
"""Print the Sparkle public key (base64) for a private key file.

Why: Sparkle has no tool that prints the public key of a key file.
The file holds base64 of a 32-byte seed. This is plain RFC 8032, only
the public key part. It needs only the Python standard library.
Usage: ed25519_public_key.py KEYFILE
"""
import base64
import hashlib
import sys

P = 2**255 - 19
D = -121665 * pow(121666, P - 2, P) % P
Q = 2**252 + 27742317777372353535851937790883648493


def _add(a, b):
    x1, y1, z1, t1 = a
    x2, y2, z2, t2 = b
    aa = (y1 - x1) * (y2 - x2) % P
    bb = (y1 + x1) * (y2 + x2) % P
    cc = 2 * t1 * t2 * D % P
    dd = 2 * z1 * z2 % P
    e, f, g, h = bb - aa, dd - cc, dd + cc, bb + aa
    return (e * f % P, g * h % P, f * g % P, e * h % P)


def _mul(s, pt):
    r = (0, 1, 1, 0)
    while s:
        if s & 1:
            r = _add(r, pt)
        pt = _add(pt, pt)
        s >>= 1
    return r


def _base():
    y = 4 * pow(5, P - 2, P) % P
    x2 = (y * y - 1) * pow(D * y * y + 1, P - 2, P) % P
    x = pow(x2, (P + 3) // 8, P)
    if (x * x - x2) % P:
        x = x * pow(2, (P - 1) // 4, P) % P
    if x & 1:
        x = P - x
    return (x, y, 1, x * y % P)


def public_key(seed):
    h = hashlib.sha512(seed).digest()
    a = int.from_bytes(h[:32], "little")
    a &= (1 << 254) - 8
    a |= 1 << 254
    x, y, z, _ = _mul(a, _base())
    zi = pow(z, P - 2, P)
    x, y = x * zi % P, y * zi % P
    return (y | ((x & 1) << 255)).to_bytes(32, "little")


def main():
    if len(sys.argv) != 2:
        sys.stderr.write("usage: ed25519_public_key.py KEYFILE\n")
        return 2
    try:
        with open(sys.argv[1], "r") as f:
            seed = base64.b64decode(f.read().strip(), validate=True)
    except Exception as e:
        sys.stderr.write("cannot read key file: %s\n" % type(e).__name__)
        return 1
    if len(seed) != 32:
        sys.stderr.write("key file is not base64 of a 32-byte seed\n")
        return 1
    print(base64.b64encode(public_key(seed)).decode())
    return 0


sys.exit(main())
