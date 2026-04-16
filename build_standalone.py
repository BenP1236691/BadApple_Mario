#!/usr/bin/env python3
"""
Build standalone Bad Apple ROM (no Mario).
MMC3 1MB, 16-tile quadrant (64x60), DPCM audio, flicker-free unrolled upload.
"""

import cv2, numpy as np, subprocess, os, sys

INPUT_VIDEO = "../on_cmd/bad_apple.mp4"
DPCM_RATE_HZ = 16885
DPCM_RATE_INDEX = 0x0C
TARGET_FPS = 15
BANK_SIZE = 8192
TOTAL_BANKS = 128
CODE_BANKS = 2
DPCM_SAMPLE_SIZE = 4081
FRAME_KEYFRAME = 0x80
FRAME_REPEAT = 0x40

def frame_to_tilemap(frame):
    blocks = frame.reshape(30, 8, 32, 8)
    tl = blocks[:, :4, :, :4].mean(axis=(1, 3)) >= 128
    tr = blocks[:, :4, :, 4:].mean(axis=(1, 3)) >= 128
    bl = blocks[:, 4:, :, :4].mean(axis=(1, 3)) >= 128
    br = blocks[:, 4:, :, 4:].mean(axis=(1, 3)) >= 128
    return ((tl.astype(np.uint8) << 3) | (tr.astype(np.uint8) << 2) |
            (bl.astype(np.uint8) << 1) | br.astype(np.uint8)).flatten().tolist()

def encode_keyframe(tm):
    d = bytearray([FRAME_KEYFRAME])
    for i in range(0, 960, 2):
        d.append(((tm[i] & 0xF) << 4) | (tm[i+1] & 0xF if i+1 < 960 else 0))
    return bytes(d)

def encode_delta(prev, curr):
    d = bytearray([0x00]); pos = 0
    while pos < 960:
        s = pos
        while pos < 960 and prev[pos] == curr[pos]: pos += 1
        skip = pos - s
        while skip > 255: d.append(255); d.append(0); skip -= 255
        d.append(skip)
        if pos >= 960: break
        s = pos
        while pos < 960 and prev[pos] != curr[pos]: pos += 1
        cnt = pos - s; ci = 0
        while ci < cnt:
            e = min(cnt - ci, 255); d.append(e)
            for j in range(0, e, 2):
                hi = curr[s+ci+j] & 0xF
                lo = curr[s+ci+j+1] & 0xF if ci+j+1 < cnt else 0
                d.append((hi << 4) | lo)
            ci += e
            if ci < cnt: d.append(0)
    return bytes(d)

def encode_frame(prev, curr):
    if prev == curr: return bytes([FRAME_REPEAT])
    delta = encode_delta(prev, curr)
    kf = encode_keyframe(curr)
    return delta if len(delta) <= len(kf) else kf

def encode_nes_dpcm(pcm_u8):
    out = []; counter = 64
    for i in range(0, len(pcm_u8), 8):
        b = 0
        for bit in range(8):
            idx = i + bit
            t = pcm_u8[idx] >> 1 if idx < len(pcm_u8) else counter
            if t >= counter: b |= (1 << bit); counter = min(127, counter + 2)
            else: counter = max(0, counter - 2)
        out.append(b)
    return bytes(out)

def pack_audio_banks(dpcm):
    banks = []; off = 0
    while off < len(dpcm):
        bank = bytearray(BANK_SIZE)
        a = dpcm[off:off+DPCM_SAMPLE_SIZE]; bank[0:len(a)] = a; off += len(a)
        b = dpcm[off:off+DPCM_SAMPLE_SIZE]; bank[0x1000:0x1000+len(b)] = b; off += len(b)
        banks.append(bytes(bank))
    return banks

def generate_upload_asm(path):
    with open(path, "w") as f:
        f.write("; Auto-generated unrolled upload\n\n")
        chunks = [(0x0300, 256, 0x2000), (0x0400, 256, 0x2100),
                  (0x0500, 256, 0x2200), (0x0600, 192, 0x2300)]
        for ci, (base, count, ppu) in enumerate(chunks):
            f.write(f".proc upload_chunk_{ci}\n")
            f.write(f"    BIT PPUSTATUS\n")
            f.write(f"    LDA #${ppu >> 8:02X}\n    STA PPUADDR\n")
            f.write(f"    LDA #${ppu & 0xFF:02X}\n    STA PPUADDR\n")
            for i in range(count):
                f.write(f"    LDA ${base + i:04X}\n    STA PPUDATA\n")
            f.write(f"    RTS\n.endproc\n\n")

