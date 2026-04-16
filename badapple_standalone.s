; =============================================================================
; Bad Apple Standalone - flicker-free + audio
; Unrolled NMI upload (fits in vblank), DPCM audio with timer-based advance
; All code in fixed bank at $E000. Frame data via R7 at $A000. Audio via R6 at $C000.
; =============================================================================

.include "constants.inc"

.segment "ZEROPAGE"
data_ptr:       .res 2
buf_ptr:        .res 2
frame_bank:     .res 1
audio_bank:     .res 1
audio_phase:    .res 1
audio_done:     .res 1
nmi_count:      .res 1
frames_lo:      .res 1
frames_hi:      .res 1
temp:           .res 1
change_count:   .res 1
kf_lo:          .res 1
kf_hi:          .res 1
upload_ready:   .res 1
upload_chunk:   .res 1
dpcm_timer:     .res 1

.segment "CODE"

PPUCTRL   = $2000
PPUMASK   = $2001
PPUSTATUS = $2002
PPUSCROLL = $2005
PPUADDR   = $2006
PPUDATA   = $2007
NTBUF     = $0300

FT_KEYFRAME = $80
FT_REPEAT   = $40

; =============================================================================
.proc reset
    SEI
    CLD
    LDX #$FF
    TXS
    LDA #$00
    STA PPUCTRL
    STA PPUMASK
    STA $4010
    STA $4015
    LDA #$40
    STA $4017
:   BIT PPUSTATUS
    BPL :-
    LDX #$00
    LDA #$00
@c: STA $0000,X
    STA $0100,X
    STA $0200,X
    STA $0300,X
    STA $0400,X
    STA $0500,X
    STA $0600,X
    STA $0700,X
    INX
    BNE @c
:   BIT PPUSTATUS
    BPL :-

    ; MMC3 mode 1
    LDA #$47
    STA $8000
    LDA #FRAME_DATA_FIRST_BANK
    STA $8001
    LDA #$46
    STA $8000
    LDA #AUDIO_FIRST_BANK
    STA $8001
    LDA #$00
    STA $A000
    LDA #$80
    STA $A001

    ; CHR tiles
    BIT PPUSTATUS
    LDA #$00
    STA PPUADDR
    STA PPUADDR
    LDX #$00
@chr:
    LDA chr_tile_data,X
    STA PPUDATA
    INX
    BNE @chr

    ; Palette
    BIT PPUSTATUS
    LDA #$3F
    STA PPUADDR
    LDA #$00
    STA PPUADDR
    LDA #$0F
    STA PPUDATA
    STA PPUDATA
    STA PPUDATA
    LDA #$30
    STA PPUDATA

    ; Clear nametable
    BIT PPUSTATUS
    LDA #$20
    STA PPUADDR
    LDA #$00
    STA PPUADDR
    LDX #4
    LDY #0
    LDA #$00
@nt:STA PPUDATA
    INY
    BNE @nt
    DEX
    BNE @nt

    ; State
    LDA #$00
    STA data_ptr
    LDA #$A0
    STA data_ptr+1
    LDA #FRAME_DATA_FIRST_BANK
    STA frame_bank
    LDA #AUDIO_FIRST_BANK
    STA audio_bank
    LDA #$00
    STA audio_phase
    STA audio_done
    STA nmi_count
    STA upload_ready
    STA upload_chunk
    LDA #29
    STA dpcm_timer
    LDA #TOTAL_FRAMES_LO
    STA frames_lo
    LDA #TOTAL_FRAMES_HI
    STA frames_hi

    ; Start DPCM
    LDA #$46
    STA $8000
    LDA audio_bank
    STA $8001
    LDA #DPCM_RATE_REG
    STA $4010
    LDA #$7F
    STA $4011
    LDA #$00
    STA $4012
    LDA #$FF
    STA $4013
    LDA #$10
    STA $4015

    ; Enable NMI + rendering
    BIT PPUSTATUS
    LDA #$00
    STA PPUSCROLL
    STA PPUSCROLL
    LDA #$80
    STA PPUCTRL
    LDA #$0A
    STA PPUMASK
.endproc

; =============================================================================
.proc main_loop
@wait:
    LDA upload_ready
    BNE @wait

    LDA frames_lo
    ORA frames_hi
    BEQ @halt

    ; Set R7 to frame data bank and decompress
    LDA #$47
    STA $8000
    LDA frame_bank
    STA $8001
    JSR decompress_frame

    ; Restore R6 to audio bank (DPCM reads from $C000)
    LDA audio_done
    BNE @no_audio
    LDA #$46
    STA $8000
    LDA audio_bank
    STA $8001

    ; Timer-based DPCM sample advance
    DEC dpcm_timer
    BNE @no_audio
    LDA #29
    STA dpcm_timer
    LDA audio_phase
    EOR #$01
    STA audio_phase
    BNE @play_b
    ; Phase 0: next bank, sample A
    INC audio_bank
    LDA audio_bank
    CMP #AUDIO_LAST_BANK+1
    BCS @audio_end
    LDA #$46
    STA $8000
    LDA audio_bank
    STA $8001
    LDA #$00
    STA $4012
    JMP @restart
@play_b:
    LDA #$40
    STA $4012
@restart:
    LDA #$FF
    STA $4013
    LDA #$00
    STA $4015
    LDA #$10
    STA $4015
    JMP @no_audio
@audio_end:
    LDA #$01
    STA audio_done
    LDA #$00
    STA $4015
@no_audio:

    ; Trigger NMI upload
    LDA #$00
    STA upload_chunk
    LDA #$01
    STA upload_ready

    ; Decrement frames
    LDA frames_lo
    SEC
    SBC #$01
    STA frames_lo
    BCS @wait
    DEC frames_hi
    JMP @wait

@halt:
    JMP @halt
.endproc

; =============================================================================
.proc decompress_frame
    JSR read_data_byte
    CMP #FT_KEYFRAME
    BEQ keyframe
    AND #FT_REPEAT
    BNE @done
    JMP decode_delta
@done:
    RTS

keyframe:
    LDA #<NTBUF
    STA buf_ptr
    LDA #>NTBUF
    STA buf_ptr+1
    LDA #<480
    STA kf_lo
    LDA #>480
    STA kf_hi
    LDY #$00
@lp:JSR read_data_byte
    STA temp
    LSR A
    LSR A
    LSR A
    LSR A
    STA (buf_ptr),Y
    INC buf_ptr
    BNE :+
    INC buf_ptr+1
:   LDA temp
    AND #$0F
    STA (buf_ptr),Y
    INC buf_ptr
    BNE :+
    INC buf_ptr+1
:   LDA kf_lo
    SEC
    SBC #$01
    STA kf_lo
    BCS :+
    DEC kf_hi
:   LDA kf_lo
    ORA kf_hi
    BNE @lp
    RTS
.endproc

; =============================================================================
.proc decode_delta
    LDA #<NTBUF
    STA buf_ptr
    LDA #>NTBUF
    STA buf_ptr+1
@seg:
    JSR read_data_byte
    CLC
    ADC buf_ptr
    STA buf_ptr
    BCC :+
    INC buf_ptr+1
:   ; inline check_done
    LDA buf_ptr+1
    CMP #$06
    BCC @read_count
    BNE @done
    LDA buf_ptr
    CMP #$C0
    BCS @done
@read_count:
    JSR read_data_byte
    TAX
    BEQ @seg
    LDY #$00
@unpack:
    JSR read_data_byte
    STA temp
    LSR A
    LSR A
    LSR A
    LSR A
    STA (buf_ptr),Y
    INC buf_ptr
    BNE :+
    INC buf_ptr+1
:   DEX
    BEQ @seg_end
    LDA temp
    AND #$0F
    STA (buf_ptr),Y
    INC buf_ptr
    BNE :+
    INC buf_ptr+1
:   DEX
    BNE @unpack
@seg_end:
    LDA buf_ptr+1
    CMP #$06
    BCC @seg
    BNE @done
    LDA buf_ptr
    CMP #$C0
    BCC @seg
@done:
    RTS
.endproc

; =============================================================================
.proc read_data_byte
    LDY #$00
    LDA (data_ptr),Y
    PHA
    INC data_ptr
    BNE @chk
    INC data_ptr+1
@chk:
    LDA data_ptr+1
    CMP #$C0
    BNE @done
    LDA #$00
    STA data_ptr
    LDA #$A0
    STA data_ptr+1
    INC frame_bank
    LDA frame_bank
    CMP #AUDIO_FIRST_BANK
    BCS @overflow
    LDA #$47
    STA $8000
    LDA frame_bank
    STA $8001
    JMP @done
@overflow:
    LDA #$00
    STA frames_lo
    STA frames_hi
    DEC frame_bank
@done:
    PLA
    RTS
.endproc

; =============================================================================
.proc nmi_handler
    PHA
    TXA
    PHA
    TYA
    PHA

    INC nmi_count

    LDA upload_ready
    BEQ @done

    LDA upload_chunk
    BEQ @c0
    CMP #$01
    BEQ @c1
    CMP #$02
    BEQ @c2
    JSR upload_chunk_3
    JMP @post
@c0:JSR upload_chunk_0
    JMP @post
@c1:JSR upload_chunk_1
    JMP @post
@c2:JSR upload_chunk_2
@post:
    BIT PPUSTATUS
    LDA #$00
    STA PPUSCROLL
    STA PPUSCROLL
    LDA #$80
    STA PPUCTRL
    INC upload_chunk
    LDA upload_chunk
    CMP #$04
    BNE @done
    LDA #$00
    STA upload_ready
@done:
    PLA
    TAY
    PLA
    TAX
    PLA
    RTI
.endproc

.proc irq_handler
    RTI
.endproc

; =============================================================================
; Unrolled upload (generated, fits in vblank, no rendering disable needed)
; =============================================================================
.include "upload_unrolled.inc"

; =============================================================================
.segment "VECTORS"
.word nmi_handler
.word reset
.word irq_handler
