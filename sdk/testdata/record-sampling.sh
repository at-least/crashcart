#!/usr/bin/env bash
# Writes sampling.json beside it: install ids with the fraction each samples at and whether a rate samples it, as
# server/SPEC.md 5.1 says (the first 8 bytes of the SHA-256 of the install id's UTF-8, big-endian and unsigned, over
# 2^64, under the rate). Python computes it, apart from both SDKs, whose tests read the file: an SDK that reads the
# bytes signed, or compares with <=, disagrees with it. Each rate also has its text in an operation's tracestate
# (`r:<rate>`): the shortest decimal that reads back as the rate, in plain digits with no trailing zero, where
# Kotlin's Double.toString writes 1.0E-4. Run from anywhere; it prints what it wrote.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
python3 -I - "$here/sampling.json" <<'PY'
import decimal, hashlib, json, math, sys

def rate_text(rate):
    # repr is the shortest decimal that reads back as the rate; "f" writes it in plain digits
    text = format(decimal.Decimal(repr(rate)), "f")
    return text.rstrip("0").rstrip(".") if "." in text else text

ids = [
    "2e3f4a5b-6c7d-4e8f-9a0b-1c2d3e4f5a6b",
    "00000000-0000-4000-8000-000000000000",
    "ffffffff-ffff-4fff-bfff-ffffffffffff",
    "5d1c9e0a-3b2f-4c8d-9e7a-1f2b3c4d5e6f",
    "0b6f3a5e-6c1d-4e5f-9a7b-2c3d4e5f6a7b",
    "9a2b3c4d-5e6f-4a1b-8c2d-3e4f5a6b7c8d",
    "c0ffee00-1234-4abc-9def-0123456789ab",
    "7f3e2d1c-0b9a-4876-a543-210fedcba987",
]
cases = []
for install in ids:
    prefix = hashlib.sha256(install.encode("utf-8")).digest()[:8]
    fraction = int.from_bytes(prefix, "big") / 2**64
    rates = [1.0, 0.5, 0.1, 0.0001, fraction, math.nextafter(fraction, 2.0)]
    cases.append({
        "installID": install,
        "prefix": prefix.hex(),
        "fraction": fraction,
        "rates": [{"rate": r, "sampled": fraction < r, "text": rate_text(r)} for r in rates],
    })
# an id whose prefix has its top bit set: read signed, it would be negative and sampled at every rate
assert any(c["fraction"] >= 0.5 for c in cases), "no id with the top bit set"
with open(sys.argv[1], "w") as out:
    json.dump({
        "made": "sdk/testdata/record-sampling.sh: a fraction is the first 8 bytes of the SHA-256 of the install id, "
                "big-endian and unsigned, over 2^64; an install is sampled when it is under the rate",
        "cases": cases,
        "rateTexts": [
            {"rate": r, "text": rate_text(r)}
            for r in [1.0, 0.5, 0.1, 0.3, 2 / 3, 0.001, 0.0001, 1e-05, 1e-07, 1.5e-10, 0.123456789012345678]
        ],
    }, out, indent=2)
    out.write("\n")
print(f"wrote {sys.argv[1]}: {len(cases)} install ids, {sum(len(c['rates']) for c in cases)} rates")
PY
