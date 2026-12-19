INCLUDE "driver.inc"
SECTION "VBlank vector", ROM0[$0040]
    reti
SECTION "Cartridge header", ROM0[$0100]
    nop
    jp Start
    ds $0150 - @, 0
SECTION "Player state", WRAM0
wFrameCounter:: ds 2
; Debug mailbox: $FF means no request; 0..254 selects a song next frame.
wRequestedSong:: ds 1
wStopRequest:: ds 1
SECTION "Demo player", ROM0[$0150]
Start:
    di
    ld sp, $DFFF
    xor a
    ldh [rIE], a
    ldh [rIF], a
    ldh [rBGP], a
    ld [wFrameCounter], a
    ld [wFrameCounter + 1], a
    ld [wStopRequest], a
    ld a, $FF
    ld [wRequestedSong], a
    call drv_init
    ld b, BANK(MusicData)
    xor a
    call drv_sndreq
    xor a
    ldh [rIF], a
    ld a, 1
    ldh [rIE], a
    ei
.loop:
    halt
    nop
    ld a, [wStopRequest]
    and a
    jr z, .request
    xor a
    ld [wStopRequest], a
    call drv_stop
.request:
    ld a, [wRequestedSong]
    cp $FF
    jr z, DriverFrameBegin
    push af
    ld a, $FF
    ld [wRequestedSong], a
    ld b, BANK(MusicData)
    pop af
    call drv_sndreq
DriverFrameBegin::
    call drv_main
DriverFrameEnd::
    ld hl, wFrameCounter
    inc [hl]
    jr nz, .counted
    inc hl
    inc [hl]
.counted:
    jp Start.loop
IF DEF(COMPILED_MUSIC)
SECTION "Compiled music", ROMX[MUSIC_START], BANK[1]
MusicData::
    ds $4000, $FF
ELIF DEF(TEST_ROM)
INCLUDE "fixtures.asm"
ELSE
INCLUDE "demo.asm"
ENDC
