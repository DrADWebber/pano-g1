; Copyright (c) 2026 A D Webber
; SPDX-License-Identifier: Apache-2.0
;
; A program for the Atari Lynx, to see whether the machine works: 16 bars of colour. While a key is held down, the
; first bar shows it: button A is bit 0 of its green.

PEN     = $FDA0          ; green, and 16 bytes further blue and red
VIDEO   = $FD94
SOUND   = $FD20
JOYSTICK = $FCB0
screen  = $2000
line    = $10            ; 2 bytes

        .org $01F6
        .byte $80, $08, >start, <start, >end-start+10, <end-start+10, $42, $53, $39, $33
start:  lda #1           ; a wave of 2 steps, each of 142 x 8 us: 440 Hz
        sta SOUND+1
        lda #141
        sta SOUND+4
        lda #$1B
        sta SOUND+5
        lda #$7F
        sta SOUND
        lda #<screen
        sta line
        sta VIDEO
        lda #>screen
        sta line+1
        sta VIDEO+1
        ldx #15
pens:   txa
        sta PEN,x        ; bar n has green n, red 15 - n and blue 5
        eor #$0F
        ora #$50
        sta PEN+16,x
        dex
        bpl pens
        ldx #102
row:    ldy #79
        lda #$FF         ; from right to left, 5 bytes of each colour
bar:    sta (line),y
        dey
        sta (line),y
        dey
        sta (line),y
        dey
        sta (line),y
        dey
        sta (line),y
        dey
        sec
        sbc #$11
        bcs bar
        lda line
        clc
        adc #80
        sta line
        bcc same_page
        inc line+1
same_page:
        dex
        bne row
keys:   lda JOYSTICK
        sta PEN
        bra keys
end:
