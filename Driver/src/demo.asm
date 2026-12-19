; Original four-channel demonstration, 96 ticks per whole note, ~120 BPM.
SECTION "Demo music", ROMX[MUSIC_START], BANK[1]
MusicData::
    db "GBD", GBD_VERSION
    db 1, 2
    far DemoWaves
    far DemoSong
DemoSong:
    db 0, DEV_PULSE1
    far DemoLead
    db 12
    db 1, DEV_PULSE2
    far DemoHarmony
    db 24
    db 2, DEV_WAVE
    far DemoBass
    db 24
    db 3, DEV_NOISE
    far DemoDrums
    db 6
    db $FF
DemoLead:
    db CMD_TEMPO
    dw $CDBC ; 120 BPM at 96 ticks per whole note
    db 0
    db CMD_TONE, 2, CMD_VOLUME, 12, CMD_GATE, $C6, CMD_PAN, 2
    db CMD_VENV
    far LeadEnvelope
    db 0
    db CMD_FOREVER
    db 48, 52, 55, 60, 59, 55, 52, 50
    db 53, 57, 60, 65, 64, 60, 57, 55
    db CMD_END
DemoHarmony:
    db CMD_TONE, 1, CMD_VOLUME, 7, CMD_GATE, $C6, CMD_PAN, 1
    db CMD_FOREVER
    db 40, 43, 40, 43, 41, 45, 41, 45
    db CMD_END
DemoBass:
    db CMD_TONE, 0, CMD_VOLUME, 3, CMD_GATE, $C7
    db CMD_FOREVER
    db CMD_LOOP, 2
    far .after
    db 24, 31, CMD_NEXT
.after:
    db 29, 36, 29, 36
    db CMD_END
DemoDrums:
    db CMD_TONE, 0, CMD_VOLUME, 8
    db CMD_VENV
    far DrumEnvelope
    db 0
    db CMD_FOREVER
    db CMD_CALL
    far .beat
    db CMD_CALL
    far .beat
    db CMD_END
.beat:
    db 20, CMD_REST, 48, CMD_REST, 28, CMD_REST, 48, CMD_REST
    db CMD_NEXT
LeadEnvelope:
    db 2, 3
    db 15, 2, 11, 0, 7, 2, 0, 0
DrumEnvelope:
    db 3, 4
    db 15, 1, 7, 1, 0, 0, 0, 0
DemoWaves:
    ; Triangle: 32 4-bit samples, high nibble first.
    wave_data $01, $23, $45, $67, $89, $AB, $CD, $EF, \
              $FE, $DC, $BA, $98, $76, $54, $32, $10
    ; Saw: selectable with CMD_TONE, 1 on channel 3.
    wave_data $00, $11, $22, $33, $44, $55, $66, $77, \
              $88, $99, $AA, $BB, $CC, $DD, $EE, $FF
