; Copyright (c) 2026 A D Webber
; SPDX-License-Identifier: Apache-2.0
;
; A boot ROM for the Atari Lynx, 512 bytes at $FE00. The original is copyrighted. This one only does what games need:
;
;   $FE00  select page A of the cartridge
;   $FE19  start again
;   $FE4A  load a part of the game from the current page to the address in $05, and jump to $0200
;   $FF80  reset
;
; A part starts with 256 minus its number of blocks. Each block has 51 bytes, the lowest first: a number b. b^3 modulo
; the number at "modulus" is 50 bytes of program, as differences from one byte to the next.
;
; It takes about 0.7 s for each block. Loading uses $07 to $AF of the zero page.
;
; If the host puts an address into "program", the ROM starts what is there, and leaves the memory alone.

SYSCTL1 = $FD87          ; 0 strobe, 1 cartridge power
IODAT   = $FD8B          ; 1 the next address bit of the cartridge
RCART0  = $FCB2

target  = $05            ; 2 bytes
sum     = $07
blocks  = $08
index   = $09
bits    = $0A
value   = $0B
factor  = $0C
b       = $10            ; three numbers of 51 bytes, the lowest first
square  = $43
result  = $76

        .org $FE00
        jmp select
        .org $FE10
return: rti

        .org $FE19
start_again:
        jmp reset

; result = result - modulus, if it is not less
reduce: ldx #50
compare:
        lda result,x
        cmp modulus,x
        bcc reduced
        bne subtract
        dex
        bpl compare
subtract:
        ldx #0
        ldy #51
        sec
sub1:   lda result,x
        sbc modulus,x
        sta result,x
        inx
        dey
        bne sub1
reduced:
        rts

        .org $FE4A
        jmp load

; result = b * the number at X, modulo the modulus
multiply:
        stx factor
        ldx #50
clear:  stz result,x
        dex
        bpl clear
        ldy #50
next_byte:
        sty index
        tya
        clc
        adc factor
        tax
        lda 0,x
        sta value
        lda #8
        sta bits
next_bit:
        ldx #0
        ldy #51
        clc
double: rol result,x
        inx
        dey
        bne double
        asl value
        bcc no_add
        ldx #0
        ldy #51
        clc
add:    lda result,x
        adc b,x
        sta result,x
        inx
        dey
        bne add
        jsr reduce
no_add: jsr reduce
        dec bits
        bne next_bit
        ldy index
        dey
        bpl next_byte
        rts

load:   stz sum
        lda RCART0
        sta blocks
next_block:
        ldx #0
read:   lda RCART0
        sta b,x
        inx
        cpx #51
        bne read
        ldx #b
        jsr multiply
        ldx #50
copy:   lda result,x
        sta square,x
        dex
        bpl copy
        ldx #square
        jsr multiply
        ldy #0
write:  lda result,y
        clc
        adc sum
        sta sum
        sta (target),y
        iny
        cpy #50
        bne write
        tya
        clc
        adc target
        sta target
        bcc same_page
        inc target+1
same_page:
        inc blocks
        bne next_block
        jmp $0200

; The page goes into the cartridge's shift register, highest bit first. A rising strobe takes a bit.
select: phx
        ldx #8
shift:  asl a
        pha
        lda #$06
        rol a
        asl a
        sta IODAT        ; $18, or $1A for a 1
        lda #3
        sta SYSCTL1
        dea
        sta SYSCTL1
        pla
        dex
        bne shift
        plx
        rts

; The line and picture timers for 60 pictures a second, and the display. Written from the last to the first, so that
; a timer has its count before it starts.
registers:
        .byte $01, $00, $09, $08, $92
settings:
        .byte $18, $9E, $1F, $68, $09

modulus:
        .byte $79, $7E, $AC, $FD, $E1, $FE, $F4, $58, $2A, $BA, $F2, $4C, $36, $89, $64, $13, $1C, $D4, $1B, $38, $63
        .byte $4D, $3C, $6E, $30, $5A, $36, $00, $26, $B0, $A3, $B6, $19, $4A, $1C, $56, $FD, $3C, $B2, $71, $D7, $95
        .byte $26, $A2, $D8, $06, $28, $94, $A3, $B5, $35

        .org $FF80
reset:  sei
        cld
        ldx #$FF
        txs
        ldx #4
preset: ldy registers,x
        lda settings,x
        sta $FD00,y
        dex
        bpl preset
        lda program+1
        beq cartridge
        jmp (program)
cartridge:
        inx
zero:   stz 0,x
        inx
        bne zero
        txa
        ldy #0
        ldx #1           ; pages 1 to $FB
page:   stx target+1
fill:   sta (target),y
        iny
        bne fill
        inx
        cpx #$FC
        bne page
        lda #0
        jsr select
        lda #2
        sta target+1
        jmp load

        .org $FFF4
program:
        .byte 0, 0
        .org $FFFA
        .byte <return, >return, <reset, >reset, <return, >return
