; GBDriverCLI DSP: playback ROM with a live channel display.
; Ported from FamiDriverCLI's FCDSP. The graphics and font come from bg.chr.
; The background is drawn once: volume bars are drawn full and partly covered
; by background-coloured sprites, key markers are sprites. Each text field keeps
; its tiles in WRAM; a changed field sets a dirty bit and is copied to its fixed
; VRAM address at the start of the next VBlank. The wave graph is four tiles
; redrawn in WRAM when the wave changes. The remaining CPU time is the count of
; the loop that waits for VBlank; the CPU meter row is shown only when the
; compiler sets DspMeter (gbdrvc --meter).
; On a Game Boy Color, with the header's CGB flag ($143 bit 7) set, the same
; screen gets colour: white text on a navy frame (title, time, meter, help)
; and a teal panel, keyboards and the noise ruler on white, red markers.
; The attribute map in VRAM bank 1 is set once; nothing changes per frame.
INCLUDE "driver.inc"
INCLUDE "dsp_assets.inc"
SETCHARMAP dsp              ; text literals are font tile numbers

DEF rP1 EQU $FF00
DEF rLCDC EQU $FF40
DEF rSCY EQU $FF42
DEF rSCX EQU $FF43
DEF rLY EQU $FF44
DEF rDMA EQU $FF46
DEF rOBP0 EQU $FF48
DEF rOBP1 EQU $FF49
DEF rVBK EQU $FF4F
DEF rBCPS EQU $FF68
DEF rBCPD EQU $FF69
DEF rOCPS EQU $FF6A
DEF rOCPD EQU $FF6B
; CGB BG palettes (CgbBgPalettes).
DEF PAL_FRAME EQU 0         ; navy: title, info, meter and help rows
DEF PAL_PANEL EQU 1         ; teal: master and channel rows
DEF PAL_KEYS EQU 2          ; white: keyboards
DEF PAL_GRAPH EQU 3         ; teal with a light blue wave graph
DEF PAL_RULER EQU 4         ; white: the noise ruler, its bottom line too

DEF TEXT_WIDTH EQU 20
DEF DUTY_COL EQU 6          ; pulse duty
DEF WAVE_COL EQU 4          ; wave graph
DEF NOTE_COL EQU 9          ; note name, noise register
DEF PAN_COL EQU 13
DEF VOL_COL EQU 16
DEF ROW_MASTER EQU 3
DEF MASTER_L_LABEL EQU 7
DEF MASTER_L_COL EQU 9
DEF MASTER_R_LABEL EQU 14
DEF MASTER_R_COL EQU 16
DEF CH_ROW_SQ1 EQU 5
DEF CH_ROW_STEP EQU 3       ; text row, keyboard (its bottom edge is the separator), blank
DEF NOISE_ROW EQU CH_ROW_SQ1 + 3 * CH_ROW_STEP + 1
DEF RULER_COL EQU 2
DEF RULER_TILES EQU 16
DEF ROW_INFO EQU 1           ; song number and play time
DEF SONG_COL EQU 0
DEF TIME_COL EQU 12
DEF ROW_CPU EQU 16
DEF CUR_COL EQU 2
DEF MIN_COL EQU 9
DEF DROP_COL EQU 17
DEF ROW_HELP EQU 17
DEF NO_VALUE EQU $FE        ; never equal to a cached field
DEF WAVE_GRAPH_VRAM EQU $8000 + DSP_TILE_WAVE_GRAPH * 16
DEF WAVE_GRAPH_LAST_LY EQU 147 ; later starts leave the graph for the next VBlank
DEF WAVE_GRAPH_SIZE EQU 32  ; low-plane bytes of the four graph tiles
ASSERT LOW(WAVE_GRAPH_VRAM) + 2 * WAVE_GRAPH_SIZE <= 256

; Graph of the wave recorded by wave_data as number \1: for each of the four
; tiles, eight rows from the top. A column of sample n is (n + 1) / 2 pixels
; high from the bottom, so 0 is empty and 15 fills all eight rows.
MACRO wave_graph
    FOR GT, 4
        FOR GY, 8
            DEF GROW = 0
            FOR GX, 8
                DEF GS = GT * 8 + GX
                DEF GI = GS / 2
                DEF GN = WAVE_\1_{d:GI}
                IF GS % 2 == 0
                    DEF GN = GN >> 4
                ENDC
                IF ((GN & 15) + 1) / 2 >= 8 - GY
                    DEF GROW |= $80 >> GX
                ENDC
            ENDR
            db GROW
        ENDR
    ENDR
ENDM

; Shadow OAM: 4 key markers, a spare slot, then 4 hide sprites per device.
DEF OAM_MARK EQU 0
DEF OAM_HIDE EQU 5 * 4
DEF VOL_X EQU VOL_COL * 8 + 8   ; OAM X of the first volume bar tile

; Channel text row of device \1 and its BG map address of column \2.
MACRO ch_map
    DEF CH_MAP = $9800 + (CH_ROW_SQ1 + CH_ROW_STEP * (\1)) * 32 + (\2)
ENDM

SECTION "VBlank vector", ROM0[$0040]
    jp VBlankHandler

SECTION "Cartridge header", ROM0[$0100]
    nop
    jp Start
    ds $0150 - @, 0

SECTION "Player state", WRAM0
wFrameCounter:: ds 2
; Debug mailbox: $FF means no request; 0..254 selects a song next frame.
wRequestedSong:: ds 1
wStopRequest:: ds 1

SECTION "DSP OAM", WRAM0, ALIGN[8]
wShadowOAM: ds 160

