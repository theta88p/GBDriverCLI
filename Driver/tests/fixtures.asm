; Deterministic ROM fixtures for tests/test_driver.py.
SECTION "Test music", ROMX[MUSIC_START], BANK[1]
MusicData::
    db "GBD", GBD_VERSION
    db 50, 2
    far TestWaves
    far BasicSong
    far TimingSong
    far GateSong
    far SlurSong
    far LoopsSong
    far CallsSong
    far EnvelopesSong
    far SlowSong
    far FastSong
    far PrioritySong
    far WavesSong
    far NoiseSong
    far DetuneSong
    far SweepSong
    far UnknownSong
    far UnderflowSong
    far OverflowSong
    far BudgetSong
    far SwitchSong
    far BadWaveSong
    far AllTracksSong
    far BadDescriptorSong
    far VolumesSong
    far LowSong
    far FixedGateSong
    far RatioGateSong
    far HSweepSong
    far HEnvSong
    far DelayedEnvSong
    far CallBreakSong
    far NestedLoopsSong
    far ZeroLengthSong
    far PanMasterSong
    far DownSweepSong
    far KeyClampSong
    far WaveGateSong
    far TiedSweepSong
    far SlurEnvelopeSong
    far StressSong
    far LimitedWaveVolumeSong
    far BadWaveEnvelopeSong
    far SmoothWaveSong
    far RapidWaveSong
    far BadHardwareModeSong
    far BadHardwareWaveSong
    far BadHardwarePitchSong
    far BadHardwareReleaseSong
    far BadWaveRegisterSong
    far KeyReleaseSong
    far SubFrameSong
BasicSong:
    db 0, 0
    far Basic0
    db 200
    db 1, 1
    far Basic1
    db 200
    db 2, 2
    far Basic2
    db 200
    db 3, 3
    far Basic3
    db 200
    db $FF
TimingSong:
    db 0, 0
    far TimingTrack
    db 1
    db $FF
GateSong:
    db 0, 0
    far GateTrack
    db 1
    db $FF
SlurSong:
    db 0, 0
    far SlurTrack
    db 1
    db $FF
LoopsSong:
    db 0, 0
    far LoopsTrack
    db 1
    db $FF
CallsSong:
    db 0, 0
    far CallsTrack
    db 1
    db $FF
EnvelopesSong:
    db 0, 0
    far EnvelopesTrack
    db 1
    db $FF
SlowSong:
    db 0, 0
    far SlowTrack
    db 1
    db $FF
FastSong:
    db 0, 0
    far FastTrack
    db 1
    db $FF
PrioritySong:
    db 0, 0
    far Priority0
    db 1
    db 1, 0
    far Priority1
    db 1
    db $FF
WavesSong:
    db 0, 2
    far WavesTrack
    db 1
    db $FF
NoiseSong:
    db 0, 3
    far NoiseTrack
    db 1
    db $FF
DetuneSong:
    db 0, 0
    far DetuneTrack
    db 1
    db $FF
SweepSong:
    db 0, 0
    far SweepTrack
    db 1
    db $FF
UnknownSong:
    db 0, 0
    far UnknownTrack
    db 1
    db $FF
UnderflowSong:
    db 0, 0
    far UnderflowTrack
    db 1
    db $FF
OverflowSong:
    db 0, 0
    far OverflowTrack
    db 1
    db $FF
; Song kept for numbering: a command-only infinite loop now hangs the driver
; (the compiler rejects it), so the tests no longer play it.
BudgetSong:
    db 0, 0
    far BudgetTrack
    db 1
    db $FF
SwitchSong:
    db 0, 0
    far SwitchTrack
    db 1
    db $FF
BadWaveSong:
    db 0, 2
    far BadWaveTrack
    db 10
    db $FF
AllTracksSong:
    db 0, 0
    far AllTracks0
    db 255
    db 1, 1
    far AllTracks1
    db 255
    db 2, 2
    far AllTracks2
    db 255
    db 3, 3
    far AllTracks3
    db 255
    db 4, 0
    far AllTracks4
    db 255
    db 5, 1
    far AllTracks5
    db 255
    db 6, 2
    far AllTracks6
    db 255
    db 7, 3
    far AllTracks7
    db 255
    db $FF
BadDescriptorSong:
    db MAX_TRACK, 0
    far Basic0
    db 10
    db $FF
VolumesSong:
    db 0, 0
    far VolumesTrack
    db 1
    db $FF
LowSong:
    db 0, 0
    far LowTrack
    db 10
    db $FF
FixedGateSong:
    db 0, 0
    far FixedGateTrack
    db 1
    db $FF
RatioGateSong:
    db 0, 0
    far RatioGateTrack
    db 1
    db $FF
