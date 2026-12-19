; GBS v1 adapter. The host supplies A=zero-based song and SP=$DFFF.
; No interrupt/LCD ownership: the GBS player schedules GbsPlay at VBlank rate.
INCLUDE "driver.inc"

; Keep the driver and all its absolute references above the GBS load address.
; The music occupies whole ROM banks from bank 1; the driver selects them by
; writing to $2000, which GBS players map like an MBC.
SECTION "GBS reserved addresses", ROM0[$0000]
    ds $0400, $FF

SECTION "GBS entry points", ROM0[$0400]
GbsInit::
    jp GbsInitImpl
GbsPlay::
    jp drv_main
ASSERT GbsInit == $0400
ASSERT GbsPlay == $0403
GbsInitImpl:
    push af
    call drv_init
    pop af
    ld b, BANK(MusicData)
    jp drv_sndreq

; The compiler writes the music from bank 1 on.
SECTION "GBS compiled music", ROMX[MUSIC_START], BANK[1]
MusicData::
    ds $4000, $FF
