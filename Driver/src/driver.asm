; Game Boy sound driver. LR35902 / RGBDS, DMG and CGB normal speed.
INCLUDE "driver.inc"

SECTION "Driver state", WRAM0, ALIGN[8]
wTracks::
UNION
    ds TRACK_SIZE * MAX_TRACK
NEXTU
    ds TRACK_FIELDS             ; the state shares track 0's page
wDriverState:
wMusicBank:: ds 1 ; ROM bank of the header at MUSIC_START
wSongCount: ds 1
wWaveCount:: ds 1
wWaveTable:: ds 2
wWaveBank:: ds 1
wFarBank: ds 1
wTempo:: ds 3 ; 8.16 ticks/frame: fraction low, fraction high, integer
wTempoAccum: ds 2 ; fraction low, high
wPlaying:: ds 1
wLastError:: ds 1
wCommandBudget: ds 1 ; descriptor count while a song starts
wEnvField: ds 1


wParam: ds 1
wSweepMagnitude: ds 2
wNewOwner: ds 4
wOwners:: ds 4
wLoadedWave: ds 1
wDriverStateEnd:
ENDU
ASSERT wDriverStateEnd <= wTracks + TRACK_SIZE

; Last value written to each APU register, indexed by its low address byte
; (see SHADOW_VOLUME in driver.inc): NR10, NR41 (noise LFSR width), NRx2 and
; the NRx3/NRx4 period. The key-on flags follow at SHADOW_KEYON.
; Scratch state of the running drv_main: HRAM for the shorter, faster ldh.
SECTION "Driver HRAM", HRAM
hDriverHram:
hTicks: ds 1 ; ticks to play this frame
hRemaining: ds 1 ; ticks the current track has left (AdvanceTrack)
hTrigger:: ds 1
hDevice:: ds 1
hOutputPan: ds 1
hEnvMode: ds 1
hEnvHardware: ds 1
hNoteOffset: ds 1
hPitchOffset: ds 1
hPeriodKey: ds 1 ; tPerNote of this frame, 0: the period is not cached
hEnvelopeVolume: ds 1
hTrackIndex: ds 1
hTrackCount: ds 1 ; highest track index used by the song + 1
hPendingSong: ds 1
hDriverHramEnd:

SECTION "APU shadow", WRAM0, ALIGN[8]
wApuShadow:: ds SHADOW_SIZE

SECTION "Sound driver", ROM0
; All public routines clobber AF, BC, DE, HL. Serialize calls with drv_main.
drv_init::
    xor a
    ldh [rNR52], a
    ld hl, wTracks
    ld bc, TRACK_SIZE * MAX_TRACK
    call ClearMemory
    ld hl, wApuShadow
    ld bc, SHADOW_SIZE
    call ClearMemory
    ld hl, hDriverHram
    ld bc, hDriverHramEnd - hDriverHram
    call ClearMemory
    ld a, $80
    ldh [rNR52], a
    ld a, $77
    ldh [rNR50], a
    ld a, $FF
    ldh [rNR51], a
    jp drv_stop
; Clear BC bytes at HL (BC > 0). Clobbers AF, BC, HL.
ClearMemory:
    xor a
    inc b
    inc c
    jr .check
.loop:
    ld [hli], a
.check:
    dec c
    jr nz, .loop
    dec b
    jr nz, .loop
    ret
; Clear the track record at DE. Clobbers AF, B, HL.
ClearTrack:
    ld h, d
    ld l, 0
    xor a
    ld b, TRACK_FIELDS / 8
.loop:
    REPT 8
        ld [hli], a
    ENDR
    dec b
    jr nz, .loop
    ret

; A = zero-based song index, B = ROM bank whose MUSIC_START holds the header.
; Carry = invalid request. Like drv_main, it leaves another ROM bank selected.
drv_sndreq::
    push af
    push bc
    call drv_stop
    pop bc
    pop af
    ld [wParam], a
    ld a, b
    ld [wMusicBank], a
    ld [rROMB0], a
    ld hl, MUSIC_START
    ld a, [hli]
    cp 'G'
    jp nz, BadHeader
    ld a, [hli]
    cp 'B'
    jp nz, BadHeader
    ld a, [hli]
    cp 'D'
    jp nz, BadHeader
    ld a, [hli]
    cp GBD_VERSION
    jp nz, BadHeader
    ld a, [hli]
    and a
    jp z, BadHeader
    ld [wSongCount], a
    ld b, a
    ld a, [wParam]
    cp b
    jp nc, BadSong
    ld a, [hli]
    ld [wWaveCount], a
    call ReadFarHL
    ld [wWaveBank], a
    ld a, c
    ld [wWaveTable], a
    ld a, b
    ld [wWaveTable + 1], a
    ld a, [wParam]          ; three bytes per song pointer
    ld c, a
    ld b, 0
    add hl, bc
    add hl, bc
    add hl, bc
    call ReadFarHL
    ld [rROMB0], a          ; the descriptor never crosses a bank
    ld h, b
    ld l, c
    ld a, MAX_TRACK + 2
    ld [wCommandBudget], a
.descriptor:
    ld a, [wCommandBudget]
    dec a
    ld [wCommandBudget], a
    jp z, BadTrack
    ld a, [hli]
    cp $FF
    jr z, .ready
    cp MAX_TRACK
    jp nc, BadTrack
    ld c, a
    inc c
    ldh a, [hTrackCount]
    cp c
    jr nc, .countReady
    ld a, c
    ldh [hTrackCount], a
.countReady:
    ld a, c
    dec a
    call TrackAddress ; A -> DE; HL preserved
    push hl
    tr_get tActive
    and a
    jr nz, .duplicate
    ; drv_stop only deactivates records: clear the ones this song uses.
    call ClearTrack
    pop hl
    ld a, [hli]
    cp 4
    jp nc, BadTrack
    push hl
    tr_set tDevice
    pop hl
    call ReadFarHL
    push hl
    tr_set tBank
    tr_store_word tPtr
    pop hl
    ld a, [hli]
    and a
    jp z, BadTrack
    push hl
    tr_set tDefLen
    call GetVolumeMax
    tr_set tVolume
    tr_set tVolumeMax
    ld a, 3
    call StorePan
    tr_get tDevice
    cp DEV_WAVE
    ld a, 2
    jr c, .defaultTone
    xor a
.defaultTone:
    tr_set tTone
    ld a, 1
    tr_set tActive
    pop hl
    jp .descriptor
.duplicate:
    pop hl
    jp BadTrack
.ready:
    xor a
    ld [wLastError], a
    ld hl, wTempo
    ld [hli], a             ; tempo 1.0
    ld [hli], a
    inc a
    ld [hli], a
    dec a
    ld [hli], a             ; wTempoAccum
    ld [hl], a
    inc a
    ld [wPlaying], a
    ld a, $77
    ldh [rNR50], a
    and a
    ret
BadHeader:
    ld a, ERR_HEADER
    jr RequestError
BadSong:
    ld a, ERR_SONG
    jr RequestError
BadTrack:
    ld a, ERR_TRACK
RequestError:
    push af
    call drv_stop
    pop af
    ld [wLastError], a
    scf
    ret

; Stop all tracks, silence APU, preserve music base for CMD_PLAY.
drv_stop::
    ; Deactivate only; drv_sndreq clears each record it activates.
    ld hl, wTracks + tActive
    ld bc, TRACK_SIZE
    ld e, MAX_TRACK
    xor a