HSweepSong:
    db 0, 0
    far HSweepTrack
    db 1
    db $FF
HEnvSong:
    db 0, 0
    far HEnvTrack
    db 1
    db $FF
DelayedEnvSong:
    db 0, 0
    far DelayedEnvTrack
    db 1
    db $FF
CallBreakSong:
    db 0, 0
    far CallBreakTrack
    db 1
    db $FF
NestedLoopsSong:
    db 0, 0
    far NestedLoopsTrack
    db 1
    db $FF
ZeroLengthSong:
    db 0, 0
    far ZeroLengthTrack
    db 1
    db $FF
PanMasterSong:
    db 0, 0
    far PanMasterTrack
    db 1
    db $FF
DownSweepSong:
    db 0, 0
    far DownSweepTrack
    db 1
    db $FF
KeyReleaseSong:
    db 0, 0
    far KeyReleaseTrack
    db 1
    db $FF
KeyClampSong:
    db 0, 0
    far KeyClampTrack
    db 10
    db $FF
Basic0:
    db CMD_TONE, 2, 57, CMD_END
Basic1:
    db CMD_TONE, 2, 57, CMD_END
Basic2:
    db CMD_TONE, 0, 57, CMD_END
Basic3:
    db CMD_TONE, 0, 57, CMD_END
TimingTrack:
    db $80+48, 2, $80+50, 3, CMD_REST_LEN, 2, CMD_END
GateTrack:
    db CMD_GATE, $43, $80+57, 8, CMD_END
SlurTrack:
    db CMD_GATE, $42, $80+57, 3, CMD_SLUR, $80+60, 3, CMD_END
LoopsTrack:
    db CMD_LOOP, 2
    far .exit
    .body:
    db 48, CMD_BREAK, 50, CMD_NEXT
    .exit:
    db 52, CMD_END
CallsTrack:
    db CMD_CALL
    far .sub1
    db 55, CMD_END
    .sub1:
    db 48, CMD_CALL
    far .sub2
    db 52, CMD_NEXT
    .sub2:
    db 50, CMD_NEXT
EnvelopesTrack:
    db CMD_VENV
    far TestVEnv
    db 0, CMD_FENV
    far TestFEnv
    db 0, CMD_NENV
    far TestNEnv
    db 0, CMD_TENV
    far TestTEnv
    db 0, CMD_FSHIFT, 1, CMD_GATE, $84, $80+57, 8, CMD_END
SlowTrack:
    db CMD_TEMPO
    dw $8000
    db 0
    db CMD_VENV
    far SlowVEnv
    db 0, $80+57, 100, CMD_END
FastTrack:
    db CMD_TEMPO
    dw 0
    db 2
    db 48, 49, 50, 51, 52, 53, 54, 55, CMD_END
Priority0:
    db CMD_REST_LEN, 2, $80+60, 2, CMD_END
Priority1:
    db $80+48, 100, CMD_END
WavesTrack:
    db CMD_TONE, 0, $80+57, 3, CMD_TONE, 1, CMD_SLUR, $80+60, 3, CMD_FOREVER, $80+57, 3, CMD_END
NoiseTrack:
    db CMD_TONE, 0, $80+57, 3, CMD_TONE, 1, CMD_SLUR, $80+57, 3, CMD_END
DetuneTrack:
    db CMD_KEY, 9, CMD_DETUNE, 5, $80+48, 10, CMD_END
SweepTrack:
    db CMD_SWEEP, 12, 1
    dw 64
    db $80+57, 10, CMD_END
UnknownTrack:
    db $FF
UnderflowTrack:
    db CMD_NEXT
OverflowTrack:
    db CMD_LOOP, 2
    far .exit
    db CMD_LOOP, 2
    far .exit
    db CMD_LOOP, 2
    far .exit
    db CMD_LOOP, 2
    far .exit
    .exit:
    db CMD_END
BudgetTrack:
    db CMD_FOREVER, CMD_END
SwitchTrack:
    db CMD_PLAY, 0
BadWaveTrack:
    db CMD_TONE, 9, 57, CMD_END
AllTracks0:
    db CMD_TONE, 2, 57, CMD_END
AllTracks1:
    db CMD_TONE, 2, 57, CMD_END
AllTracks2:
    db CMD_TONE, 0, 57, CMD_END
AllTracks3:
    db CMD_TONE, 2, 57, CMD_END
AllTracks4:
    db CMD_TONE, 2, 57, CMD_END
AllTracks5:
    db CMD_TONE, 2, 57, CMD_END
AllTracks6:
    db CMD_TONE, 0, 57, CMD_END
AllTracks7:
    db CMD_TONE, 2, 57, CMD_END