def main():
    print("=== Video ===")
    cap = cv2.VideoCapture(INPUT_VIDEO)
    src_fps = cap.get(cv2.CAP_PROP_FPS)
    skip = max(1, round(src_fps / TARGET_FPS))
    tilemaps, idx = [], 0
    while True:
        ret, frame = cap.read()
        if not ret: break
        if idx % skip == 0:
            frame = cv2.resize(frame, (256, 240), interpolation=cv2.INTER_AREA)
            if len(frame.shape) == 3: frame = cv2.cvtColor(frame, cv2.COLOR_BGR2GRAY)
            tilemaps.append(frame_to_tilemap(frame))
        idx += 1
    cap.release()
    print(f"  {len(tilemaps)} frames")
    fdata = bytearray(); prev = [0] * 960
    for tm in tilemaps:
        fdata.extend(encode_frame(prev, tm)); prev = list(tm)
    print(f"  Frame data: {len(fdata)/1024:.1f} KB ({len(fdata)/len(tilemaps):.1f} B/frame)")

    print("=== Audio ===")
    subprocess.run(["ffmpeg", "-y", "-i", INPUT_VIDEO, "-af", "volume=8,alimiter=limit=1",
                     "-ar", str(DPCM_RATE_HZ), "-ac", "1", "-f", "u8", "-acodec", "pcm_u8",
                     "audio_raw.bin"], check=True, capture_output=True)
    pcm = bytearray(open("audio_raw.bin", "rb").read()); os.remove("audio_raw.bin")
    lo, hi = min(pcm), max(pcm)
    if hi > lo:
        for i in range(len(pcm)): pcm[i] = (pcm[i] - lo) * 255 // (hi - lo)
    dpcm = encode_nes_dpcm(bytes(pcm))
    print(f"  DPCM: {len(dpcm)/1024:.1f} KB")

    fb = (len(fdata) + BANK_SIZE - 1) // BANK_SIZE
    audio_banks_list = pack_audio_banks(dpcm)
    ab = len(audio_banks_list)
    data_banks = TOTAL_BANKS - CODE_BANKS
    if fb + ab > data_banks: sys.exit(f"Need {fb+ab} banks, only {data_banks} available")
    audio_first = fb
    audio_last = fb + ab - 1
    print(f"  Frames: banks 0-{fb-1}, Audio: banks {audio_first}-{audio_last}")

    # Generate constants.inc and upload code
    with open("constants.inc", "w") as f:
        f.write("; Auto-generated\n")
        f.write(f"FRAME_DATA_FIRST_BANK = 0\n")
        f.write(f"FRAME_DATA_LAST_BANK = {fb-1}\n")
        f.write(f"AUDIO_FIRST_BANK = {audio_first}\n")
        f.write(f"AUDIO_LAST_BANK = {audio_last}\n")
        f.write(f"TOTAL_FRAMES_LO = {len(tilemaps) & 0xFF}\n")
        f.write(f"TOTAL_FRAMES_HI = {(len(tilemaps) >> 8) & 0xFF}\n")
        f.write(f"DPCM_RATE_REG = ${0x80 | DPCM_RATE_INDEX:02X}\n\n")
        # CHR tile data
        f.write("chr_tile_data:\n")
        for pat in range(16):
            tl, tr = (pat >> 3) & 1, (pat >> 2) & 1
            bl, br = (pat >> 1) & 1, pat & 1
            top = (0xF0 if tl else 0) | (0x0F if tr else 0)
            bot = (0xF0 if bl else 0) | (0x0F if br else 0)
            tile = [top]*4 + [bot]*4 + [top]*4 + [bot]*4
            f.write(f"    .byte {', '.join(f'${b:02X}' for b in tile)}\n")

    generate_upload_asm("upload_unrolled.inc")

    # Assemble
    print("=== Assemble ===")
    cc65 = os.path.join(os.environ.get("TEMP", os.environ.get("TMP", "C:/Users/Ben/AppData/Local/Temp")), "cc65", "bin")
    ca65 = os.path.join(cc65, "ca65.exe")
    ld65 = os.path.join(cc65, "ld65.exe")
    r = subprocess.run([ca65, "badapple_standalone.s", "-o", "badapple.o"],
                       capture_output=True, text=True)
    if r.returncode != 0: print(r.stderr); sys.exit("Assembly failed")
    r = subprocess.run([ld65, "-C", "mmc3.cfg", "badapple.o", "-o", "code.bin"],
                       capture_output=True, text=True)
    if r.returncode != 0: print(r.stderr); sys.exit("Link failed")
    code = open("code.bin", "rb").read()
    print(f"  Code: {len(code)} bytes")

    # Build ROM
    print("=== Building ROM ===")
    rom = bytearray()
    rom.extend(fdata + b'\xff' * (fb * BANK_SIZE - len(fdata)))
    for b in audio_banks_list: rom.extend(b)
    rom.extend(b'\xff' * ((data_banks - fb - ab) * BANK_SIZE))
    rom.extend(b'\xff' * BANK_SIZE)  # second-to-last bank
    assert len(rom) == (TOTAL_BANKS - 1) * BANK_SIZE
    mapper = 4
    prg_16k = TOTAL_BANKS * BANK_SIZE // 16384
    hdr = bytes([0x4E,0x45,0x53,0x1A, prg_16k, 0, (mapper&0xF)<<4|1, mapper&0xF0, 0,0,0,0,0,0,0,0])
    with open("badapple_standalone.nes", "wb") as f:
        f.write(hdr + rom + code)
    print(f"  ROM: badapple_standalone.nes ({len(hdr)+len(rom)+len(code)} bytes)")
    print("=== Done! ===")

if __name__ == "__main__":
    main()
