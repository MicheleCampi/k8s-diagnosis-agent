#!/usr/bin/env python3
"""Lab JWT issuer "diag-lab": an RSA key, its JWKS, and short-lived tokens.

  labjwt.py init DIR          write DIR/key.pem and DIR/jwks.json
  labjwt.py token DIR SUB     print an RS256 token for subject SUB, valid $TOKEN_TTL_S seconds (default 2 h)

Needs PyJWT with the crypto extra (pip install "pyjwt[crypto]").
"""
import json
import os
import sys
import time
from pathlib import Path

import jwt
from cryptography.hazmat.primitives import serialization
from cryptography.hazmat.primitives.asymmetric import rsa
from jwt.algorithms import RSAAlgorithm

ISSUER = "diag-lab"
KID = "diag-lab-1"


def init(d: Path) -> None:
    d.mkdir(parents=True, exist_ok=True)
    key = rsa.generate_private_key(public_exponent=65537, key_size=2048)
    (d / "key.pem").write_bytes(key.private_bytes(
        serialization.Encoding.PEM, serialization.PrivateFormat.PKCS8, serialization.NoEncryption()))
    jwk = json.loads(RSAAlgorithm.to_jwk(key.public_key()))
    jwk.update({"kid": KID, "alg": "RS256", "use": "sig"})
    (d / "jwks.json").write_text(json.dumps({"keys": [jwk]}, separators=(",", ":")))


def token(d: Path, sub: str) -> str:
    now = int(time.time())
    claims = {"iss": ISSUER, "sub": sub, "iat": now, "exp": now + int(os.environ.get("TOKEN_TTL_S", "7200"))}
    return jwt.encode(claims, (d / "key.pem").read_bytes(), algorithm="RS256", headers={"kid": KID})


if __name__ == "__main__":
    if len(sys.argv) >= 3 and sys.argv[1] == "init":
        init(Path(sys.argv[2]))
    elif len(sys.argv) >= 4 and sys.argv[1] == "token":
        print(token(Path(sys.argv[2]), sys.argv[3]))
    else:
        sys.exit(__doc__)
