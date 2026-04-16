#!/usr/bin/env python3
"""
Convert Bad Apple MP4 to NES ROM data.
16 quadrant tiles (64x60 effective resolution), delta compression, DPCM audio.
"""

import cv2
import numpy as np
import subprocess
import os
import sys

INPUT_VIDEO = "../on_cmd/bad_apple.mp4"
DPCM_RATE_HZ = 8364
DPCM_RATE_INDEX = 0x07
TARGET_FPS = 15
BANK_SIZE = 8192
TOTAL_BANKS = 128          # 1 MB PRG ROM
CODE_BANKS = 2
DPCM_SAMPLE_SIZE = 4081

FRAME_KEYFRAME = 0x80
FRAME_REPEAT = 0x40


def frame_to_tilemap(frame):
    """Vectorized: 256x240 grayscale -> 32x30 quadrant tile indices."""
    # Reshape into 30x8 x 32x8 blocks, then split quadrants
    blocks = frame.reshape(30, 8, 32, 8)
    tl = blocks[:, :4, :, :4].mean(axis=(1, 3)) >= 128  # 30x32
    tr = blocks[:, :4, :, 4:].mean(axis=(1, 3)) >= 128
    bl = blocks[:, 4:, :, :4].mean(axis=(1, 3)) >= 128
    br = blocks[:, 4:, :, 4:].mean(axis=(1, 3)) >= 128
    tilemap = (tl.astype(np.uint8) << 3) | (tr.astype(np.uint8) << 2) | \
              (bl.astype(np.uint8) << 1) | br.astype(np.uint8)
    return tilemap.flatten().tolist()


def encode_keyframe(tilemap):
    data = bytearray([FRAME_KEYFRAME])
    for i in range(0, 960, 2):
        hi = tilemap[i] & 0x0F
        lo = tilemap[i + 1] & 0x0F if i + 1 < 960 else 0
        data.append((hi << 4) | lo)
    return bytes(data)


def encode_delta(prev, curr):
    data = bytearray([0x00])
    pos = 0
    while pos < 960:
        skip_start = pos
        while pos < 960 and prev[pos] == curr[pos]:
            pos += 1
        skip = pos - skip_start
        while skip > 255:
            data.append(255)
            data.append(0)
            skip -= 255
        data.append(skip)
        if pos >= 960:
            break
        change_start = pos
        while pos < 960 and prev[pos] != curr[pos]:
            pos += 1
        count = pos - change_start
        ci = 0
        while ci < count:
            emit = min(count - ci, 255)
            data.append(emit)
            for j in range(0, emit, 2):
                hi = curr[change_start + ci + j] & 0x0F
                lo = curr[change_start + ci + j + 1] & 0x0F if ci + j + 1 < count else 0
                data.append((hi << 4) | lo)
            ci += emit
            if ci < count:
                data.append(0)
    return bytes(data)


def encode_frame(prev, curr):
    if prev == curr:
        return bytes([FRAME_REPEAT])
    delta = encode_delta(prev, curr)
    kf = encode_keyframe(curr)
    return delta if len(delta) <= len(kf) else kf


def encode_nes_dpcm(pcm_u8):
    """Vectorized DPCM encoding."""
    n = len(pcm_u8)
    pad = (8 - n % 8) % 8
    samples = np.frombuffer(pcm_u8 + bytes(pad), dtype=np.uint8).astype(np.int16) >> 1
    output = []
    counter = 64
    for i in range(0, len(samples), 8):
        byte_val = 0
        for bit in range(8):
            target = int(samples[i + bit]) if i + bit < n else counter
            if target >= counter:
                byte_val |= (1 << bit)
                counter = min(127, counter + 2)
            else:
                counter = max(0, counter - 2)
        output.append(byte_val)
    return bytes(output)


def pack_audio_banks(dpcm_data):
    banks = []
    offset = 0
    while offset < len(dpcm_data):
        bank = bytearray(BANK_SIZE)
        chunk_a = dpcm_data[offset:offset + DPCM_SAMPLE_SIZE]
        bank[0:len(chunk_a)] = chunk_a
        offset += len(chunk_a)
        chunk_b = dpcm_data[offset:offset + DPCM_SAMPLE_SIZE]
        bank[0x1000:0x1000 + len(chunk_b)] = chunk_b
        offset += len(chunk_b)
        banks.append(bytes(bank))
    return banks


def generate_chr_asm():
    lines = ["chr_tile_data:"]
    for pat in range(16):
        tl, tr = (pat >> 3) & 1, (pat >> 2) & 1
        bl, br = (pat >> 1) & 1, pat & 1
        top = (0xF0 if tl else 0) | (0x0F if tr else 0)
        bot = (0xF0 if bl else 0) | (0x0F if br else 0)
        tile = [top]*4 + [bot]*4 + [top]*4 + [bot]*4
        lines.append(f"    .byte {', '.join(f'${b:02X}' for b in tile)}")
    return "\n".join(lines)