SECTION "DSP state", WRAM0
; Text cells as tile numbers, copied to VRAM when dirty.
wNoteText:: ds 4 * 3        ; noise: NR43
wToneText:: ds 4 * 3        ; duty tiles; unused for the wave and the noise
wPanText:: ds 4 * 2
wCpuText:: ds 4             ; idle count of the last frame, written every frame
wMinText:: ds 4
wDropText:: ds 2
wSongText:: ds 7            ; "001/003"
wTimeText:: ds 8            ; "MM:SS:FF"; the colons are drawn once
wMasterText:: ds 8          ; left and right master volume bars
wDirty: ds 1                ; bit dev: note, bit 4 + dev: tone or wave graph, 7: master
wDirty2: ds 1               ; bit dev: pan, 4: song, 5: drops, 6: minimum
wTimeDirty: ds 1            ; bit 0: frames, 1: seconds, 2: minutes
; Last displayed values.
wPeriodCache: ds 4 * 2      ; high byte $FF: recompute at the next key-on
wVolCache: ds 4
wToneCache: ds 4
wPanCache: ds 4
wMasterCache: ds 1          ; NR50 & $77 of the shown bars
wDspSong:: ds 1
wPadHeld: ds 1
wIdle:: ds 2                ; idle loop count of the last frame
wMinIdle:: ds 2             ; smallest idle count since the song started
wMinSkip: ds 1              ; frames to leave out after a song start
wDrops:: ds 1
wWaveGraphSrc:: ds 2        ; ROM graph of the wave channel's wave
; Play time of the song: 16-bit fraction of a second, then BCD frames,
; seconds and minutes. Runs while the driver plays.
wTimeFrac: ds 2
wTime:: ds 3
; Hardware envelope model of SQ1, SQ2 and NOI (the wave slot is unused).
wEnvVol:: ds 4              ; current hardware volume
wEnvCount: ds 4             ; 64 Hz ticks to the next step, 0: stopped
wEnvFrac: ds 1              ; fraction of the 64 Hz ticks per frame
wEnvTicks: ds 1             ; ticks in this frame: 1 or 2
DEF ENV_STATE_SIZE EQU 4 + 4 + 1 + 1

SECTION "DSP HRAM", HRAM
hOAMDMA: ds 10
hVBlankCount: ds 1
hLastVBlank: ds 1
hCgb: ds 1                  ; 1 on a Game Boy Color in colour mode

; The compiler patches these fields through the companion symbols.
SECTION "DSP text", ROM0
SETCHARMAP main             ; raw ASCII: CopyText converts it
DspTitleText::
IF DEF(COMPILED_MUSIC)
    ds TEXT_WIDTH, $20
ELSE
    db "   GBDRIVER DEMO    "
ENDC
DspArtistText::
    ds TEXT_WIDTH, $20
DspCopyrightText::           ; kept for the compiler; not shown
    ds TEXT_WIDTH, $20
; Wave graphs of the song's waves in wave order, WAVE_GRAPH_SIZE bytes each:
; four tiles of eight low-plane rows from the top. The compiler stores them in
; ROM0 at DspGraphSpace (VBlank copies them whatever bank is selected) and
; patches this pointer.
DspWaveGraphs::
IF DEF(COMPILED_MUSIC)
    dw BlankWaveGraph
ELSE
    dw DemoWaveGraphs
ENDC
BlankWaveGraph:
    ds WAVE_GRAPH_SIZE, 0
; 1: show the CPU meter row. The compiler sets it for --meter.
DspMeter::
IF DEF(COMPILED_MUSIC)
    db 0
ELSE
    db 1
ENDC
HelpText:
    db "<>SONG A:PLAY B:STOP"
    ASSERT @ - HelpText == TEXT_WIDTH
SETCHARMAP dsp

SECTION "DSP player", ROM0
VBlankHandler:
    push af
    ldh a, [hVBlankCount]
    inc a
    ldh [hVBlankCount], a
    pop af
    reti

Start:
    di
    ld sp, $DFFF
    xor a
    ldh [rIE], a
    ldh [rIF], a
    call DspInit
    xor a
    ld [wFrameCounter], a
    ld [wFrameCounter + 1], a
    ld [wStopRequest], a
    ld a, $FF
    ld [wRequestedSong], a
    call drv_init
    xor a
    call StartSong
    xor a
    ldh [hVBlankCount], a
    ldh [hLastVBlank], a
    ldh [rIF], a
    ld a, 1
    ldh [rIE], a
    ei
.loop:
    call WaitFrame
    call DspWrite
    call ReadInput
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
    pop af
    call StartSong
DriverFrameBegin::
    call drv_main
DriverFrameEnd::
    ld hl, wFrameCounter
    inc [hl]
    jr nz, .frameCounted
    inc hl
    inc [hl]
.frameCounted:
    call DspUpdate
    jp Start.loop

; A=song number. Restarts the play time, the drop counter and the minimum
; idle count.
StartSong:
    ld [wDspSong], a
    ; "NNN/TTT": one-based song number and the song count.
    ld hl, wSongText
    inc a
    call PutDec3
    ld [hl], '/'
    inc hl
    ld a, BANK(MusicData)
    ld [rROMB0], a
    ld a, [MusicData + 4]
    call PutDec3
    ld a, [wDspSong]
    ld b, BANK(MusicData)
    call drv_sndreq
    xor a
    ld hl, wTimeFrac
    REPT 5
        ld [hli], a
    ENDR
    call TimeText
    xor a
    ld [wDrops], a
    ld a, '0'
    ld [wDropText], a
    ld [wDropText + 1], a
    ld a, $FF
    ld [wMinIdle], a
    ld [wMinIdle + 1], a
    ; This frame and the next one still count the time of the song start.
    ld a, 2
    ld [wMinSkip], a
    ld hl, wMinText
    ld a, '-'
    REPT 4
        ld [hli], a
    ENDR
    ld hl, wDirty2
    ld a, [hl]
    or %01110000
    ld [hl], a
    ret

; Wait for the next VBlank, counting idle loops. A frame that arrives after
; its VBlank already started is a drop: no idle time and the counter goes up.
WaitFrame:
    ld de, 0
    ldh a, [hLastVBlank]
    ld b, a
    ldh a, [hVBlankCount]
    cp b
    jr nz, .late
.wait:
    inc de
    ldh a, [hVBlankCount]
    cp b
    jr z, .wait
    ldh [hLastVBlank], a
    ld a, e
    ld [wIdle], a
    ld a, d
    ld [wIdle + 1], a
    ret
.late:
    ldh [hLastVBlank], a
    xor a
    ld [wIdle], a
    ld [wIdle + 1], a
    ld hl, wDrops
    inc [hl]
    ld a, [hl]
    ld hl, wDropText
    call PutHex
    ld hl, wDirty2
    set 5, [hl]
    ret

; Right/Left: next/previous song. A or Start: restart. B: stop.
ReadInput:
    ld a, $20
    ldh [rP1], a
    ldh a, [rP1]
    ldh a, [rP1]
    cpl
    and $0F
    swap a
    ld b, a
    ld a, $10
    ldh [rP1], a
    REPT 6
        ldh a, [rP1]
    ENDR
    cpl
    and $0F
    or b
    ld b, a
    ld a, $30
    ldh [rP1], a
    ld a, [wPadHeld]
    cpl
    and b
    ld c, a
    ld a, b
    ld [wPadHeld], a
    ld a, c
    and a
    ret z
    ld a, BANK(MusicData)   ; drv_main leaves any music bank selected
    ld [rROMB0], a
    ld a, [MusicData + 4]
    ld d, a                 ; song count
    bit 4, c
    jr nz, .next
    bit 5, c
    jr nz, .previous
    ld a, c
    and %1001               ; A or Start
    jr nz, .restart
    bit 1, c
    ret z
    ld a, 1
    ld [wStopRequest], a
    ret
