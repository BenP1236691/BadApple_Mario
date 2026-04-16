; =============================================================================
; Bad Apple Player for combined SMB ROM - FLICKER FREE
; R7 = bank 3 (this code at $A000) - NEVER changes
; R6 = frame data / audio at $C000 - time-shared
; NMI calls here safely since R7 is stable
; =============================================================================

BA_mode          = $EB
BA_data_ptr_lo   = $00
BA_data_ptr_hi   = $01
BA_buf_ptr_lo    = $02
BA_buf_ptr_hi    = $03
BA_frame_bank    = $04
BA_audio_bank    = $05
BA_audio_phase   = $06
BA_audio_done    = $07
BA_nmi_count     = $08
BA_frames_lo     = $09
BA_frames_hi     = $0a
BA_temp          = $0b
BA_change_count  = $0c
BA_kf_lo         = $0d
BA_kf_hi         = $0e
BA_upload_ready  = $10
BA_upload_chunk  = $11
BA_dpcm_timer    = $12
MMC3_R6          = $46

.include "ba_constants.asm"

NTBUF = $0300
FT_KEYFRAME = $80
FT_REPEAT   = $40

.base $A000

; =============================================================================
BA_Init:
-   BIT $2002
    BPL -
-   BIT $2002
    BPL -
    LDA #$00
    LDX #$00
-   STA $0000,x
    STA $0100,x
    STA $0200,x
    STA $0300,x
    STA $0400,x
    STA $0500,x
    STA $0600,x
    STA $0700,x
    INX
    BNE -
    BIT $2002
    LDA #$00
    STA $2006
    STA $2006
    LDX #$00
-   LDA BA_ChrTiles,x
    STA $2007
    INX
    BNE -
    BIT $2002
    LDA #$3F
    STA $2006
    LDA #$00
    STA $2006
    LDA #$0F
    STA $2007
    STA $2007
    STA $2007
    LDA #$30
    STA $2007
    BIT $2002
    LDA #$20
    STA $2006
    LDA #$00
    STA $2006
    LDX #$04
    LDY #$00
    LDA #$00
-   STA $2007
    INY
    BNE -
    DEX
    BNE -
    LDA #$00
    STA BA_data_ptr_lo
    LDA #$C0
    STA BA_data_ptr_hi
    LDA #BA_FRAME_FIRST_BANK
    STA BA_frame_bank
    LDA #BA_AUDIO_FIRST_BANK
    STA BA_audio_bank
    LDA #$00
    STA BA_audio_phase
    STA BA_audio_done
    STA BA_nmi_count
    STA BA_upload_ready
    STA BA_upload_chunk
    LDA #29
    STA BA_dpcm_timer
    LDA #BA_TOTAL_FRAMES_LO
    STA BA_frames_lo
    LDA #BA_TOTAL_FRAMES_HI
    STA BA_frames_hi
    LDA #$BA
    STA BA_mode
    ; Start DPCM
    LDA #MMC3_R6
    STA $8000
    LDA BA_audio_bank
    STA $8001
    LDA #BA_DPCM_RATE_REG
    STA $4010
    LDA #$7F
    STA $4011
    LDA #$00
    STA $4012
    LDA #$FF
    STA $4013
    LDA #$10
    STA $4015
    ; Enable
    BIT $2002
    LDA #$00
    STA $2005
    STA $2005
    LDA #$80
    STA $2000
    LDA #$0A
    STA $2001

; =============================================================================
BA_MainLoop:
-   LDA BA_upload_ready
    BNE -
    LDA BA_frames_lo
    ORA BA_frames_hi
    BNE BA_HasFrames
    JMP BA_Halt
BA_HasFrames:
    ; Frame data via R6 at $C000 (R7 stays on bank 3 = this code!)
    LDA #MMC3_R6
    STA $8000
    LDA BA_frame_bank
    STA $8001
    JSR BA_Decompress
    ; Restore R6 to audio
    LDA BA_audio_done
    BNE BA_NoAudio
    LDA #MMC3_R6
    STA $8000
    LDA BA_audio_bank
    STA $8001
    DEC BA_dpcm_timer
    BNE BA_NoAudio
    LDA #29
    STA BA_dpcm_timer
    LDA BA_audio_phase
    EOR #$01
    STA BA_audio_phase
    BNE BA_PlayB
    INC BA_audio_bank
    LDA BA_audio_bank
    CMP #BA_AUDIO_LAST_BANK+1
    BCS BA_AudioEnd
    LDA #MMC3_R6
    STA $8000
    LDA BA_audio_bank
    STA $8001
    LDA #$00
    STA $4012
    JMP BA_AudioRestart
