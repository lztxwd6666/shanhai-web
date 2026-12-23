#!/usr/bin/env python3
"""Compare six ordinary WebSocket frames offline with Python websockets."""
import argparse
import io
import json
from pathlib import Path
import subprocess

import websockets
from websockets.frames import Close, Frame, Opcode


TEXT = "Café 🌿 catalog"
REASON = "Fini ✓"
TEXT_BYTES = TEXT.encode("utf-8")
# Split inside the encoded e-acute; only the complete text message is UTF-8.
SPLIT = TEXT_BYTES.index("é".encode("utf-8")) + 1
CORPUS = (
    (True, Frame(Opcode.TEXT, TEXT_BYTES[:SPLIT], fin=False)),
    (True, Frame(Opcode.PING, b"catalog")),
    (True, Frame(Opcode.CONT, TEXT_BYTES[SPLIT:])),
    (False, Frame(Opcode.PONG, b"catalog")),
    (False, Frame(Opcode.BINARY, b"catalog-thumbnail\x00" * 8)),
    (False, Frame(Opcode.CLOSE, Close(1000, REASON).serialize())),
)


def run(binary, mode, args):
    return subprocess.check_output([binary, mode, *args], text=True, timeout=5).splitlines()


def read_frame(wire, masked):
    stream = io.BytesIO(wire)

    def read_exact(count):
        yield from ()
        data = stream.read(count)
        assert len(data) == count
        return data

    parser = Frame.parse(read_exact, mask=masked, max_size=256)
    try:
        next(parser)
    except StopIteration as done:
        assert stream.tell() == len(wire)
        return done.value
    raise AssertionError("valid frame didn't finish")


def check(binary):
    binary = binary.resolve(strict=True)
    wires = [frame.serialize(mask=masked) for masked, frame in CORPUS]
    decoded = [json.loads(row) for row in run(
        binary, "decode", [f"{int(masked)}:{wire.hex()}" for (masked, _), wire in zip(CORPUS, wires)],
    )]
    assert decoded == [
        {"fin": frame.fin, "opcode": int(frame.opcode), "payload": frame.data.hex(),
         "rsv": [frame.rsv1, frame.rsv2, frame.rsv3], "used": len(wire)}
        for (_, frame), wire in zip(CORPUS, wires)
    ]
    encoded = run(binary, "encode", [
        f"{int(masked)}:{int(frame.fin)}:{int(frame.opcode)}:{frame.data.hex()}"
        for masked, frame in CORPUS
    ])
    assert len(encoded) == len(CORPUS)
    confirmed = [read_frame(bytes.fromhex(wire), masked) for (masked, _), wire in zip(CORPUS, encoded)]
    assert confirmed == [frame for _, frame in CORPUS]
    assert (confirmed[0].data + confirmed[2].data).decode("utf-8") == TEXT
    assert confirmed[1].data == confirmed[3].data
    assert Close.parse(confirmed[-1].data) == Close(1000, REASON)
    print(f"6 valid frames match Python websockets {websockets.__version__} in both directions")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("binary", type=Path)
    check(parser.parse_args().binary)
