# SPDX-FileCopyrightText: 2026 MatrixChat contributors
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Validate generated assets, dimensions, CRC, decoded pixels and references."""
import json
from pathlib import Path
import struct
import subprocess
import tempfile
import zlib

ROOT = Path(__file__).resolve().parents[1]
def require(ok, message):
    if not ok:
        raise ValueError(message)

def png(data, size):
    require(data[:8] == b"\x89PNG\r\n\x1a\n", "PNG signature")
    pos = 8
    chunks = []
    end = False
    while pos < len(data):
        length, kind = struct.unpack_from(">I4s", data, pos)
        body = data[pos+8:pos+8+length]
        require(zlib.crc32(kind + body) == struct.unpack_from(">I", data, pos+8+length)[0], "PNG CRC")
        if kind == b"IHDR":
            require(struct.unpack(">IIBBBBB", body) == (size,size,8,2,0,0,0), "PNG dimensions/RGB")
        if kind == b"IDAT":
            chunks.append(body)
        pos += length + 12
        if kind == b"IEND":
            end = True
            break
    require(end and pos == len(data), "PNG termination")
    pixels = zlib.decompress(b"".join(chunks))
    require(len(pixels) == size*(size*3+1), "PNG pixel length")
    decoded = bytearray()
    for offset in range(0, len(pixels), size*3+1):
        kind = pixels[offset]
        require(kind in (0, 1), "Unexpected PNG filter")
        row = bytearray(pixels[offset+1:offset+1+size*3])
        if kind == 1:
            for i in range(3, len(row)):
                row[i] = (row[i] + row[i-3]) % 256
        decoded.extend(row)
    require(len(set(decoded)) > 20, "Missing brand color variation")
    return bytes(decoded)

def main():
    with tempfile.TemporaryDirectory() as name:
        generated = Path(name)
        subprocess.run(["node", str(ROOT/"scripts/generate_matrixchat_icons.mjs"), name], check=True)
        for file in generated.glob("*.png"):
            png(file.read_bytes(), int(file.stem.split("-")[-1]))
        assets = [ROOT/"assets/branding/matrixchat-512.png", *sorted((ROOT/"web/icons").glob("matrixchat-*.png")), *sorted((ROOT/"ios/Runner/Assets.xcassets/MatrixChatLaunch.imageset").glob("matrixchat-*.png"))]
        for platform in ("ios", "macos"):
            catalog = ROOT/platform/"Runner/Assets.xcassets/AppIcon.appiconset"
            for item in json.loads((catalog/"Contents.json").read_text())["images"]:
                name = item["filename"]
                expected = int(float(item["size"].split("x")[0]) * int(item["scale"][0]))
                require(name == f"matrixchat-{expected}.png", "Wrong catalog reference")
                assets.append(catalog/name)
        for asset in assets:
            size = int(asset.stem.split("-")[-1])
            require(png(asset.read_bytes(), size) == png((generated/asset.name).read_bytes(), size), "Generated file mismatch: " + str(asset))
        android = ROOT/"android/app/src/main/res/drawable-xhdpi/matrixchat_brand_art.png"
        require(png(android.read_bytes(), 256) == png((generated/"matrixchat-256.png").read_bytes(), 256), "Android artwork mismatch")
        
        ico = (ROOT/"windows/runner/resources/matrixchat.ico").read_bytes()
        reserved, kind, count = struct.unpack_from("<HHH", ico)
        require((reserved,kind,count) == (0,1,6), "ICO header")
        for i in range(count):
            width,height,_,_,planes,bits,length,offset = struct.unpack_from("<BBBBHHII",ico,6+i*16)
            require(width==height and planes==1 and offset+length<=len(ico), "ICO directory")
            require(png(ico[offset:offset+length],width or 256) == png((generated/f"matrixchat-{width or 256}.png").read_bytes(),width or 256), "ICO pixels mismatch")
        manifest = json.loads((ROOT/"web/manifest.json").read_text())
        for item in manifest["icons"]:
            require(item["src"].startswith("icons/matrixchat-") and (ROOT/"web"/item["src"]).is_file(), "PWA icon reference")
        print("MatrixChat icon RGB/CRC/dimensions/catalog and deterministic regeneration: PASS")

if __name__ == "__main__":
    main()