.next:
    ld a, [wDspSong]
    inc a
    cp d
    jr c, .request
    xor a
    jr .request
.previous:
    ld a, [wDspSong]
    and a
    jr nz, .down
    ld a, d
.down:
    dec a
    jr .request
.restart:
    ld a, [wDspSong]
.request:
    ld [wRequestedSong], a
    ret

; ---------------------------------------------------------------------------
; VBlank: sprites and the CPU count every frame, other fields only when
; dirty. Each field goes straight to its fixed BG map or tile address.
; ---------------------------------------------------------------------------
MACRO copy_cells ; source, BG map address, count (never crosses a map row)
    ld hl, \1
    ld de, \2
    REPT \3
        ld a, [hli]
        ld [de], a
        inc e
    ENDR
ENDM
MACRO dirty_copy ; register, bit, source, BG map address, count
    bit \2, \1
    jr z, .skip\@
    copy_cells \3, \4, \5
.skip\@:
ENDM

DspWrite:
    ldh a, [rLY]
    cp 144
    ret c                   ; missed the VBlank: keep the dirty bits
    cp 152
    ret nc
    call hOAMDMA
    ; The wave graph goes first, and only early in the VBlank: its 32 low-plane
    ; bytes from ROM (the high plane stays 0).
    ld a, [wDirty]
    bit 4 + DEV_WAVE, a
    jp z, .cells
    ldh a, [rLY]
    cp WAVE_GRAPH_LAST_LY + 1
    jp nc, .cells
    ld a, [wWaveGraphSrc]
    ld l, a
    ld a, [wWaveGraphSrc + 1]
    ld h, a
    ld de, WAVE_GRAPH_VRAM
    REPT WAVE_GRAPH_SIZE
        ld a, [hli]
        ld [de], a
        inc e
        inc e
    ENDR
    ld hl, wDirty
    res 4 + DEV_WAVE, [hl]
.cells:
    ld a, [DspMeter]
    and a
    jr z, .noMeter
    copy_cells wCpuText, $9800 + ROW_CPU * 32 + CUR_COL, 4
.noMeter:
    ; Play time: only the fields that changed (the frames every frame).
    ld a, [wTimeDirty]
    and a
    jr z, .timeDone
    ld c, a
    dirty_copy c, 0, wTimeText + 6, $9800 + ROW_INFO * 32 + TIME_COL + 6, 2
    dirty_copy c, 1, wTimeText + 3, $9800 + ROW_INFO * 32 + TIME_COL + 3, 2
    dirty_copy c, 2, wTimeText, $9800 + ROW_INFO * 32 + TIME_COL, 2
    xor a
    ld [wTimeDirty], a
.timeDone:
    ld a, [wDirty]
    ld c, a
    ld a, [wDirty2]
    ld b, a
    or c
    ret z
    FOR DEV, 4
        ch_map DEV, NOTE_COL
        dirty_copy c, DEV, wNoteText + DEV * 3, CH_MAP, 3
        IF DEV < DEV_WAVE
            ch_map DEV, DUTY_COL
            dirty_copy c, 4 + DEV, wToneText + DEV * 3, CH_MAP, 3
        ENDC
        ch_map DEV, PAN_COL
        dirty_copy b, DEV, wPanText + DEV * 2, CH_MAP, 2
    ENDR
    bit 7, c
    jr z, .master
    copy_cells wMasterText, $9800 + ROW_MASTER * 32 + MASTER_L_COL, 4
    copy_cells wMasterText + 4, $9800 + ROW_MASTER * 32 + MASTER_R_COL, 4
.master:
    dirty_copy b, 4, wSongText, $9800 + ROW_INFO * 32 + SONG_COL, 7
    ld a, [DspMeter]
    and a
    jr z, .cellsDone
    dirty_copy b, 6, wMinText, $9800 + ROW_CPU * 32 + MIN_COL, 4
    dirty_copy b, 5, wDropText, $9800 + ROW_CPU * 32 + DROP_COL, 2
.cellsDone:
    ld a, c
    and 1 << (4 + DEV_WAVE) ; a graph left for the next VBlank
    ld [wDirty], a
    xor a
    ld [wDirty2], a
    ret

; ---------------------------------------------------------------------------
; Per-frame update. Each channel has its own code with fixed addresses.
; ---------------------------------------------------------------------------
DspUpdate:
    ; The envelope clock is 64 Hz and a frame is 1/59.73 s: 1 + 18.3/256 ticks.
    ld a, [wEnvFrac]
    add 18
    ld [wEnvFrac], a
    ld a, 1
    adc 0
    ld [wEnvTicks], a
    call UpdateSq1
    call UpdateSq2
    call UpdateWav
    call UpdateNoi
    call UpdateMaster
    call UpdateTime
    ld a, [DspMeter]
    and a
    ret z
    ; Remaining CPU time: idle count of the last frame and its minimum, in hex.
    ld hl, wCpuText
    ld a, [wIdle + 1]
    ld d, a
    call PutHex
    ld a, [wIdle]
    ld e, a
    call PutHex
    ld a, [wMinSkip]
    and a
    jr z, .minimum
    dec a
    ld [wMinSkip], a
    ret
.minimum:
    ld hl, wMinIdle
    ld a, e
    sub [hl]
    inc hl
    ld a, d
    sbc [hl]
    ret nc                  ; not below the minimum
    ld [hl], d
    dec hl
    ld [hl], e
    ld hl, wMinText
    ld a, d
    call PutHex
    ld a, e
    call PutHex
    ld hl, wDirty2
    set 6, [hl]
    ret

; Master volume bars from NR50: left bits 6-4, right bits 2-0 (Vin ignored).
; Volume n shows n + 1 half tiles of the bar, so 7 fills all four tiles.
UpdateMaster:
    ldh a, [rNR50]
    and $77
    ld b, a
    ld a, [wMasterCache]
    cp b
    ret z
    ld a, b
    ld [wMasterCache], a
    ld hl, wMasterText
    swap a
    call MasterBar
    ld a, b
    call MasterBar
    ld hl, wDirty
    set 7, [hl]
    ret

; A & 7 = volume -> four bar tiles at HL. Keeps B.
MasterBar:
    and 7
    inc a
    ld c, a                 ; half tiles to fill
    ld d, 4
