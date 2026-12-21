"""Measure the CPU time of one drv_main call per video frame in PyBoy.

Each frame's cost runs from DriverFrameBegin (the `call drv_main`) to
DriverFrameEnd, so it includes the call and return. TIMA runs at 262144 Hz
(16 T-cycles per step) and wraps every 4096 T-cycles; DIV steps every 256
T-cycles. TIMA gives the low bits and DIV picks the wrap count, so each
frame is measured to within 16 T-cycles. The timer interrupt stays disabled.

Scenarios:
  test.gb      fixture songs that stress the driver (build with `make test-rom`)
  gbdriver.gb  the demo ROM (`make all`)
  --mml FILE   MML compiled to a ROM with gbdrvc.exe. The compiler embeds the
               player template it was built with: rebuild it after a driver
               change (build.ps1 -Target compiler-template, then MSBuild).

Results can be saved with --save and compared with --compare.
"""
from pathlib import Path
import argparse
import json
import statistics
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
LOCAL_PACKAGES = ROOT / ".tools" / "test-python"
if LOCAL_PACKAGES.exists():
    sys.path.insert(0, str(LOCAL_PACKAGES))
from pyboy import PyBoy

FRAME_CYCLES = 70224
DEFAULT_COMPILER = ROOT.parent / "bin" / "Win32" / "Release" / "gbdrvc.exe"
# (song index in tests/fixtures.asm, frames, label)
TEST_SONGS = [
    (38, 240, "8 tracks x 4 envelopes"),
    (20, 240, "8 tracks, long notes"),
    (8, 240, "2 ticks per frame"),
    (13, 240, "software sweep"),
    (41, 240, "wave switches"),
    (42, 240, "wave switch every frame"),
]


def symbols(path):
    result = {}
    for line in path.read_text(encoding="utf-8").splitlines():
        if line and not line.startswith(";"):
            address, name = line.split()[:2]
            result[name] = int(address.split(":")[1], 16)
    return result


class Bench:
    def __init__(self, rom, sym, cgb=False, profile=False):
        self.sym = symbols(Path(sym))
        self.p = PyBoy(str(rom), window="null", sound_emulated=True, cgb=cgb)
        self.p.set_emulation_speed(0)
        self.costs = []
        self.interrupted = 0
        self.start = None
        self.pending = None
        self.measuring = False
        self.call_time = {}
        self.p.hook_register(0, self.sym["DriverFrameBegin"], self.begin, None)
        self.p.hook_register(0, self.sym["DriverFrameEnd"], self.end, None)
        self.p.hook_register(0, 0x0040, self.irq, None)
        self.p.tick(90, False, True)
        self.p.memory[0xFF06] = 0  # TMA: TIMA wraps to 0
        self.p.memory[0xFF07] = 5  # 262144 Hz, enabled; IE keeps the timer IRQ off
        if profile:
            self.profile(rom)

    def begin(self, _):
        m = self.p.memory
        self.measuring = self.pending is None and m[self.sym["wPlaying"]] != 0
        self.start = (m[0xFF04], m[0xFF05])
        self.hit_irq = False

    def irq(self, _):
        if self.start is not None:
            self.hit_irq = True

    def end(self, _):
        m = self.p.memory
        div, tima = m[0xFF04], m[0xFF05]
        div0, tima0 = self.start
        self.start = None
        if self.pending is not None:
            if self.pending == "stop":
                m[self.sym["wStopRequest"]] = 1
            else:
                m[self.sym["wRequestedSong"]] = self.pending
            self.pending = None
            return
        if not self.measuring:
            return
        self.costs.append(elapsed((div0, tima0), (div, tima)))
        if self.hit_irq:
            self.interrupted += 1

    def run(self, song, frames):
        """Start `song` (None: keep the current one) and measure `frames` frames."""
        self.costs = []
        self.interrupted = 0
        self.call_time = {}
        self.pending = song
        limit = frames * 5 + 200
        while len(self.costs) < frames and limit:
            self.p.tick(1, False, True)
            limit -= 1
        return list(self.costs)

    def close(self):
        self.p.stop(save=False)


    def timer(self):
        m = self.p.memory
        return m[0xFF04], m[0xFF05]

    def profile(self, rom):
        """Time each call made by drv_main, UpdateTrack and WriteAPU.

        The call instruction and the instruction after it are hooked, so a
        routine's time includes its callees (and the not-taken conditional
        calls cost nothing)."""
        data = Path(rom).read_bytes()
        names = {address: name for name, address in self.sym.items() if "." not in name}
        self.calls = {}
        self.call_time = {}
        for first, last in [("drv_main", "TickTrack"), ("UpdateTrack", "UpdateAudible"),
                            ("WriteAPU", "WritePulse1")]:
            for pc in range(self.sym[first], self.sym[last]):
                if data[pc] in (0xCD, 0xC4, 0xCC, 0xD4, 0xDC):
                    target = data[pc+1] | data[pc+2] << 8
                    if target in names:
                        key = f"{first} -> {names[target]}"
                        self.p.hook_register(0, pc, self.call_enter, key)
                        self.p.hook_register(0, pc+3, self.call_leave, key)
        self.call_time.clear()

    def call_enter(self, key):
        self.calls[key] = self.timer()

    def call_leave(self, key):
        if key in self.calls and self.measuring:
            self.call_time[key] = self.call_time.get(key, 0) + elapsed(self.calls.pop(key), self.timer())


