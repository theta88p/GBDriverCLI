; GBDriverCLI bytecode v2. Music data starts at $4000 of its first ROM bank and
; may span banks. Pointers are far: dw address ($4000..$7FFF), db bank offset.
IF !DEF(GB_DRIVER_INC)
DEF GB_DRIVER_INC EQU 1
DEF MAX_TRACK EQU 8
DEF MAX_LOOP EQU 3
DEF MAX_TEMPO EQU 16 ; ticks per frame, exclusive; the compiler checks it too
; Each track record starts a 256-byte page, so D selects the track and a field
; is read with "ld e, field / ld a, [de]". Only the first TRACK_FIELDS bytes
; belong to the record; the driver keeps its own state after track 0's.
DEF TRACK_SIZE EQU 256
DEF TRACK_FIELDS EQU 128
DEF DEV_PULSE1 EQU 0
DEF DEV_PULSE2 EQU 1
DEF DEV_WAVE EQU 2
DEF DEV_NOISE EQU 3
DEF CMD_REST EQU $6C
DEF CMD_LOOP EQU $6D
DEF CMD_NEXT EQU $6E
DEF CMD_BREAK EQU $6F
DEF CMD_GATE EQU $70
DEF CMD_SHIFT EQU $71
DEF CMD_KEY EQU $72
DEF CMD_SLUR EQU $73
DEF CMD_TONE EQU $74
DEF CMD_TEMPO EQU $75
DEF CMD_PLAY EQU $76
DEF CMD_VENV EQU $77
DEF CMD_VENV_OFF EQU $78
DEF CMD_FENV EQU $79
DEF CMD_FENV_OFF EQU $7A
DEF CMD_NENV EQU $7B
DEF CMD_NENV_OFF EQU $7C
DEF CMD_TENV EQU $7D
DEF CMD_TENV_OFF EQU $7E
DEF CMD_END EQU $7F
DEF CMD_REST_LEN EQU $EC
DEF CMD_FOREVER EQU $ED
DEF CMD_LENGTH EQU $EE
DEF CMD_VOLUME EQU $EF
DEF CMD_FSHIFT EQU $F0
DEF CMD_DETUNE EQU $F1
DEF CMD_HSWEEP EQU $F2
DEF CMD_HENV EQU $F3
DEF CMD_SWEEP EQU $F4
DEF CMD_SWEEP_OFF EQU $F5
DEF CMD_ENV_OFF EQU $F6
DEF CMD_WRITE EQU $F7
DEF CMD_CALL EQU $F8
DEF CMD_PAN EQU $F9
DEF CMD_MASTER EQU $FA
DEF CMD_REGISTER_ENV EQU $FB
DEF CMD_NOISE_REGISTER EQU $FC
DEF CMD_BANK EQU $FD ; continue at $4000 of the next bank
DEF GBD_VERSION EQU 2
DEF MUSIC_START EQU $4000
; MBC ROM bank select (MBC1/MBC5 low bits, GBS players).
DEF rROMB0 EQU $2000
DEF ERR_HEADER EQU 1
DEF ERR_SONG EQU 2
DEF ERR_TRACK EQU 3
DEF ERR_COMMAND EQU 4
DEF ERR_STACK EQU 5
DEF ERR_VALUE EQU 7
DEF rNR10 EQU $FF10
DEF rNR11 EQU $FF11
DEF rNR12 EQU $FF12
DEF rNR13 EQU $FF13
DEF rNR14 EQU $FF14
DEF rNR21 EQU $FF16
DEF rNR22 EQU $FF17
DEF rNR23 EQU $FF18
DEF rNR24 EQU $FF19
DEF rNR30 EQU $FF1A
DEF rNR31 EQU $FF1B
DEF rNR32 EQU $FF1C
DEF rNR33 EQU $FF1D
DEF rNR34 EQU $FF1E
DEF rNR41 EQU $FF20
DEF rNR42 EQU $FF21
DEF rNR43 EQU $FF22
DEF rNR44 EQU $FF23
DEF rNR50 EQU $FF24
DEF rNR51 EQU $FF25
DEF rNR52 EQU $FF26
DEF rIF EQU $FF0F
DEF rIE EQU $FFFF
DEF rBGP EQU $FF47
; Track record; DE points to the current record throughout the engine.
DEF tActive EQU 0
DEF tDevice EQU 1
DEF tPtr EQU 2
DEF tLength EQU 4
DEF tGateCtr EQU 5
DEF tDefLen EQU 6
DEF tGate EQU 7
DEF tNote EQU 8
DEF tVolume EQU 9
DEF tOutVolume EQU 10
DEF tTone EQU 11
DEF tOutTone EQU 12
DEF tKey EQU 13
DEF tDetune EQU 14
DEF tPan EQU 15
DEF tFlags EQU 16 ; bit0 held, bit1 key-on, bit2 key-off, bit3 slur
DEF tForever EQU 17
DEF tDepth EQU 19
DEF tPeriod EQU 20
DEF tHSwp EQU 22
DEF tHEnv EQU 23
DEF tFShift EQU 24
DEF tEnvOff EQU 25
DEF tSweepOn EQU 26
DEF tSweepEnd EQU 27
DEF tSweepDelay EQU 28
DEF tSweepStep EQU 29 ; legacy increment or tagged Fami-style speed
DEF tSweepCount EQU 31
DEF tSweepCur EQU 32
DEF tSweepTarget EQU 34
DEF tOutHEnv EQU 36 ; effective hardware envelope after the software volume stage
DEF tEnvTrigger EQU 37 ; bit0 restart on stage entry, bit1 explicit stage he setting
DEF tOutAudible EQU 38 ; includes a zero-volume hardware attack that can rise
DEF tRegisterEnv EQU 39 ; bit0 register-style volume, bit1 pending restart
; Envelope: pointer(2), delay, position, counter, value, enabled, bank.
DEF tVEnv EQU 40
DEF tFEnv EQU 48
DEF tNEnv EQU 56
DEF tTEnv EQU 64
DEF tNoiseMode EQU 72 ; 1: tTone holds an absolute NR43 byte
DEF tOutNoiseMode EQU 73 ; effective tone after the tone envelope
; Period cache of pulse and wave tracks without a running sweep: the inputs of
; the last computed period and the result. tPerNote is note + 1; 0 is empty.
DEF tPerNote EQU 74
DEF tPerDetune EQU 75
DEF tPerPitch EQU 76
DEF tPerShift EQU 77
DEF tPerPeriod EQU 78
; Q caches length and result. q uses tGateLen as a valid flag for tGateAhead.
DEF tGateLen EQU 80
DEF tGateOut EQU 81
DEF eDelay EQU 2
DEF ePos EQU 3
DEF eCount EQU 4
DEF eValue EQU 5
DEF eOn EQU 6
DEF eBank EQU 7
; Stack slot: count (0=call), body/return pointer(2), exit pointer(2),
; body/return bank, exit bank.
DEF tStack EQU 82
DEF STACK_SLOT EQU 7
DEF sBodyBank EQU 5
DEF sExitBank EQU 6
DEF tBank EQU tStack + MAX_LOOP * STACK_SLOT ; bank of tPtr
DEF tForeverBank EQU tBank + 1
; Last hEnvHardware of each envelope (tVEnv, tFEnv, tNEnv, tTEnv), for the
; frames that reuse the current entry without reading the table.
DEF tEnvCache EQU tForeverBank + 1
; Nonzero when the last UpdateTrack result repeats while no sequence byte is
; read, no key-on/off happens and no envelope entry ends (no running sweep).
DEF tStatic EQU tEnvCache + 4
; Nonzero when this frame took the static path: the device writes would repeat.
DEF tQuiet EQU tStatic + 1
; NR51 bits of tPan for this track's device.
DEF tPanMask EQU tQuiet + 1
; Note + signed transpose of the last note read, signed 8-bit and not clamped:
; the note envelope is added in 8 bits and the sum is clamped to 0..107.
DEF tBaseNote EQU tPanMask + 1
ASSERT tVEnv == 40 && tFEnv == 48 && tNEnv == 56 && tTEnv == 64
ASSERT tGateOut + 1 <= tStack
; Channel-native volume maximum (15, or 3 for the wave channel), set with the device.
DEF tVolumeMax EQU tBaseNote + 1
; Track settings suspended by a direct vr register override.
DEF tSavedVolume EQU tVolumeMax + 1
DEF tSavedHEnv EQU tSavedVolume + 1
; Cached 8.16 tick distance to look ahead for a q gate.
DEF tGateAhead EQU tSavedHEnv + 1
ASSERT tGateAhead + 3 <= TRACK_FIELDS
; wApuShadow is page aligned and indexed by the low byte of an APU register,
; so a device's entries are found from its NRx2 address (5 apart per device).
; Volume: last NRx2 (NR32 for the wave). Key-on: set to 1 when the device is
; triggered; a display clears it to follow the hardware envelope.
DEF SHADOW_VOLUME EQU LOW(rNR12)
DEF SHADOW_KEYON EQU LOW(rNR14) + $10
DEF SHADOW_STRIDE EQU 5
DEF SHADOW_SIZE EQU SHADOW_KEYON + 3 * SHADOW_STRIDE + 1
; Field access through DE: D is the record page, E becomes the field. These
; keep HL and every flag.
MACRO tr_get
    ld e, \1
    ld a, [de]