.tile:
    ld a, c
    cp 2
    ld a, DSP_TILE_VOL
    jr nc, .full
    ld a, c
    and a
    ld a, DSP_TILE_BLANK
    jr z, .store
    ld a, DSP_TILE_VOL_HALF
    ld c, 2                 ; 0 after .full: the next tiles are blank
.full:
    dec c
    dec c
.store:
    ld [hli], a
    dec d
    jr nz, .tile
    ret

; Play time: a frame is 1/59.7275 s = 1097.25 / 65536 s. While the driver
; plays, add 1097 to the fraction (1098 every fourth frame); its carry is one
; second. Frames since that second (0..59), seconds and minutes are BCD; the
; time stops at 99:59:59.
UpdateTime:
    ld a, [wPlaying]
    and a
    ret z
    ld hl, wTime + 2
    ld a, [hld]
    cp $99
    jr nz, .run
    ld a, [hld]
    cp $59
    jr nz, .run
    ld a, [hl]
    cp $59
    ret z
.run:
    ld a, [wFrameCounter]
    and 3
    cp 1                    ; carry on one frame in four
    ld hl, wTimeFrac
    ld a, [hl]
    adc LOW(1097)
    ld [hli], a
    ld a, [hl]
    adc HIGH(1097)
    ld [hli], a
    jr c, .second
    ld a, [hl]              ; frames
    add 1                   ; inc would leave the carry for daa
    daa
    ld [hl], a
    ld b, %001
    jr TimeDigits
.second:
    xor a
    ld [hli], a             ; frames
    ld a, [hl]              ; seconds
    add 1
    daa
    cp $60
    jr nc, .minute
    ld [hl], a
    ld b, %011
    jr TimeDigits
.minute:
    xor a
    ld [hli], a
    ld a, [hl]              ; minutes
    add 1
    daa
    jr nc, .storeMinute
    ld a, $59               ; stop at 99:59:59
    ld [hld], a             ; minutes, fixed below
    ld [hld], a             ; seconds
    ld [hli], a             ; frames
    inc hl
    ld a, $99
.storeMinute:
    ld [hl], a
; All of wTime -> "MM:SS:FF" digits in wTimeText.
TimeText:
    ld b, %111
; B = fields of wTime to redraw: bit 0 frames, 1 seconds, 2 minutes. Each
; field also includes the ones below it.
TimeDigits:
    ld a, [wTimeDirty]
    or b
    ld [wTimeDirty], a
    ld hl, wTimeText + 6
    ld a, [wTime]
    call PutHex
    bit 1, b
    ret z
    ld hl, wTimeText + 3
    ld a, [wTime + 1]
    call PutHex
    bit 2, b
    ret z
    ld hl, wTimeText
    ld a, [wTime + 2]
    jp PutHex

; HL = record of track A (one 256-byte page per track), C = its low byte.
TrackRecord:
    add HIGH(wTracks)
    ld h, a
    ld l, 0
    ld c, l
    ret

; A = hardware volume of pulse or noise device \1. A trigger reloads the
; volume and the period from NRx2; then each period of 64 Hz ticks moves the
; volume one step up (bit 3) or down until it reaches 15 or 0. Period 0 holds.
; Keeps C and H.
MACRO hw_volume
    ld a, [wApuShadow + SHADOW_KEYON + (\1) * SHADOW_STRIDE]
    and a
    jr z, .run\@
    xor a
    ld [wApuShadow + SHADOW_KEYON + (\1) * SHADOW_STRIDE], a
    ld a, [wApuShadow + SHADOW_VOLUME + (\1) * SHADOW_STRIDE]
    ld b, a
    and 7
    ld [wEnvCount + \1], a
    ld a, b
    swap a
    and $0F
    ld [wEnvVol + \1], a
    jr .done\@
.run\@:
    ld a, [wEnvCount + \1]
    and a
    jr z, .hold\@
    ld b, a
    ld a, [wEnvTicks]
    ld d, a
.tick\@:
    dec b
    jr nz, .next\@
    ld a, [wApuShadow + SHADOW_VOLUME + (\1) * SHADOW_STRIDE]
    ld e, a
    and 7
    ld b, a                 ; next period
    ld a, [wEnvVol + \1]
    bit 3, e
    jr z, .down\@
    cp 15
    jr z, .stop\@
    inc a
    jr .step\@
.down\@:
    and a
    jr z, .stop\@
    dec a
.step\@:
    ld [wEnvVol + \1], a
.next\@:
    dec d
    jr nz, .tick\@
    ld a, b
    jr .count\@
.stop\@:
    xor a
.count\@:
    ld [wEnvCount + \1], a
.hold\@:
    ld a, [wEnvVol + \1]
.done\@:
ENDM

; A=volume 0..15 for device \1: move its four hide sprites.
MACRO volume_bar
    ld b, a
    ld a, [wVolCache + \1]
    cp b
    jr z, .volumeDone\@
    ld a, b
    ld [wVolCache + \1], a
    add a
    add VOL_X
    ld [wShadowOAM + OAM_HIDE + (\1) * 16 + 1], a
    add 8
    ld [wShadowOAM + OAM_HIDE + (\1) * 16 + 5], a
    add 8
    ld [wShadowOAM + OAM_HIDE + (\1) * 16 + 9], a
    add 8
    ld [wShadowOAM + OAM_HIDE + (\1) * 16 + 13], a
.volumeDone\@:
ENDM

; HL=track record, C=its low byte. Pan field of device \1, then return.
MACRO pan_field
    ld a, c
    or tPan
    ld l, a
    ld a, [hl]
    and 3
    ld b, a
    ld a, [wPanCache + \1]
    cp b
    ret z
    ld a, b
    ld [wPanCache + \1], a
    ld hl, wPanText + (\1) * 2
    call PanText
    ld hl, wDirty2
    set \1, [hl]
    ret
ENDM

; Key off: hide the marker, cover the volume bar and blank the note.
MACRO key_off
    xor a
    ld [wShadowOAM + OAM_MARK + (\1) * 4], a
    ld a, $FF
    ld [wPeriodCache + (\1) * 2 + 1], a
    xor a
    volume_bar \1
    ld hl, wNoteText + (\1) * 3
    ld a, [hl]
    cp ' '
    ret z
    ld a, ' '
    ld [hli], a
    ld [hli], a
    ld [hl], a
    ld hl, wDirty
    set \1, [hl]
    ret
ENDM

; Pulse or wave channel of device \1.
MACRO tone_channel
    ld a, [wPlaying]
    and a
    jp z, .off
    ld a, [wOwners + \1]
    cp MAX_TRACK
    jp nc, .off
    call TrackRecord
