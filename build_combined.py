#!/usr/bin/env python3
"""
Build combined SMB + Bad Apple ROM.
Generates unrolled upload code, correct constants, assembles everything.
"""

import cv2, numpy as np, subprocess, os, sys

INPUT_VIDEO = "../on_cmd/bad_apple.mp4"
SMB_PRG = "smb/smb_prg.bin"
SMB_CHR = "smb/smb1.chr"
DPCM_RATE_HZ = 16885
DPCM_RATE_INDEX = 0x0C
TARGET_FPS = 15
BANK_SIZE = 8192
TOTAL_BANKS = 128
DPCM_SAMPLE_SIZE = 4081
FRAME_KEYFRAME = 0x80
FRAME_REPEAT = 0x40
FRAME_START_BANK = 4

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

def generate_unrolled_upload(path):
    """Generate fully unrolled upload routines. 8 cycles/byte = fits in vblank."""
    with open(path, "w") as f:
        f.write("; Auto-generated unrolled PPU upload - DO NOT EDIT\n")
        f.write("; 8 cycles/byte, fits entirely within vblank. Zero rendering disable.\n\n")
        chunks = [(0x0300, 256, 0x2000), (0x0400, 256, 0x2100),
                  (0x0500, 256, 0x2200), (0x0600, 192, 0x2300)]
        for ci, (base, count, ppu) in enumerate(chunks):
            f.write(f"BA_Up{ci}:\n")
            f.write(f"    BIT $2002\n")
            f.write(f"    LDA #${ppu >> 8:02X}\n")
            f.write(f"    STA $2006\n")
            f.write(f"    LDA #${ppu & 0xFF:02X}\n")
            f.write(f"    STA $2006\n")
            for i in range(count):
                f.write(f"    LDA ${base + i:04X}\n")
                f.write(f"    STA $2007\n")
            f.write(f"    RTS\n\n")

def main():
    if not os.path.exists(SMB_PRG): sys.exit(f"Missing: {SMB_PRG}")
    if not os.path.exists(SMB_CHR): sys.exit(f"Missing: {SMB_CHR}")

    # --- Video ---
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
    print(f"  Frame data: {len(fdata)/1024:.1f} KB")

    # --- Audio ---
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

    # --- Layout ---
    fb = (len(fdata) + BANK_SIZE - 1) // BANK_SIZE
    audio_banks = pack_audio_banks(dpcm)
    ab = len(audio_banks)
    audio_start = FRAME_START_BANK + fb
    audio_end = audio_start + ab - 1
    if FRAME_START_BANK + fb + ab > 126: sys.exit("ERROR: too many banks")
    print(f"  Frames: banks {FRAME_START_BANK}-{FRAME_START_BANK+fb-1}, Audio: banks {audio_start}-{audio_end}")

    # --- Generate BA constants and unrolled upload ---
    print("=== Generating BA code ===")
    with open("smb/ba_constants.asm", "w") as f:
        f.write("; Auto-generated constants\n")
        f.write(f"BA_FRAME_FIRST_BANK = {FRAME_START_BANK}\n")
        f.write(f"BA_AUDIO_FIRST_BANK = {audio_start}\n")
        f.write(f"BA_AUDIO_LAST_BANK  = {audio_end}\n")
        f.write(f"BA_TOTAL_FRAMES_LO  = ${len(tilemaps) & 0xFF:02X}\n")
        f.write(f"BA_TOTAL_FRAMES_HI  = ${(len(tilemaps) >> 8) & 0xFF:02X}\n")
        f.write(f"BA_DPCM_RATE_REG    = ${0x80 | DPCM_RATE_INDEX:02X}\n")
    generate_unrolled_upload("smb/ba_upload.asm")

    # --- Assemble BA code ---
    smb_dir = os.path.join(os.path.dirname(os.path.abspath(__file__)), "smb")
    asm6f = os.path.join(smb_dir, "asm6f_64.exe")
    r = subprocess.run([asm6f, "bad_apple.asm", "ba_code.bin", "-L"],
                       capture_output=True, text=True, cwd=smb_dir)
    if r.returncode != 0:
        print(r.stdout); print(r.stderr); sys.exit("BA assembly failed")
    ba_code = open("smb/ba_code.bin", "rb").read()
    print(f"  BA code: {len(ba_code)} bytes")
    if len(ba_code) > BANK_SIZE:
        sys.exit(f"ERROR: BA code {len(ba_code)} > {BANK_SIZE} bytes!")

    # Get BA_NMI_Handler address from listing
    nmi_addr = None
    for line in open("smb/bad_apple.lst").readlines():
        if "BA_NMI_Handler:" in line:
            raw = line.strip().split()[0].lstrip("0")  # strip leading zeros
            if not raw: raw = "0"
            nmi_addr = raw
            break
    if nmi_addr:
        print(f"  BA_NMI_Handler at ${nmi_addr}")
        defs = open("smb/src/defs.asm").read()
        import re
        defs = re.sub(r'BA_NMI_Handler\s*=\s*\$[0-9A-Fa-f]+',
                      f'BA_NMI_Handler = ${nmi_addr}', defs)
        open("smb/src/defs.asm", "w").write(defs)

    # --- Reassemble SMB with correct NMI address (run from smb/ dir) ---
    r = subprocess.run([asm6f, "smb_only.asm", "smb_prg.bin"],
                       capture_output=True, text=True, cwd=smb_dir)
    if r.returncode != 0:
        print(r.stdout); print(r.stderr); sys.exit("SMB assembly failed")
    smb_prg = open("smb/smb_prg.bin", "rb").read()
    smb_chr = open(SMB_CHR, "rb").read()

    # --- Build ROM ---
    print("=== Building ROM ===")
    rom = bytearray()
    rom.extend(smb_prg[0:BANK_SIZE])              # bank 0
    rom.extend(smb_prg[BANK_SIZE:2*BANK_SIZE])     # bank 1
    rom.extend(smb_chr)                            # bank 2
    rom.extend(ba_code + b'\xFF' * (BANK_SIZE - len(ba_code)))  # bank 3
    rom.extend(fdata + b'\xFF' * (fb * BANK_SIZE - len(fdata)))  # banks 4..N
    for bank in audio_banks: rom.extend(bank)       # audio banks
    rom.extend(b'\xFF' * ((126 - FRAME_START_BANK - fb - ab) * BANK_SIZE))  # padding
    rom.extend(smb_prg[2*BANK_SIZE:3*BANK_SIZE])   # bank 126
    rom.extend(smb_prg[3*BANK_SIZE:4*BANK_SIZE])   # bank 127
    assert len(rom) == TOTAL_BANKS * BANK_SIZE

    mapper = 4
    prg_16k = TOTAL_BANKS * BANK_SIZE // 16384
    hdr = bytes([0x4E, 0x45, 0x53, 0x1A, prg_16k, 0,
                 (mapper & 0xF) << 4 | 0x01, mapper & 0xF0, 0,0,0,0,0,0,0,0])
    with open("badapple.nes", "wb") as f:
        f.write(hdr + rom)
    print(f"  ROM: badapple.nes ({len(hdr)+len(rom)} bytes)")
    print("=== Done! ===")

if __name__ == "__main__":
    main()
