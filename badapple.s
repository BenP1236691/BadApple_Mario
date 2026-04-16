; =============================================================================
; Bad Apple on NES - 64x60 resolution, flicker-free, DPCM audio
;
; 16 quadrant tiles for 4x detail. Delta-compressed 4-bit tile indices.
; Nametable uploaded across 4 vblanks via unrolled code.
;
; MMC3 mode 1:
;   $8000-$9FFF  Fixed second-to-last bank
;   $A000-$BFFF  R7 switchable - frame data
;   $C000-$DFFF  R6 switchable - DPCM audio
;   $E000-$FFFF  Fixed last bank - code
; =============================================================================

.include "constants.inc"

FT_KEYFRAME = $80
FT_REPEAT   = $40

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
upload_ready:   .res 1
upload_chunk:   .res 1
temp:           .res 1
change_count:   .res 1
kf_count_lo:    .res 1
kf_count_hi:    .res 1

.segment "CODE"

PPUCTRL   = $2000
PPUMASK   = $2001
PPUSTATUS = $2002
PPUSCROLL = $2005
PPUADDR   = $2006
PPUDATA   = $2007
MMC3_SEL  = $8000
MMC3_DAT  = $8001
MMC3_MIR  = $A000
MMC3_PRAM = $A001
APU_DMC_FREQ = $4010
APU_DMC_RAW  = $4011
APU_DMC_ADDR = $4012
APU_DMC_LEN  = $4013
APU_STATUS   = $4015
APU_FRMCTR   = $4017
MMC3_R6 = $46
MMC3_R7 = $47
NTBUF   = $0200
NTBUF_END_HI = $05
NTBUF_END_LO = $C0

; =============================================================================
.proc reset
    SEI
    CLD
    LDX #$40
    STX APU_FRMCTR
    LDX #$FF
    TXS
    INX
    STX PPUCTRL
    STX PPUMASK
    STX APU_DMC_FREQ
    STX APU_STATUS

:   BIT PPUSTATUS
    BPL :-

    LDA #$00
    LDX #$00
@clr:
    STA $0000,X
    STA $0100,X
    STA $0200,X
    STA $0300,X
    STA $0400,X
    STA $0500,X
    STA $0600,X
    STA $0700,X
    INX
    BNE @clr

:   BIT PPUSTATUS
    BPL :-

    ; MMC3 mode 1
    LDA #MMC3_R7
    STA MMC3_SEL
    LDA #FRAME_DATA_FIRST_BANK
    STA MMC3_DAT
    LDA #MMC3_R6
    STA MMC3_SEL
    LDA #AUDIO_FIRST_BANK
    STA MMC3_DAT
    LDA #$00
    STA MMC3_MIR
    LDA #$80
    STA MMC3_PRAM

    ; Write 16 CHR tiles (256 bytes)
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
@nt:
    STA PPUDATA
    INY
    BNE @nt
    DEX
    BNE @nt

    ; State
    LDA #<$A000
    STA data_ptr
    LDA #>$A000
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
    LDA #TOTAL_FRAMES_LO
    STA frames_lo
    LDA #TOTAL_FRAMES_HI
    STA frames_hi

    BIT PPUSTATUS
    LDA #$00
    STA PPUSCROLL
    STA PPUSCROLL
    LDA #$80
    STA PPUCTRL
    LDA #$0A
    STA PPUMASK

    ; Start DPCM
    LDA #DPCM_RATE_REG
    STA APU_DMC_FREQ
    LDA #$40
    STA APU_DMC_RAW
    LDA #$00
    STA APU_DMC_ADDR
    LDA #$FF
    STA APU_DMC_LEN
    LDA #$10
    STA APU_STATUS
    CLI
.endproc

; =============================================================================
.proc main_loop
@wait:
    LDA upload_ready
    BNE @wait

    LDA frames_lo
    ORA frames_hi
    BEQ @halt

    JSR decompress_to_buffer

    LDA #$00
    STA upload_chunk
    LDA #$01
    STA upload_ready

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
; DECOMPRESS TO BUFFER
; =============================================================================
.proc decompress_to_buffer
    JSR read_data_byte
    CMP #FT_KEYFRAME
    BEQ @keyframe
    AND #FT_REPEAT
    BNE @repeat
    JMP decode_delta

@repeat:
    RTS

@keyframe:
    LDA #<NTBUF
    STA buf_ptr
    LDA #>NTBUF
    STA buf_ptr+1
    ; 480 packed bytes to read
    LDA #<480
    STA kf_count_lo
    LDA #>480
    STA kf_count_hi
    LDY #0

@kf_loop:
    JSR read_data_byte
    STA temp

    ; High nibble
    LSR A
    LSR A
    LSR A
    LSR A
    STA (buf_ptr),Y
    INC buf_ptr
    BNE :+
    INC buf_ptr+1