IF (\1) == DEV_WAVE
    ld a, c
    or tOutVolume
    ld l, a
    ld a, [hl]
    and 3                   ; 0..3 = mute, 25%, 50%, 100% -> 0, 4, 8, 15
    add a
    add a
    cp 12
    jr nz, .waveVolume
    ld a, 15
.waveVolume:
ELSE
    hw_volume \1
ENDC
    and a
    jp z, .off              ; zero volume counts as key off, as in FCDSP
    volume_bar \1
    ; Period -> note name and key marker, only when the period changed.
    ld a, c
    or tPeriod
    ld l, a
    ld a, [hli]
    ld e, a
    ld d, [hl]
    ld a, [wPeriodCache + (\1) * 2]
    cp e
    jr nz, .note
    ld a, [wPeriodCache + (\1) * 2 + 1]
    cp d
    jr z, .tone
.note:
    ld a, e
    ld [wPeriodCache + (\1) * 2], a
    ld a, d
    ld [wPeriodCache + (\1) * 2 + 1], a
    push hl
    push bc
    call PitchNote
IF (\1) == DEV_WAVE
    dec b                   ; The wave channel sounds one octave lower.
ENDC
    ld hl, wNoteText + (\1) * 3
    call NoteAndMarker
    jr z, .sameText
    ld hl, wDirty
    set \1, [hl]
.sameText:
    ld a, 16 + (CH_ROW_SQ1 + 1 + CH_ROW_STEP * (\1)) * 8
    ld [wShadowOAM + OAM_MARK + (\1) * 4], a
    ld a, c
    ld [wShadowOAM + OAM_MARK + (\1) * 4 + 1], a
    ld a, b
    ld [wShadowOAM + OAM_MARK + (\1) * 4 + 2], a
    pop bc
    pop hl
.tone:
    ld a, c
    or tOutTone
    ld l, a
    ld a, [hl]
IF (\1) != DEV_WAVE
    and 3
ENDC
    ld b, a
    ld a, [wToneCache + \1]
    cp b
    jr z, .pan
    ld a, b
    ld [wToneCache + \1], a
    push hl
IF (\1) == DEV_WAVE
    push bc
    call WaveGraph
    pop bc
ELSE
    ld hl, wToneText + (\1) * 3
    call DutyText
ENDC
    ld hl, wDirty
    set 4 + (\1), [hl]
    pop hl
.pan:
    pan_field \1
.off:
    key_off \1
ENDM

UpdateSq1:
    tone_channel DEV_PULSE1
UpdateSq2:
    tone_channel DEV_PULSE2
UpdateWav:
    tone_channel DEV_WAVE

; Noise: NR43 in hex (bit 3 is the LFSR width), marker on the shift/ratio ruler.
UpdateNoi:
    ld a, [wPlaying]
    and a
    jp z, .off
    ld a, [wOwners + DEV_NOISE]
    cp MAX_TRACK
    jp nc, .off
    call TrackRecord
    hw_volume DEV_NOISE
    and a
    jp z, .off
    volume_bar DEV_NOISE
    ; NR43 = period low byte, with the width bit from the tone in mode 0.
    ld a, c
    or tPeriod
    ld l, a
    ld e, [hl]
    ld a, c
    or tOutNoiseMode
    ld l, a
    ld a, [hl]
    and a
    jr nz, .register
    ld a, c
    or tOutTone
    ld l, a
    ld a, [hl]
    and 1
    add a
    add a
    add a
    or e
    ld e, a
.register:
    ld a, [wPeriodCache + DEV_NOISE * 2 + 1]
    and a
    jr nz, .changed         ; $FF: shown after a key off
    ld a, [wPeriodCache + DEV_NOISE * 2]
    cp e
    jr z, .pan
.changed:
    ld a, e
    ld [wPeriodCache + DEV_NOISE * 2], a
    xor a
    ld [wPeriodCache + DEV_NOISE * 2 + 1], a
    push hl
    ld hl, wNoteText + DEV_NOISE * 3
    ld [hl], '$'
    inc hl
    ld a, e
    ld b, a
    call PutHex
    ld hl, wDirty
    set DEV_NOISE, [hl]
    ; Ruler position = 151 - (shift * 8 + ratio).
    ld a, b
    and $F0
    rrca
    ld e, a
    ld a, b
    and 7
    or e
    ld e, a
    ld a, 143 + 8
    sub e
    ld [wShadowOAM + OAM_MARK + DEV_NOISE * 4 + 1], a
    ld a, NOISE_ROW * 8 + 16
    ld [wShadowOAM + OAM_MARK + DEV_NOISE * 4], a
    pop hl
.pan:
    pan_field DEV_NOISE
.off:
    key_off DEV_NOISE

; A=duty 0..3 -> pulse shape tile, its tail and a blank at HL.
DutyText:
    ld e, DSP_TILE_DUTY_TAIL
    cp 3
    jr c, .tail
    ld e, DSP_TILE_DUTY_TAIL_75
.tail:
    add DSP_TILE_DUTY
    ld [hli], a
    ld a, e
    ld [hli], a
    ld [hl], DSP_TILE_BLANK
    ret

; A=wave number. Points the VBlank copy at the wave's graph in ROM, or at a
; blank graph when the song has no such wave. Uses DE and HL.
WaveGraph:
    ld e, a
    ld a, [wWaveCount]
    cp e
    ld hl, BlankWaveGraph
    jr z, .set
    jr c, .set
    ld l, e
    ld h, 0
    REPT 5                  ; WAVE_GRAPH_SIZE bytes per wave
        add hl, hl
    ENDR
    ld a, [DspWaveGraphs]
    ld e, a
    ld a, [DspWaveGraphs + 1]
    ld d, a
    add hl, de
.set:
    ld a, l
    ld [wWaveGraphSrc], a
    ld a, h
    ld [wWaveGraphSrc + 1], a
    ret

; A=NR51 bits for the channel (bit 1 left, bit 0 right) -> L and R tiles at HL.
PanText:
    ld b, a
    ld a, DSP_TILE_PAN_L
    bit 1, b
    jr nz, .left
    ld a, DSP_TILE_PAN_OFF
.left:
    ld [hli], a
    ld a, DSP_TILE_PAN_R
    bit 0, b
    jr nz, .right
    ld a, DSP_TILE_PAN_OFF
.right:
    ld [hl], a
    ret

