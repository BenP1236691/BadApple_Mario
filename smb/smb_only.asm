; SMB assembly - outputs raw 32KB PRG binary (no iNES header)
; Modified with MMC3 init, CHR RAM copy, and Bad Apple hook

.enum $0000
.include "src/defs.asm"
.ende
.enum $0000
.include "src/ram.asm"
.ende

.base $8000
.include "src/prg.asm"
