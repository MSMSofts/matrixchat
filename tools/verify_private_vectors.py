#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 MatrixChat contributors
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Independent verifier for the fixed MCP1/MCF1 Dart known-answer fixtures."""
from __future__ import annotations

import base64
import ctypes
import ctypes.util
import hashlib
import hmac
import json
import re
import struct
import sys
from pathlib import Path

from argon2.low_level import Type, hash_secret_raw
from cryptography.hazmat.primitives.ciphers.aead import AESGCM
from cryptography.hazmat.primitives import hashes
from cryptography.hazmat.primitives.kdf.hkdf import HKDF


def require(condition: bool, message: str) -> None:
    if not condition:
        raise AssertionError(message)


sodium_name = ctypes.util.find_library("sodium")
if not sodium_name:
    raise RuntimeError("libsodium is required for independent XChaCha20-Poly1305 verification")
sodium = ctypes.CDLL(sodium_name)
sodium.sodium_init.restype = ctypes.c_int
if sodium.sodium_init() < 0:
    raise RuntimeError("libsodium initialization failed")

decrypt_fn = sodium.crypto_aead_xchacha20poly1305_ietf_decrypt
decrypt_fn.argtypes = [
    ctypes.c_void_p, ctypes.POINTER(ctypes.c_ulonglong), ctypes.c_void_p,
    ctypes.c_void_p, ctypes.c_ulonglong, ctypes.c_void_p, ctypes.c_ulonglong,
    ctypes.c_void_p, ctypes.c_void_p,
]
decrypt_fn.restype = ctypes.c_int


def xchacha_decrypt(ciphertext: bytes, nonce: bytes, key: bytes, aad: bytes) -> bytes:
    output = ctypes.create_string_buffer(len(ciphertext))
    output_length = ctypes.c_ulonglong()
    cbuf = ctypes.create_string_buffer(ciphertext)
    adbuf = ctypes.create_string_buffer(aad)
    nbuf = ctypes.create_string_buffer(nonce)
    kbuf = ctypes.create_string_buffer(key)
    result = decrypt_fn(
        output, ctypes.byref(output_length), None,
        cbuf, len(ciphertext), adbuf, len(aad), nbuf, kbuf,
    )
    if result != 0:
        raise ValueError("XChaCha20-Poly1305 authentication failed")
    return output.raw[: output_length.value]


def hkdf(ikm: bytes, salt: bytes, info: bytes) -> bytes:
    return HKDF(
        algorithm=hashes.SHA256(), length=32, salt=salt, info=info
    ).derive(ikm)


def root_key(mode: str, salt: bytes, key: bytes | None, password: bytes | None,
             room: str, epoch: str) -> bytes:
    derived_password = None
    if password is not None:
        derived_password = hash_secret_raw(
            password, salt, time_cost=3, memory_cost=65536,
            parallelism=4, hash_len=32, type=Type.ID, version=19,
        )
    material = (key or b"") + (derived_password or b"")
    info = json.dumps(
        ["MCP1/root", room, epoch, mode],
        separators=(",", ":"), ensure_ascii=False,
    ).encode("utf-8")
    return hkdf(material, salt, info)


def aad(room: str, epoch: str, mode: str, sender: str, device: str,
        record_type: str, object_id: bytes, index: int, layer: str) -> bytes:
    return json.dumps(
        ["MCP1", room, epoch, mode, sender, device, record_type,
         base64.urlsafe_b64encode(object_id).decode("ascii"), index, layer],
        separators=(",", ":"), ensure_ascii=False,
    ).encode("utf-8")


def open_record(record: bytes, root: bytes, object_id: bytes, mode: str,
                sender: str, device: str, record_type: str, index: int,
                room: str, epoch: str) -> bytes:
    require(len(record) >= 68, "record shorter than fixed AEAD overhead")
    aad_aes = aad(room, epoch, mode, sender, device, record_type, object_id, index, "aes")
    aad_x = aad(room, epoch, mode, sender, device, record_type, object_id, index, "xchacha")
    x_key = hkdf(root, object_id, aad_x)
    inner = xchacha_decrypt(record[24:], record[:24], x_key, aad_x)
    require(len(inner) >= 28, "inner AES record too short")
    aes_key = hkdf(root, object_id, aad_aes)
    return AESGCM(aes_key).decrypt(inner[:12], inner[12:], aad_aes)


def read_u32(data: bytes, offset: int) -> tuple[int, int]:
    require(offset + 4 <= len(data), "truncated u32")
    return struct.unpack(">I", data[offset:offset + 4])[0], offset + 4


def main() -> None:
    test_path = Path(sys.argv[1]) if len(sys.argv) > 1 else Path(
        "packages/matrixchat_private/test/known_answer_test.dart"
    )
    source = test_path.read_text(encoding="utf-8")
    vectors = dict(re.findall(
        r"PrivateMode\.(keyAndPassword|password|key)\s*:\s*'([^']+)'",
        source,
    ))
    require(set(vectors) == {"key", "password", "keyAndPassword"},
            "could not locate all three Dart text fixtures")

    salt = bytes(range(16))
    key = bytes(range(32))
    password = "vector passphrase — آزمایش".encode("utf-8")
    room = "!vector:example.org"
    epoch = "kat1"
    sender = "@alice:example.org"
    device = "ALICE"
    expected_text = "سلام MatrixChat 🔒"

    for mode, envelope in vectors.items():
        fields = envelope.split(".")
        require(len(fields) == 3 and fields[0] == "MCP1" and fields[1] == epoch,
                f"invalid {mode} fixture envelope")
        payload = base64.urlsafe_b64decode(fields[2])
        require(len(payload) >= 32 + 68, f"short {mode} fixture")
        object_id, record = payload[:32], payload[32:]
        root = root_key(
            mode, salt,
            key if mode != "password" else None,
            password if mode != "key" else None,
            room, epoch,
        )
        plaintext = open_record(record, root, object_id, mode, sender, device,
                                "text", 0, room, epoch)
        require(plaintext.decode("utf-8") == expected_text,
                f"{mode} text fixture plaintext mismatch")
        try:
            open_record(record, root, object_id, mode, sender, "OTHER",
                        "text", 0, room, epoch)
        except ValueError:
            pass
        else:
            raise AssertionError(f"{mode} fixture did not bind the Matrix device")
        print(f"PASS MCP1 independent text vector: {mode}")

    file_match = re.search(r"const encoded = '([^']+)'", source)
    require(file_match is not None, "could not locate MCF1 fixture")
    wire = base64.urlsafe_b64decode(file_match.group(1))
    require(wire[:4] == b"MCF1" and len(wire) >= 36, "invalid MCF1 header")
    object_id = wire[4:36]
    mode = "keyAndPassword"
    root = root_key(mode, salt, key, password, room, epoch)

    offset = 36
    metadata_length, offset = read_u32(wire, offset)
    require(68 <= metadata_length <= 8192 + 68, "invalid metadata length")
    metadata_record = wire[offset:offset + metadata_length]
    require(len(metadata_record) == metadata_length, "truncated metadata record")
    offset += metadata_length
    metadata = open_record(metadata_record, root, object_id, mode, sender, device,
                            "file-meta", 0, room, epoch)
    require(json.loads(metadata.decode("utf-8")) ==
            ["نمونه.bin", "application/octet-stream"], "metadata mismatch")

    chunks: list[bytes] = []
    chunk_index = 0
    final_record = b""
    while True:
        size, offset = read_u32(wire, offset)
        if size == 0:
            final_record = wire[offset:offset + 80]
            require(len(final_record) == 80, "truncated final record")
            offset += 80
            final_plain = open_record(final_record, root, object_id, mode,
                                      sender, device, "file-end",
                                      chunk_index + 1, room, epoch)
            break
        require(68 <= size <= 1024 * 1024 + 68, "invalid data record size")
        record = wire[offset:offset + size]
        require(len(record) == size, "truncated data record")
        offset += size
        chunk_index += 1
        chunks.append(open_record(record, root, object_id, mode, sender, device,
                                  "file-chunk", chunk_index, room, epoch))

    file_plain = b"".join(chunks)
    require(struct.unpack(">III", final_plain) ==
            (chunk_index, len(file_plain) >> 32, len(file_plain) & 0xFFFFFFFF),
            "authenticated final record length/count mismatch")
    require(file_plain == bytes([0, 1, 2, 127, 128, 255]), "binary fixture mismatch")
    require(offset == len(wire), "trailing bytes after final record")
    print("PASS MCF1 independent binary attachment vector")

    tampered = final_record[:-1] + bytes([final_record[-1] ^ 1])
    try:
        open_record(tampered, root, object_id, mode, sender, device,
                    "file-end", chunk_index + 1, room, epoch)
    except ValueError:
        pass
    else:
        raise AssertionError("tampered final record was accepted")
    print("PASS MCF1 final-record tamper rejection")

    verify_room = "!verify:example.org"
    verify_epoch = "epoch-7"
    verify_key = bytes(range(1, 33))
    verify_root = root_key("key", salt, verify_key, None, verify_room, verify_epoch)
    verify_message = json.dumps(
        ["MCP1/verification-code", verify_room, verify_epoch, "key"],
        separators=(",", ":"), ensure_ascii=False,
    ).encode("utf-8")
    short_code = hmac.new(verify_root, verify_message, hashlib.sha256).hexdigest()[:24].upper()
    short_code = "-".join(short_code[i:i + 6] for i in range(0, 24, 6))
    require(short_code == "1F54C7-A3CA39-DA1844-393C97",
            "verification code differs from independent HMAC vector")
    print("PASS MCP1 out-of-band verification HMAC vector")


if __name__ == "__main__":
    main()