BA_PlayB:
    LDA #$40
    STA $4012
BA_AudioRestart:
    LDA #$FF
    STA $4013
    LDA #$00
    STA $4015
    LDA #$10
    STA $4015
    JMP BA_NoAudio
BA_AudioEnd:
    LDA #$01
    STA BA_audio_done
    LDA #$00
    STA $4015
BA_NoAudio:
    LDA #$00
    STA BA_upload_chunk
    LDA #$01
    STA BA_upload_ready
    LDA BA_frames_lo
    SEC
    SBC #$01
    STA BA_frames_lo
    BCS +
    DEC BA_frames_hi
+   JMP BA_MainLoop

; =============================================================================
; After Bad Apple finishes: reset back to SMB via JMP to Start ($8000)
; Start is in bank 0 which gets mapped via the MMC3 init inside Start itself.
; =============================================================================
BA_Halt:
    SEI
    LDA #$00
    STA BA_mode               ; exit BA mode
    STA $2000                 ; disable NMI
    STA $2001                 ; disable rendering
    STA $4015                 ; silence
    ; Bank 127 is always at $E000. Start ($8000) is in bank 0.
    ; We need R6=0 in mode 0 for $8000 to have SMB code.
    ; But Start itself sets up the banks. However, Start is AT $8000
    ; and we need bank 0 mapped there to execute it.
    ; Set mode 0, R6=bank0 so $8000 = SMB Start
    LDA #$06                  ; R6, mode 0
    STA $8000
    LDA #$00
    STA $8001
    ; Now $8000 has SMB Start. Jump there for full clean reset.
    JMP $8000                 ; Start

; =============================================================================
; NMI HANDLER - called from $E000 bank. Safe because R7=bank3 always.
; Uploads one chunk per vblank using unrolled code. Fits in vblank = no flash.
; =============================================================================
BA_NMI_Handler:
    INC BA_nmi_count
    LDA BA_upload_ready
    BNE BA_NMI_Do
    RTS
BA_NMI_Do:
    LDA BA_upload_chunk
    BEQ BA_DC0
    CMP #$01
    BEQ BA_DC1
    CMP #$02
    BEQ BA_DC2
    JSR BA_Up3
    JMP BA_NMI_Post
BA_DC0:
    JSR BA_Up0
    JMP BA_NMI_Post
BA_DC1:
    JSR BA_Up1
    JMP BA_NMI_Post
BA_DC2:
    JSR BA_Up2
BA_NMI_Post:
    BIT $2002
    LDA #$00
    STA $2005
    STA $2005
    LDA #$80
    STA $2000
    INC BA_upload_chunk
    LDA BA_upload_chunk
    CMP #$04
    BNE BA_NMI_Ret
    LDA #$00
    STA BA_upload_ready
BA_NMI_Ret:
    RTS

; =============================================================================
; DECOMPRESS
; =============================================================================
BA_Decompress:
    JSR BA_ReadByte
    CMP #FT_KEYFRAME
    BEQ BA_Keyframe
    AND #FT_REPEAT
    BNE BA_RepeatRTS
    JMP BA_Delta
BA_RepeatRTS:
    RTS
BA_Keyframe:
    LDA #<NTBUF
    STA BA_buf_ptr_lo
    LDA #>NTBUF
    STA BA_buf_ptr_hi
    LDA #<480
    STA BA_kf_lo
    LDA #>480
    STA BA_kf_hi
    LDY #$00
BA_KF_Loop:
    JSR BA_ReadByte
    STA BA_temp
    LSR
    LSR
    LSR
    LSR
    STA (BA_buf_ptr_lo),y
    INC BA_buf_ptr_lo
    BNE +
    INC BA_buf_ptr_hi
+   LDA BA_temp
    AND #$0F
    STA (BA_buf_ptr_lo),y
    INC BA_buf_ptr_lo
    BNE +
    INC BA_buf_ptr_hi
+   LDA BA_kf_lo
    SEC
    SBC #$01
    STA BA_kf_lo
    BCS +
    DEC BA_kf_hi
+   LDA BA_kf_lo
    ORA BA_kf_hi
    BNE BA_KF_Loop
    RTS

BA_Delta:
    LDA #<NTBUF
    STA BA_buf_ptr_lo
    LDA #>NTBUF
    STA BA_buf_ptr_hi
BA_Seg:
    JSR BA_ReadByte
    CLC
    ADC BA_buf_ptr_lo
    STA BA_buf_ptr_lo
    BCC +
    INC BA_buf_ptr_hi
+   LDA BA_buf_ptr_hi
    CMP #$06
    BCC BA_RdCnt
    BNE BA_DDone
    LDA BA_buf_ptr_lo
    CMP #$C0
    BCS BA_DDone
