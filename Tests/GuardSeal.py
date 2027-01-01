"""Compile the shipping seal in isolation. Use only disposable test keys.

Run python3 -B Tests/GuardSeal.py [--openssl /absolute/path/to/openssl].
The OpenSSL CLI is an independent test client, never a reporter dependency.
"""
import argparse
import base64
import ctypes
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile


ROOT = Path(__file__).resolve().parent.parent
WINDOWS = sys.platform == "win32"
APPLE = sys.platform == "darwin"
SIZE = 384
# Public modulus of a discarded, synthetic OpenSSL RSA-3072/65537 test pair.
PUBLIC = base64.b64decode(
    "z/mzbskTpsEx7cY3jB4K4soQ8KHZg7xjt1e3n9WhobPoTmAET+Y8OmMKSY1qVGQztlaQDDa1EY3KYjoc"
    "B3bM5L+hVoFS1Ul19AejeSn9rB3iImH6wNoYVD1K4iL38K77Fq5dVVKrfmcihr1AY2PhV3ZKqF7yYi71"
    "n6/16sg2hHE0vtUYHXt8XpNFmQS3MMdwnNJUSfATrxkT+OzTkkT0Y0urEFb1yO/8BLx9/pgWxrWriJt7"
    "u1H8IsW4Uj/S6Z+fh66cISRUSaNvw62BI2nCjvfnhR3UEDUTqFT7m8ilrqjIEZD/Z9Lcbkic/rUmNjmH"
    "5UrATr5zSGjq6AMocReK4nt1bC86oYhdwucYWd3x7XCDP6/Oxgimvyy5Vj0Ukyu6PKtdD7lkrH1HbX7u"
    "nOS7Ti3qYU+OSUJrrgbje4ypWgZTtK2deEfBfMscaVXJxS004/qIaUQ7SiW5Av5m6XnSySBqYXLB1ByU"
    "FtTWleymimwemZy2oLhCzflfG7kOR+Nl"
)


def verifier(explicit):
    candidates = []
    if explicit:
        if not Path(explicit).is_absolute():
            raise ValueError("--openssl must identify an absolute test executable")
        candidates.append(Path(explicit))
    else:
        if APPLE:
            candidates.extend(Path(prefix) / "opt/openssl@3/bin/openssl"
                              for prefix in ("/opt/homebrew", "/usr/local"))
        if WINDOWS:
            root = Path(os.environ.get("ProgramFiles", r"C:\Program Files"))
            candidates.extend((root / "OpenSSL-Win64/bin/openssl.exe", root / "Git/usr/bin/openssl.exe"))
        if installed := shutil.which("openssl"):
            candidates.append(Path(installed))
    for program in candidates:
        if program.is_file():
            version = subprocess.run([str(program), "version"], capture_output=True, timeout=15)
            if version.returncode == 0 and version.stdout.startswith(b"OpenSSL 3."):
                return str(program)
    if explicit or not WINDOWS:
        raise RuntimeError("OpenSSL 3 required for independent verification. Supply --openssl PATH.")
    return None


def build(folder):
    flags = ["-std=c11", "-Wall", "-Wextra", "-Werror", "-O2", "-I" + str(ROOT / "SharedCore/include")]
    if APPLE:
        binary = folder / "seal.dylib"
        flags += ["-dynamiclib", "-framework", "CoreFoundation", "-framework", "Security"]
    elif WINDOWS:
        binary = folder / "seal.dll"
        flags += ["-shared", "-Xlinker", "/EXPORT:am_guard_seal", "-lbcrypt"]
    else:
        binary = folder / "seal.so"
        # No -lcrypto. Fail the test build if a provider symbol leaks into linkage.
        flags += ["-shared", "-fPIC", "-pthread", "-Wl,--no-undefined", "-ldl"]
    subprocess.run(["clang", str(ROOT / "SharedCore/GuardSeal.c"), *flags, "-o", str(binary)],
                   cwd=folder, check=True, timeout=90)
    return ctypes.CDLL(str(binary))