ENDM
MACRO tr_set
    ld e, \1
    ld [de], a
ENDM
MACRO tr_word
    ld e, \1
    ld a, [de]
    ld c, a
    ld e, (\1) + 1
    ld a, [de]
    ld b, a
ENDM
MACRO tr_store_word
    ld e, \1
    ld a, c
    ld [de], a
    ld e, (\1) + 1
    ld a, b
    ld [de], a
ENDM
ASSERT TRACK_SIZE == 256
; Z if the envelope at track field \1 is off.
MACRO env_off
    ld e, (\1) + eOn
    ld a, [de]
    and a
ENDM
; Far pointer in music data: the address in the switchable window, then the
; bank relative to the bank of MusicData (the header).
MACRO far
    dw \1
    db BANK(\1) - BANK(MusicData)
ENDM
; A = next sequence byte at BC; advances BC. A bank ends with CMD_BANK, so
; BC never leaves the window.
MACRO read_seq
    ld a, [bc]
    inc bc
ENDM
; tPtr = BC, the sequence after the note or rest. Keeps HL.
MACRO save_seq
    ld e, tPtr
    ld a, c
    ld [de], a
    inc e
    ld a, b
    ld [de], a
ENDM
; One wave of the wave table: 16 bytes of 32 4-bit samples, high nibble first.
; The bytes are also recorded as WAVE_<wave>_<byte> (WAVE_COUNT waves) so a
; player can derive data such as graphs from them while assembling.
MACRO wave_data
    ASSERT _NARG == 16, "wave_data takes 16 bytes"
    IF !DEF(WAVE_COUNT)
        DEF WAVE_COUNT = 0
    ENDC
    FOR WAVE_I, 16
        db \1
        DEF WAVE_{d:WAVE_COUNT}_{d:WAVE_I} = \1
        SHIFT
    ENDR
    DEF WAVE_COUNT += 1
ENDM
ENDC