.deactivate:
    ld [hl], a
    add hl, bc
    dec e
    jr nz, .deactivate
    ldh [hTrackCount], a
    ld [wPlaying], a
    ld [wTempoAccum], a
    ld [wTempoAccum + 1], a
    ld [wApuShadow + LOW(rNR10)], a
    ldh [rNR10], a
    ldh [rNR32], a
    ld a, $08
    ldh [rNR12], a
    ldh [rNR22], a
    ldh [rNR42], a
    ld a, $80
    ldh [rNR14], a
    ldh [rNR24], a
    ldh [rNR44], a
    ld a, $FF
    ld hl, wOwners
    REPT 4
        ld [hli], a
    ENDR
    ld hl, wApuShadow + LOW(rNR11)
    ld b, LOW(rNR44) - LOW(rNR11) + 1
.invalidate:
    ld [hli], a
    dec b
    jr nz, .invalidate
    ld [wLoadedWave], a
    ldh [hPendingSong], a
    ret

; A = track index -> DE. Preserve HL.
TrackAddress:
    add HIGH(wTracks)
    ld d, a
    ld e, 0
    ret

; Far pointer at HL -> BC = address, A = absolute bank; HL += 3. Keeps DE.
ReadFarHL:
    ld a, [hli]
    ld c, a
    ld a, [hli]
    ld b, a
    ld a, [wMusicBank]
    add [hl]
    inc hl
    ret

; Call once per VBlank (4194304 / 70224 Hz). Tempo is 8.16 ticks/call.
drv_main::
    ld a, [wPlaying]
    and a
    ret z
    ASSERT wTempoAccum == wTempo + 3
    ld hl, wTempo
    ld a, [hli]
    ld b, a
    ld a, [hli]
    ld c, a
    ld a, [hli]
    ld e, a
    ld a, b
    add [hl]
    ld [hli], a
    ld a, c
    adc [hl]
    ld [hl], a
    ld a, e
    adc 0
    ldh [hTicks], a
    ld a, $FF
    ld hl, wNewOwner
    REPT 4
        ld [hli], a
    ENDR
    ldh a, [hTrackCount]
    and a
    jr z, .output
    xor a
    ldh [hTrackIndex], a
    ld de, wTracks
.track:
    tr_get tActive
    and a
    jr z, .next
    tr_get tFlags
    and 1
    tr_set tFlags
    ldh a, [hTicks]
    and a
    call nz, AdvanceTrack
    ldh a, [hPendingSong]
    cp $FF
    jp nz, RequestPending
    tr_get tActive
    and a
    jr z, .next
    call UpdateTrack
    ; Each device goes to the lowest numbered audible track. Tracks run in
    ; ascending order, so the first claim wins.
    tr_get tActive
    and a
    jr z, .next
    tr_get tOutAudible
    and a
    jr z, .next
    tr_get tDevice
    ld c, a
    ld b, 0
    ld hl, wNewOwner
    add hl, bc
    ld a, [hl]
    inc a
    jr nz, .next
    ldh a, [hTrackIndex]
    ld [hl], a
.next:
    ld hl, hTrackIndex
    inc [hl]
    ldh a, [hTrackCount]
    cp [hl]
    jr z, .output
    inc d                   ; next record page
    jr .track
.output:
    jp WriteAPU

; Play A = 1..MAX_TEMPO ticks of a track, stopping at each of its own note and gate
; events. Only the state after the last tick is output: a note that ends within
; the frame is not heard, but its length and commands still count.
AdvanceTrack:
    cp 2
    jr c, TickTrack
.step:
    ldh [hRemaining], a
    ld b, a
    ; B = ticks up to the next event. Only Q counts its gate in ticks; its
    ; nonzero counter never exceeds the remaining note length.
    tr_get tGate
    cp $C0
    jr c, .length
    tr_get tGateCtr
    and a
    jr nz, .limit
.length:
    tr_get tLength
    and a
    jr nz, .limit
    inc a                   ; the initial sequence load consumes one tick
.limit:
    cp b
    jr nc, .batch
    ld b, a
.batch:
    ldh a, [hRemaining]
    sub b
    ldh [hRemaining], a
    ld a, b
    call TickTrack
    ldh a, [hRemaining]
    and a
    jr z, .merge
    ldh a, [hPendingSong]
    inc a
    ret nz                  ; a song request ends the frame
    tr_get tActive
    and a
    ret z
    tr_get tFlags
    and 7                   ; a slur lasts for one event; keep key-on/off
    tr_set tFlags
    ldh a, [hRemaining]
    jr .step
.merge:
    ; The frame ends held or released: drop the opposite event, which an
    ; earlier step may have left.
    tr_get tFlags
    bit 0, a
    jr z, .released
    and $FB                 ; held: no key-off
    tr_set tFlags
    ret
.released:
    and $FD                 ; released: no key-on
    tr_set tFlags
    ret

; Play A ticks, at most up to the track's next event.
TickTrack:
    ld b, a
    tr_get tLength
    sub b
    jr c, LoadSequence
    tr_set tLength
    jr z, LoadSequence
    tr_get tGate
    cp $C0
    ret c                   ; only Q counts ticks
    tr_get tGateCtr
    sub b
    ret c                   ; gate already off
    tr_set tGateCtr
    ret nz
GateOff:
    tr_word tPtr
    tr_get tBank
    ld [rROMB0], a
    ld a, [bc]
    cp CMD_BANK
    jr nz, .peeked
    tr_get tBank            ; the next command starts the following bank
    inc a
    ld [rROMB0], a
    ld a, [MUSIC_START]
.peeked:
    cp CMD_SLUR
    ret z
KeyOff:
    tr_get tFlags
    bit 0, a
    ret z
    and $FE
    or 4
    tr_set tFlags
    ret

; While a sequence is read, BC is the address of the next byte (read_seq) and
; tBank is its bank, selected in rROMB0. A note or rest stores BC in tPtr
; (save_seq); the handlers keep BC unless they move the sequence.
LoadSequence:
    xor a
    tr_set tStatic          ; commands may change any input of UpdateTrack
    tr_get tBank
    ld [rROMB0], a
    tr_word tPtr
    ; No command limit: the compiler rejects runs of more than 63 commands
    ; without a note or rest, command-only infinite loops included.
ContinueSequence:
    read_seq
    ; Every byte has a handler; A keeps the byte.
    ld l, a
    ld h, HIGH(CommandLow)
    ld e, [hl]
    inc h
    ld h, [hl]
    ld l, e
    jp hl

; Far pointer at BC in the sequence -> HL = address, A = absolute bank;
; BC += 3. Uses E.
ReadFar:
    read_seq
    ld l, a
    read_seq
    ld h, a
    read_seq
    ld e, a
    ld a, [wMusicBank]
    add e
    ret
; Continue the sequence at bank A, address BC. Keeps BC and D.
SetSequenceFar:
    tr_set tBank
    ld [rROMB0], a
    ret
; Note $00..$6B (default length) or $80..$EB (length follows).
DefaultNote:
    ld l, a
    tr_get tDefLen
    jr StartNote
LengthNote:
    sub $80
    ld l, a
    read_seq
; A = length, L = note.
StartNote:
    and a
    jp z, BadValue
    tr_set tLength
    ld h, a
    save_seq
    ld c, h                 ; C = length
    tr_get tNote
    ld h, a                 ; H = previous note
    ld a, l
    tr_set tNote
    ; tBaseNote = note + signed transpose, 8-bit. The transpose in force when
    ; the note is read applies to the whole note.
    tr_get tKey
    add l
    tr_set tBaseNote
    ; tGateCtr = gate of this length. Notes of one length usually follow each
    ; other, so the last result is reused while the length is the same.
    tr_get tGate
    and a
    jr z, .gate             ; whole length
    cp $C0
    jr nc, .shaped
    cp $80
    jr c, .shorten
    and $3F                 ; u: include this frame's initial decrement
    inc a
    jr .gate
.shorten:
    ld a, 2                 ; q: skip the attack frame, then test each frame
.gate:
    tr_set tGateCtr
    xor a
    tr_set tEnvOff
    tr_get tFlags
    bit 3, a
    jr nz, .slur
    ld a, 3
    tr_set tFlags
    jr .sweep
