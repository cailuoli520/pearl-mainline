#!/usr/bin/env python3
"""Convert a raw disk image to an Android sparse image (format v1)."""

import os
import struct
import sys

BLOCK_SIZE = 4096
RAW_BLOCK_LIMIT = 4096  # 16 MiB per RAW chunk, same limit as fastboot tooling

CHUNK_RAW = 0xCAC1
CHUNK_DONT_CARE = 0xCAC3


def main():
    if len(sys.argv) != 3:
        raise SystemExit("usage: mk-sparse.py <raw-image> <sparse-image>")
    src, dst = sys.argv[1], sys.argv[2]
    size = os.path.getsize(src)
    if size % BLOCK_SIZE:
        raise SystemExit(f"{src}: size is not a multiple of {BLOCK_SIZE}")
    zero = bytes(BLOCK_SIZE)
    total_blocks = 0
    total_chunks = 0
    raw_data = bytearray()
    raw_blocks = 0
    zero_run = 0

    with open(src, "rb") as fin, open(dst, "wb") as fout:
        fout.write(bytes(28))  # header placeholder

        def emit(ctype, blocks, data=b""):
            nonlocal total_blocks, total_chunks
            fout.write(struct.pack("<HHII", ctype, 0, blocks, 12 + len(data)))
            if data:
                fout.write(data)
            total_blocks += blocks
            total_chunks += 1

        def flush_raw():
            nonlocal raw_blocks
            if raw_blocks:
                emit(CHUNK_RAW, raw_blocks, raw_data)
                raw_data.clear()
                raw_blocks = 0

        while True:
            block = fin.read(BLOCK_SIZE)
            if not block:
                break
            if len(block) != BLOCK_SIZE:
                raise SystemExit(f"{src}: truncated block")
            if block == zero:
                flush_raw()
                zero_run += 1
                continue
            if zero_run:
                emit(CHUNK_DONT_CARE, zero_run)
                zero_run = 0
            raw_data += block
            raw_blocks += 1
            if raw_blocks >= RAW_BLOCK_LIMIT:
                flush_raw()
        flush_raw()
        if zero_run:
            emit(CHUNK_DONT_CARE, zero_run)
        fout.seek(0)
        fout.write(struct.pack("<IHHHHIIII", 0xED26FF3A, 1, 0, 28, 12,
                               BLOCK_SIZE, total_blocks, total_chunks, 0))
    print(f"sparse: {dst} ({total_blocks} blocks, {total_chunks} chunks)")


if __name__ == "__main__":
    main()
