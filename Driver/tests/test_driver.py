"""Run assembled ROMs in PyBoy; assert sequence timing and real APU writes.

Build with `make all test-rom` first. Requires PyBoy 2.6.1 (see README).
"""
from pathlib import Path
import sys

ROOT = Path(__file__).resolve().parents[1]
LOCAL_PACKAGES = ROOT / ".tools" / "test-python"
if LOCAL_PACKAGES.exists():
    sys.path.insert(0, str(LOCAL_PACKAGES))
from pyboy import PyBoy


def symbols(path):
    result = {}
    for line in path.read_text(encoding="utf-8").splitlines():
        if line and not line.startswith(";"):
            address, name = line.split()[:2]
            result[name] = int(address.split(":")[1], 16)
    return result


class Player:
    def __init__(self, name="test", cgb=False):
        self.sym = symbols(ROOT / "build" / (name + ".sym"))
        self.p = PyBoy(str(ROOT / "build" / (name + ".gb")),
                       window="null", sound_emulated=True, cgb=cgb)
        self.p.set_emulation_speed(0)
        self.frames = []
        self.tempo_after_first = None
        self.pending = None
        self.writes = []
        self.wave_events = []
        self.envelope_writes = []
        self.start_timer = 0
        self.master_volume = None
        self.costs = []
        for label, callback in [("DriverFrameBegin", self.begin),
                                ("DriverFrameEnd", self.end),
                                ("WritePeriodRegister.write", self.period), ("SetMaster.write", self.master),
                                ("WriteEnvelopeRegister.register", self.envelope)]:
            self.p.hook_register(0, self.sym[label], callback, None)
        for label, kind, offset in [
                ("WriteWave.suspend", "off", 0), ("WriteWave.retrigger", "off", 0),
                ("WriteWave.trigger", "on", 2), ("WriteWave.period", "trigger", 0),
                ("WriteWave.resume", "resume", 0), ("WriteWave.volumeWrite", "volume", 0),
                *[("WriteWave.copy", "ram", 3*i+1) for i in range(16)]]:
            self.p.hook_register(0, self.sym[label]+offset, self.wave, kind)
        self.p.tick(90, False, True)
        self.p.memory[0xFF07] = 4  # 4096 Hz timer, no timer interrupt.

    def get(self, name):
        return self.p.memory[self.sym[name]]

    def begin(self, _):
        if len(self.frames) == 1 and self.tempo_after_first is not None:
            addr = self.sym["wTempo"]
            self.p.memory[addr:addr+3] = list(self.tempo_after_first.to_bytes(3, "little"))
        self.start_timer = self.p.memory[0xFF05]
        self.writes = []
        self.wave_events = []
        self.envelope_writes = []

    def period(self, _):
        self.writes.append((self.get("hDevice"), self.get("hTrigger")))

    def wave(self, kind):
        if kind=="trigger":
            self.period(None)
        m = self.p.memory
        self.wave_events.append({"kind": kind, "value": self.p.register_file.A,
                                 "time": m[0xFF05], "pan": m[0xFF25], "dac": m[0xFF1A]&0x80,
                                 "ram": list(m[0xFF30:0xFF40]) if kind=="on" else []})

    def envelope(self, _):
        self.envelope_writes.append((self.get("hDevice"),self.p.register_file.A))

    def master(self, _):
        self.master_volume = self.p.register_file.A

    def end(self, _):
        if self.pending is not None:
            if self.pending == "stop":
                self.p.memory[self.sym["wStopRequest"]] = 1
            else:
                self.p.memory[self.sym["wRequestedSong"]] = self.pending
            self.pending = None
            self.frames.clear()
            return
        m = self.p.memory
        base = self.sym["wTracks"]
        tracks = [list(m[base + 256*i:base + 256*i + 96]) for i in range(8)]
        f = {"tracks": tracks, "owners": list(m[self.sym["wOwners"]:self.sym["wOwners"]+4]),
             "error": self.get("wLastError"), "playing": self.get("wPlaying"),
             "regs": list(m[0xFF10:0xFF27]), "wave": [],
             "wave_events": list(self.wave_events), "envelope_writes": list(self.envelope_writes),
             "writes": list(self.writes), "master": self.master_volume, "tempo": int.from_bytes(m[self.sym["wTempo"]:self.sym["wTempo"]+3], "little")}
        self.frames.append(f)
        # Upper bound with 1024 T-cycle resolution; meaningful after warm-up.
        cost = ((m[0xFF05] - self.start_timer) & 255) * 1024 + 1024
        self.costs.append(cost)

    def run(self, song, count, tempo_after_first=None):
        self.tempo_after_first = tempo_after_first
        self.pending = song
        self.frames.clear()
        for _ in range(count * 5 + 100):
            self.p.tick(1, False, True)
            if self.pending is None and len(self.frames) >= count:
                return self.frames[:count]
        raise AssertionError("ROM did not complete the requested driver frames")

    def read_wave(self):
        # Wave RAM is inaccessible while CH3 is active on DMG/CGB.
        # Read only after the scenario; the next run reinitializes the APU.
        self.p.memory[0xFF1A] = 0
        return list(self.p.memory[0xFF30:0xFF40])

    def close(self):
        self.p.stop(save=False)