; A=semitone, B=octave, HL=3 text cells. Writes "C#4" where it differs.
; Returns NZ if a cell changed, C=marker OAM X and B=marker tile.
NoteAndMarker:
    ld e, a
    ld a, b
    cp 10
    jr c, .inRange
    ld b, 9                 ; Only one digit fits; show "B 9" above that.
    ld e, 11
.inRange:
    ld a, b
    add '0'
    ld d, a
    push bc
    push de
    ld a, e
    add a
    add LOW(NoteNames)
    ld e, a
    ld d, HIGH(NoteNames)
    ld c, 0
    ld a, [de]
    cp [hl]
    jr z, .same1
    ld [hl], a
    inc c
.same1:
    inc hl
    inc e
    ld a, [de]
    cp [hl]
    jr z, .same2
    ld [hl], a
    inc c
.same2:
    inc hl
    pop de
    ld a, d
    cp [hl]
    jr z, .same3
    ld [hl], a
    inc c
.same3:
    ld a, c
    and a
    pop bc
    push af
    ; x = clamp((octave - 2) * 12 + semitone, 0, 79) * 2 + 8
    ld a, b
    sub 2
    jr c, .left
    ld c, a
    add a
    add c
    add a
    add a
    add e
    cp 80
    jr c, .x
    ld a, 79
    jr .x
.left:
    xor a
.x:
    add a
    add 8
    ld c, a
    ; Black keys use a lighter marker so it stays visible.
    ld a, e
    add LOW(BlackKeys)
    ld l, a
    ld a, HIGH(BlackKeys)
    adc 0
    ld h, a
    ld b, [hl]
    pop af
    ret

; DE=pulse period -> A=semitone (0=C), B=octave of the pulse pitch.
; The wavelength 2048 - period halves per octave: shift it into 128..255,
; count the shifts as octaves and read the semitone from one small table.
PitchNote:
    ld a, d
    and 7
    ld h, a
    xor a
    sub e
    ld l, a
    ld a, 8
    sbc h
    ld h, a                 ; HL = 2048 - period (1..2048)
    ld b, DSP_PITCH_BASE_OCTAVE
.lower:
    ld a, h
    and a
    jr z, .raise
    srl h
    rr l
    dec b
    jr .lower
.raise:
    ld a, l
.raiseLoop:
    bit 7, a
    jr nz, .lookup
    add a
    inc b
    jr .raiseLoop
.lookup:
    ld e, a
    ld d, 0
    ld hl, DspPitchNote - 128
    add hl, de
    ld a, [hl]
    cp 12
    ret c
    sub 12                  ; C of the next octave.
    inc b
    ret

; ---------------------------------------------------------------------------
; Text helpers
; ---------------------------------------------------------------------------
; A (0..255) -> three decimal digits at HL.
PutDec3:
    ld c, '0'
.hundreds:
    cp 100
    jr c, .tens
    sub 100
    inc c
    jr .hundreds
.tens:
    ld [hl], c
    inc hl
    ld c, '0'
.tensLoop:
    cp 10
    jr c, .ones
    sub 10
    inc c
    jr .tensLoop
.ones:
    ld [hl], c
    inc hl
    add '0'
    ld [hli], a
    ret

; A -> two hex digits at HL.
PutHex:
    push af
    swap a
    call PutNibble
    pop af
PutNibble:
    and $0F
    add '0'
    cp '9' + 1
    jr c, .digit
    add 'A' - '9' - 1
.digit:
    ld [hli], a
    ret

; ---------------------------------------------------------------------------
; Initialization
; ---------------------------------------------------------------------------
DspInit:
    ldh a, [rLCDC]
    add a
    jr nc, .lcdOff
.waitVBlank:
    ldh a, [rLY]
    cp 144
    jr c, .waitVBlank
    xor a
    ldh [rLCDC], a
.lcdOff:
    ; Colour only for a ROM flagged CGB enhanced (gbdrvc -c) on CGB hardware: a
    ; write to BCPD advances the auto-incrementing BCPS index; a DMG has no
    ; such registers (the boot value of A is not relied on).
    ld b, 0
    ld a, [$0143]
    add a
    jr nc, .dmg
    ld a, $80
    ldh [rBCPS], a
    ldh [rBCPD], a
    ldh a, [rBCPS]
    and $3F
    dec a
    jr nz, .dmg
    inc b
.dmg:
    ld a, b
    ldh [hCgb], a
    xor a
    ldh [rSCY], a
    ldh [rSCX], a
    ; Graphics, font and sprite tiles at $8000, then a blank wave graph.
    ld hl, DspTiles
    ld de, $8000
    ld bc, DspTilesEnd - DspTiles
    call CopyBytes
    ld hl, WAVE_GRAPH_VRAM
    ld bc, 4 * 16
    xor a
    call FillBytes
    ld a, LOW(BlankWaveGraph)
    ld [wWaveGraphSrc], a
    ld a, HIGH(BlankWaveGraph)
    ld [wWaveGraphSrc + 1], a
    ; Clear the BG map, OAM and its shadow.
    ld hl, $9800
    ld bc, $0400
    ld a, DSP_TILE_BLANK
    call FillBytes
    ld hl, $FE00
    ld bc, 160
    xor a
    call FillBytes
    ld hl, wShadowOAM
    ld bc, 160
    xor a
    call FillBytes
    ; Text cells start blank; every field is written at the first VBlank.
    ld hl, wNoteText
    ld bc, wCpuText - wNoteText
    ld a, ' '
    call FillBytes
    ld hl, CounterZero
    ld de, wCpuText
    ld bc, 4 + 4 + 2        ; CPU count, minimum, drops
    call CopyBytes
    ld a, $7F               ; the master bars wait for their first update
    ld [wDirty], a
    ld a, $FF
    ld [wDirty2], a
    ld hl, wPeriodCache
    ld bc, 4 * 2
    call FillBytes
    ld a, $FF
    ld hl, wMinIdle
    ld [hli], a
    ld [hl], a
    ld hl, wVolCache
    ld bc, 4
    xor a
    call FillBytes
    ld hl, wEnvVol
    ld bc, ENV_STATE_SIZE
    xor a
    call FillBytes
    ld hl, wToneCache
    ld bc, 4 + 4 + 1        ; tone, pan, master
    ld a, NO_VALUE
    call FillBytes
    xor a
    ld [wPadHeld], a
    ld [wTimeDirty], a
    ld [wIdle], a
    ld [wIdle + 1], a
    ld [wDrops], a
    ld [wMinSkip], a
    ; The noise marker keeps its tile; tone markers get theirs at each note.
    ld a, DSP_TILE_MARK_NOISE
    ld [wShadowOAM + OAM_MARK + DEV_NOISE * 4 + 2], a
    ; Markers: OBP0 on a DMG, the red OBJ palette 1 on a CGB.
    ld a, 1
    FOR DEV, 4
        ld [wShadowOAM + OAM_MARK + DEV * 4 + 3], a
    ENDR
    ; Hide sprites over every volume bar.
    ld hl, wShadowOAM + OAM_HIDE
    ld b, 16 + (CH_ROW_SQ1) * 8 ; OAM Y of the SQ1 text row