.slur:
    and 7
    or 1
    tr_set tFlags
    bit 1, a
    jr nz, .sweep
    tr_get tNote
    cp h
    ret z
.sweep:
    tr_get tSweepOn
    and a
    ret z
    jp InitSweep.on
.shaped:
    ld b, a                 ; B = gate setting
    tr_get tGateLen
    cp c
    jr nz, .compute
    tr_get tGateOut
    jr .gate
.compute:
    ld a, c
    tr_set tGateLen
    ld a, b
    and $3F
    ; Q: length * ratio / 8 (ratio 0..8). Halving after each ratio bit from
    ; the lowest keeps the sum within A and carry and floors like a single /8.
    cp 8
    jr nz, .ratio
    ld a, c
    jr .save
.ratio:
    jp nc, BadValue
    ld b, a
    xor a
    REPT 3
        srl b
        jr nc, .half\@
        add c
.half\@:
        rra
    ENDR
    and a
    jr nz, .save
    ld a, 1
.save:
    tr_set tGateOut
    jr .gate
DefaultRest:
    tr_get tDefLen
    jr StartRest
LengthRest:
    read_seq
StartRest:
    and a
    jp z, BadValue
    tr_set tLength
    xor a
    tr_set tGateCtr
    save_seq
    jp KeyOff

; Bytecode command dispatch. Unsupported opcodes stop only the faulty track.
; \1 = LOW or HIGH, then one handler per byte.
MACRO handlers
    DEF PART EQUS "\1"
    SHIFT
    REPT _NARG
        db {PART}(\1)
        SHIFT
    ENDR
    PURGE PART
ENDM
; One page of handler address bytes for sequence bytes $00..$FF.
MACRO command_page
    REPT $6C
        db \1(DefaultNote)
    ENDR
    handlers \1, DefaultRest, LoopStart, LoopNext, LoopBreak, SetGate, \
        RelativeKey, AbsoluteKey, Slur, SetTone, SetTempo, PlaySong, \
        SetVEnv, ClearVEnv, SetFEnv, ClearFEnv, SetNEnv, ClearNEnv, \
        SetTEnv, ClearTEnv, EndTrack
    REPT $EC - $80
        db \1(LengthNote)
    ENDR
    handlers \1, LengthRest, Forever, SetLength, SetVolume, SetFShift, SetDetune, \
        SetHSweep, SetHEnv, SetSweep, ClearSweep, DisableEnv, MemoryWrite, \
        CallSequence, SetPan, SetMaster, SetRegisterEnvelope, SetNoiseRegister, \
        NextBank
    REPT 2
        db \1(UnknownCommand)
    ENDR
ENDM

PUSHS "Sound driver dispatch", ROM0, ALIGN[8]
CommandLow:
    command_page LOW
CommandHigh:
    command_page HIGH
ASSERT CommandHigh == CommandLow + $100
POPS

; A sequence reaching the end of a bank continues at the start of the next.
NextBank:
    tr_get tBank
    inc a
    ld bc, MUSIC_START
    call SetSequenceFar
    jp ContinueSequence

SetGate:
    read_seq
    tr_set tGate
    xor a
    tr_set tGateLen         ; the cached gate is stale
    jp ContinueSequence
RelativeKey:
    read_seq
    ld l, a
    tr_get tKey
    add l
    jr StoreKey
AbsoluteKey:
    read_seq
StoreKey:
    tr_set tKey
    jp ContinueSequence
Slur:
    tr_get tFlags
    or 8
    tr_set tFlags
    jp ContinueSequence
SetNoiseRegister:
    tr_get tDevice
    cp DEV_NOISE
    jp nz, BadValue
    ld a, 1
    tr_set tNoiseMode
    jr SetToneValue
SetTone:
    xor a
    tr_set tNoiseMode
SetToneValue:
    read_seq
    tr_set tTone
    xor a
    tr_set tTEnv + eOn
    jp ContinueSequence
SetTempo:
    read_seq
    ld l, a
    read_seq
    ld h, a
    read_seq                ; integer part: below MAX_TEMPO ticks per frame
    cp MAX_TEMPO
    jp nc, BadValue
    and a
    jr nz, .store
    ld a, h
    or l
    jp z, BadValue
    xor a
.store:
    ld [wTempo + 2], a
    ld a, l
    ld [wTempo], a
    ld a, h
    ld [wTempo + 1], a
    ; All tracks share the tempo. Invalidate even a q already in progress.
    ld hl, wTracks + tGateLen
    xor a
    REPT MAX_TRACK
        ld [hl], a
        inc h
    ENDR
    jp ContinueSequence
PlaySong:
    read_seq
    ldh [hPendingSong], a
    ret
RequestPending:
    ld a, [wMusicBank]
    ld b, a
    ldh a, [hPendingSong]
    jp drv_sndreq
SetLength:
    read_seq
    and a
    jp z, BadValue
    tr_set tDefLen
    jp ContinueSequence
; Channel-native logical volume range. Preserve BC and DE.
GetVolumeMax:
    tr_get tDevice
    cp DEV_WAVE
    ld a, 3
    ret z
    ld a, 15
    ret
RestoreTrackVolume:
    tr_get tRegisterEnv
    and a
    ret z
    xor a
    tr_set tRegisterEnv
    tr_get tSavedVolume
    tr_set tVolume
    tr_get tSavedHEnv
    tr_set tHEnv
    ret
; Absolute $00..$0F or relative; either is limited to the device's maximum.
SetVolume:
    call RestoreTrackVolume
    read_seq
    ld l, a
    tr_get tVolumeMax
    ld h, a
    ld a, l
    cp 16
    jr c, .maximum
    cp $20
    jr nc, .signed
    and $0F
    ld l, a
.signed:
    tr_get tVolume
    add l
    bit 7, a
    jr z, .maximum
    xor a
.maximum:
    cp h
    jr c, .store
    jr z, .store
    ld a, h
.store:
    tr_set tVolume
    jp ContinueSequence
SetFShift:
    read_seq
    cp 8
    jp nc, BadValue
    tr_set tFShift
    jp ContinueSequence
SetDetune:
    read_seq
    tr_set tDetune
    jp ContinueSequence
SetHSweep:
    read_seq
    and $7F
    tr_set tHSwp
    jp ContinueSequence
SetHEnv:
    call RestoreTrackVolume
    read_seq
    and $0F
    tr_set tHEnv
    jp ContinueSequence
SetRegisterEnvelope:
    tr_get tDevice
    cp DEV_WAVE
    jp z, BadValue
    tr_get tRegisterEnv
    and a
    jr nz, .replace
    tr_get tVolume
    tr_set tSavedVolume
    tr_get tHEnv
    tr_set tSavedHEnv
    xor a
    tr_set tVEnv + eOn
.replace:
    read_seq
    ld l, a
    and $0F
    tr_set tHEnv
    ld a, l
    swap a
    and $0F
    tr_set tVolume
    ld a, 3
    tr_set tRegisterEnv
    jp ContinueSequence
DisableEnv:
    ld a, 1
    tr_set tEnvOff
    jp ContinueSequence
SetPan:
    read_seq
    cp 4
    jp nc, BadValue
    call StorePan
    jp ContinueSequence
; A = pan 0..3 -> tPan and the device's NR51 bits in tPanMask. Keeps BC and D.
StorePan:
    tr_set tPan
    ld l, a
    tr_get tDevice
    add a
    add a
    add l
    add LOW(PanTable)
    ld l, a
    adc HIGH(PanTable)
    sub l
    ld h, a
    ld a, [hl]
    tr_set tPanMask
    ret
SetMaster:
    read_seq
    and $77
.write:
    ldh [rNR50], a
    jp ContinueSequence
MemoryWrite:
    read_seq
    ld l, a
    read_seq
    ld h, a
    read_seq
    ld [hl], a
    jp ContinueSequence