BA_RdCnt:
    JSR BA_ReadByte
    STA BA_change_count
    BEQ BA_Seg
    LDY #$00
BA_Unpack:
    JSR BA_ReadByte
    STA BA_temp
    LSR
    LSR
    LSR
    LSR
    STA (BA_buf_ptr_lo),y
    INC BA_buf_ptr_lo
    BNE +
    INC BA_buf_ptr_hi
+   DEC BA_change_count
    BEQ BA_SEnd
    LDA BA_temp
    AND #$0F
    STA (BA_buf_ptr_lo),y
    INC BA_buf_ptr_lo
    BNE +
    INC BA_buf_ptr_hi
+   DEC BA_change_count
    BNE BA_Unpack
BA_SEnd:
    LDA BA_buf_ptr_hi
    CMP #$06
    BCC BA_Seg
    BNE BA_DDone
    LDA BA_buf_ptr_lo
    CMP #$C0
    BCC BA_Seg
BA_DDone:
    RTS

BA_ReadByte:
    LDY #$00
    LDA (BA_data_ptr_lo),y
    PHA
    INC BA_data_ptr_lo
    BNE BA_RBChk
    INC BA_data_ptr_hi
BA_RBChk:
    LDA BA_data_ptr_hi
    CMP #$E0
    BNE BA_RBDone
    LDA #$00
    STA BA_data_ptr_lo
    LDA #$C0
    STA BA_data_ptr_hi
    INC BA_frame_bank
    LDA BA_frame_bank
    CMP #BA_AUDIO_FIRST_BANK
    BCS BA_RBOver
    LDA #MMC3_R6
    STA $8000
    LDA BA_frame_bank
    STA $8001
    JMP BA_RBDone
BA_RBOver:
    LDA #$00
    STA BA_frames_lo
    STA BA_frames_hi
    DEC BA_frame_bank
BA_RBDone:
    PLA
    RTS

; =============================================================================
BA_ChrTiles:
    .db $00,$00,$00,$00,$00,$00,$00,$00, $00,$00,$00,$00,$00,$00,$00,$00
    .db $00,$00,$00,$00,$0F,$0F,$0F,$0F, $00,$00,$00,$00,$0F,$0F,$0F,$0F
    .db $00,$00,$00,$00,$F0,$F0,$F0,$F0, $00,$00,$00,$00,$F0,$F0,$F0,$F0
    .db $00,$00,$00,$00,$FF,$FF,$FF,$FF, $00,$00,$00,$00,$FF,$FF,$FF,$FF
    .db $0F,$0F,$0F,$0F,$00,$00,$00,$00, $0F,$0F,$0F,$0F,$00,$00,$00,$00
    .db $0F,$0F,$0F,$0F,$0F,$0F,$0F,$0F, $0F,$0F,$0F,$0F,$0F,$0F,$0F,$0F
    .db $0F,$0F,$0F,$0F,$F0,$F0,$F0,$F0, $0F,$0F,$0F,$0F,$F0,$F0,$F0,$F0
    .db $0F,$0F,$0F,$0F,$FF,$FF,$FF,$FF, $0F,$0F,$0F,$0F,$FF,$FF,$FF,$FF
    .db $F0,$F0,$F0,$F0,$00,$00,$00,$00, $F0,$F0,$F0,$F0,$00,$00,$00,$00
    .db $F0,$F0,$F0,$F0,$0F,$0F,$0F,$0F, $F0,$F0,$F0,$F0,$0F,$0F,$0F,$0F
    .db $F0,$F0,$F0,$F0,$F0,$F0,$F0,$F0, $F0,$F0,$F0,$F0,$F0,$F0,$F0,$F0
    .db $F0,$F0,$F0,$F0,$FF,$FF,$FF,$FF, $F0,$F0,$F0,$F0,$FF,$FF,$FF,$FF
    .db $FF,$FF,$FF,$FF,$00,$00,$00,$00, $FF,$FF,$FF,$FF,$00,$00,$00,$00
    .db $FF,$FF,$FF,$FF,$0F,$0F,$0F,$0F, $FF,$FF,$FF,$FF,$0F,$0F,$0F,$0F
    .db $FF,$FF,$FF,$FF,$F0,$F0,$F0,$F0, $FF,$FF,$FF,$FF,$F0,$F0,$F0,$F0
    .db $FF,$FF,$FF,$FF,$FF,$FF,$FF,$FF, $FF,$FF,$FF,$FF,$FF,$FF,$FF,$FF

; =============================================================================
; Unrolled upload chunks (generated by build script)
; =============================================================================
.include "ba_upload.asm"