.hideRow:
    ld c, VOL_X
    ld d, 4
.hideSprite:
    ld a, b
    ld [hli], a
    ld a, c
    ld [hli], a
    add 8
    ld c, a
    ld a, DSP_TILE_HIDE
    ld [hli], a
    ld a, %00010000         ; OBP1 (CGB OBJ palette 0): every colour is the background
    ld [hli], a
    dec d
    jr nz, .hideSprite
    ld a, b
    add CH_ROW_STEP * 8
    ld b, a
    cp 16 + (CH_ROW_SQ1 + 4 * CH_ROW_STEP) * 8
    jr c, .hideRow
    ; OAM DMA routine must run from HRAM.
    ld hl, OAMDMA
    ld de, hOAMDMA
    ld bc, OAMDMAEnd - OAMDMA
    call CopyBytes
    ; Static background.
    ld hl, StaticText
    call DrawStaticText
    ld a, [DspMeter]
    and a
    ld hl, MeterText
    call nz, DrawStaticText
    ld hl, DspTitleText
    ld de, $9800 + 0 * 32
    call CopyText
    ld hl, HelpText
    ld de, $9800 + ROW_HELP * 32
    call CopyText
    ld hl, $9800 + 2 * 32
    call DrawSeparator
    FOR DEV, 3
        ld hl, $9800 + (CH_ROW_SQ1 + 1 + CH_ROW_STEP * DEV) * 32
        call DrawKeyboard
    ENDR
    ; The ruler's bottom line runs on to both screen edges.
    ld hl, $9800 + NOISE_ROW * 32
    ld bc, TEXT_WIDTH
    ld a, DSP_TILE_UNDERLINE
    call FillBytes
    ld hl, $9800 + NOISE_ROW * 32 + RULER_COL
    ld bc, RULER_TILES
    ld a, DSP_TILE_RULER
    call FillBytes
    FOR DEV, 4
        ch_map DEV, VOL_COL
        ld hl, CH_MAP
        ld bc, 4
        ld a, DSP_TILE_VOL
        call FillBytes
    ENDR
    ch_map DEV_WAVE, WAVE_COL
    ld hl, CH_MAP
    FOR TILE, 4
        ld [hl], DSP_TILE_WAVE_GRAPH + TILE
        inc hl
    ENDR
    ldh a, [hCgb]
    and a
    call nz, CgbInit
    ld a, %11100100
    ldh [rBGP], a
    ldh [rOBP0], a
    xor a
    ldh [rOBP1], a
    ld a, %10010011         ; LCD on, $8000 tiles, $9800 map, OBJ on, BG on
    ldh [rLCDC], a
    ret

; Game Boy Color only, with the LCD off: palettes and the BG attribute map.
CgbInit:
    ld a, $80               ; index 0, auto-increment
    ldh [rBCPS], a
    ld hl, CgbBgPalettes
    ld b, CgbBgPalettesEnd - CgbBgPalettes
.bg:
    ld a, [hli]
    ldh [rBCPD], a
    dec b
    jr nz, .bg
    ld a, $80
    ldh [rOCPS], a
    ld b, CgbObjPalettesEnd - CgbObjPalettes
.obj:
    ld a, [hli]
    ldh [rOCPD], a
    dec b
    jr nz, .obj
    ld a, 1
    ldh [rVBK], a
    ld hl, $9800
    ld bc, $0400
    ld a, PAL_PANEL         ; bank 0 tiles, no flip, no priority
    call FillBytes
    ld hl, CgbAttrRuns
.row:
    ld a, [hli]
    and a
    jr z, .done
    ld e, [hl]              ; low byte of the map address
    inc hl
    ld b, [hl]              ; cells
    inc hl
    ld c, [hl]              ; palette
    inc hl
    push hl
    ld h, a
    ld l, e
.cell:
    ld [hl], c
    inc hl
    dec b
    jr nz, .cell
    pop hl
    jr .row
.done:
    xor a
    ldh [rVBK], a
    ret

; HL=source, DE=destination, BC=count.
CopyBytes:
    ld a, b
    or c
    ret z
.loop:
    ld a, [hli]
    ld [de], a
    inc de
    dec bc
    ld a, b
    or c
    jr nz, .loop
    ret

; HL=destination, BC=count, A=value.
FillBytes:
    ld d, a
    ld a, b
    or c
    ret z
.loop:
    ld a, d
    ld [hli], a
    dec bc
    ld a, b
    or c
    jr nz, .loop
    ret

; HL=20-byte ASCII text, DE=BG map row. Folds lowercase; unknown -> "?".
CopyText:
    ld b, TEXT_WIDTH
.loop:
    ld a, [hli]
    cp $61                  ; ASCII 'a'
    jr c, .upper
    cp $7B                  ; ASCII 'z' + 1
    jr nc, .upper
    sub $20
.upper:
    cp $20
    jr c, .unknown
    cp $60
    jr c, .store
.unknown:
    ld a, $3F               ; ASCII '?'
.store:
    add DSP_TILE_FONT - $20
    ld [de], a
    inc de
    dec b
    jr nz, .loop
    ret

; HL=static_text list ending with 0.
DrawStaticText:
    ld a, [hli]
    and a
    ret z
    ld d, a
    ld a, [hli]
    ld e, a
.copy:
    ld a, [hli]
    and a
    jr z, DrawStaticText
    ld [de], a
    inc de
    jr .copy

DrawSeparator:
    ld bc, TEXT_WIDTH
    ld a, DSP_TILE_LINE
    jp FillBytes

DrawKeyboard:
    ld b, TEXT_WIDTH
    ld a, DSP_TILE_KEYS
.loop:
    ld [hli], a
    inc a
    cp DSP_TILE_KEYS + 3
    jr c, .next
    ld a, DSP_TILE_KEYS
.next:
    dec b
    jr nz, .loop
    ret

OAMDMA:
    ld a, HIGH(wShadowOAM)
    ldh [rDMA], a
    ld a, 40
.wait:
    dec a
    jr nz, .wait
    ret
OAMDMAEnd:
    ASSERT OAMDMAEnd - OAMDMA == 10