Forever:
    tr_store_word tForever
    tr_get tBank
    tr_set tForeverBank
    jp ContinueSequence
EndTrack:
    tr_word tForever
    ld a, b
    or c
    jr z, FinishTrack
    tr_get tForeverBank
    call SetSequenceFar
    jp ContinueSequence
FinishTrack:
    xor a
    tr_set tActive
    tr_set tOutVolume
    ret
UnknownCommand:
    ld a, ERR_COMMAND
    jr TrackError
BadValue:
    ld a, ERR_VALUE
TrackError:
    ld [wLastError], a
    jp FinishTrack

; Three shared stack levels for finite loops and subroutine calls. The slot
; routines keep BC.
StackSlot:
    tr_get tDepth
    ld l, a
    add a
    add a
    add a
    sub l                   ; STACK_SLOT = 7 bytes
    add tStack
    ld l, a
    ld h, d
    ret
PushSlot:
    tr_get tDepth
    cp MAX_LOOP
    jr nc, .error
    call StackSlot
    push hl
    tr_get tDepth
    inc a
    tr_set tDepth
    pop hl
    and a
    ret
.error:
    ld a, ERR_STACK
    ld [wLastError], a
    scf
    ret
TopSlot:
    tr_get tDepth
    and a
    jr z, PushSlot.error
    dec a
    tr_set tDepth
    call StackSlot
    push hl
    tr_get tDepth
    inc a
    tr_set tDepth
    pop hl
    and a
    ret
PopSlot:
    tr_get tDepth
    dec a
    tr_set tDepth
    ret
LoopStart:
    read_seq
    and a
    jp z, BadValue
    push af
    call PushSlot
    jr c, .full
    pop af
    ld [hli], a             ; count
    push hl                 ; body: the sequence after the exit pointer
    inc hl
    inc hl
    read_seq
    ld [hli], a             ; exit address
    read_seq
    ld [hli], a
    read_seq
    ld e, a
    ld a, [wMusicBank]
    add e
    inc hl
    ld [hld], a             ; exit bank
    ASSERT sExitBank == STACK_SLOT - 1 && sBodyBank == 5
    tr_get tBank
    ld [hl], a              ; body bank
    pop hl
    ld a, c
    ld [hli], a
    ld [hl], b
    jp ContinueSequence
.full:
    pop af
    jp FinishTrack
LoopNext:
    call TopSlot
    jp c, FinishTrack
    ld a, [hl]
    and a
    jr z, .return
    dec [hl]
    jr z, .pop
    call SlotBody
    jp ContinueSequence
.return:
    call SlotBody
.pop:
    call PopSlot
    jp ContinueSequence
; HL = stack slot: continue at its body or return pointer.
SlotBody:
    inc hl
    ld a, [hli]
    ld c, a
    ld a, [hli]
    ld b, a
    inc hl
    inc hl
    ASSERT sBodyBank == 5
    ld a, [hl]
    jp SetSequenceFar
LoopBreak:
    call TopSlot
    jp c, FinishTrack
    ld a, [hl]
    cp 1
    jp nz, ContinueSequence
    inc hl
    inc hl
    inc hl
    ld a, [hli]
    ld c, a
    ld a, [hli]
    ld b, a
    inc hl
    ASSERT sExitBank == 6
    ld a, [hl]
    call SetSequenceFar
    call PopSlot
    jp ContinueSequence
CallSequence:
    call PushSlot
    jp c, FinishTrack
    xor a
    ld [hli], a             ; count 0: a call
    push bc                 ; the far pointer to call
    inc bc
    inc bc
    inc bc
    ld a, c
    ld [hli], a             ; return address
    ld a, b
    ld [hli], a
    xor a
    ld [hli], a
    ld [hli], a
    tr_get tBank
    ld [hli], a             ; return bank
    xor a
    ld [hl], a
    pop bc
    call ReadFar
    ld b, h
    ld c, l
    call SetSequenceFar
    jp ContinueSequence

SetVEnv:
    call RestoreTrackVolume
    ld a, tVEnv
    jr SetEnvelope
SetFEnv:
    ld a, tFEnv
    jr SetEnvelope
SetNEnv:
    ld a, tNEnv
    jr SetEnvelope
SetTEnv:
    ld a, tTEnv
SetEnvelope:
    ld [wEnvField], a
    call ReadFar            ; HL = table
    ld [wFarBank], a
    ld [rROMB0], a
    ; Validate the header once here; RunEnvelope trusts it every frame.
    inc hl
    ld a, [hl]
    dec hl
    bit 7, a
    jr nz, .extended
    and $7F
    jp z, BadValue
    jr .valid
.extended:
    and $7F
    jp z, BadValue
    ld a, [wEnvField]
    cp tVEnv
    jr z, .volume
    cp tTEnv
    jp nz, BadValue
    tr_get tDevice
    cp DEV_NOISE
    jp nz, BadValue
    jr .valid
.volume:
    tr_get tDevice
    cp DEV_WAVE
    jp z, BadValue
.valid:
    tr_get tBank
    ld [rROMB0], a
    ld a, [wEnvField]
    ld e, a
    ld a, l
    ld [de], a
    inc e
    ld a, h
    ld [de], a
    inc e
    ASSERT eDelay == 2
    read_seq
    ld [de], a
    ld h, d
    ld l, e
    inc hl
    xor a
    ld [hli], a ; ePos = 0: start at entry 1 even during a slur.
    ld [hli], a ; eCount = 0: take .get -> .keyon so attack delay applies.
    ld [hli], a ; eValue
    inc a
    ld [hli], a
    ASSERT eBank == eOn + 1
    ld a, [wFarBank]
    ld [hl], a
    jp ContinueSequence
ClearVEnv:
    call RestoreTrackVolume
    ld a, tVEnv
    jr ClearEnvelope
ClearFEnv:
    ld a, tFEnv
    jr ClearEnvelope
ClearNEnv:
    ld a, tNEnv
    jr ClearEnvelope
ClearTEnv:
    ld a, tTEnv
ClearEnvelope:
    add eOn
    ld l, a
    ld h, d
    xor a
    ld [hl], a
    jp ContinueSequence

SetSweep:
    read_seq
    tr_set tSweepEnd
    read_seq
    tr_set tSweepDelay
    read_seq
    ld l, a
    read_seq
    ld h, a
    cp $80
    jr z, .famiSpeed
    cp $40
    jr z, .famiSpeed
    cp 8
    jp nc, BadValue
    or l
    jp z, BadValue
    jr .store
.famiSpeed:
    ld a, l
    and a
    jp z, BadValue
    cp 8
    jp nc, BadValue
.store:
    ld e, tSweepStep
    ld a, l
    ld [de], a
    inc e
    ld a, h
    ld [de], a
    ld a, 1
    tr_set tSweepOn
    jp ContinueSequence
ClearSweep:
    xor a
    tr_set tSweepOn
    jp ContinueSequence

; Legacy (value, frames) pairs; release bit7 selects (value, frames, mode) triples.
; Volume modes: $00..$0F=he, $FF=inherit. Noise tone: $10=NR43, $FF=tone.
; Carry set iff enabled, A = value. D is preserved; E, BC and HL are not.
; The header was validated by SetEnvelope. A field's address is D:(E + offset).
; The caller has checked with env_off that the envelope is enabled.
; A = envelope record: tVEnv, tFEnv, tNEnv or tTEnv. Reads the table when
; the entry changes or on key-on/off; while it continues, UpdateTrack uses the
; stored value (env_stored). The caller has checked eOn. Returns A = value.
RunEnvelope:
    ld e, a
    ld h, d
    ld l, tFlags
    ld b, [hl]              ; B = track flags
    ; HL = table: loop byte, release byte (bit7: triples), then the entries.
    ; BC addresses the record's fields (B = D) until the position is known.
    ld a, e
    add eBank
    ld l, a
    ld a, [hl]
    ld [rROMB0], a
    ld l, e
    ld a, [hli]
    ld h, [hl]
    ld l, a
    ld a, b
    ld b, d
    bit 1, a
    jr nz, .keyon
    bit 2, a
    jr nz, .keyoff
    ld a, e
    add eCount
    ld c, a
    ld a, [bc]
    and a
    jr z, .get
    dec a
    jr z, .advance
    ld [bc], a
