; =============================================================================
; Combined SMB + Bad Apple ROM
; MMC3 mapper, 1MB PRG, CHR RAM
;
; Bank layout:
;   Banks 0-1: SMB $8000-$BFFF (mapped via R6, R7 in mode 0)
;   Bank 2: SMB CHR data (copied to CHR RAM at startup)
;   Bank 3: Bad Apple code (mapped at $A000 via R7 in mode 1)
;   Banks 4+: Bad Apple frame data + audio data
;   Bank 126: SMB $C000-$DFFF (fixed at $C000 in mode 0, $8000 in mode 1)
;   Bank 127: SMB $E000-$FFFF (fixed at $E000 always, contains hook)
; =============================================================================

; iNES header - MMC3, 1MB PRG, CHR RAM
    .db "NES", $1a
    .db 64                       ; 64 x 16KB = 1MB PRG
    .db 0                        ; 0 = CHR RAM
    .db $41                      ; mapper 4 low nybble + vertical mirroring
    .db $00                      ; mapper 4 high nybble
    .dsb 8, $00

; --- Definitions ---
.enum $0000
.include "src/defs.asm"
.ende
.enum $0000
.include "src/ram.asm"
.ende

; =============================================================================
; BANK 0: SMB $8000-$9FFF (8KB)
; =============================================================================
.base $8000
.include "src/prg.asm"

; The prg.asm generates 32KB ($8000-$FFFF).
; asm6f will place it starting at the current file position.
; Banks 0-3 = first 32KB of output after header.

; After prg.asm, we're at the end of SMB code.
; Pad to end of bank 3 (32KB from $8000)
; prg.asm should already fill exactly 32KB.

; =============================================================================
; BANK 2 area: CHR data gets placed by the Python build script
; BANK 3: Bad Apple code gets placed by the Python build script
; Banks 4+: frame/audio data from convert.py
; Bank 126-127: SMB $C000-$FFFF (already in the 32KB above)
; =============================================================================
; The Python build script handles the full ROM assembly.
; This file only assembles the 32KB SMB code with the hook.