VolumesTrack:
    db CMD_VOLUME, 15, 57, CMD_VOLUME, $11, 57, CMD_VOLUME, $FB, 57, CMD_VOLUME, $F1, 57, CMD_END
LowTrack:
    db 0, CMD_END
FixedGateTrack:
    db CMD_GATE, $81, $80+57, 8, CMD_END
RatioGateTrack:
    ; Same length twice (cached gate), then new gates with the same length and
    ; a ratio that rounds down (7 * 5 / 8 = 4).
    db CMD_GATE, $C4, $80+57, 8, $80+57, 8
    db CMD_GATE, $C7, $80+57, 8, CMD_GATE, $C5, $80+57, 7, CMD_END
HSweepTrack:
    db CMD_HSWEEP, $19, $80+57, 100, CMD_END
HEnvTrack:
    db CMD_HENV, 9, CMD_VOLUME, 4, $80+57, 100, CMD_END
DelayedEnvTrack:
    db CMD_VENV
    far SlowVEnv
    db 3, $80+57, 100, CMD_END
CallBreakTrack:
    db CMD_LOOP, 2
    far .exit
    db CMD_CALL
    far .sub
    db CMD_BREAK, 52, CMD_NEXT
    .exit:
    db 55, CMD_END
    .sub:
    db 48, CMD_NEXT
NestedLoopsTrack:
    db CMD_LOOP, 2
    far .outer
    db CMD_LOOP, 2
    far .inner
    db 48, CMD_NEXT
    .inner:
    db 50, CMD_NEXT
    .outer:
    db 52, CMD_END
ZeroLengthTrack:
    db CMD_LENGTH, 0, 57, CMD_END
PanMasterTrack:
    db CMD_PAN, 2, CMD_MASTER, $35, $80+57, 10, CMD_END
DownSweepTrack:
    db CMD_SWEEP, $F4, 0
    dw 200
    db $80+57, 10, CMD_END
KeyClampTrack:
    db CMD_KEY, $80, CMD_NENV
    far TestNEnv
    db 0, 57, CMD_END
; A transpose read before a rest does not move the releasing note.
KeyReleaseTrack:
    db CMD_VENV
    far SustainVEnv
    db 0, $80+57, 2, CMD_KEY, 12, CMD_REST_LEN, 4, CMD_END
SustainVEnv: db 2, 3, 15, 0, 15, 0, 10, 0
TestVEnv: db 2, 3, 15, 1, 8, 0, 0, 0
TestFEnv: db 1, 2, 2, 0, 0, 0
TestNEnv: db 1, 2, 12, 0, 0, 0
TestTEnv: db 1, 2, 1, 0, 2, 0
SlowVEnv: db 3, 4, 15, 1, 10, 1, 5, 0, 0, 0
TestWaves:
    db $01, $23, $45, $67, $89, $AB, $CD, $EF
    db $FE, $DC, $BA, $98, $76, $54, $32, $10
    db $00, $11, $22, $33, $44, $55, $66, $77
    db $88, $99, $AA, $BB, $CC, $DD, $EE, $FF
WaveGateSong:
    db 0, DEV_WAVE
    far WaveGateTrack
    db 4, $FF
WaveGateTrack:
    db CMD_GATE, $82, 57, 57, 57, CMD_END
TiedSweepSong:
    db 0, DEV_PULSE1
    far TiedSweepTrack
    db 2, $FF
TiedSweepTrack:
    db CMD_SWEEP, 12, 0
    dw 32
    db 57, CMD_SLUR, 57, CMD_SLUR, 57, CMD_END
SlurEnvelopeSong:
    db 0, DEV_PULSE1
    far SlurEnvelopeTrack
    db 3, $FF
SlurEnvelopeTrack:
    db 57, CMD_VENV
    far SlowVEnv
    db 1, CMD_SLUR, 60, CMD_END
StressSong:
    FOR I, MAX_TRACK
        db I, I % 4
        IF I % 4 == DEV_WAVE
            far StressWaveTrack
        ELSE
            far StressTrack
        ENDC
        db 255
    ENDR
    db $FF
StressTrack:
    db CMD_TONE, 0, CMD_VENV
    far TestVEnv
    db 0, CMD_FENV
    far TestFEnv
    db 0, CMD_NENV
    far TestNEnv
    db 0, CMD_TENV
    far TestTEnv
    db 0, 57, CMD_END
TestWaveVEnv: db 2, 3, 3, 1, 2, 0, 0, 0
StressWaveTrack:
    db CMD_TONE, 0, CMD_VENV
    far TestWaveVEnv
    db 0, CMD_FENV
    far TestFEnv
    db 0, CMD_NENV
    far TestNEnv
    db 0, CMD_TENV
    far TestWaveTEnv
    db 0, 57, CMD_END