.get:
    ld a, e
    add ePos
    ld c, a
    ld a, [bc]
    and a
    jr z, .keyon            ; A table selected during a slur starts here.
    ld c, a
    xor a                   ; mode 0: the entry continues
    jr .entry
.keyon:
    ld c, 1
    ld a, 1
    jr .position
.keyoff:
    ld a, e
    cp tVEnv
    jr z, .release
    bit 7, [hl]             ; other envelopes may loop through key-off
    jr nz, .get
.release:
    inc hl
    ld a, [hld]
    and $7F
    ld c, a
    ld a, 2
    jr .position
.advance:
    ld a, e
    add ePos
    ld c, a
    ld a, [bc]
    inc a
    ld c, a                 ; C = next position
    inc hl
    ld a, [hld]
    and $7F
    cp c
    ld a, 2
    jr nz, .position
    ; The release position: loop while held, or for a looping non-volume
    ; envelope; otherwise the release stage starts.
    push bc
    ld c, tFlags
    ld a, [bc]
    pop bc
    rrca                    ; bit0: held
    jr c, .loop
    ld a, e
    cp tVEnv
    ld a, 2
    jr z, .position
    bit 7, [hl]
    jr z, .position
.loop:
    ld a, [hl]
    and $7F
    ld c, a
    ld a, 2
.position:
    ; A = mode (1 key-on, 2 a new entry), C = position.
    ld b, a
    ld a, e
    add ePos
    ld e, a
    ld a, c
    ld [de], a
    ld a, e
    sub ePos
    ld e, a
    ld a, b
.entry:
    ; A = mode, C = position 1..127. Pairs: header(2) + (position-1)*2 =
    ; position*2. Triples: header(2) + (position-1)*3 = position*3-1.
    ldh [hEnvMode], a
    inc hl
    ld a, [hld]
    ld b, 0
    add a
    jr c, .triples
    add hl, bc
    add hl, bc
    ld a, [hli]
    ld c, a                 ; C = value
    ld b, [hl]              ; B = duration
    ldh a, [hEnvHardware]    ; pairs keep the caller's hardware setting
    jr .cache
.triples:
    add hl, bc
    add hl, bc
    add hl, bc
    dec hl
    ld a, [hli]
    ld c, a                 ; C = value
    ld a, [hli]
    ld b, a                 ; B = duration
    ld a, [hl]              ; mode byte: $FF inherits; he 0..$0F; $10 tone = NR43
    ldh [hEnvHardware], a
.cache:
    ; A = hardware setting, C = value, B = duration.
    ld h, a
    ld a, e
    rrca
    rrca
    rrca
    add tEnvCache - tVEnv / 8
    ld l, a
    ld a, h
    ld h, d
    ld [hl], a
    ld a, e
    add eValue
    ld l, a
    ld [hl], c
    ldh a, [hEnvMode]
    and a
    jr z, .value            ; the entry continues: keep its count
    dec a
    ld a, b
    jr nz, .count
    ; Delay prolongs the attack's first value. Zero duration holds forever.
    and a
    jr z, .count
    ld a, e
    add eDelay
    ld l, a
    ld a, [hl]
    add b
    jr nc, .count
    ld a, $FF
.count:
    ld b, a
    ld a, e
    add eCount
    ld l, a
    ld [hl], b
.value:
    ld a, c
    scf
    ret

; Inline fast path of RunEnvelope for envelope \1: without key-on/off and
; while the entry continues, falls through with A = the stored value; jumps to
; \2 when the table must be read. Sets H = D; uses A and L.
MACRO env_stored
    ld h, d
    ld l, tFlags
    ld a, [hl]
    and 6
    jr nz, \2              ; key-on or key-off
    ld l, (\1) + ePos
    ld a, [hli]             ; ePos; HL = eCount
    and a
    jr z, \2               ; just selected: starts at entry 1
    ld a, [hl]
    and a
    jr z, .stored\@        ; zero duration holds the entry
    dec a
    jr z, \2               ; the entry ends this frame
    ld [hl], a
.stored\@:
    inc l
    ld a, [hl]              ; eValue
ENDM

; Static path of UpdateTrack, HL = D:any. Count envelope \1 down; jump to \2
; when its entry ends this frame (the count is then left unchanged).
MACRO count_env
    ld l, (\1) + eOn
    ld a, [hl]
    and a
    jr z, .counted\@
    ld l, (\1) + eCount
    ld a, [hl]
    and a
    jr z, .counted\@       ; zero duration holds
    dec a
    jr z, \2
    ld [hl], a
.counted\@:
ENDM
; Undo count_env \1: a running envelope that was counted has a nonzero count.
MACRO uncount_env
    ld l, (\1) + eOn
    ld a, [hl]
    and a
    jr z, .restored\@
    ld l, (\1) + eCount
    ld a, [hl]
    and a
    jr z, .restored\@
    inc [hl]
.restored\@:
ENDM

; Called once a frame, including frames with no tick. D = track page.
FrameGate:
    tr_get tGateCtr
    and a
    ret z
    ld b, a
    tr_get tGate
    cp $C0
    ret nc
    cp $80
    jr c, .shorten
    ld a, b
    dec a
    tr_set tGateCtr
    ret nz
    jp GateOff
.shorten:
    dec b
    jr z, .predict
    ld a, b
    tr_set tGateCtr
    ret
.predict:
    tr_get tGateLen
    and a
    call z, CacheGateAhead
    ; floor(accumulator + q * tempo) >= remaining ticks?
    ld hl, wTempoAccum
    tr_get tGateAhead
    add [hl]
    inc hl
    tr_get tGateAhead + 1
    adc [hl]
    tr_get tGateAhead + 2
    adc 0
    jr c, .release          ; 256 ticks or more: past any note
    ld b, a
    tr_get tLength
    cp b
    jr c, .release
    ret nz
.release:
    xor a
    tr_set tGateCtr
    jp GateOff

; Six-bit frame count times 8.16 ticks/frame, saturated to 24 bits: a length
; is at most 255 ticks, so 256 ticks or more always reach the end of the note.
CacheGateAhead:
    tr_get tGate
    add a
    add a
    ld c, a
    ld b, 6
    ld hl, 0
    ld e, l
.loop:
    add hl, hl
    rl e
    jr c, .saturate
    sla c
    jr nc, .next
    ld a, [wTempo]
    add l
    ld l, a
    ld a, [wTempo + 1]
    adc h
    ld h, a
    ld a, [wTempo + 2]
    adc e
    jr c, .saturate
    ld e, a
.next:
    dec b
    jr nz, .loop
    jr .store
.saturate:
    ld hl, $FFFF
    ld e, l
.store:
    ld a, e
    tr_set tGateAhead + 2
    ld a, h
    tr_set tGateAhead + 1
    ld a, l
    tr_set tGateAhead
    ld a, 1
    tr_set tGateLen
    ret

UpdateTrack:
    ; Runs once a frame, so envelopes and sweeps advance once a frame.
    call FrameGate
    ; A static track only counts its envelopes down: every output field keeps
    ; the value of the last full update.
    tr_get tStatic
    and a
    jp z, .full
    tr_get tFlags
    and 6
    jp nz, .full            ; key-on or key-off this frame
    tr_get tEnvOff
    and a
    jr nz, .static          ; envelopes are not running
    ; Count the running entries down. An entry that ends this
    ; frame needs the full update: the counts already taken are given back,
    ; as RunEnvelope counts every envelope there.
    ld h, d
    count_env tVEnv, .fullV
    count_env tFEnv, .fullF
    count_env tNEnv, .fullN
    count_env tTEnv, .fullT
    jr .static
.fullT:
    uncount_env tNEnv
.fullN:
    uncount_env tFEnv
.fullF:
    uncount_env tVEnv
.fullV:
    jp .full
.static:
    tr_get tEnvTrigger
    and 2                   ; no entry starts: keep only the explicit he bit
    tr_set tEnvTrigger
    ld a, 1
    tr_set tQuiet
    ret
.envelopesOff:
    tr_get tNoiseMode
    tr_set tOutNoiseMode
    tr_get tTone
    tr_set tOutTone
    jp .calculate
.full:
    xor a
    tr_set tQuiet
    ldh [hNoteOffset], a
    ldh [hPitchOffset], a
    tr_set tEnvTrigger
    tr_set tOutAudible
    tr_get tRegisterEnv
    bit 1, a
    jr z, .registerReady
    and 1
    tr_set tRegisterEnv
    ld a, 1
    tr_set tEnvTrigger
.registerReady:
    tr_get tHEnv
    tr_set tOutHEnv
    tr_get tFlags
    and 1
    jr z, .volume           ; A = 0
    tr_get tVolumeMax
.volume:
    ldh [hEnvelopeVolume], a
    tr_get tEnvOff
    and a
    jp nz, .envelopesOff
    ; Disabled envelopes are skipped; a continuing entry returns its stored
    ; value inline, and RunEnvelope reads the table only when it changes.
    env_off tNEnv
    jr z, .pitch
    env_stored tNEnv, .noteTable
    jr .noteValue
.noteTable:
    ld a, tNEnv
    call RunEnvelope
.noteValue:
    ldh [hNoteOffset], a
.pitch:
    env_off tFEnv
    jr z, .tone
    env_stored tFEnv, .pitchTable
    jr .pitchValue
.pitchTable:
    ld a, tFEnv
    call RunEnvelope
.pitchValue:
    ldh [hPitchOffset], a
.tone:
    env_off tTEnv
    jr z, .toneOff
    env_stored tTEnv, .toneTable
    tr_set tOutTone
    ld l, tEnvCache + tTEnv / 8 - tVEnv / 8
    ld a, [hl]              ; the entry's mode
    jr .toneHardware
.toneTable:
    ld a, $FF
    ldh [hEnvHardware], a
    ld a, tTEnv
    call RunEnvelope
    tr_set tOutTone
    ldh a, [hEnvHardware]
.toneHardware:
    cp $10
    ld a, 0
    jr nz, .toneMode
    inc a
.toneMode:
    tr_set tOutNoiseMode
    jr .volumeEnv
.toneOff:
    ; Without a tone envelope the track's tone is output.
    tr_get tNoiseMode
    tr_set tOutNoiseMode
    tr_get tTone
    tr_set tOutTone
.volumeEnv:
    env_off tVEnv
    jr z, .calculate
    env_stored tVEnv, .volumeTable
    ld c, a
    ld l, tEnvCache
    ld a, [hl]              ; the entry's he setting
    cp $FF
    jr z, .hardwareReady
    tr_set tOutHEnv
    ld b, 2                 ; Explicit he, but do not restart held entries.
    jr .hardwareFlags
.volumeTable:
    ld a, $FF
    ldh [hEnvHardware], a
    ld a, tVEnv
    call RunEnvelope
    ld c, a
    ldh a, [hEnvHardware]
    cp $FF
    jr z, .hardwareReady
    tr_set tOutHEnv
    ldh a, [hEnvMode]
    and a
    ld b, 2                 ; Explicit he, but do not restart held entries.
    jr z, .hardwareFlags
    inc b
.hardwareFlags:
    tr_get tEnvTrigger
    or b
    tr_set tEnvTrigger
.hardwareReady:
    ld a, c
    ldh [hEnvelopeVolume], a
.calculate:
    tr_get tDevice
    cp DEV_WAVE
    jr z, .waveVolume
    ; Pulse/noise: round(track * envelope / 15).
    ldh a, [hEnvelopeVolume]
    swap a
    ld c, a
    tr_get tVolume
    or c
    ld c, a
    ld b, 0
    ld hl, VolumeTable
    jr .scaleVolume
.waveVolume:
    ; Wave: both operands and the result are native 0..3 levels.
    ldh a, [hEnvelopeVolume]
    add a
    add a
    ld c, a
    tr_get tVolume
    or c
    ld c, a
    ld b, 0
    ld hl, WaveVolumeScale
.scaleVolume:
    add hl, bc
    ld a, [hl]
    tr_set tOutVolume
    call EffectiveNote
    ld c, a
    ; Pulse and wave periods depend only on the note, detune, pitch offset and
    ; frequency shift unless a sweep is running; reuse the last result.
    xor a
    ldh [hPeriodKey], a
    tr_get tDevice
    cp DEV_NOISE
    jp z, .noisePeriod
    ld b, a                 ; B = device until the period table is chosen
    tr_get tEnvOff
    and a
    jr nz, .cacheable       ; no sweep, and the pitch offset is 0
    tr_get tSweepOn
    and a
    jr nz, .compute
.cacheable:
    ld a, c
    inc a
    ldh [hPeriodKey], a
    ld h, d
    ld l, tPerNote
    cp [hl]
    jr nz, .compute
    tr_get tDetune
    ld l, tPerDetune
    cp [hl]
    jr nz, .compute
    ldh a, [hPitchOffset]
    ld l, tPerPitch
    cp [hl]
    jr nz, .compute
    tr_get tFShift
    ld l, tPerShift
    cp [hl]
    jr nz, .compute
    ld l, tPerPeriod
    ld a, [hli]
    ld b, [hl]
    ld c, a
    jp .audible
.compute:
    ; Pulse or wave: C = note -> BC = period from the device's table.
    ld a, b
    cp DEV_WAVE
    ld hl, PulsePeriods
    jr nz, .periodTable
    ld hl, WavePeriods
.periodTable:
    ld a, c
    add a
    ld c, a
    ld b, 0
    add hl, bc
    ld a, [hli]
    ld c, a
    ld b, [hl]
    ld a, b
    cp $FF
    jr nz, .period
    ; Below the channel's hardware range: silent.
    xor a
    tr_set tOutVolume
    ld bc, 0
    jr .store
.noisePeriod:
    ld a, c
    call NoisePeriod
    jr .audible
.period:
    tr_get tEnvOff
    and a
    jr nz, .detune
    tr_get tSweepOn
    and a
    jr z, .detune
    call AdvanceSweep
    tr_word tSweepCur
.detune:
    ; BC += signed detune, then signed pitch offset << frequency shift; each
    ; is skipped when 0.
    tr_get tDetune
    and a
    jr z, .pitchPeriod
    ld l, a
    rla
    sbc a
    ld h, a
    add hl, bc
    ld b, h
    ld c, l
.pitchPeriod:
    ldh a, [hPitchOffset]   ; 0 while the envelopes are off
    and a
    jr z, .clamp
    ld l, a
    rla
    sbc a
    ld h, a
    tr_get tFShift
    and a
    jr z, .addPitch
.shift:
    add hl, hl
    dec a
    jr nz, .shift
.addPitch:
    add hl, bc
    ld b, h
    ld c, l
.clamp:
    ; Not clamped: detune and pitch envelopes must keep the period in 0..$7FF.
    ldh a, [hPeriodKey]
    and a
    jr z, .audible
    ld h, d
    ld l, tPerNote
    ldh a, [hPeriodKey]
    ld [hli], a
    tr_get tDetune
    ld [hli], a             ; tPerDetune
    ldh a, [hPitchOffset]
    ld [hli], a             ; tPerPitch
    tr_get tFShift
    ld [hli], a             ; tPerShift
    ld a, c
    ld [hli], a             ; tPerPeriod
    ld [hl], b
.audible:
    ; A nonzero volume is audible; otherwise UpdateAudible checks for a rising
    ; hardware envelope. Keeps BC.
    tr_get tOutVolume
    and a
    jr z, .quiet
    ld a, 1
    tr_set tOutAudible
    jr .store
.quiet:
    call UpdateAudible
.store:
    tr_store_word tPeriod
    ; A running sweep moves the period every frame.
    tr_get tEnvOff
    and a
    ld a, 1
    jr nz, .setStatic
    tr_get tSweepOn
    xor 1
.setStatic:
    tr_set tStatic
    ret

; Keep an increasing hardware envelope audible even with initial volume zero.
UpdateAudible:
    tr_get tOutVolume
    and a
    jr nz, .audible
    tr_get tDevice
    cp DEV_WAVE
    ret z
    tr_get tVolume
    and a
    jr nz, .hardware
    tr_get tRegisterEnv
    bit 0, a
    ret z
.hardware:
    tr_get tOutHEnv
    cp 9                    ; Increasing, nonzero pace ($09..$0F).
    ret c
    tr_get tFlags
    bit 0, a
    jr nz, .audible
    tr_get tEnvTrigger
    bit 1, a                ; A release stage may explicitly request a rise.
    ret z
.audible:
    ld a, 1
    tr_set tOutAudible
    ret

; tBaseNote + signed note envelope in 8 bits: negative -> 0, above 107 -> 107.
; Uses C and E.
EffectiveNote:
    ld e, tBaseNote
    ld a, [de]
    ld c, a
    ldh a, [hNoteOffset]
    add c
    cp 108
    ret c
    rla                     ; carry = sign
    ld a, 107
    ret nc
    xor a
    ret
SignedHL:
    ld l, a
    ld h, 0
    bit 7, a
    ret z
    dec h
    ret
AddSignedPeriod:
    call SignedHL
    add hl, bc
    ld b, h
    ld c, l
    ret
ClampPeriod:
    bit 7, b
    jr z, .high
    ld bc, 0
    ret
.high:
    ld a, b
    cp 8
    ret c
    ld bc, $7FF
    ret

; A=note -> BC=GB period; carry set below the channel's hardware range.
NotePeriod:
    push af
    tr_get tDevice
    cp DEV_NOISE
    jr z, .noise
    cp DEV_WAVE
    ld hl, PulsePeriods
    jr nz, .table
    ld hl, WavePeriods
.table:
    pop af
    add a
    ld c, a
    ld b, 0
    add hl, bc
    ld a, [hli]
    ld c, a
    ld b, [hl]
    ld a, b
    cp $FF
    jr z, .invalid
    and a
    ret
.invalid:
    scf
    ret
.noise:
    pop af
    call NoisePeriod
    and a
    ret
; A = note -> BC = NR43 value: the tone envelope's direct value, or the table.
NoisePeriod:
    ld c, a
    ld b, 0
    tr_get tOutNoiseMode
    and a
    jr z, .table
    tr_get tOutTone
    ld c, a
    ret
.table:
    ld a, c
    and $3F
    ld c, a
    ld hl, NoisePeriods
    add hl, bc
    ld c, [hl]
    ret

; Sweep operates on period values, automatically choosing target direction.
InitSweep:
    tr_get tSweepOn
    and a
    ret z
.on:
    xor a
    ldh [hNoteOffset], a
    call EffectiveNote
    push af
    call NotePeriod
    tr_store_word tSweepCur
    tr_get tSweepEnd
    ld l, a
    ld h, 0
    bit 7, a
    jr z, .offset
    dec h
.offset:
    pop af
    ld c, a
    ld b, 0
    add hl, bc
    bit 7, h
    jr z, .high
    ld a, 0
    jr .target
.high:
    ld a, h
    and a
    jr nz, .top
    ld a, l
    cp 108
    jr c, .target
.top:
    ld a, 107
.target:
    call NotePeriod
    call ClampPeriod
    tr_store_word tSweepTarget
    tr_get tSweepDelay
    tr_set tSweepCount
    ret
AdvanceSweep:
    tr_get tFlags
    bit 1, a
    ret nz
    tr_get tSweepCount
    and a
    jr z, .step
    dec a
    tr_set tSweepCount
    ret
.step:
    call CalculateSweepMagnitude
    ld a, c
    ld [wSweepMagnitude], a
    ld a, b
    ld [wSweepMagnitude + 1], a
    tr_word tSweepCur
    push bc
    tr_word tSweepTarget
    ld h, b
    ld l, c
    pop bc
    ld a, b
    cp h
    jr c, .up
    jr nz, .down
    ld a, c
    cp l
    ret z
    jr c, .up
.down:
    push hl
    push bc
    call LoadSweepMagnitude
    pop hl
    ld a, l
    sub c
    ld l, a
    ld a, h
    sbc b
    ld h, a
    pop bc ; BC target, HL candidate
    jr c, .target
    ld a, h
    cp b
    jr c, .target
    jr nz, .candidate
    ld a, l
    cp c
    jr c, .target
    jr .candidate
.up:
    push hl
    push bc
    call LoadSweepMagnitude
    pop hl
    add hl, bc
    pop bc
    ld a, h
    cp b
    jr c, .candidate
    jr nz, .target
    ld a, l
    cp c
    jr nc, .target
.candidate:
    ld b, h
    ld c, l
.target:
    tr_store_word tSweepCur
    ret

; BC = movement in GB period units, DE = track. Called only once per video frame.
; $8001..$8007: Fami shift speed. $4001..$4007: one unit every N frames.
; $0001..$07FF: original v1 fixed increment (binary compatibility).
CalculateSweepMagnitude:
    tr_word tSweepStep
    ld a, b
    cp $80
    jr z, .shift
    cp $40
    ret nz
    ld a, c
    dec a
    tr_set tSweepCount
    ld bc, 1
    ret
.shift:
    ld a, c
    add 2
    push af
    tr_word tSweepCur
    tr_get tDetune
    call AddSignedPeriod
    call ClampPeriod
    ; GB register is an up-counter reload: use its complementary timer period.
    ; This corresponds to the descending timer used by the NES pulse channels.
    ld hl, $0800
    ld a, l
    sub c
    ld l, a
    ld a, h
    sbc b
    ld h, a
    pop af
.loop:
    srl h
    rr l
    dec a
    jr nz, .loop
    ld b, h
    ld c, l
    ld a, b
    or c
    ret nz
    inc c
    ret
LoadSweepMagnitude:
    ld a, [wSweepMagnitude]
    ld c, a
    ld a, [wSweepMagnitude + 1]
    ld b, a
    ret

; Write each device from the owner drv_main selected in wNewOwner. The devices
; are expanded with their own addresses; the writers get C = LOW(NRx2).
MACRO write_device ; \1 = device
    DEF ENV_REG = SHADOW_VOLUME + (\1) * SHADOW_STRIDE
    ld hl, wOwners + (\1)
    ld a, [wNewOwner + (\1)]
    cp [hl]
    ld [hl], a
    ld b, 0
    jr z, .same\@
    inc b                   ; a new owner restarts the device
.same\@:
    cp $FF
    jr nz, .owned\@
    ; No owner: silence the device once.
    ld hl, wApuShadow + ENV_REG
    ld a, [hl]
    and a
    jr z, .done\@
    xor a
    ld [hl], a
    IF (\1) == DEV_WAVE
        ldh [rNR32], a
    ELSE
        ld a, $08
        ldh [$FF00 + ENV_REG], a
        ld a, $80
        ldh [$FF00 + ENV_REG + 2], a
    ENDC
    jr .done\@
.owned\@:
    add HIGH(wTracks)
    ld d, a
    ld a, \1
    ldh [hDevice], a
    tr_get tFlags
    and 2                   ; key-on
    jr z, .flags\@
    ld b, 1
.flags\@:
    ld a, b
    ldh [hTrigger], a
    tr_get tPanMask
    ld hl, hOutputPan
    or [hl]
    ld [hl], a
    ; The same owner after a static update would write the cached values again.
    ld a, b
    and a
    jr nz, .write\@
    tr_get tQuiet
    and a
    jr nz, .done\@
.write\@:
    ld c, ENV_REG
    IF (\1) == DEV_PULSE1
        call WritePulse1
    ELIF (\1) == DEV_PULSE2
        call WritePulse
    ELIF (\1) == DEV_WAVE
        call WriteWave
    ELSE
        call WriteNoise
    ENDC
.done\@:
ENDM

WriteAPU:
    xor a
    ldh [hOutputPan], a
    FOR DEVICE, 4
        write_device DEVICE
    ENDR
    ldh a, [hOutputPan]
    ld hl, rNR51
    cp [hl]
    ret z
    ld [hl], a
    ret

; Pulse 1: a new NR10 sweep retriggers the device. C = LOW(rNR12).
WritePulse1:
    tr_get tHSwp
    ld hl, wApuShadow + LOW(rNR10)
    cp [hl]
    jr z, WritePulse
    ld [hl], a
    ldh [rNR10], a
    ld a, 1
    ldh [hTrigger], a
; C = LOW(NRx2) of a pulse device.
WritePulse:
    tr_get tOutTone
    and 3
    rrca
    rrca
    dec c
    ldh [c], a              ; NRx1
    inc c
    call WriteEnvelopeRegister
    jp WritePeriodRegister

; C = LOW(NRx2); keeps C and D.
WriteEnvelopeRegister:
    tr_get tEnvTrigger
    rrca                    ; bit0: restart on stage entry
    jr nc, .volume
    ld a, 1
    ldh [hTrigger], a
.volume:
    tr_get tOutVolume
    swap a
    ld b, a
    tr_get tOutHEnv
    or b
    ld b, a
    ; $08 keeps the DAC enabled when software volume is zero.
    and $F8
    jr nz, .compare
    ld b, $08
.compare:
    ld h, HIGH(wApuShadow)
    ld l, c
    ld a, b
    cp [hl]
    jr nz, .write
    ldh a, [hTrigger]
    and a
    ret z
    ld a, b
.write:
    ld [hl], a
.register:
    ldh [c], a
    ld a, 1
    ldh [hTrigger], a
    ret

; C = LOW(rNR42).
WriteNoise:
    ; Changing LFSR width requires retriggering to avoid hardware lockup.
    tr_get tOutNoiseMode
    and a
    tr_get tOutTone
    jr z, .width
    rrca
    rrca
    rrca
.width:
    and 1
    ld hl, wApuShadow + LOW(rNR41)
    cp [hl]
    jr z, .same
    ld [hl], a
    ld a, 1
    ldh [hTrigger], a
.same:
    call WriteEnvelopeRegister
    jp WritePeriodRegister

WriteWave:
    tr_get tOutTone
    ld c, a
    ld a, [wWaveCount]
    cp c
    jp z, .invalid
    jp c, .invalid
    push bc
    tr_get tOutVolume
    add LOW(WaveVolumes)
    ld l, a
    adc HIGH(WaveVolumes)
    sub l
    ld h, a
    ld c, [hl]
    ld a, [wApuShadow + LOW(rNR32)]
    cp c
    jr z, .volumeReady
    ld a, c
.volumeWrite:
    ldh [rNR32], a
    ld [wApuShadow + LOW(rNR32)], a
.volumeReady:
    pop bc
    ld a, [wLoadedWave]
    cp c
    jr z, .unchanged
    ld a, c
    ld [wLoadedWave], a
    ld l, a
    ld h, 0
    REPT 4
        add hl, hl
    ENDR
    ld a, [wWaveBank]
    ld [rROMB0], a
    ld a, [wWaveTable]
    ld c, a
    ld a, [wWaveTable + 1]
    ld b, a
    add hl, bc
    ; Prepare the pointer, period and cache while the old wave still plays.
    push hl
    ld a, 1
    ldh [hTrigger], a
    call PrepareWaveTrigger
    pop hl
    push af
    and $BB                 ; Disconnect only CH3 from both mixer outputs.
    ldh [rNR51], a
    xor a
.suspend:
    ldh [rNR30], a
    ; GBMC uses this short DMG stop delay before its unrolled RAM transfer.
    nop
    nop
.copy:
    FOR OFFSET, 16
        ld a, [hli]
        ldh [$FF30 + OFFSET], a
    ENDR
.trigger:
    ; Keep DAC enable and the trigger adjacent to the completed transfer.
    ld a, $80
    ldh [rNR30], a
    ld a, c
    ldh [rNR33], a
    ld a, b
    or $80
.period:
    ldh [rNR34], a
.resume:
    pop af
    ldh [rNR51], a
    ret
.unchanged:
    ldh a, [hTrigger]
    and a
    ld c, LOW(rNR32)
    jp z, WritePeriodRegister
    call PrepareWaveTrigger
    push af
    and $BB
    ldh [rNR51], a
    xor a
.retrigger:
    ; Same-wave key-ons still stop CH3 to prevent DMG retrigger corruption.
    ldh [rNR30], a
    jr .trigger
.invalid:
    xor a
    ldh [rNR32], a
    ld a, ERR_VALUE
    ld [wLastError], a
    jp FinishTrack

; Return BC=period, A=current pan. Do all bookkeeping before stopping CH3.
PrepareWaveTrigger:
    tr_word tPeriod
    ld a, c
    ld [wApuShadow + LOW(rNR33)], a
    ld a, b
    ld [wApuShadow + LOW(rNR34)], a
    ldh a, [rNR51]
    ret

; C = LOW(NRx2). Writes NRx3/NRx4 when the period changed or hTrigger is set.
WritePeriodRegister:
    ld e, tPeriod + 1
    ld a, [de]
    ld b, a
    ld a, c
    cp LOW(rNR42)
    ld e, tPeriod
    ld a, [de]
    jr nz, .cache
    ld l, a
    tr_get tOutNoiseMode
    and a
    ld a, l
    jr nz, .cache
    tr_get tOutTone
    and 1
    add a
    add a
    add a                   ; LFSR width: NR43 bit 3
    or l
.cache:
    ld e, a                 ; E = low byte; no more track fields are read
    ld h, HIGH(wApuShadow)
    ld l, c
    inc l                   ; NRx3
    cp [hl]
    jr nz, .write
    inc l
    ld a, b
    cp [hl]
    dec l
    jr nz, .write
    ldh a, [hTrigger]
    and a
    ret z
.write:
    ld [hl], e
    inc l
    ld [hl], b
    inc c
    ld a, e
    ldh [c], a              ; NRx3
    inc c
    ldh a, [hTrigger]
    and a
    ld a, b
    jr z, .high
    or $80
    ldh [c], a              ; NRx4 with trigger
    ld a, l
    add SHADOW_KEYON - LOW(rNR14)
    ld l, a
    ld [hl], 1
    ret
.high:
    ldh [c], a
    ret

PanTable:
    db $00, $01, $10, $11
    db $00, $02, $20, $22
    db $00, $04, $40, $44
    db $00, $08, $80, $88
WaveVolumes:
    db $00, $60, $40, $20 ; 0=mute, 1=25%, 2=50%, 3=100%.
WaveVolumeScale:
    ; round(track * envelope / 3); rows=envelope, columns=track.
    db 0, 0, 0, 0
    db 0, 0, 1, 1
    db 0, 1, 1, 2
    db 0, 1, 2, 3
INCLUDE "periods.inc"