def elapsed(start, end):
    """T-cycles between two (DIV, TIMA) readings with TIMA at 262144 Hz."""
    fine = (end[1] - start[1]) & 255          # 16-cycle steps, modulo 256
    coarse = ((end[0] - start[0]) & 255) * 16 # 16-cycle steps, within 16
    return 16 * (fine + 256 * round((coarse - fine) / 256))


def measure(results, name, bench, song, frames):
    costs = bench.run(song, frames)
    ordered = sorted(costs) or [0]
    results[name] = {
        "frames": len(costs),
        "mean": round(statistics.fmean(costs)) if costs else 0,
        "median": ordered[len(ordered)//2],
        "p99": ordered[min(len(ordered)-1, len(ordered)*99//100)],
        "max": ordered[-1],
        "interrupted": bench.interrupted,
        "calls": {k: round(v / max(len(costs), 1)) for k, v in
                  sorted(bench.call_time.items(), key=lambda item: -item[1])},
    }


def bench_test_rom(results, args):
    bench = Bench(ROOT/"build"/"test.gb", ROOT/"build"/"test.sym", args.cgb, args.profile)
    try:
        for song, frames, label in TEST_SONGS:
            measure(results, f"test {song}: {label}", bench, song, frames)
        # Exclude setup and stay inside the first 255-tick note.
        for ticks in (2, 3):
            bench.run(20, 1)
            bench.p.memory[bench.sym["wTempo"] + 2] = ticks
            measure(results, f"test 20: 8 sustained tracks, {ticks} ticks", bench, None, 80)
    finally:
        bench.close()


def bench_demo(results, args):
    bench = Bench(ROOT/"build"/"gbdriver.gb", ROOT/"build"/"gbdriver.sym", args.cgb, args.profile)
    try:
        measure(results, "demo ROM", bench, None, args.frames)
    finally:
        bench.close()


def bench_mml(results, args):
    compiler = Path(args.compiler)
    driver = ROOT/"build"/"driver.o"
    if driver.exists() and compiler.stat().st_mtime < driver.stat().st_mtime:
        print(f"warning: {compiler} is older than build/driver.o; "
              "it may embed an older driver.", file=sys.stderr)
    with tempfile.TemporaryDirectory() as tmp:
        for i, mml in enumerate(args.mml):
            mml = Path(mml)
            rom = Path(tmp)/f"song{i}.gb"
            subprocess.run([str(compiler), "--gb", "-o", str(rom), str(mml)],
                           check=True, stdout=subprocess.DEVNULL)
            bench = Bench(rom, rom.with_suffix(".sym"), args.cgb, args.profile)
            try:
                measure(results, f"mml: {mml.name}", bench, None, args.frames)
            finally:
                bench.close()


def show(results, baseline=None):
    head = f"{'scenario':42} {'frames':>6} {'mean':>7} {'median':>7} {'p99':>7} {'max':>7} {'max%':>6}"
    if baseline:
        head += f" {'dmean':>7} {'dmax':>7}"
    print(head)
    for name, r in results.items():
        line = (f"{name[:42]:42} {r['frames']:>6} {r['mean']:>7} {r['median']:>7} "
                f"{r['p99']:>7} {r['max']:>7} {100*r['max']/FRAME_CYCLES:>5.1f}%")
        if baseline and name in baseline:
            b = baseline[name]
            line += f" {r['mean']-b['mean']:>+7} {r['max']-b['max']:>+7}"
        if r["interrupted"]:
            line += f"  ({r['interrupted']} frames include the VBlank handler)"
        print(line)
        for call, cycles in r.get("calls", {}).items():
            if cycles * 100 >= r["mean"]:  # at least 1% of the mean
                print(f"    {call:38} {cycles:>7} {100*cycles/max(r['mean'],1):5.1f}%")
    print("T-cycles per drv_main call (16 T-cycle resolution); max% is of one"
          f" {FRAME_CYCLES} T-cycle frame.")


def main():
    parser = argparse.ArgumentParser(description=__doc__,
                                     formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--cgb", action="store_true", help="run as CGB (default DMG)")
    parser.add_argument("--frames", type=int, default=3600,
                        help="frames for the demo ROM and each MML song (default 3600 = 1 min)")
    parser.add_argument("--mml", nargs="*", default=[], help="MML files to compile and measure")
    parser.add_argument("--compiler", default=str(DEFAULT_COMPILER), help="gbdrvc.exe path")
    parser.add_argument("--no-test-rom", action="store_true")
    parser.add_argument("--no-demo", action="store_true")
    parser.add_argument("--profile", action="store_true",
                        help="also show the mean time per frame of each call drv_main,"
                             " UpdateTrack and WriteAPU make (inclusive)")
    parser.add_argument("--save", help="write the results as JSON")
    parser.add_argument("--compare", help="JSON from an earlier --save to compare against")
    args = parser.parse_args()

    results = {}
    if not args.no_test_rom:
        bench_test_rom(results, args)
    if not args.no_demo:
        bench_demo(results, args)
    if args.mml:
        bench_mml(results, args)
    baseline = json.loads(Path(args.compare).read_text(encoding="utf-8")) if args.compare else None
    show(results, baseline)
    if args.save:
        Path(args.save).write_text(json.dumps(results, indent=1, ensure_ascii=False), encoding="utf-8")


if __name__ == "__main__":
    main()
