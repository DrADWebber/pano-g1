; Copyright (c) 2026 A D Webber
; SPDX-License-Identifier: Apache-2.0
;
; A cartridge for the NES, to see whether the machine works: 32 columns, of which every fourth has the colour of the
; keys on controller 1, and a sprite.

CTRL    = $2000
MASK    = $2001
STATUS  = $2002
SCROLL  = $2005
ADDRESS = $2006
DATA    = $2007
SOUND   = $4000
COPY    = $4014
PAD     = $4016
sprites = $0200
keys    = $10

; The start of a .nes file: 16 KB of program and RAM for the patterns
        .org $BFF0
        .byte $4E, $45, $53, $1A, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0

start:  sei
        cld
        ldx #$FF
        txs
        inx
        stx CTRL
        stx MASK
        bit STATUS
wait1:  bit STATUS       ; the picture unit takes two pictures to get ready
        bpl wait1
wait2:  bit STATUS
        bpl wait2

        lda #1           ; 440 Hz: 1,789,773 / 16 / 254
        sta SOUND+$15
        lda #$BF
        sta SOUND
        lda #$08
        sta SOUND+1
        lda #253
        sta SOUND+2
        lda #0
        sta SOUND+3

        lda #0           ; four characters, each with one of the four colours
        sta ADDRESS
        sta ADDRESS
        ldx #0
dots:   lda patterns,x
        ldy #8
plane:  sta DATA
        dey
        bne plane
        inx
        cpx #8
        bne dots

        lda #$20         ; 30 rows with 0, 1, 2, 3, 0, 1 and so on
        sta ADDRESS
        lda #0
        sta ADDRESS
        ldy #30
row:    ldx #0
cell:   txa
        and #3
        sta DATA
        inx
        cpx #32
        bne cell
        dey
        bne row
        ldx #0           ; and the next set of colours after every 4 columns
sets:   txa
        and #3
        tay
        lda set,y
        sta DATA
        inx
        cpx #64
        bne sets

        lda #$3F
        sta ADDRESS
        lda #0
        sta ADDRESS
        ldx #0
paint:  lda colours,x
        sta DATA
        inx
        cpx #20
        bne paint

        lda #$FF         ; no sprites but one
        ldx #0
hide:   sta sprites,x
        inx
        bne hide
        ldx #3
one:    lda sprite,x
        sta sprites,x
        dex
        bpl one

picture:
        bit STATUS       ; after every picture:
        bpl picture
        lda #0
        sta $2003
        lda #>sprites
        sta COPY
        lda #1           ; the keys, A first
        sta PAD
        lsr
        sta PAD
        ldx #8
key:    lda PAD
        lsr
        rol keys
        dex
        bne key
        lda #$3F         ; become the colour behind everything
        sta ADDRESS
        lda #0
        sta ADDRESS
        lda keys
        sta DATA
        lda #0
        sta ADDRESS
        sta ADDRESS
        sta SCROLL
        sta SCROLL
        sta CTRL
        lda #$1E
        sta MASK
        jmp picture

nothing:
        rti

patterns:
        .byte 0, 0, $FF, 0, 0, $FF, $FF, $FF
set:    .byte 0, $55, $AA, $FF
colours:
        .byte 0, $11, $12, $13, 0, $14, $15, $16, 0, $17, $18, $19, 0, $1A, $1B, $1C, 0, $20, $20, $20
sprite: .byte 100, 3, 0, 100

        .org $FFFA
        .byte <nothing, >nothing, <start, >start, <nothing, >nothing