:

    ; Low nibble
    LDA temp
    AND #$0F
    STA (buf_ptr),Y
    INC buf_ptr
    BNE :+
    INC buf_ptr+1
:

    ; Decrement 16-bit counter
    LDA kf_count_lo
    SEC
    SBC #1
    STA kf_count_lo
    BCS :+
    DEC kf_count_hi
:
    LDA kf_count_lo
    ORA kf_count_hi
    BNE @kf_loop
    RTS
.endproc

; =============================================================================
; DECODE DELTA
; =============================================================================
.proc decode_delta
    LDA #<NTBUF
    STA buf_ptr
    LDA #>NTBUF
    STA buf_ptr+1

@segment:
    ; Read skip, advance buf_ptr
    JSR read_data_byte
    CLC
    ADC buf_ptr
    STA buf_ptr
    BCC :+
    INC buf_ptr+1
:

    JSR check_done
    BCS @done

    ; Read change count
    JSR read_data_byte
    STA change_count
    BEQ @segment

    ; Unpack tiles
    LDY #0
@unpack:
    JSR read_data_byte
    STA temp

    ; High nibble
    LSR A
    LSR A
    LSR A
    LSR A
    STA (buf_ptr),Y
    INC buf_ptr
    BNE :+
    INC buf_ptr+1
:
    DEC change_count
    BEQ @seg_end

    ; Low nibble
    LDA temp
    AND #$0F
    STA (buf_ptr),Y
    INC buf_ptr
    BNE :+
    INC buf_ptr+1
:
    DEC change_count
    BNE @unpack

@seg_end:
    JSR check_done
    BCC @segment
@done:
    RTS
.endproc

; =============================================================================
.proc check_done
    LDA buf_ptr+1
    CMP #NTBUF_END_HI
    BCC @no
    BNE @yes
    LDA buf_ptr
    CMP #NTBUF_END_LO
    RTS
@yes:
    SEC
    RTS
@no:
    CLC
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
    PHP
    SEI
    LDA #MMC3_R7
    STA MMC3_SEL
    LDA frame_bank
    STA MMC3_DAT
    PLP
@done:
    PLA
    RTS
.endproc

; =============================================================================
; NMI HANDLER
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
@c0:
    JSR upload_chunk_0
    JMP @post
@c1:
    JSR upload_chunk_1
    JMP @post
@c2:
    JSR upload_chunk_2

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

; =============================================================================
; UPLOAD CHUNKS
; =============================================================================
.proc upload_chunk_0
    BIT PPUSTATUS
    LDA #$20
    STA PPUADDR
    LDA #$00
    STA PPUADDR
    .repeat 256, i
        LDA NTBUF+i
        STA PPUDATA
    .endrepeat
    RTS
.endproc

.proc upload_chunk_1
    BIT PPUSTATUS
    LDA #$21
    STA PPUADDR
    LDA #$00
    STA PPUADDR
    .repeat 256, i
        LDA NTBUF+256+i
        STA PPUDATA
    .endrepeat
    RTS
.endproc

.proc upload_chunk_2
    BIT PPUSTATUS
    LDA #$22
    STA PPUADDR
    LDA #$00
    STA PPUADDR
    .repeat 256, i
        LDA NTBUF+512+i
        STA PPUDATA
    .endrepeat
    RTS
.endproc

.proc upload_chunk_3
    BIT PPUSTATUS
    LDA #$23
    STA PPUADDR
    LDA #$00
    STA PPUADDR
    .repeat 192, i
        LDA NTBUF+768+i
        STA PPUDATA
    .endrepeat
    RTS
.endproc

; =============================================================================
; IRQ HANDLER - DPCM audio
; =============================================================================
.proc irq_handler
    PHA
    TXA
    PHA

    LDA APU_STATUS

    LDA audio_done
    BNE @exit

    LDA audio_phase
    EOR #$01
    STA audio_phase
    BNE @play_b

    ; Next bank, play sample A
    INC audio_bank
    LDA audio_bank
    CMP #AUDIO_LAST_BANK+1
    BCS @end

    LDA #MMC3_R6
    STA MMC3_SEL
    LDA audio_bank
    STA MMC3_DAT
    LDA #$00
    STA APU_DMC_ADDR
    LDA #$FF
    STA APU_DMC_LEN
    JMP @restart

@play_b:
    LDA #$40
    STA APU_DMC_ADDR
    LDA #$FF
    STA APU_DMC_LEN

@restart:
    LDA #$00
    STA APU_STATUS
    LDA #$10
    STA APU_STATUS
    JMP @exit

@end:
    LDA #$01
    STA audio_done
    LDA #$00
    STA APU_STATUS

@exit:
    PLA
    TAX
    PLA
    RTI
.endproc

; =============================================================================
.segment "VECTORS"
.word nmi_handler
.word reset
.word irq_handler