; ---------------------------------------------------------------------------
; Data
; ---------------------------------------------------------------------------
MACRO static_text ; row, column, tiles...
    db HIGH($9800 + (\1) * 32 + (\2)), LOW($9800 + (\1) * 32 + (\2))
    SHIFT 2
    db \#, 0
ENDM
StaticText:
    static_text ROW_INFO, TIME_COL + 2, ":"
    static_text ROW_INFO, TIME_COL + 5, ":"
    static_text ROW_MASTER, 0, DSP_TILE_MASTER, DSP_TILE_MASTER + 1, DSP_TILE_MASTER + 2, DSP_TILE_MASTER + 3, DSP_TILE_MASTER + 4
    static_text ROW_MASTER, MASTER_L_LABEL, DSP_TILE_PAN_L
    static_text ROW_MASTER, MASTER_R_LABEL, DSP_TILE_PAN_R
    static_text CH_ROW_SQ1, 0, DSP_TILE_PULSE, DSP_TILE_PULSE + 1, DSP_TILE_PULSE + 2, DSP_TILE_PULSE + 3
    static_text CH_ROW_SQ1 + CH_ROW_STEP, 0, DSP_TILE_PULSE, DSP_TILE_PULSE + 1, DSP_TILE_PULSE + 2, DSP_TILE_PULSE + 4
    static_text CH_ROW_SQ1 + 2 * CH_ROW_STEP, 0, DSP_TILE_WAVE, DSP_TILE_WAVE + 1, DSP_TILE_WAVE + 2, DSP_TILE_WAVE + 3
    static_text CH_ROW_SQ1 + 3 * CH_ROW_STEP, 0, DSP_TILE_NOISE, DSP_TILE_NOISE + 1, DSP_TILE_NOISE + 2, DSP_TILE_NOISE + 3
    db 0
MeterText:
    static_text ROW_CPU, CUR_COL - 2, DSP_TILE_CUR, DSP_TILE_CUR + 1
    static_text ROW_CPU, MIN_COL - 2, DSP_TILE_MIN, DSP_TILE_MIN + 1
    static_text ROW_CPU, DROP_COL - 3, DSP_TILE_DROP, DSP_TILE_DROP + 1, DSP_TILE_DROP + 2
    db 0
; CGB colours: RGB 0..31 each.
MACRO rgb
    dw (\1) | (\2) << 5 | (\3) << 10
ENDM
DEF NAVY EQUS "0, 1, 3"
DEF TEAL EQUS "0, 6, 8"
DEF SHADE EQUS "6, 13, 17"      ; shadow of the panel text and bars
DEF GREY EQUS "12, 12, 12"
DEF LIGHT_BLUE EQUS "8, 12, 16"
DEF WHITE EQUS "31, 31, 31"
DEF RED EQUS "31, 0, 0"
MACRO palette ; colours 0..3, three components each
    REPT 4
        rgb \1, \2, \3
        SHIFT 3
    ENDR
ENDM
; BG palettes, then OBJ palettes (CgbInit reads them in one run).
CgbBgPalettes:
    palette {NAVY}, {GREY}, {SHADE}, {WHITE}     ; PAL_FRAME
    palette {TEAL}, {SHADE}, {WHITE}, {WHITE}    ; PAL_PANEL: lines in colour 2
    palette {WHITE}, {GREY}, {NAVY}, {NAVY}      ; PAL_KEYS
    palette {TEAL}, {LIGHT_BLUE}, {WHITE}, {WHITE} ; PAL_GRAPH
    palette {WHITE}, {GREY}, {WHITE}, {WHITE}     ; PAL_RULER: ticks in colour 3
CgbBgPalettesEnd:
CgbObjPalettes:
    palette {TEAL}, {TEAL}, {TEAL}, {TEAL}       ; 0: hide sprites, the panel colour
    palette {WHITE}, {RED}, {RED}, {RED}         ; 1: key and ruler markers
CgbObjPalettesEnd:
; Runs of BG map cells and their palette, ending with 0; the rest is PAL_PANEL.
MACRO attr_run ; row, column, cells, palette
    db HIGH($9800 + (\1) * 32 + (\2)), LOW($9800 + (\1) * 32 + (\2)), \3, \4
ENDM
CgbAttrRuns:
    attr_run 0, 0, TEXT_WIDTH, PAL_FRAME
    attr_run ROW_INFO, 0, TEXT_WIDTH, PAL_FRAME
    attr_run ROW_CPU, 0, TEXT_WIDTH, PAL_FRAME
    attr_run ROW_HELP, 0, TEXT_WIDTH, PAL_FRAME
    FOR DEV, 3
        attr_run CH_ROW_SQ1 + 1 + CH_ROW_STEP * DEV, 0, TEXT_WIDTH, PAL_KEYS
    ENDR
    attr_run NOISE_ROW, RULER_COL, RULER_TILES, PAL_RULER
    attr_run CH_ROW_SQ1 + CH_ROW_STEP * DEV_WAVE, WAVE_COL, 4, PAL_GRAPH
    db 0
; Initial CPU count, minimum and drops, in the order of their WRAM cells.
CounterZero:
    db "0000", "----", "00"
; 24 bytes indexed within one page.
SECTION "DSP note names", ROM0, ALIGN[5]
NoteNames:
    db "C C#D D#E F F#G G#A A#B "
    ASSERT HIGH(NoteNames) == HIGH(@ - 1)
BlackKeys:
    db DSP_TILE_MARK_WHITE, DSP_TILE_MARK_BLACK, DSP_TILE_MARK_WHITE, DSP_TILE_MARK_BLACK
    db DSP_TILE_MARK_WHITE, DSP_TILE_MARK_WHITE, DSP_TILE_MARK_BLACK, DSP_TILE_MARK_WHITE
    db DSP_TILE_MARK_BLACK, DSP_TILE_MARK_WHITE, DSP_TILE_MARK_BLACK, DSP_TILE_MARK_WHITE

SETCHARMAP main
IF DEF(COMPILED_MUSIC)
; Placed last in ROM0 by compiler_player.link: the free space up to $3FFF holds
; the wave graphs. The compiler writes the music from bank 1 on.
SECTION "DSP graph space", ROM0
DspGraphSpace::
SECTION "Compiled music", ROMX[MUSIC_START], BANK[1]
MusicData::
    ds $4000, $FF
ELSE
INCLUDE "demo.asm"
SECTION "Demo wave graphs", ROM0
DemoWaveGraphs:
    FOR W, WAVE_COUNT
        wave_graph {d:W}
    ENDR
ENDC
