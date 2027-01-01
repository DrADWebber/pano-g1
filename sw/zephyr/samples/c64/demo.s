; Copyright (c) 2026 A D Webber
; SPDX-License-Identifier: Apache-2.0
;
; A cartridge for the Commodore 64 that needs none of its ROMs, to see whether the machine works: 40 columns of colour
; and a sprite. The border shows joystick 2, and the first column whether the space bar is down.

screen  = $0400
font    = $0800
sprite  = $0A00
colour  = $D800
VIC     = $D000
SID     = $D400
PORT_A  = $DC00
PORT_B  = $DC01

; The start of a .crt file, for a cartridge that takes the place of the KERNAL ("Ultimax"), and its only chip
        .org $DFB0
        .byte $43, $36, $34, $20, $43, $41, $52, $54, $52, $49, $44, $47, $45, $20, $20, $20
        .byte 0, 0, 0, $40, 1, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0
        .byte 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
        .byte 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
        .byte $43, $48, $49, $50, 0, 0, $20, $10, 0, 0, 0, 0, $E0, 0, $20, 0

start:  sei
        cld
        ldx #$FF
        txs
        lda #<7493       ; 440 Hz: 7493 * 985,248 / 2^24
        sta SID
        lda #>7493
        sta SID+1
        lda #$F0         ; loud until the end
        sta SID+6
        lda #$0F
        sta SID+$18
        lda #$11         ; a triangle
        sta SID+4
        ldx #0
        stx VIC+$11      ; no picture yet
fill:   lda #0           ; character 0 everywhere
        sta screen,x
        sta screen+$100,x
        sta screen+$200,x
        sta screen+$300,x
        dex
        bne fill
        ldx #7
chars:  lda #$FF         ; character 0 is full, and character 1 empty
        sta font,x
        lda #0
        sta font+8,x
        dex
        bpl chars
        ldx #63
dots:   lda #$FF
        sta sprite,x
        dex
        bpl dots

        lda #<colour     ; each column has its number as colour
        sta $10
        sta $12
        lda #>colour
        sta $11
        lda #>screen
        sta $13
        ldx #25
row:    ldy #39
cell:   tya
        sta ($10),y
        dey
        bpl cell
        iny
        lda #1           ; the first one shows the background
        sta ($12),y
        lda $10
        clc
        adc #40
        sta $10
        sta $12
        bcc same_page
        inc $11
        inc $13
same_page:
        dex
        bne row

        lda #$28         ; sprite 0: white, at 100, 100
        sta screen+$3F8
        lda #100
        sta VIC
        sta VIC+1
        lda #1
        sta VIC+$27
        sta VIC+$15
        lda #$12         ; screen and font
        sta VIC+$18
        lda #$08
        sta VIC+$16
        lda #3           ; the video chip sees the first 16 KB
        sta $DD02
        sta $DD00
        lda #$1B
        sta VIC+$11

keys:   lda #0           ; the joystick pulls at port A
        sta $DC02
        sta $DC03
        lda PORT_A
        eor #$FF
        sta VIC+$20
        lda #$FF         ; the space bar is in column 7, row 4
        sta $DC02
        lda #$7F
        sta PORT_A
        lda PORT_B
        and #$10
        beq pressed
        lda #0
        sta VIC+$21
        jmp keys
pressed:
        lda #7
        sta VIC+$21
        jmp keys

nothing:
        rti

        .org $FFFA
        .byte <nothing, >nothing, <start, >start, <nothing, >nothing