def note(f, track=0):
    return f["tracks"][track][8] if f["tracks"][track][0] else None


def period(f, track=0):
    t = f["tracks"][track]
    return t[20] + 256*t[21]


def eq(actual, expected):
    assert actual == expected, (actual, expected)


def run_suite(cgb):
    player = Player(cgb=cgb)
    tests = 0
    def check(label, action):
        nonlocal tests
        action()
        tests += 1
        print("PASS", "CGB" if cgb else "DMG", label)

    try:
        f = player.run(0, 3)[0]
        check("four channels, A4 tuning, packed wave RAM", lambda: (
            eq(f["error"], 0), eq(f["owners"], [0,1,2,3]), eq(f["tracks"][2][9],3), eq(f["tracks"][2][10],3),
            eq([period(f,i) for i in range(3)], [1750,1750,1899]),
            eq(f["regs"][0x16] & 15, 15),
            eq(player.read_wave(), [1,0x23,0x45,0x67,0x89,0xAB,0xCD,0xEF,0xFE,0xDC,0xBA,0x98,0x76,0x54,0x32,0x10])))
        f = player.run(1, 8)
        check("note/rest duration and end", lambda: (
            eq([note(x) for x in f], [48,48,50,50,50,50,50,None]),
            eq([x["tracks"][0][10] for x in f], [15,15,15,15,15,0,0,0])))
        f = player.run(2, 9)
        check("q gate", lambda: eq([x["tracks"][0][10] for x in f], [15]*5+[0]*4))
        f = player.run(3, 7)
        check("slur preserves gate and avoids retrigger", lambda: (
            eq([x["tracks"][0][10] for x in f], [15]*4+[0]*3),
            eq([w for w in f[3]["writes"] if w[0]==0], [(0,0)])))
        for song, expected, label in [
            (4,[48,50,48,52,None],"loop break on last pass"),
            (5,[48,50,52,55,None],"nested subroutines"),
            (29,[48,52,48,55,None],"calls inside loops"),
            (30,[48,48,50,48,48,50,52,None],"nested loops")]:
            f = player.run(song,len(expected))
            check(label, lambda f=f,expected=expected: eq([note(x) for x in f],expected))
        f = player.run(6, 6)
        check("four envelopes and release", lambda: (
            eq(period(f[0]), 1903), eq(f[0]["tracks"][0][12],1),
            eq([x["tracks"][0][10] for x in f], [15,8,8,8,0,0])))
        f = player.run(7, 5)
        check("envelopes advance on skipped sequence ticks", lambda: (
            eq([x["tracks"][0][10] for x in f], [15,10,5,5,5]),
            eq([x["tracks"][0][4] for x in f], [100,100,99,99,98])))
        f = player.run(8, 4)
        check("two sequence ticks per frame", lambda: eq([note(x) for x in f], [48,50,52,54]))
        f = player.run(9, 5)
        check("track priority, fallback, and restoration", lambda: eq([x["owners"][0] for x in f],[1,1,0,0,1]))
        f = player.run(10, 15)
        check("wave switch and repeated DMG triggers preserve RAM", lambda: (
            eq(player.read_wave(),list(range(0,256,17))),
            eq(f[-1]["error"],0)))
        f = player.run(11, 5)
        check("noise LFSR width retriggers even on slur", lambda: (
            eq(f[0]["regs"][0x12]&8,0), eq(f[3]["regs"][0x12]&8,8),
            eq([w for w in f[3]["writes"] if w[0]==3],[(3,1)])))
        f = player.run(12, 1)
        check("transpose and signed detune", lambda: eq(period(f[0]),1755))
        f = player.run(48, 6)
        check("transpose applies from the next note, not to a release", lambda: (
            eq([period(x) for x in f], [1750]*6),
            eq([x["tracks"][0][10] for x in f], [15,15,10,10,10,10])))
        f = player.run(13, 6)
        check("upward software sweep saturates at target", lambda: eq([period(x) for x in f],[1750,1750,1814,1878,1899,1899]))
        f = player.run(33, 5)
        check("downward software sweep saturates at target", lambda: eq([period(x) for x in f],[1750,1550,1452,1452,1452]))
        for song,error,label in [(14,4,"unknown opcode"),(15,5,"stack underflow"),
                                 (16,5,"stack overflow"),
                                 (19,7,"invalid wave"),(21,3,"invalid descriptor"),(31,7,"zero note length"),
                                 (254,2,"invalid song index"),
                                 (44,7,"extended wave envelope"),
                                 (45,7,"extended pitch envelope"),(46,7,"zero extended release position"),
                                 (47,7,"wave hardware register command")]:
            f = player.run(song,2)
            check(label, lambda f=f,error=error: (eq(f[-1]["error"],error),eq(f[-1]["tracks"][0][0],0)))
        f = player.run(39, 2)
        check("wave volume above 3 is limited to 3",lambda: (
            eq(f[-1]["error"],0),eq(f[-1]["tracks"][0][0],1),eq(f[-1]["tracks"][0][9:11],[3,3])))
        f = player.run(18, 3)
        check("song request opcode",lambda: (eq(f[-1]["owners"],[0,1,2,3]),eq(f[-1]["error"],0)))
        f = player.run(20, 4)
        check("all 8 tracks and 255-tick length",lambda: (
            eq([t[0] for t in f[0]["tracks"]],[1]*8),eq(f[0]["owners"],[0,1,2,3]),
            eq([x["tracks"][7][4] for x in f],[255,254,253,252])))
        f = player.run(22, 5)
        check("relative volume clamps to 0..15",lambda: eq([x["tracks"][0][10] for x in f],[15,15,10,0,0]))
        f = player.run(23, 2)
        check("notes below hardware range are silent",lambda: eq(f[0]["owners"][0],255))
        f = player.run(24,9)
        check("fixed u gate",lambda: eq([x["tracks"][0][10] for x in f],[15]*1+[0]*8))
        f = player.run(25,32)
        check("proportional Q gate, reused and recomputed after a gate change",lambda: eq(
            [x["tracks"][0][10] for x in f],
            [15]*4+[0]*4 + [15]*4+[0]*4 + [15]*7+[0] + [15]*4+[0]*4))
        # Compare 3.5 ticks/frame with the same sequence at one tick/frame.
        def gate_state(frame):
            track = frame["tracks"][0]
            return track[4], track[5], track[10]

        fast = player.run(25, 9, tempo_after_first=0x038000)
        check("batched ticks cross Q gates and note boundaries", lambda: eq(
            [gate_state(x) for x in fast], [gate_state(f[i * 7 // 2]) for i in range(9)]))
        f = player.run(49, 7)
        triggers = [[w for w in x["writes"] if w[0]==0] for x in f]
        check("only the state after a frame's last tick is output", lambda: (
            eq([note(x) for x in f], [48,50,53,55,60,64,None]),
            eq([x["tracks"][0][10] for x in f][:6], [15,0,15,15,15,15]),
            eq([t[-1][1] if t else None for t in triggers][2:6], [1,0,1,1]),
            eq([t for t in triggers[1] if t[1]], []),
            eq([len(t)<=1 for t in triggers], [True]*7),
            eq(f[6]["owners"][0], 255), eq(f[-1]["error"], 0)))
        f = player.run(26, 8)
        check("hardware sweep is not overwritten each frame",lambda: (
            eq(f[0]["regs"][0]&0x7F,0x19),eq([w for x in f[1:] for w in x["writes"] if w[0]==0],[])))
        f = player.run(27, 8)
        check("hardware envelope is not restarted each frame",lambda: (
            eq(f[0]["regs"][2],0x49),eq([w for x in f[1:] for w in x["writes"] if w[0]==0],[])))
        f = player.run(28, 6)
        check("envelope attack delay",lambda:eq([x["tracks"][0][10] for x in f],[15,15,15,15,10,5]))
        f = player.run(32, 1)
        check("stereo panning and master volume",lambda:(eq(f[0]["regs"][0x15],0x10),eq(f[0]["master"],0x35)))
        f = player.run(34, 1)
        check("signed note clamp",lambda:eq(f[0]["owners"][0],255))
        f = player.run(35, 12)
        check("repeated wave gates mute NR32 every time",lambda: (
            eq([x["regs"][0xC]&0x60 for x in f],[0x20,0x20,0,0]*3),
            eq(f[-1]["error"],0)))
        f = player.run(36, 6)
        check("same-note ties preserve software sweep phase",lambda:
              eq([period(x) for x in f],[1750,1782,1814,1846,1878,1899]))
        f = player.run(37, 6)
        check("envelope selected during slur starts at first entry with attack delay",lambda:
              eq([x["tracks"][0][10] for x in f],[15,15,15,15,15,10]))
        f = player.run(38, 6)
        check("8 tracks with four envelopes each remain valid",lambda:
              eq([x["error"] for x in f],[0]*6))
        print("8-track/four-envelope stress cost upper bound:",max(player.costs[-6:]))
        check_wave_switch(player, check)
        player.run(0,2)
        f = player.run("stop",2)
        check("stop mutes all devices",lambda:(eq(f[0]["playing"],0),eq(f[0]["owners"],[255]*4),eq(f[0]["regs"][2],8),eq(f[0]["regs"][7],8),eq(f[0]["regs"][0x11],8),eq(f[0]["regs"][0xC]&0x60,0)))
        f = player.run(0,2)
        check("restart resets tempo and state",lambda:(eq(f[0]["tempo"],65536),eq(f[0]["error"],0),eq(f[0]["owners"],[0,1,2,3])))
        print("Maximum measured driver cost upper bound:",max(player.costs[-50:]),"T-cycles (last 50 frames)")
        return tests
    finally:
        player.close()


def check_wave_switch(player, check):
    # 262144 Hz TIMA measures the stop/restart window to within 16 T-cycles.
    # Timer IRQ stays disabled. Restore the ordinary cost profiler afterwards.
    cost_start = len(player.costs)
    player.p.memory[0xFF07] = 5
    try:
        f = player.run(41, 19)
        def events(frame, kind):
            return [e for e in frame["wave_events"] if e["kind"]==kind]
        check("wave RAM transfers occur only when the wave changes", lambda:
              eq([i for i,x in enumerate(f) if events(x,"ram")], [0,6,10,16]))
        check("wave slurs, volume and sustained notes avoid DAC toggles", lambda: (
            eq([i for i,x in enumerate(f) if events(x,"off")], [0,6,8,10,14,16]),
            eq([i for i,x in enumerate(f) if events(x,"volume")], [0,4,14])))
        check("one DAC stop and trigger per wave restart", lambda: (
            eq([len(events(x,"off")) for x in f], [len(events(x,"on")) for x in f]),
            eq([len(events(x,"off")) for x in f], [len(events(x,"trigger")) for x in f]),
            eq(max(len(events(x,"off")) for x in f),1)))
        for i in [0,6,10,16]:
            x=f[i]
            expected = ([1,0x23,0x45,0x67,0x89,0xAB,0xCD,0xEF,
                         0xFE,0xDC,0xBA,0x98,0x76,0x54,0x32,0x10]
                        if i in [0,10] else list(range(0,256,17)))
            eq([e["value"] for e in events(x,"ram")], expected)
            eq(events(x,"on")[0]["ram"],expected)
            assert all(e["dac"]==0 for e in events(x,"ram"))
        check("all 16 wave bytes are written and verified with DAC stopped", lambda:
              eq(f[-1]["error"],0))
        durations=[]
        for i,x in enumerate(f):
            if not events(x,"off"):
                continue
            for e in x["wave_events"]:
                if e["kind"] in ["off","ram","on","trigger","resume"]:
                    eq(e["pan"]&0x44,0)
                    if i:
                        eq(e["pan"]&0xBB,0x38)  # CH1/2 left, CH4 right.
            eq(x["regs"][0x15],0x3C if i<10 else 0x78)
            durations.append(((events(x,"trigger")[0]["time"]-
                               events(x,"off")[0]["time"])&255)*16)
        check("wave restarts mask only CH3 and restore stereo routing", lambda:
              eq(f[17]["regs"][0x15],0x78))
        check("wave stop to retrigger stays below 432 T-cycles", lambda:
              eq(all(t<=416 for t in durations),True))
        print("Wave stop-to-trigger measurements (16 T-cycle resolution):",durations)
        f=player.run(42,120)
        for x in f:
            eq(x["error"],0)
            eq(len(events(x,"ram")),16)
            eq(events(x,"on")[0]["ram"], [e["value"] for e in events(x,"ram")])
        check("120 consecutive high-pitch wave-envelope switches preserve RAM", lambda:
              eq(len(f),120))
    finally:
        player.p.memory[0xFF07] = 4
        del player.costs[cost_start:]


def check_demo():
    player = Player("gbdriver")
    try:
        player.frames.clear()
        for _ in range(1000):
            player.p.tick(1,False,True)
        assert player.frames
        assert all(f["error"]==0 for f in player.frames)
        assert all(f["owners"][i]==i for f in player.frames for i in range(3) if f["tracks"][i][10])
        assert any(f["owners"][3]==3 for f in player.frames)
        assert max(player.costs[-1000:]) < 70224
        print("PASS demo: 1000 frames, all devices, no errors; maximum cost upper bound",max(player.costs[-1000:]))
    finally:
        player.close()


if __name__ == "__main__":
    total = run_suite(False) + run_suite(True)
    check_demo()
    print(f"All {total} assertions groups and the long demo passed.")