TestWaveTEnv: db 1, 2, 1, 0, 0, 0
LimitedWaveVolumeSong:
    db 0, DEV_WAVE
    far LimitedWaveVolumeTrack
    db 10, $FF
LimitedWaveVolumeTrack:
    db CMD_VOLUME, 4, 57, CMD_END
; Song kept for numbering: the driver no longer checks this value while playing.
BadWaveEnvelopeSong:
    db 0, DEV_WAVE
    far BadWaveEnvelopeTrack
    db 10, $FF
BadWaveEnvelopeTrack:
    db CMD_VENV
    far BadWaveEnvelope
    db 0, 57, CMD_END
BadWaveEnvelope:
    db 1, 2, 4, 0, 0, 0

; Keep the other three channels sounding while CH3 switches and changes pan.
SmoothWaveSong:
    db 0, DEV_PULSE1
    far SmoothPulseTrack
    db 255
    db 1, DEV_PULSE2
    far SmoothPulseTrack
    db 255
    db 2, DEV_WAVE
    far SmoothWaveTrack
    db 2
    db 3, DEV_NOISE
    far SmoothNoiseTrack
    db 255, $FF
SmoothPulseTrack:
    db CMD_PAN, 2, 57, CMD_END
SmoothNoiseTrack:
    db CMD_PAN, 1, 57, CMD_END
SmoothWaveTrack:
    db CMD_PAN, 1, CMD_TONE, 0, 12
    db CMD_SLUR, 107
    db CMD_VOLUME, 2, CMD_SLUR, 107
    db CMD_TONE, 1, CMD_SLUR, 107
    db 107
    db CMD_PAN, 2, CMD_TONE, 0, CMD_SLUR, 12
    db CMD_VOLUME, 0, CMD_SLUR, 12
    db CMD_VOLUME, 3, CMD_SLUR, 12
    db CMD_TONE, 1, CMD_SLUR, 107
    db CMD_END
RapidWaveSong:
    db 0, DEV_WAVE
    far RapidWaveTrack
    db 255, $FF
RapidWaveTrack:
    db CMD_TENV
    far RapidWaveTEnv
    db 0, 107, CMD_END
RapidWaveTEnv: db 1, 3, 1, 1, 0, 1, 0, 0

; Song kept for numbering: the driver no longer checks this value while playing.
BadHardwareModeSong:
    db 0, DEV_PULSE1
    far BadHardwareModeTrack
    db 10, $FF
BadHardwareModeTrack:
    db CMD_VENV
    far BadHardwareModeEnv
    db 0, 57, CMD_END
BadHardwareModeEnv: db 1, $82, 15, 1, $10, 0, 0, $FF
BadHardwareWaveSong:
    db 0, DEV_WAVE
    far BadHardwareWaveTrack
    db 10, $FF
BadHardwareWaveTrack:
    db CMD_VENV
    far BadHardwareValidEnv
    db 0, 57, CMD_END
BadHardwarePitchSong:
    db 0, DEV_PULSE1
    far BadHardwarePitchTrack
    db 10, $FF
BadHardwarePitchTrack:
    db CMD_FENV
    far BadHardwareValidEnv
    db 0, 57, CMD_END
BadHardwareValidEnv: db 1, $82, 3, 1, 1, 0, 0, $FF
BadHardwareReleaseSong:
    db 0, DEV_PULSE1
    far BadHardwareReleaseTrack
    db 10, $FF
BadHardwareReleaseTrack:
    db CMD_VENV
    far BadHardwareReleaseEnv
    db 0, 57, CMD_END
BadHardwareReleaseEnv: db 1, $80, 15, 0, 1

BadWaveRegisterSong:
    db 0, DEV_WAVE
    far BadWaveRegisterTrack
    db 10, $FF
BadWaveRegisterTrack:
    db CMD_REGISTER_ENV, $F1, 57, CMD_END

; Three ticks per frame from the second frame on.
SubFrameSong:
    db 0, DEV_PULSE1
    far SubFrameTrack
    db 10, $FF
SubFrameTrack:
    db CMD_TEMPO, 0, 0, 3, $80+48, 1
    db $80+50, 1, $EC, 2                        ; ends before the frame does: silent
    db $EC, 1, $80+52, 1, CMD_SLUR, $80+53, 1   ; the slur keeps the key-on
    db $EC, 1, CMD_SLUR, $80+55, 2              ; no key-on after the rest
    db $80+57, 1, $80+58, 1, $80+60, 1          ; one trigger
    db $80+62, 1, CMD_SLUR, $EC, 1, $80+64, 1   ; the slur ends with the rest
    db $80+65, 1, CMD_END