def call(seal, modulus, message, *, key_size=SIZE, input_size=None, capacity=SIZE,
         null_output=False, reject=False):
    # Canaries flank the actual destination. Every error must preserve it all.
    sentinel = b"\xa5" * (SIZE + 2)
    storage = ctypes.create_string_buffer(sentinel, len(sentinel))
    address = None if null_output else ctypes.byref(storage, 1)
    length = len(message) if input_size is None else input_size
    result = seal(modulus, key_size, message, length, address, capacity)
    if reject:
        assert result == 0 and storage.raw == sentinel
        return None
    assert result == 1 and storage.raw[0] == storage.raw[-1] == 0xa5
    encrypted = storage.raw[1:-1]
    assert len(encrypted) == SIZE and encrypted != sentinel[1:-1]
    return encrypted


def native(seal):
    assert len(PUBLIC) == SIZE
    message = bytes(300)
    one = call(seal, PUBLIC, b"\0")
    two = call(seal, PUBLIC, message)
    assert one != two and two != call(seal, PUBLIC, message)
    limit = ctypes.c_size_t(-1).value
    for size in (0, 1, SIZE - 1, SIZE + 1, limit):
        call(seal, PUBLIC, message, key_size=size, reject=True)
        call(seal, PUBLIC, message, capacity=size, reject=True)
    for size in (0, 301, 318, SIZE, limit):
        call(seal, PUBLIC, bytes(SIZE), input_size=size, reject=True)
    call(seal, PUBLIC, None, input_size=1, reject=True)
    call(seal, PUBLIC, message, null_output=True, reject=True)
    for bad in (None, bytes(SIZE), b"\xff" * SIZE, b"\x81" * SIZE,
                b"\x7f" + PUBLIC[1:], PUBLIC[:-1] + b"\x02"):
        call(seal, bad, message, reject=True)
    print("PASS native RSA-3072 seal, randomized output, strict sizes, invalid keys and canaries")


def independent(seal, openssl, folder):
    def command(*args, data=None):
        return subprocess.run([openssl, *args], input=data, capture_output=True, check=True,
                              timeout=60, cwd=folder).stdout

    key = command("genpkey", "-algorithm", "RSA", "-pkeyopt", "rsa_keygen_bits:3072",
                  "-pkeyopt", "rsa_keygen_pubexp:65537")
    modulus = bytes.fromhex(command("rsa", "-noout", "-modulus", data=key).decode("ascii").split("=")[1])
    assert len(modulus) == SIZE and modulus != PUBLIC
    # POSIX supplies the disposable key on stdin. Windows pkeyutl needs a file
    # in this run's private temporary directory, removed even on test failure.
    key_path = folder / "temporary-test.pem"
    ciphertext = folder / "ciphertext.bin"
    try:
        if WINDOWS:
            with key_path.open("xb") as output:
                output.write(key)
        for length in (1, 2, 31, 32, 128, 255, 299, 300):
            payload = bytes(i % 256 for i in range(length))
            sealed = call(seal, modulus, payload)
            ciphertext.write_bytes(sealed)
            recovered = command("pkeyutl", "-decrypt", "-inkey", str(key_path) if WINDOWS else "/dev/stdin",
                                "-in", str(ciphertext), "-pkeyopt", "rsa_padding_mode:oaep",
                                "-pkeyopt", "rsa_oaep_md:sha256", "-pkeyopt", "rsa_mgf1_md:sha256",
                                data=None if WINDOWS else key)
            assert recovered == payload, f"round trip failed for {length} bytes"
    finally:
        if WINDOWS:
            key_path.unlink(missing_ok=True)
    print("PASS OpenSSL 3 verified 8 native OAEP-SHA256/MGF1-SHA256 round trips, 1 through 300 bytes")


def main():
    if not __debug__:
        raise RuntimeError("Run without -O to enable all checks")
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--openssl", default=os.environ.get("GUARD_SEAL_OPENSSL"))
    options = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="agentmeter-seal-") as temp:
        folder = Path(temp)
        library = build(folder)
        try:
            seal = library.am_guard_seal
            seal.argtypes = [ctypes.c_void_p, ctypes.c_size_t] * 3
            seal.restype = ctypes.c_int32
            native(seal)
            openssl = verifier(options.openssl)
            if openssl:
                independent(seal, openssl, folder)
            else:
                print("::warning::SKIP independent verification. Windows test host has no OpenSSL 3.")
        finally:
            if WINDOWS:
                import _ctypes
                _ctypes.FreeLibrary(library._handle)


if __name__ == "__main__":
    main()
