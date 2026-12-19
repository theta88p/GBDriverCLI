; Environment smoke test: a sustained A4 on pulse channel 2.
; The white screen is intentional. This is a standalone DMG ROM.

DEF rIF   EQU $FF0F
DEF rNR21 EQU $FF16
DEF rNR22 EQU $FF17
DEF rNR23 EQU $FF18
DEF rNR24 EQU $FF19
DEF rNR50 EQU $FF24
DEF rNR51 EQU $FF25
DEF rNR52 EQU $FF26
DEF rBGP  EQU $FF47
DEF rIE   EQU $FFFF

SECTION "VBlank vector", ROM0[$0040]
    reti

SECTION "Cartridge header", ROM0[$0100]
    nop
    jp Start
    ds $0150 - @, 0

SECTION "Smoke test", ROM0[$0150]
Start:
    di
    ld sp, $DFFF
    xor a
    ldh [rIE], a
    ldh [rIF], a
    ldh [rBGP], a
    ldh [rNR52], a

    ld a, $80
    ldh [rNR52], a         ; Enable the APU.
    ld a, $77
    ldh [rNR50], a         ; Left/right master volume.
    ld a, $22
    ldh [rNR51], a         ; Channel 2 to both outputs.
    ld a, $80
    ldh [rNR21], a         ; 50% pulse duty.
    ld a, $F0
    ldh [rNR22], a         ; Constant channel volume.
    ld a, $D6
    ldh [rNR23], a
    ld a, $86
    ldh [rNR24], a         ; Trigger, period 1750 (~440 Hz).

    xor a
    ldh [rIF], a
    ld a, $01
    ldh [rIE], a
    ei
.idle:
    halt
    nop
    jr .idle