def main():
    print("=== Extracting video frames ===")
    cap = cv2.VideoCapture(INPUT_VIDEO)
    if not cap.isOpened():
        sys.exit(f"Error: cannot open {INPUT_VIDEO}")
    src_fps = cap.get(cv2.CAP_PROP_FPS)
    frame_skip = max(1, round(src_fps / TARGET_FPS))
    print(f"  Source: {src_fps:.1f}fps, every {frame_skip} frames")

    tilemaps = []
    src_idx = 0
    while True:
        ret, frame = cap.read()
        if not ret:
            break
        if src_idx % frame_skip == 0:
            frame = cv2.resize(frame, (256, 240), interpolation=cv2.INTER_AREA)
            if len(frame.shape) == 3:
                frame = cv2.cvtColor(frame, cv2.COLOR_BGR2GRAY)
            tilemaps.append(frame_to_tilemap(frame))
        src_idx += 1
    cap.release()
    print(f"  {len(tilemaps)} frames extracted")

    print("=== Encoding frames ===")
    frame_data = bytearray()
    prev = [0] * 960
    stats = [0, 0, 0]  # key, delta, repeat
    for i, curr in enumerate(tilemaps):
        enc = encode_frame(prev, curr)
        frame_data.extend(enc)
        stats[0 if enc[0] & 0x80 else (2 if enc[0] & 0x40 else 1)] += 1
        prev = list(curr)
        if (i + 1) % 1000 == 0:
            print(f"    {i+1}/{len(tilemaps)}, {len(frame_data)} bytes")
    print(f"  Frame data: {len(frame_data)/1024:.1f} KB, avg {len(frame_data)/len(tilemaps):.1f} B/frame")
    print(f"  Key:{stats[0]} Delta:{stats[1]} Repeat:{stats[2]}")

    print("=== Audio ===")
    subprocess.run(["ffmpeg", "-y", "-i", INPUT_VIDEO,
                     "-af", "volume=4,alimiter=limit=1",
                     "-ar", str(DPCM_RATE_HZ),
                     "-ac", "1", "-f", "u8", "-acodec", "pcm_u8", "audio_raw.bin"],
                    check=True, capture_output=True)
    with open("audio_raw.bin", "rb") as f:
        pcm = bytearray(f.read())
    os.remove("audio_raw.bin")
    # Normalize to full 0-255 range for maximum DPCM volume
    lo, hi = min(pcm), max(pcm)
    if hi > lo:
        for i in range(len(pcm)):
            pcm[i] = (pcm[i] - lo) * 255 // (hi - lo)
    pcm = bytes(pcm)
    print(f"  PCM: {len(pcm)/DPCM_RATE_HZ:.1f}s (normalized {lo}-{hi} -> 0-255)")
    dpcm = encode_nes_dpcm(pcm)
    print(f"  DPCM: {len(dpcm)/1024:.1f} KB")

    fb = (len(frame_data) + BANK_SIZE - 1) // BANK_SIZE
    ab_list = pack_audio_banks(dpcm)
    ab = len(ab_list)
    avail = TOTAL_BANKS - CODE_BANKS
    if fb + ab > avail:
        sys.exit(f"ERROR: need {fb+ab} banks, only {avail} available")
    print(f"  Video: {fb} banks, Audio: {ab} banks, Total: {fb+ab+2}/{TOTAL_BANKS}")

    rom = bytearray()
    rom.extend(frame_data + b'\xff' * (fb * BANK_SIZE - len(frame_data)))
    for b in ab_list:
        rom.extend(b)
    rom.extend(b'\xff' * ((avail - fb - ab) * BANK_SIZE))
    rom.extend(b'\xff' * BANK_SIZE)  # second-to-last bank (code at $8000, unused)
    assert len(rom) == (TOTAL_BANKS - 1) * BANK_SIZE

    mapper = 4
    prg_16k = TOTAL_BANKS * BANK_SIZE // 16384  # 64 for 1MB
    hdr = bytes([0x4E,0x45,0x53,0x1A, prg_16k, 0, (mapper&0xF)<<4|1, mapper&0xF0, 0,0,0,0,0,0,0,0])
    with open("header.bin", "wb") as f:
        f.write(hdr)
    with open("banks_data.bin", "wb") as f:
        f.write(rom)
    with open("constants.inc", "w") as f:
        f.write(f"; Auto-generated\n")
        f.write(f"FRAME_DATA_FIRST_BANK = 0\nFRAME_DATA_LAST_BANK = {fb-1}\n")
        f.write(f"AUDIO_FIRST_BANK = {fb}\nAUDIO_LAST_BANK = {fb+ab-1}\n")
        f.write(f"TOTAL_FRAMES_LO = {len(tilemaps)&0xFF}\nTOTAL_FRAMES_HI = {(len(tilemaps)>>8)&0xFF}\n")
        f.write(f"DPCM_RATE_REG = ${0x80|DPCM_RATE_INDEX:02X}\n\n")
        f.write(generate_chr_asm() + "\n")
    print("=== Done ===")


if __name__ == "__main__":
    main()
