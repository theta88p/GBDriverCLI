"""Compile MML through the real MSBuild-built CLI, then execute generated ROMs."""
from pathlib import Path
import argparse
import struct
import subprocess
import sys
import tempfile
import time
import unittest

ROOT = Path(__file__).resolve().parents[2]
EXE = ROOT / 'bin/Win32/Release/gbdrvc.exe'  # the distributed 32-bit build
TEMP = ROOT / 'Compiler/tests/build'
TEMP.mkdir(exist_ok=True)


def word(data, at):
    return struct.unpack_from('<H', data, at)[0]


def far(data, at):
    """Linear music offset of a far pointer: address $4000..$7FFF, then bank."""
    return data[at+2]*0x4000 + word(data, at) - 0x4000


def track(data, song=0, number=0):
    starts = []
    selected = None
    for i in range(data[4]):
        q = far(data, 9+3*i)
        while data[q] != 255:
            start = far(data,q+2)
            starts.append(start)
            if i == song and data[q] == number:
                selected = start
            q += 6
    assert selected is not None
    end = min((x for x in starts if x>selected), default=len(data))
    return data[selected:end], selected



def instruction_length(cmd):
    """Length of a v2 bytecode instruction, including its arguments."""
    if cmd<=0x6C: return 1
    if 0x80<=cmd<=0xEC: return 2
    if cmd in (0x6E,0x6F,0x73,0x78,0x7A,0x7C,0x7E,0x7F,0xED,0xF5,0xF6,0xFD): return 1
    if cmd in (0x75,0xF7,0xF8): return 4
    if cmd in (0x6D,0x77,0x79,0x7B,0x7D,0xF4): return 5
    return 2


def long_form(code, default=24):
    """Straight-line code as it reads with a length byte on every note: each
    $EE is dropped and each short note ($00..$6C) gets the default length in
    force (24, a track's start at #Timebase 96). Other bytes are kept, so
    pointers still point into the real data."""
    out=bytearray(); i=0
    while i<len(code):
        cmd=code[i]
        if cmd<=0x6C:
            assert default is not None, 'short note with an unknown default length'
            out+=bytes([0xEC if cmd==0x6C else 0x80+cmd,default]); i+=1
        elif cmd==0xEE:
            default=code[i+1]; i+=2
        else:
            n=instruction_length(cmd); out+=code[i:i+n]; i+=n
    return bytes(out)


# File offset of MusicData (bank 1, $4000) in ROM and GBS output.
ROM_MUSIC=0x4000
GBS_MUSIC=0x70+0x4000-0x400


def wave_graph(rom,wave):
    """Expected DSP graph rows of a wave in a compiled ROM: (n+1)/2 pixels high."""
    table=ROM_MUSIC+far(rom,ROM_MUSIC+6)+16*wave
    rows=[]
    for tile in range(4):
        for y in range(8):
            row=0
            for x in range(8):
                s=tile*8+x
                n=rom[table+s//2]>>4 if s%2==0 else rom[table+s//2]&15
                if (n+1)//2>=8-y: row|=0x80>>x
            rows.append(row)
    return bytes(rows)

class CompilerTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(dir=TEMP)
        self.addCleanup(self.cleanup_temp)
        self.folder = Path(self.temp.name)
        self.source = self.folder / 'input.mml'
        self.output = self.folder / 'output.bin'

    def cleanup_temp(self):
        folder=Path(self.temp.name).resolve()
        if not folder.is_relative_to(TEMP.resolve()):
            raise AssertionError("Test cleanup must stay inside Compiler/tests/build")
        for attempt in range(20):
            try:
                self.temp.cleanup()
                return
            except OSError as error:
                # Windows can briefly retain the just-exited standalone executable.
                # Python 3.10's cleanup can surface that lock as WinError 267 too.
                if getattr(error,'winerror',None) not in (32,267) or attempt==19:
                    raise
                time.sleep(0.05)

    def run_cli(self, source, args=None, encoding='utf-8', success=True):
        self.source.write_bytes(source.replace('\r\n','\n').replace('\n','\r\n').encode(encoding))
        command = [str(EXE), str(self.source)] + (args if args is not None else ['-r','-o',str(self.output)])
        p = subprocess.run(command, capture_output=True, encoding='utf-8', errors='strict')
        if success:
            self.assertEqual(p.returncode,0,p.stdout+p.stderr)
        else:
            self.assertNotEqual(p.returncode,0,p.stdout+p.stderr)
        return p

    def binary(self, text):
        self.run_cli(text)
        return self.output.read_bytes()

    def test_basic_notes_and_gb_tempo(self):
        data=self.binary('Music0 { Track0,0 t120 o4 l8 cdefg }')
        self.assertEqual(data[:6],b'GBD\x02\x01\x01')
        code,_=track(data)
        # Repeated lengths become $EE + one-byte notes.
        self.assertEqual(code,bytes([0x75,0xBC,0xCD,0,0xEE,12,48,50,52,53,55,127]))
        self.assertEqual(long_form(code),bytes([0x75,0xBC,0xCD,0,176,12,178,12,180,12,181,12,183,12,127]))

    def test_octaves_accidentals_and_raw_default(self):
        code,_=track(self.binary('Music0 { Track0,0 o4 l%7 c+ d- >c <b# r%3 }'))
        self.assertEqual(long_form(code),bytes([177,7,177,7,188,7,188,7,236,3,127]))

    def test_zero_followed_by_note_b(self):
        cases=[('@0b8 c',[0x74,0,187,12,176,24]),('@0b c',[0x74,0,187,24,176,24]),
               ('o0b',[139,24]),('@0b1 c',[0x74,1,176,24]),('@0x1 c',[0x74,1,176,24])]
        for body,expected in cases:
            with self.subTest(body=body):
                code,_=track(self.binary('Music0 { Track0,0 '+body+' }'))
                self.assertEqual(list(long_form(code)),expected+[127])

    def test_dots_ties_and_fractional_lengths(self):
        cases=[('l8 c. d.. e4^8',[18,21,36]),('l64 cccc',[1,2,1,2]),
               ('l%5 c d%3',[5,3]),('l%5 c c8 d16^%3 e.',[5,12,9,7])]
        for body,expected in cases:
            with self.subTest(body=body):
                code,_=track(self.binary('Music0 { Track0,0 '+body+' }'))
                self.assertEqual(list(long_form(code)[1:-1:2]),expected)
        code,_=track(self.binary('#Timebase 100\nMusic0 { Track0,0 l12 cccccccccccc }'))
        self.assertEqual(sum(long_form(code,25)[1:-1:2]),100)

    def test_repeated_parts_round_per_pass_and_carry_the_error(self):
        # 4.5 ticks per pass rounds to 5 (1,2,2); four passes play 20 of the
        # ideal 18, so the following c4 is 2 ticks shorter.
        code,_=track(self.binary('Music0 { Track0,0 [4 l64 ccc] c4 }'))
        code=long_form(code)
        self.assertEqual(list(code[5:11]),[176,1,176,2,176,2])
        self.assertEqual(list(code[-3:]),[176,22,127])
        # A whole-tick pass is left alone, whatever fraction it starts with.
        code=long_form(track(self.binary('Music0 { Track0,0 l64 c [2 cc] c }'))[0])
        self.assertEqual([code[1]]+list(code[8:12:2])+[code[-2]],[1,2,1,2])
        # With ':', the part before it plays 3 times, the part after it twice.
        code=long_form(track(self.binary('Music0 { Track0,0 [3 l64 c : cc] c4 }'))[0])
        self.assertEqual(list(code[5:7]),[176,2])
        self.assertEqual(list(code[-3:]),[176,22,127])
        # A subroutine is one pass per call.
        data=self.binary('\\1 { l64 ccc }\nMusic0 { Track0,0 \\1 \\1 c4 }')
        code=long_form(track(data)[0])
        self.assertEqual(long_form(data[far(code,1):far(code,1)+7],None),bytes([176,1,176,2,176,2,110]))
        self.assertEqual(list(code[-3:]),[176,23,127])
        inherited=self.binary(r'\1 { ccc } Music0 { Track0,0 l64 \1 \1 c4 }')
        # An inherited l is rounded to whole ticks instead: 1.5 becomes 2.
        calls,_=track(inherited)
        self.assertEqual(calls[:2],bytes([0xEE,2]))
        self.assertEqual(far(calls,3),far(calls,7))
        self.assertEqual(inherited[far(calls,3):][:4],bytes([0x30,0x30,0x30,110]))
        self.assertEqual(calls[10:],bytes([176,24,127]))
        # So is the L loop.
        code,_=track(self.binary('Music0 { Track0,0 c4 L l64 ccc }'))
        self.assertEqual(list(long_form(code)),[176,24,0xED,176,1,176,2,176,2,127])

    def test_timebase_per_music_and_subroutine(self):
        # Each Music and subroutine uses the last #Timebase before its definition.
        source=('\\1 { c4 }\nMusic0 { Track0,0 c4 \\1 }\n#Timebase 192\n'
                'Music1 { Track0,0 t120 c4 \\1 }\n\\2 { c4 }\nMusic2 { Track0,0 \\2 }')
        data=self.binary(source)
        code0=long_form(track(data,0)[0])
        code1=long_form(track(data,1)[0],48)
        self.assertEqual(code0[:2],bytes([176,24]))
        self.assertEqual(code1[:6],bytes([0x75,0x78,0x9B,0x01,176,48])) # tempo 120 is $19B78 at 192
        self.assertEqual(data[far(code0,3):far(code0,3)+3],bytes([176,24,110]))
        self.assertEqual(far(code0,3),far(code1,7)) # \1 keeps timebase 96 when Music1 calls it
        self.assertEqual(data[far(track(data,2)[0],1):][:3],bytes([176,48,110]))
        # The default length in each song descriptor follows its timebase.
        self.assertEqual([data[far(data,9+3*i)+5] for i in range(3)],[24,48,48])
        p=self.run_cli('Music0 { Track0,0 c1 }\n#Timebase 192\nMusic1 { Track0,0 l1 c d }',
                       ['--start','1:2','-r','-o',str(self.output)])
        self.assertIn('Start: Music1 from tick 192',p.stdout)
        self.run_cli('Music0 { Track0,0 #Timebase 48 c }',success=False)
        self.run_cli('\\1 { #Timebase 48 c } Music0 { Track0,0 \\1 }',success=False)

    def test_long_notes_and_rests(self):
        code,_=track(self.binary('Music0 { Track0,0 a%600 r%600 l%255 r%600 }'))
        # With l%255, the parts of 255 ticks are one-byte rests.
        self.assertEqual(code,bytes([185,255,115,185,255,115,185,90,236,255,236,255,236,90,0xEE,255,0x6C,0x6C,236,90,127]))

    def test_default_length_notes(self):
        # l sets the driver default length ($EE); a note of that many ticks is
        # one byte, whether its length is written or not. A track starts with
        # its descriptor's default length (#Timebase/4), so l4 needs no $EE.
        code,_=track(self.binary('Music0 { Track0,0 c8 c8 l4 c l8 c4 c c8 }'))
        self.assertEqual(code,bytes([0xB0,12,0xB0,12,0x30,0xEE,12,0xB0,24,0x30,0x30,0x7F]))
        # An l that is not whole ticks sets nothing.
        code,_=track(self.binary('#Timebase 100\nMusic0 { Track0,0 l12 cc l%8 cc }'))
        self.assertEqual(code,bytes([0xB0,8,0xB0,8,0xEE,8,0x30,0x30,0x7F]))
        # A loop pass whose short notes rely on the default length at '['
        # starts with it again...
        code,start=track(self.binary('Music0 { Track0,0 l8 [2 c l16 d d] e }'))
        self.assertEqual(code[:2],bytes([0xEE,12]))
        self.assertEqual(code[7:],bytes([0x30,0xEE,6,0x32,0x32,0xEE,12,0x6E,0xB4,6,0x7F]))
        self.assertEqual(far(code,4),start+len(code)-3)
        # ...but not when the body sets its own first.
        code,_=track(self.binary('Music0 { Track0,0 l8 [2 l16 c l8 d] e }'))
        self.assertEqual(code[7:],bytes([0xEE,6,0x30,0xEE,12,0x32,0x6E,0x34,0x7F]))
        # The same for the L loop.
        code,_=track(self.binary('Music0 { Track0,0 c L l8 d d }'))
        self.assertEqual(code,bytes([0x30,0xED,0xEE,12,0x32,0x32,0x7F]))
        code,_=track(self.binary('Music0 { Track0,0 L c l8 d d }'))
        self.assertEqual(code,bytes([0xED,0x30,0xEE,12,0x32,0x32,0xEE,24,0x7F]))
        # A subroutine has short notes for its own l, which it returns, and
        # for the inherited one.
        data=self.binary('\\1 { l8 c c } Music0 { Track0,0 \\1 c8 c4 }')
        code,_=track(data)
        self.assertEqual(data[far(code,1):far(code,1)+5],bytes([0xEE,12,0x30,0x30,0x6E]))
        self.assertEqual(code[4:],bytes([0x30,0xB0,24,0x7F]))
        data=self.binary('\\1 { c c } Music0 { Track0,0 l8 \\1 c8 c4 }')
        code,_=track(data)
        self.assertEqual(data[far(code,3):far(code,3)+3],bytes([0x30,0x30,0x6E]))
        self.assertEqual(code[6:],bytes([0x30,0xB0,24,0x7F]))
        # A pass rounded to whole ticks gives its last note a length byte again.
        code,_=track(self.binary('#Timebase 100\nMusic0 { Track0,0 l%8 [2 l12 cc] }'))
        self.assertEqual(code[:2],bytes([0xEE,8]))
        self.assertEqual(code[7:],bytes([0x30,0xB0,9,0x6E,0x7F]))
        # A start entry restores the default length set before the start.
        data,head,target=self.start_entry('Music0 { Track0,0 l8 c ! c c }')
        self.assertEqual(head,bytes([0xEE,12]))
        self.assertEqual(data[target:target+3],bytes([0x30,0x30,0x7F]))

    def test_grace_notes(self):
        code,_=track(self.binary('Music0 { Track0,0 c~2 d~3 e4 }'))
        self.assertEqual(code,bytes([176,2,178,3,180,19,127]))

    def test_macros_forward_nested_and_longest_name(self):
        data=self.binary('Music0 { Track0,0 $abc $a }\n$a { c }\n$abc { $a d }')
        self.assertEqual(long_form(track(data)[0]),bytes([176,24,178,24,176,24,127]))

    def test_subroutine_inherited_length(self):
        data=self.binary(r'\1 { c } Music0 { Track0,0 l8 \1 \1 l16 \1 l%8 \1 }')
        code,_=track(data)
        pos=far(code,3)
        self.assertEqual([far(code,i) for i in (7,13,19)],[pos]*3)
        self.assertEqual([code[i:i+2] for i in (0,10,16)],[bytes([0xEE,n]) for n in (12,6,8)])
        self.assertEqual(data[pos:pos+2],bytes([0x30,0x6E]))
        data=self.binary(r'\1 { \2 } \2 { c l16 } Music0 { Track0,0 l8 \1 c }')
        code,_=track(data)
        self.assertEqual(code[6:],bytes([0x30,0x7F]))
        self.assertEqual(data[far(data,far(code,3)+1):][:4],bytes([0x30,0xEE,6,0x6E]))

    def sub_of(self,body,calls):
        """The only subroutine called by a track, up to its end, and the track."""
        data=self.binary('\\1 { '+body+' } Music0 { Track0,0 '+calls+' }')
        code,_=track(data)
        positions=[]; i=0
        while i<len(code):
            if code[i]==0xF8: positions.append(far(code,i+1))
            i+=instruction_length(code[i])
        self.assertEqual(len(set(positions)),1)
        return data[positions[0]:],code

    def test_subroutine_is_output_once(self):
        # Written lengths stay, even one equal to the inherited length.
        sub,_=self.sub_of('c8 c r c8.',r'l8 \1 l16 \1')
        self.assertEqual(sub[:7],bytes([0xB0,12,0x30,0x6C,0xB0,18,0x6E]))
        # Lengths computed from l follow the first call.
        sub,_=self.sub_of('c. c^8 c',r'l8 \1 l16 \1')
        self.assertEqual(sub[:6],bytes([0xB0,18,0xB0,24,0x30,0x6E]))
        # So does the length a loop pass starts with again; the caller knows
        # that it is what the call leaves in the driver.
        sub,code=self.sub_of('[2 c l16 d] l4',r'l8 \1')
        self.assertEqual(sub[5:13],bytes([0x30,0xEE,6,0x32,0xEE,12,0x6E,0xEE]))
        sub,code=self.sub_of('[2 c : l16 d]',r'l8 \1 l4 \1 c')
        self.assertEqual(sub[5:13],bytes([0x30,0x6F,0xEE,6,0x32,0xEE,12,0x6E]))
        self.assertEqual(code[-3:],bytes([0xB0,24,0x7F]))
        # A caller's loop restores the length its call relies on.
        _,code=self.sub_of('c',r'l8 [2 \1 l16 d]')
        self.assertEqual(code[-7:],bytes([0xEE,6,0x32,0xEE,12,0x6E,0x7F]))
        # The fraction of written lengths does not reach inherited ones.
        data=self.binary('#Timebase 100\n\\1 { c12 c12 c c12 } Music0 { Track0,0 l8 \\1 }')
        code,_=track(data)
        self.assertEqual(code[:2],bytes([0xEE,13])) # 12.5
        self.assertEqual(data[far(code,3):][:8],bytes([0xB0,8,0xB0,8,0x30,0xB0,9,0x6E]))
        # The driver takes 1..255 ticks; that matters only if l is used.
        for length in ('l%256','l256'):
            p=self.run_cli('\\1 { c } Music0 { Track0,0 '+length+' \\1 }',success=False)
            self.assertIn('1..255 ticks',p.stdout+p.stderr)
            self.binary('\\1 { c4 } Music0 { Track0,0 '+length+' \\1 }')
        # Every channel shares it too, but its commands are checked for each.
        data=self.binary('\\1 { c } Music0 { '+' '.join(f'Track{i},{i} \\1' for i in range(4))+' }')
        self.assertEqual(len({far(track(data,0,i)[0],1) for i in range(4)}),1)
        for body,first,second in (('v4 c',0,2),('hs1,0,1 c',0,1),('vr$F1 c',1,2),('nr$35 c',3,0)):
            self.run_cli('\\1 { '+body+f' }} Music0 {{ Track0,{first} \\1 }}')
            self.run_cli('\\1 { '+body+f' }} Music0 {{ Track0,{first} \\1 Track1,{second} \\1 }}',success=False)
        # A start inside the call gets the inherited length.
        _,head,_=self.start_entry('\\1 { c ! d } Music0 { Track0,0 l8 \\1 }')
        self.assertIn(bytes([0xEE,12]),head)

    def test_loop_relocations_and_subroutines(self):
        data=self.binary('\\1 { d }\nMusic0 { Track0,0 [2 c : \\1 ] e }')
        code,start=track(data)
        self.assertEqual(code[:2],bytes([109,2]))
        self.assertEqual(far(code,2),start+len(code)-2) # the exit is e
        code=long_form(code)
        self.assertEqual(data[far(code,9):far(code,9)+2],bytes([0x32,110]))
        self.assertEqual(code[-3:],bytes([180,24,127]))

    def test_combined_stack_depth(self):
        self.binary('\\1 { [2 c] } Music0 { Track0,0 [2 \\1] }')
        self.run_cli('\\1 { [2 [2 c]] } Music0 { Track0,0 [2 \\1] }',success=False)

    def test_sparse_music_numbers_and_play_requests(self):
        data=self.binary('Music10 { Track0,0 c } Music2 { Track0,0 @p10 }')
        self.assertEqual(data[4],2)
        self.assertEqual(track(data,0)[0],bytes([118,1,127]))
        self.assertEqual(long_form(track(data,1)[0]),bytes([176,24,127]))

    def test_envelope_headers_offsets_and_signed_bytes(self):
        data=self.binary('#OffsetV 10\n@E10 {15 F2 | 10 F0 | 0}\n@E1 {$FF F2}\nMusic0 {Track0,0 @v0,3 @f1 c}')
        code,_=track(data)
        self.assertEqual(code[0],119)
        self.assertEqual(code[4],3)
        self.assertEqual(data[far(code,1):far(code,1)+8],bytes([2,3,15,2,10,0,0,0]))
        self.assertEqual(code[5],121)
        self.assertEqual(data[far(code,6):far(code,6)+6],bytes([129,2,255,2,0,0]))

    def test_note_maps_without_destination_and_with_rest(self):
        data=self.binary('@E0 {15}\n@M0 {\nc4 @v0\nd4 e4 @v*\ne4 r\n}\nMusic0 {Track0,0 @M0 cde @M* f}')
        code=long_form(track(data)[0])
        self.assertEqual(code[5:],bytes([176,24,120,180,24,236,24,181,24,127]))

    def test_gb_wave_packing_and_sparse_wave_ids(self):
        samples=' '.join(str(i%16) for i in range(32))
        data=self.binary('@W3 {'+samples+'}\nMusic0 {Track0,2 @3 a}')
        self.assertEqual(data[5],4)
        at=far(data,6)+3*16
        self.assertEqual(data[at:at+16],bytes([1,35,69,103,137,171,205,239]*2))

    def test_gb_commands(self):
        code=long_form(track(self.binary('Music0 {Track0,0 q3 u4 Q6 k-1 K2 v12 v+2 v-1 @d3 @fs2 hs1,0,2 he3,1 p2 @master7,5 s0,12,2,4 c s* hs* he* r-}'))[0])
        prefix=[112,67,112,132,112,198,113,255,114,2,239,12,239,18,239,255,241,3,240,2,242,26,243,11,249,2,250,117,244,12,2,4,128]
        self.assertEqual(code[:len(prefix)],bytes(prefix))
        self.assertIn(bytes([245,242,0,243,0,246,236,24]),code)

    def test_full_gate_forms_clear_the_gate(self):
        code=long_form(track(self.binary('Music0 {Track0,0 Q8 c Q7 c Q0 c q0 c u0 c}'))[0])
        # Each gate command is followed by a two-byte note.
        self.assertEqual([code[i:i+2] for i in range(0,20,4)],
                         [bytes([112,g]) for g in (0,0xC7,0,0,0)])

    def test_pseudo_delay_preserves_total_duration(self):
        code,_=track(self.binary('Music0 {Track0,0 l4 v10 pd1,4,16 c d pd* e}'))
        self.assertEqual(long_form(code),bytes([239,10,176,18,239,4,176,6,239,10,178,18,239,4,176,6,239,10,180,24,127]))

    def test_comments_and_metadata(self):
        text='#Title "hello // world"\n/* header\ncomment */\nMusic0 {Track0,0 c ;line\nd /*in\nline*/ e}'
        code,_=track(self.binary(text))
        self.assertEqual(long_form(code),bytes([176,24,178,24,180,24,127]))

    def test_input_encodings_and_unicode_paths(self):
        self.source=self.folder/'日本語 入力.mml'
        self.output=self.folder/'日本語 出力.bin'
        text='#Title "日本語"\n// 日本語コメント\nMusic0 {Track0,0 c}'
        expected=None
        for encoding in ['utf-8','utf-8-sig','cp932','utf-16','utf-16-be']:
            with self.subTest(encoding=encoding):
                if encoding=='utf-16-be':
                    self.source.write_bytes(b'\xFE\xFF'+text.replace('\n','\r\n').encode('utf-16-be'))
                    p=subprocess.run([str(EXE),str(self.source),'-r','-o',str(self.output)],capture_output=True)
                    self.assertEqual(p.returncode,0,p.stderr)
                else:
                    self.run_cli(text,encoding=encoding)
                data=self.output.read_bytes()
                if expected is None: expected=data
                self.assertEqual(data,expected)

    def test_rom_header_sequence_symbols_and_standalone_exe(self):
        rom=self.folder/'music.gb'
        source='#Title "Test ROM"\nMusic0 {Track0,0 a}'
        self.run_cli(source,['-g','-o',str(rom)])
        data=rom.read_bytes()
        self.assertEqual(len(data),32768)
        self.assertEqual(data[ROM_MUSIC:ROM_MUSIC+4],b'GBD\2')
        self.assertEqual(data[0x134:0x13C],b'Test ROM')
        self.assertEqual(data[0x14D],(-sum(data[0x134:0x14D])-25)&255)
        total=(sum(data)-data[0x14E]-data[0x14F])&65535
        self.assertEqual((data[0x14E]<<8)|data[0x14F],total)
        sym=rom.with_suffix('.sym').read_bytes()
        self.assertIn(b'Music0_Track0',sym)
        self.assertNotIn(b'\n',sym.replace(b'\r\n',b''))
        import shutil
        isolated=self.folder/'isolated.exe'; shutil.copyfile(EXE,isolated)
        p=subprocess.run([str(isolated),str(self.source),'-o',str(self.folder/'isolated.gb')],cwd=self.folder,capture_output=True)
        self.assertEqual(p.returncode,0,p.stderr)

    def sym_file(self,path):
        sym={}
        for line in path.read_text().splitlines():
            parts=line.split()
            if len(parts)==2 and ':' in parts[0] and not line.startswith(';'):
                bank,address=parts[0].split(':')
                sym[parts[1]]=(int(bank,16),int(address,16))
        return sym

    def compile_near_bank_end(self,body,output,args,definitions=''):
        """Compile Music0 {Track0,0 body} so that it starts a few bytes before a
        bank ends: subroutine 1 (used by Music1) fills the banks in front of it."""
        source=lambda filler: (definitions+'\\1 {l%1 '+'c'*filler+'}\nMusic0 {Track0,0 '+body+'}\nMusic1 {Track0,1 \\1}')
        filler=24000
        for _ in range(4):
            p=self.run_cli(source(filler),args+['-o',str(output)])
            rom=ROOT/'Driver/build/bank-layout.gb'
            self.run_cli(source(filler),['-g','-o',str(rom)])
            bank,address=self.sym_file(rom.with_suffix('.sym'))['Music0_Track0']
            if 0x7FF0<=address<=0x7FFA: return p,bank,address
            filler+=0x7FF6-address          # a 1-tick note is one byte (the default length)
        self.fail('Cannot place the track near a bank end.')

    def test_music_across_rom_banks(self):
        sys.path.insert(0,str(ROOT/'Driver/tests'))
        from test_driver import Player
        notes='cdefgab'*3
        rom=ROOT/'Driver/build/dsp-banks.gb'
        p,bank,address=self.compile_near_bank_end('l%1 o4 '+notes,rom,['-g'])
        self.assertIn(' ROM banks',p.stdout)
        self.assertGreaterEqual(bank,2)
        data=rom.read_bytes()
        self.assertEqual(data[0x147],0x19)  # MBC5
        self.assertEqual(len(data),0x8000<<data[0x148])
        self.assertEqual(data[0x4000:0x4004],b'GBD\2')
        start=bank*0x4000+address-0x4000
        self.assertIn(0xFD,data[start:(bank+1)*0x4000])  # CMD_BANK before the bank end
        expected=[{'c':48,'d':50,'e':52,'f':53,'g':55,'a':57,'b':59}[n] for n in notes]
        player=Player('dsp-banks')
        try:
            frames=player.run(0,len(notes)+1)
        finally:
            player.close()
        self.assertTrue(all(f['error']==0 for f in frames))
        self.assertEqual([f['tracks'][0][8] for f in frames[:len(notes)]],expected)
        # A loop body across the bank end, an envelope in bank 1 and a call
        # from the last bank back into subroutine 1 in bank 1.
        rom=ROOT/'Driver/build/dsp-bank-loop.gb'
        _,bank,_=self.compile_near_bank_end('l%1 o4 [3 @v0 cdefg] a',rom,['-g'],'@E0 {15 F1 9 F0}\n')
        sym=self.sym_file(rom.with_suffix('.sym'))
        self.assertEqual(sym['Envelope0'][0],1)
        self.assertEqual(sym['Sub1'][0],1)
        self.assertGreater(sym['Music1_Track0'][0],sym['Sub1'][0])
        player=Player('dsp-bank-loop')
        try:
            frames=player.run(0,17)
            self.assertTrue(all(f['error']==0 for f in frames))
            self.assertEqual([f['tracks'][0][8] for f in frames[:16]],[48,50,52,53,55]*3+[57])
            self.assertEqual([f['tracks'][0][10] for f in frames[:16]],[15]*15+[15])  # keyed envelope start
            frames=player.run(1,3)
            self.assertTrue(all(f['error']==0 and f['tracks'][0][0]==1 for f in frames))
            self.assertEqual([f['tracks'][0][8] for f in frames],[48]*3)
        finally:
            player.close()
        gbs=self.folder/'banks.gbs'
        p,bank,address=self.compile_near_bank_end('l%1 '+'r'*8+' o4 a%120',gbs,[])
        data=gbs.read_bytes()
        self.assertEqual(data[GBS_MUSIC:GBS_MUSIC+4],b'GBD\2')
        from gbs_player import GbsPlayer
        import numpy as np
        player=GbsPlayer(data)
        player.start(0)
        samples=np.frombuffer(player.render(1.0),dtype='<i2').reshape(-1,2)[:,0].astype(float)
        self.assertLess(float(np.std(samples[735*2:735*8])),5)  # rests after the start click
        self.assertGreater(float(np.std(samples[round(44100*0.3):])),100)
        # Assembly output: one section per bank from GBD_MUSIC_BANK.
        asm=self.folder/'banks.asm'
        self.run_cli('\\1 {l%1 '+'c'*40000+'} Music0 {Track0,0 \\1}',['-a','-o',str(asm)])
        text=asm.read_text(encoding='utf-8')
        self.assertIn('SECTION "Compiled music 0", ROMX[$4000], BANK[GBD_MUSIC_BANK + 0]\nMusicData::',text)
        self.assertIn('SECTION "Compiled music 2", ROMX[$4000], BANK[GBD_MUSIC_BANK + 2]',text)
        self.assertNotIn('Compiled music 3',text)

    def test_rom_wave_graphs(self):
        sys.path.insert(0,str(ROOT/'Driver/tests'))
        from test_driver import Player
        output=ROOT/'Driver/build/dsp-graphs.gb'
        self.run_cli('@W1 {'+' '.join(['0']*16+['15']*16)+'} Music0 {Track0,2 @1 c}',['-g','-o',str(output)])
        data=output.read_bytes()
        sym={}
        for line in output.with_suffix('.sym').read_text().splitlines():
            parts=line.split()
            if len(parts)==2 and ':' in parts[0] and not line.startswith(';'):
                sym[parts[1]]=int(parts[0].split(':')[1],16)
        count=data[ROM_MUSIC+5]
        self.assertEqual(count,2)
        at=data[sym['DspWaveGraphs']]|data[sym['DspWaveGraphs']+1]<<8
        self.assertEqual(at,sym['DspWaveGraphData'])
        self.assertEqual(data[at:at+64],wave_graph(data,0)+wave_graph(data,1))
        # @W1: two empty tiles (0 is no pixel), then two full ones (15 fills 8 rows).
        self.assertEqual(wave_graph(data,1),bytes(16)+bytes([0xFF])*16)
        player=Player('dsp-graphs')
        try:
            player.run(0,10)
            graph=bytes(player.p.memory[0x87C0:0x8800])
            self.assertEqual(graph[0::2],wave_graph(data,1))
            self.assertEqual(graph[1::2],bytes(32))
        finally:
            player.close()

    def test_rom_channel_display(self):
        sys.path.insert(0,str(ROOT/'Driver/tests'))
        from test_driver import Player,symbols
        output=ROOT/'Driver/build/dsp-display.gb'
        source=('#Title "Display Test"\n#Artist "Ärtist"\n#Copyright "x"*30\n'
                'Music0 {Track0,0 o4 l1 @2 a Track1,2 l1 o3 v3 c Track2,3 l1 v15 c}\nMusic1 {Track0,1 c}')
        source=source.replace('"x"*30','"'+'x'*30+'"')
        self.run_cli(source,['-g','-o',str(output)])
        data=output.read_bytes()
        sym=symbols(output.with_suffix('.sym'))
        text=lambda label: data[sym[label]:sym[label]+20]
        self.assertEqual(text('DspTitleText'),b'    Display Test    ')
        self.assertEqual(text('DspArtistText'),b'       ?rtist       ')
        self.assertEqual(text('DspCopyrightText'),b'x'*20)
        for cgb in (False,True):
            with self.subTest(cgb=cgb):
                player=Player('dsp-display',cgb=cgb)
                try:
                    player.run(0,30)
                    vram=player.p.memory
                    row=lambda r: bytes(vram[0x9800+32*r:0x9800+32*r+20])
                    # Font tiles are ASCII + $10; labels and marks are bg.chr graphics.
                    txt=lambda s: bytes(c+0x10 for c in s)
                    self.assertEqual(row(0),txt(b'    DISPLAY TEST    '))
                    # Song number / count, then the play time MM:SS:FF (the artist is not shown).
                    self.assertEqual(row(1)[:7],txt(b'001/002'))
                    self.assertEqual(row(1)[12:18],txt(b'00:00:'))
                    self.assertEqual(row(2),bytes([0x02]*20))  # separator
                    self.assertEqual(row(3)[:5],bytes([0x26,0x27,0x28,0x29,0x2A]))  # Master
                    self.assertEqual([row(3)[7],row(3)[14]],[0x12,0x13])  # L and R labels
                    # Label, duty, note name (natural notes have a space), then L and R.
                    self.assertEqual(row(5)[:15],bytes([5,6,7,8,0,0,0x17,0x19,0])+txt(b'A 4')+bytes([0,0x12,0x13]))
                    self.assertEqual(row(6),bytes([0x23,0x24,0x25]*6+[0x23,0x24]))  # keyboard
                    self.assertEqual(row(8)[:15].replace(txt(b' '),b'\x00'),bytes([5,6,7,9]+[0]*11))  # never keyed on
                    self.assertEqual(row(11)[:15],bytes([10,11,12,13,0x7C,0x7D,0x7E,0x7F,0])+txt(b'C 3')+bytes([0,0x12,0x13]))
                    self.assertEqual(row(14)[:4],bytes([14,15,16,17]))
                    self.assertEqual(row(15),bytes([0x03]*2+[0x04]*16+[0x03]*2))  # noise ruler
                    self.assertEqual(data[sym['DspMeter']],0)
                    self.assertEqual(row(16),bytes(20))  # CPU meter row only with --meter
                    self.assertEqual(row(17),txt(b'<>SONG A:PLAY B:STOP'))
                    self.assertEqual(vram[sym['wDrops']],0)
                    # Wave graph of wave 0 (the default triangle): the compiler's ROM
                    # table holds the low planes; the high planes stay 0.
                    graph=bytes(vram[0x87C0:0x8800])
                    self.assertEqual(graph[1::2],bytes(32))
                    self.assertEqual(graph[0::2],wave_graph(data,0))
                    self.assertEqual(graph[0::2],bytes([0,0,0,0,1,7,0x1F,0x7F,1,7,0x1F,0x7F]+[0xFF]*4+
                                                       [0x80,0xE0,0xF8,0xFE]+[0xFF]*4+[0]*4+[0x80,0xE0,0xF8,0xFE]))
                    # Pulse 1 marker: A4 is 33 semitones above C2 on the keyboard row.
                    oam=list(vram[0xFE00:0xFEA0])
                    self.assertEqual(oam[0:2],[6*8+16,33*2+8])
                    self.assertEqual(oam[4],0)  # pulse 2 idle -> hidden
                    # Volume bars: hide sprites slide right by two pixels per step.
                    hide=lambda dev: oam[20+16*dev+1]
                    self.assertGreater(hide(0),136)
                    self.assertEqual(hide(1),136)  # pulse 2 silent: bar fully covered
                    self.assertEqual(hide(2),136+2*15)  # wave v3 = 100% -> full bar
                finally:
                    player.close()

    def test_rom_cgb_colour_display(self):
        sys.path.insert(0,str(ROOT/'Driver/tests'))
        from test_driver import Player,symbols
        source='#Title "Colour Display Test"\nMusic0 {Track0,0 o4 l1 c}'
        # -c: CGB enhanced, still runs on a DMG. Player loads build/<name>.gb.
        output=ROOT/'Driver/build/dsp-cgb.gb'
        self.run_cli(source,['-c','-o',str(output)])
        data=output.read_bytes()
        self.assertEqual(data[0x143],0x80)
        self.assertEqual(data[0x134:0x143],b'Colour Display ')
        self.assertEqual((-sum(data[0x134:0x14D])-25)&0xFF,data[0x14D])  # header checksum
        # -g: a Game Boy ROM, black and white even on a CGB; otherwise the same ROM.
        mono=ROOT/'Driver/build/dsp-mono.gb'
        self.run_cli(source,['-g','-o',str(mono)])
        mono_data=mono.read_bytes()
        self.assertEqual(mono_data[0x143],0x00)
        self.assertEqual((-sum(mono_data[0x134:0x14D])-25)&0xFF,mono_data[0x14D])
        differ=[i for i in range(len(data)) if data[i]!=mono_data[i]]
        self.assertIn(0x143,differ)
        self.assertLessEqual(set(differ),{0x143,0x14D,0x14E,0x14F})  # flag and checksums only
        sym=symbols(output.with_suffix('.sym'))
        for name,cgb,colour in (('dsp-cgb',False,False),('dsp-cgb',True,True),('dsp-mono',True,False)):
            with self.subTest(rom=name,cgb=cgb):
                player=Player(name,cgb=cgb)
                try:
                    player.run(0,10)
                    mem=player.p.memory
                    self.assertEqual(mem[sym['hCgb']],1 if colour else 0)
                    # The BG map in bank 0 is the same on both.
                    self.assertEqual(bytes(mem[0x9800+5*32:0x9800+5*32+4]),bytes([5,6,7,8]))
                    oam=list(mem[0xFE00:0xFEA0])
                    self.assertEqual([oam[4*dev+3] for dev in range(4)],[1]*4)  # markers: OBP0 / red OBJ palette 1
                    self.assertEqual(oam[20+3],0x10)  # hide sprites: OBP1 / OBJ palette 0
                    if colour:
                        # BG palettes: 0 navy frame, 1 teal panel, 2 white keys, 3 wave graph, 4 ruler.
                        attr=lambda r: [mem[1,0x9800+32*r+c] for c in range(20)]
                        for r in (0,1,16,17):
                            self.assertEqual(attr(r),[0]*20,r)
                        for r in (2,3,4,5,7,8,10,13,14):
                            self.assertEqual(attr(r),[1]*20,r)
                        for r in (6,9,12):
                            self.assertEqual(attr(r),[2]*20,r)
                        self.assertEqual(attr(11),[1]*4+[3]*4+[1]*12)
                        self.assertEqual(attr(15),[1]*2+[4]*16+[1]*2)
                        self.assertEqual(mem[0xFF4F]&1,0)  # VRAM bank 0 left selected
                finally:
                    player.close()

    def test_rom_colour_option(self):
        source='Music0 {Track0,0 c}'
        # Default extension of -c is .gbc; an output named .gbc selects colour.
        self.run_cli(source,['-c'])
        self.assertEqual(self.source.with_suffix('.gbc').read_bytes()[0x143],0x80)
        self.assertTrue(self.source.with_suffix('.sym').exists())
        out=self.source.with_name('named.gbc')
        self.run_cli(source,['-o',str(out)])
        self.assertEqual(out.read_bytes()[0x143],0x80)
        out=self.source.with_name('named.gb')
        self.run_cli(source,['-o',str(out),'-m'])
        self.assertEqual(out.read_bytes()[0x143],0x00)
        self.run_cli(source,['--gbc','-m','-o',str(out)])
        self.assertEqual(out.read_bytes()[0x143],0x80)  # explicit -c wins over .gb
        p=self.run_cli(source,['-g','-c'],success=False)
        self.assertIn('exactly one output format',p.stderr)
        p=self.run_cli(source,['-s','-m'],success=False)
        self.assertIn('-g or -c',p.stderr)

    def test_rom_hardware_envelope_display(self):
        sys.path.insert(0,str(ROOT/'Driver/tests'))
        from test_driver import Player,symbols
        output=ROOT/'Driver/build/dsp-henv.gb'
        # Down by one step per 64 Hz tick, up from zero, and down every 2 ticks.
        source='Music0 {Track0,0 o4 l1 vr$F1 c Track1,1 o4 l1 vr$09 c Track2,3 l1 vr$F2 c}'
        self.run_cli(source,['-g','-o',str(output)])
        sym=symbols(output.with_suffix('.sym'))
        player=Player('dsp-henv')
        try:
            mem=player.p.memory
            env=lambda: list(mem[sym['wEnvVol']:sym['wEnvVol']+4])
            hide=lambda dev: mem[sym['wShadowOAM']+20+16*dev+1]
            player.run(0,1)
            self.assertEqual(env()[0:2],[15,0])
            self.assertEqual(env()[3],15)
            player.run(0,8)
            vol=env()
            self.assertTrue(5<=vol[0]<=8,vol)   # 7 frames = about 7.5 ticks
            self.assertTrue(7<=vol[1]<=10,vol)
            self.assertTrue(11<=vol[3]<=12,vol)
            self.assertEqual(hide(0),136+2*vol[0])
            self.assertEqual(hide(3),136+2*vol[3])
            player.run(0,24)
            vol=env()
            self.assertEqual([vol[0],vol[1]],[0,15])  # stopped at the limits
            self.assertTrue(3<=vol[3]<=5,vol)
            self.assertEqual(hide(0),136)  # silent: bar covered
            self.assertEqual(hide(1),136+30)
            self.assertEqual(mem[sym['wDrops']],0)
        finally:
            player.close()

    def test_assembly_output_crlf(self):
        output=self.folder/'music.asm'
        self.run_cli('Music0 {Track0,0 c}',['-a','-o',str(output)])
        data=output.read_bytes()
        self.assertIn(b'ROMX[$4000], BANK[GBD_MUSIC_BANK + 0]\r\nMusicData::',data)
        self.assertNotIn(b'\n',data.replace(b'\r\n',b''))

    def test_diagnostics(self):
        cases=[('', 'No Music'),('Music0 {Track0,0 c','Missing'),
               ('Music0 {Track0,0 c Track0,1 d}','Duplicate'),
               ('Music0 {Track0,4 c}','device'),('Music0 {Track16,0 c}','Track'),
               ('Music0 {Track0,0 o9 c}','Octave'),('Music0 {Track0,0 c0}','length'),
               ('Music0 {Track0,0 l%4 c%}','length'),('Music0 {Track0,0 c~24 d4}','Grace'),
               ('Music0 {Track0,0 c~2}','Grace'),('Music0 {Track0,0 [0 c]}','count'),
               ('Music0 {Track0,0 [2 c}','Missing'),('Music0 {Track0,0 : c}','inside'),
               ('Music0 {Track0,0 ]}','Unexpected'),('Music0 {Track0,0 [2[2[2[2 c]]]]}','nesting'),
               ('Music0 {Track0,0 \\9}','Undefined'),('\\0 {\\0} Music0 {Track0,0 \\0}','Recursive'),
               ('$a {$b} $b {$a} Music0 {Track0,0 $a}','Recursive'),
               ('Music0 {Track0,0 $missing}','Undefined'),('Music0 {Track0,0 @v9 c}','Undefined'),
               ('@E0 {} Music0 {Track0,0 c}','Empty'),('@E0 {F2} Music0 {Track0,0 c}','follow'),
               ('@E0 {15||0} Music0 {Track0,0 @v0 c}','Envelope'),
               ('@W0 {1 2} Music0 {Track0,2 c}','32 samples'),
               ('Music0 {Track0,2 @5 c}','Undefined'),('Music0 {Track0,3 @2 c}','Noise'),
               ('Music0 {Track0,1 hs1,0,2 c}','channel 1'),('Music0 {Track0,2 he1,0 c}','no hardware'),
               ('Music0 {Track0,3 @d1 c}','Noise'),('Music0 {Track0,3 s0,2,0,1 c}','Noise'),
               ('Music0 {Track0,0 t65535 c}','Tempo'),('Music0 {Track0,0 @p9}','Undefined Music'),
               ('Music0 {Track0,0 ?}','Unknown'),('#ExpDevice VRC6\nMusic0 {}','Unsupported'),
               ('Music0 {Track0,0 L}','63 commands'),
               ('Music0 {Track0,0 '+('v15 '*64)+'c}','63 commands'),
               ('Music0 {Track0,0 [255 v15] c}','63 commands')]
        for text,message in cases:
            with self.subTest(text=text[:60]):
                p=self.run_cli(text,success=False)
                self.assertIn(message.lower(),p.stderr.lower())
        self.binary('Music0 {Track0,0 '+('v15 '*62)+'c}')

    def test_macro_name_containing_track(self):
        data=self.binary('$track0 {c}\nMusic0 {Track0,0 $track0 Track1,1 d}')
        self.assertEqual(long_form(track(data,number=0)[0]),bytes([176,24,127]))
        self.assertEqual(long_form(track(data,number=1)[0]),bytes([178,24,127]))

    def test_large_nested_loops_and_final_command_budget(self):
        self.binary('Music0 {Track0,0 [255 [255 [255 c]]] d}')
        self.run_cli('Music0 {Track0,0 [255 [255 [255 c]]] '+('v15 '*64)+'d}',success=False)

    def test_fami_software_sweep_speeds(self):
        # Verify emitted modes and actual playback against an independent timer model.
        sys.path.insert(0,str(ROOT/'Driver/tests'))
        from test_driver import Player
        output=ROOT/'Driver/build/sweep-speed.gb'
        for speed in list(range(1,8))+list(range(-7,0)):
            for device in (0,2):
                for semitones in (12,-12):
                    with self.subTest(speed=speed,device=device,semitones=semitones):
                        delay=3 if abs(speed)==3 else 0
                        detune=(12 if device==0 else -12) if abs(speed)==2 else 0
                        source=f'Music0 {{Track0,{device} @d{detune} l%100 s0,{semitones},{delay},{speed} a}}'
                        data=self.binary(source)
                        code=long_form(track(data)[0])
                        self.assertEqual(code[2:7],bytes([244,semitones&255,delay,abs(speed),128 if speed>0 else 64]))
                        self.run_cli(source,['-g','-o',str(output)])
                        clock=65536 if device==2 else 131072
                        current=2048-round(clock/440)
                        target=2048-round(clock/(440*2**(semitones/12)))
                        expected=[current+detune]
                        counter=delay
                        for _ in range(34):
                            if counter:
                                counter-=1
                            else:
                                if speed>0:
                                    amount=max(1,(2048-max(0,min(2047,current+detune)))>>(speed+2))
                                else:
                                    amount=1
                                    counter=-speed-1
                                current=min(target,current+amount) if target>current else max(target,current-amount)
                            expected.append(current+detune)
                        player=Player('sweep-speed')
                        try:
                            frames=player.run(0,len(expected))
                            actual=[f['tracks'][0][20]+256*f['tracks'][0][21] for f in frames]
                            self.assertEqual(actual,expected)
                            self.assertTrue(all(f['error']==0 for f in frames))
                        finally:
                            player.close()
        for source,expected in [
            ('Music0 {Track0,0 s0,12,0,-3 a%2 & a%2 & a%2 & a%2 & a%2 & a%2}',
             [1750,1751,1751,1751,1752,1752,1752,1753,1753,1753]),
            ('Music0 {Track0,0 t300 l%255 s0,12,0,-3 a}',
             [1750,1751,1751,1751,1752,1752,1752,1753,1753,1753])]:
            with self.subTest(ties_and_fast_ticks=source):
                self.run_cli(source,['-g','-o',str(output)])
                player=Player('sweep-speed',cgb=True)
                try:
                    frames=player.run(0,len(expected))
                    self.assertEqual([f['tracks'][0][20]+256*f['tracks'][0][21] for f in frames],expected)
                    self.assertTrue(all(f['error']==0 for f in frames))
                finally:
                    player.close()
        for speed in (0,8,-8,64):
            with self.subTest(invalid_speed=speed):
                p=self.run_cli(f'Music0 {{Track0,0 s0,12,0,{speed} a}}',success=False)
                self.assertIn('speed',p.stderr.lower())

    def test_frame_gates(self):
        sys.path.insert(0,str(ROOT/'Driver/tests'))
        from test_driver import Player
        output=ROOT/'Driver/build/frame-gates.gb'
        # Track 0 provides independent note boundaries, including fractional
        # ticks, several ticks in a frame, and a tempo change during a note.
        for tempo in (60,112,300):
            with self.subTest(tempo=tempo):
                self.run_cli(f"""Music0 {{
                    Track0,0 t{tempo} c%24 d%24 e%24 f%24 g%24
                    Track1,1 u4 c%24 d%24 u63 e%24 u0 f%24 g%24
                    Track2,2 v3 q3 c%24 d%24 q63 e%24 q0 f%24 g%24
                    Track3,3 r%30 t150 r%100
                }}""",['-g','-o',str(output)])
                player=Player('frame-gates')
                try:
                    frames=player.run(0,240)
                finally:
                    player.close()
                self.assertTrue(all(f['error']==0 for f in frames))
                notes=[f['tracks'][0][8] for f in frames]
                starts=[0]+[i for i in range(1,len(notes)) if notes[i]!=notes[i-1]]
                self.assertGreaterEqual(len(starts),5)
                for j,(start,end) in enumerate(zip(starts,starts[1:5])):
                    length=end-start
                    for track,on in [(1,4 if j<2 else length),
                                     (2,[length-3,length-3,1,length][j])]:
                        actual=[bool(f['tracks'][track][10]) for f in frames[start:end]]
                        self.assertEqual(actual,[True]*on+[False]*(length-on),(track,j))

    def test_frame_gates_keep_time_at_several_ticks_per_frame(self):
        sys.path.insert(0,str(ROOT/'Driver/tests'))
        from test_driver import Player
        output=ROOT/'Driver/build/frame-gates-fast.gb'
        # u and q count frames, so their counters may exceed the ticks left.
        # Every track must still cross its note boundaries with track 0.
        notes='[4 c%5 d%7 e%3 f%11 g%24]'
        for tempo in (300,500,1200,2389):
            with self.subTest(tempo=tempo):
                self.run_cli(f"""Music0 {{
                    Track0,0 t{tempo} {notes}
                    Track1,1 u63 {notes}
                    Track2,2 v3 q2 {notes}
                    Track3,1 Q4 {notes}
                }}""",['-g','-o',str(output)])
                player=Player('frame-gates-fast')
                try:
                    frames=player.run(0,120)
                finally:
                    player.close()
                self.assertTrue(all(f['error']==0 for f in frames))
                for i,f in enumerate(frames):
                    # Active, remaining length and note.
                    states=[(t[0],t[4],t[8]) for t in f['tracks'][:4]]
                    self.assertEqual(states,[states[0]]*4,i)

    def test_tempo_limit(self):
        # 16 ticks per frame is just below t2390 at #Timebase 96.
        code,_=track(self.binary('Music0 { Track0,0 t2389 c }'))
        self.assertEqual((code[0],code[3]),(0x75,15))
        p=self.run_cli('Music0 { Track0,0 t2390 c }',success=False)
        self.assertIn('16 ticks per frame',p.stderr)

    def test_q_gate_look_ahead_does_not_wrap(self):
        sys.path.insert(0,str(ROOT/'Driver/tests'))
        from test_driver import Player
        output=ROOT/'Driver/build/q-ahead.gb'
        # q frames times ticks per frame passes 256 ticks for the longer q.
        notes='[4 c%255 d%255]'
        for tempo,short,long in ((1200,20,40),(2389,8,20),(2389,15,63)):
            with self.subTest(tempo=tempo,short=short,long=long):
                self.run_cli(f"""Music0 {{
                    Track0,0 t{tempo} {notes}
                    Track1,1 q{short} {notes}
                    Track2,2 v3 q{long} {notes}
                }}""",['-g','-o',str(output)])
                player=Player('q-ahead')
                try:
                    frames=player.run(0,110)
                finally:
                    player.close()
                self.assertTrue(all(f['error']==0 for f in frames))
                notes_on=[f['tracks'][0][8] for f in frames]
                starts=[0]+[i for i in range(1,len(frames)) if notes_on[i]!=notes_on[i-1]]
                self.assertGreaterEqual(len(starts),4)
                for start,end in zip(starts,starts[1:]):
                    length=end-start
                    for track_,q in ((1,short),(2,long)):
                        on=max(1,length-q)
                        actual=[bool(f['tracks'][track_][10]) for f in frames[start:end]]
                        self.assertEqual(actual,[True]*on+[False]*(length-on),(track_,start))

    def test_wave_native_volume_levels(self):
        sys.path.insert(0,str(ROOT/'Driver/tests'))
        from test_driver import Player
        output=ROOT/'Driver/build/wave-volume.gb'
        levels=[0,0x60,0x40,0x20]

        def play(source,count,cgb=False):
            self.run_cli(source,['-g','-o',str(output)])
            player=Player('wave-volume',cgb=cgb)
            try:
                frames=player.run(0,count)
                self.assertTrue(all(f['error']==0 for f in frames))
                return frames
            finally:
                player.close()

        for cgb in (False,True):
            with self.subTest(cgb=cgb,scenario='four levels'):
                frames=play('Music0 {Track0,2 l%2 v0 a v1 a v2 a v3 a}',8,cgb)
                volumes=[0,0,1,1,2,2,3,3]
                self.assertEqual([f['tracks'][0][9] for f in frames],volumes)
                self.assertEqual([f['tracks'][0][10] for f in frames],volumes)
                self.assertEqual([f['regs'][12]&0x60 for f in frames],[levels[v] for v in volumes])
            with self.subTest(cgb=cgb,scenario='relative volume clamps'):
                frames=play('Music0 {Track0,2 l%1 v3 a v+1 a v-2 a v-3 a v+2 a}',5,cgb)
                self.assertEqual([f['tracks'][0][10] for f in frames],[3,3,1,0,2])
            with self.subTest(cgb=cgb,scenario='release'):
                frames=play('@E0 {3 | 2 F0 | 1 F2 0}\nMusic0 {Track0,2 @v0 u3 a%8}',8,cgb)
                volumes=[3,2,2,1,1,0,0,0]
                self.assertEqual([f['tracks'][0][10] for f in frames],volumes)
                self.assertEqual([f['regs'][12]&0x60 for f in frames],[levels[v] for v in volumes])
        for volume in range(4):
            for envelope in range(4):
                with self.subTest(volume=volume,envelope=envelope):
                    source=f'@E0 {{{envelope}}}\nMusic0 {{Track0,2 v{volume} @v0 a%100}}'
                    data=self.binary(source)
                    code,_=track(data)
                    self.assertEqual(code[:2],bytes([239,volume]))
                    self.assertEqual(data[far(code,3)+2],envelope)
                    f=play(source,1)[0]
                    expected=(volume*envelope+1)//3
                    self.assertEqual(f['tracks'][0][10],expected)
                    self.assertEqual(f['regs'][12]&0x60,levels[expected])
        frames=play('Music0 {Track0,2 a%10 Track1,0 a%10 Track2,1 a%10 Track3,3 a%10}',1)
        self.assertEqual([t[9] for t in frames[0]['tracks'][:4]],[3,15,15,15])
        # A subroutine shared by wave and pulse returns each to its own maximum
        # after a pseudo-delay tail, whichever channel is compiled first.
        for devices in ((2,0),(0,2)):
            with self.subTest(devices=devices):
                frames=play('\\0 {l%8 pd1,1,48 a a} Music0 {'+' '.join(f'Track{i},{d} \\0 r1' for i,d in enumerate(devices))+'}',24)
                for i,d in enumerate(devices):
                    maximum=3 if d==2 else 15
                    seen=[f['tracks'][i][9] for f in frames]
                    changes=[v for k,v in enumerate(seen) if not k or v!=seen[k-1]]
                    self.assertEqual(changes[:3],[maximum,1,maximum])
                    self.assertEqual({f['tracks'][i][0] for f in frames},{1})
        code,_=track(self.binary('Music0 {Track0,2 l4 pd1,1,16 a}'))
        self.assertEqual(code,bytes([185,18,239,1,185,6,239,3,127]))
        for body in ['v4 a','v15 a','v+4 a','v-4 a','pd1,4,16 a','@v0 a','@M0 a','\\0']:
            with self.subTest(invalid_wave_volume=body):
                source='@E0 {4}\n@M0 {a4 @v0}\n\\0 {v4 a}\nMusic0 {Track0,2 '+body+'}'
                p=self.run_cli(source,success=False)
                self.assertIn('0..3' if not body.startswith('pd') else '-1..3',p.stderr)
        # The same envelope definition and v15 remain valid on pulse/noise.
        self.binary('@E0 {15}\nMusic0 {Track0,0 v15 @v0 a Track1,1 v15 a Track2,3 v15 a}')

    def test_envelope_hardware_encoding(self):
        source='@E0 {15 he1,0 F2 | 10 he* F0 | 5 he2,1 F2 0} Music0 {Track0,0 @v0 a}'
        data=self.binary(source)
        code,_=track(data)
        at=far(code,1)
        self.assertEqual(data[at:at+14],bytes([2,0x83,15,2,1,10,0,0,5,2,10,0,0,255]))
        # A plain entry inherits the track he setting; the implicit release stays plain.
        data=self.binary('@E0 {15 he7,1 F0 8} Music0 {Track0,1 @v0 a}')
        code,_=track(data); at=far(code,1)
        self.assertEqual(data[at:at+11],bytes([0x81,0x83,15,0,15,8,1,255,0,0,255]))
        # Existing pair tables retain exactly their former binary representation.
        data=self.binary('@E0 {15 F2 | 10 F0 | 0} Music0 {Track0,0 @v0 a}')
        code,_=track(data); at=far(code,1)
        self.assertEqual(data[at:at+8],bytes([2,3,15,2,10,0,0,0]))

    def test_envelope_register_values(self):
        readable='@E0 {15 he1,0 F2 | 10 he2,0 F2 12 he1,1 F2 | 6 he1,0 F2 0 he*} '
        registers='@E0 {vr$F1 F2 | vr$A2 F2 vr$C9 F2 | vr$61 F2 vr$00} '
        for device in [0,1,3]:
            with self.subTest(device=device):
                song=f'Music0 {{Track0,{device} v12 @v0 a2}}'
                self.assertEqual(self.binary(registers+song),self.binary(readable+song))
        # Decimal, binary, lower case and boundary values share the same register format.
        self.assertEqual(self.binary('@E0 {vr241 VR%10101001 Vr255 vR0 vr$08 vr$0F} Music0 {Track0,0 @v0 a}'),
                         self.binary('@E0 {15 he1,0 10 he1,1 15 he7,1 0 he* 0 he0,1 0 he7,1} Music0 {Track0,0 @v0 a}'))
        data=self.binary('@E0 {vr$F1 F0} Music0 {Track0,0 @v0,3 a}')
        code,_=track(data);at=far(code,1)
        self.assertEqual(code[4],3)
        self.assertEqual(data[at:at+8],bytes([0x81,0x82,15,0,1,0,0,255]))
        self.assertEqual(self.binary('@E0 {VR=$F1 F2 vr=169} Music0 {Track0,0 vr$F1 @v0 a}'),
                         self.binary('@E0 {15 he1,0 F2 10 he1,1} Music0 {Track0,0 VR241 @v0 a}'))
        # Existing numeric bytes keep their meaning, including $FF as signed pitch data.
        data=self.binary('@E0 {$FF F2} Music0 {Track0,0 @f0 a}')
        code,_=track(data);at=far(code,1)
        self.assertEqual(data[at:at+6],bytes([0x81,2,255,2,0,0]))

    def test_envelope_register_diagnostics(self):
        for value in ['vr-1','vr256','vr$100','vr','vr$GG','vr$F1 he*','R$F1']:
            with self.subTest(value=value):
                self.run_cli('@E0 {'+value+'} Music0 {Track0,0 @v0 a}',success=False)
        for body in ['Track0,2 @v0 a','Track0,0 @f0 a','Track0,0 @n0 a','Track0,0 @t0 a']:
            with self.subTest(body=body):
                p=self.run_cli('@E0 {vr$00} Music0 {'+body+'}',success=False)
                self.assertIn('pulse/noise volume envelope',p.stderr)

    def test_noise_register_values(self):
        for command in ['nr$35','nr53','nr%00110101','nr0x35','NR$35','Nr=53','nR=$35']:
            with self.subTest(command=command):
                code,_=track(self.binary(f'Music0 {{Track0,3 {command} a}}'))
                self.assertEqual(long_form(code),bytes([0xFC,0x35,0x80+57,24,0x7F]))
        source='@M0 {c4 nr$35\nd4 nr$08} $sound {nr$FF} \\0 {nr$00 a} Music0 {Track0,3 @M0 cd $sound \\0}'
        data=self.binary(source)
        self.assertIn(bytes([0xFC,0x35,0x80+48,24,0xFC,8,0x80+50,24,0xFC,255,0xF8]),long_form(track(data)[0]))
        self.assertIn(bytes([0xFC,0,57,0x6E]),data)
        data=self.binary('@E0 {nr$00 F2 | nr$01 F3 1 F0 | nr$FF} Music0 {Track0,3 @t0,4 a}')
        code,_=track(data); at=far(code,1)
        self.assertEqual(code[4],4)
        self.assertEqual(data[at:at+14],bytes([2,0x84,0,2,0x10,1,3,0x10,1,0,255,255,0,0x10]))
        self.assertEqual(self.binary('@E0 {NR=255 nr%00000000 nr0x01} Music0 {Track0,3 @t0 a}'),
                         self.binary('@E0 {nr$FF nr$00 nr$01} Music0 {Track0,3 @t0 a}'))
        # Ordinary noise tone tables retain their original two-byte representation.
        data=self.binary('@E0 {0 F2 1 F0} Music0 {Track0,3 @t0 a}')
        code,_=track(data); at=far(code,1)
        self.assertEqual(data[at:at+8],bytes([0x81,3,0,2,1,0,0,0]))

    def test_noise_register_diagnostics(self):
        for command in ['nr-1','nr256','nr$100','nr','nr=','nr$GG']:
            with self.subTest(command=command):
                self.run_cli('Music0 {Track0,3 '+command+' a}',success=False)
                self.run_cli('@E0 {'+command+'} Music0 {Track0,3 @t0 a}',success=False)
        for device in [0,1,2]:
            for body in ['nr$35 a','@M0 c','\\0']:
                with self.subTest(device=device,body=body):
                    p=self.run_cli(f'@M0 {{c4 nr$35}} \\0 {{nr$35 a}} Music0 {{Track0,{device} {body}}}',success=False)
                    self.assertIn('requires the noise channel',p.stderr)
        for body in ['Track0,0 @t0 a','Track0,1 @t0 a','Track0,2 @t0 a',
                     'Track0,3 @v0 a','Track0,3 @n0 a']:
            with self.subTest(body=body):
                p=self.run_cli('@E0 {nr$00} Music0 {'+body+'}',success=False)
                self.assertIn('noise tone envelope',p.stderr)
        for values in ['nr$35 vr$F1','15 he1,0 nr$08','nr$35 2','nr$08 -1']:
            with self.subTest(values=values):
                self.run_cli('@E0 {'+values+'} Music0 {Track0,3 @t0 a}',success=False)
        p=self.run_cli('Music0 {Track0,3 L [2 nr$7F]}',success=False)
        self.assertIn('63 commands',p.stderr)

    def test_noise_register_playback(self):
        sys.path.insert(0,str(ROOT/'Driver/tests'))
        from test_driver import Player
        output=ROOT/'Driver/build/noise-register.gb'
        # Every NR43 byte survives note changes; width changes alone retrigger a slur.
        source='Music0 {Track0,3 '+''.join(f'nr${value:02X} '+('&' if value else '')+'c%2 ' for value in range(256))+'}'
        self.run_cli(source,['-g','-o',str(output)])
        for cgb in (False,True):
            with self.subTest(cgb=cgb):
                player=Player('noise-register',cgb=cgb)
                try:
                    f=player.run(0,512)
                    self.assertTrue(all(x['error']==0 for x in f))
                    self.assertEqual([x['regs'][18] for x in f],[v for v in range(256) for _ in range(2)])
                    self.assertEqual([i for i,x in enumerate(f) if (3,1) in x['writes']],[0]+list(range(16,512,16)))
                finally:
                    player.close()
        # A mixed tone envelope overrides the base nr setting, then @t* restores it.
        source='@E0 {nr$35 F2 nr$08 F2 1 F0} Music0 {Track0,3 nr$22 @t0,1 c%8 @t* &d%2 @0 &d%2}'
        self.run_cli(source,['-g','-o',str(output)])
        for cgb in (False,True):
            with self.subTest(cgb=cgb,envelope=True):
                player=Player('noise-register',cgb=cgb)
                try:
                    f=player.run(0,12)
                    self.assertTrue(all(x['error']==0 for x in f))
                    self.assertEqual([x['regs'][18] for x in f],[0x35]*3+[8]*2+[0x3F]*3+[0x22]*2+[0x35]*2)
                finally:
                    player.close()
        # Note envelopes affect table tones, but absolute NR43 values ignore note offsets.
        source='@E0 {12 F0} Music0 {Track0,3 @n0 nr$01 c%2 &d%2 @1 &d%2}'
        self.run_cli(source,['-g','-o',str(output)])
        player=Player('noise-register')
        try:
            f=player.run(0,6)
            self.assertTrue(all(x['error']==0 for x in f))
            self.assertEqual([x['regs'][18] for x in f],[1]*4+[0x0D]*2)
        finally:
            player.close()

    def test_noise_register_envelope_timing(self):
        sys.path.insert(0,str(ROOT/'Driver/tests'))
        from test_driver import Player
        output=ROOT/'Driver/build/noise-register.gb'
        cases=[
            ('@E0 {nr$35 F1 | nr$08 F2 nr$01 F1 | nr$00} Music0 {Track0,3 @t0 c%8}',
             [0x35,8,8,1,8,8,1,8]),
            ('@E0 {nr$35 F0 | nr$35 F0 | nr$08 F2 nr$01} @E1 {15 F0 | 15 F0 | 15 F0} '
             'Music0 {Track0,3 @v1 @t0 u4 c%8}',[0x35]*4+[8]*2+[1]*2),
            ('@E0 {0 F1 1 F1} Music0 {Track0,3 nr$22 @t0 c%4 @t* &d%2 @t0 &c%2 nr$09 &c%2}',
             [0x37,0x3F,0x37,0x3F,0x22,0x22,0x37,0x3F,9,9]),
            ('@E0 {'+' '.join(f'nr{v}' for v in range(126))+'} Music0 {Track0,3 @t0 c%130}',
             list(range(126))+list(range(4)))
        ]
        for source,expected in cases:
            self.run_cli(source,['-g','-o',str(output)])
            for cgb in (False,True):
                with self.subTest(cgb=cgb,source=source[:80]):
                    player=Player('noise-register',cgb=cgb)
                    try:
                        frames=player.run(0,len(expected))
                        self.assertTrue(all(f['error']==0 for f in frames))
                        self.assertEqual([f['regs'][18] for f in frames],expected)
                    finally:
                        player.close()

    def test_track_register_values(self):
        for device in [0,1,3]:
            for command in ['vr$F1','vr241','vr%11110001','vr0xF1','VR$F1','Vr241','vR$F1','vr=241','vr=%11110001','vr=0xF1','vr=$F1']:
                with self.subTest(device=device,command=command):
                    code,_=track(self.binary(f'Music0 {{Track0,{device} {command} a}}'))
                    self.assertEqual(long_form(code),bytes([0xFB,0xF1,0x80+57,24,0x7F]))
        # Uppercase rests and raw tick lengths retain their old interpretation.
        code,_=track(self.binary('Music0 {Track0,0 vr$FF r4 R4 r%12 R%12}'))
        self.assertEqual(long_form(code),bytes([0xFB,255,0xEC,24,0xEC,24,0xEC,12,0xEC,12,0x7F]))
        # A raw setting can be the only note-map command, without becoming a rest destination.
        source='@M0 {c4 vr$F1\nd4 r vr$A2} Music0 {Track0,3 @M0 cd}'
        code,_=track(self.binary(source))
        self.assertEqual(long_form(code),bytes([0xFB,0xF1,0x80+48,24,0xFB,0xA2,0xEC,24,0x7F]))

    def test_register_hex_values_are_one_byte(self):
        # $/0x register values stop after two hex digits, so a following note stays a note.
        for command in ['vr$f1c','vr0xF1c','VR=$F1c']:
            with self.subTest(command=command):
                code,_=track(self.binary(f'Music0 {{Track0,0 {command}}}'))
                self.assertEqual(long_form(code),bytes([0xFB,0xF1,0x80+48,24,0x7F]))
        code,_=track(self.binary('Music0 {Track0,3 nr$35c nr$3c}'))
        self.assertEqual(long_form(code),bytes([0xFC,0x35,0x80+48,24,0xFC,0x3C,0x7F]))
        # Inside @E, the duration can follow the register value without a space.
        data=self.binary('@E0 {vr$F1F2 vr$00} Music0 {Track0,0 @v0 a}')
        code,_=track(data); at=far(code,1)
        self.assertEqual(data[at:at+11],bytes([0x81,0x83,15,2,1,0,1,0,0,0,0xFF]))
        source='$sound {vr$F1} \\0 {vr$A2 a} Music0 {Track0,0 $sound c \\0}'
        data=self.binary(source)
        self.assertIn(bytes([0xFB,0xF1,0x80+48,24,0xF8]),long_form(track(data)[0]))
        self.assertIn(bytes([0xFB,0xA2,57,0x6E]),data)
        # Relative volume uses the track level saved before vr.
        code,_=track(self.binary('Music0 {Track0,0 v7 vr$A1 v+2 c pd1,4,16 d}'))
        self.assertEqual(code[-3:],bytes([0xEF,9,0x7F]))
        code,_=track(self.binary('Music0 {Track0,0 vr$09 pd1,4,16 a}'))
        self.assertEqual(code[-3:],bytes([0xFB,9,0x7F]))
        code,_=track(self.binary('Music0 {Track0,0 vr$09 v+0 pd1,4,16 a}'))
        self.assertEqual(code[-3:],bytes([0xFB,9,0x7F]))
        code,_=track(self.binary('Music0 {Track0,0 vr$F1 he* pd1,4,16 a}'))
        self.assertEqual(code[-3:],bytes([0xEF,15,0x7F]))

    def test_track_register_diagnostics(self):
        for command in ['vr=-1','vr=256','vr$100','vr=','vr$GG','vr-1','vr256','vr']:
            with self.subTest(command=command):
                p=self.run_cli('Music0 {Track0,0 '+command+' a}',success=False)
                self.assertTrue('register value' in p.stderr or 'number' in p.stderr)
        for body in ['vr$F1 a','vr$00 a','@M0 c','\\0']:
            with self.subTest(wave=body):
                p=self.run_cli('@M0 {c4 vr$F1} \\0 {vr$F1 a} Music0 {Track0,2 '+body+'}',success=False)
                self.assertIn('no hardware volume envelope',p.stderr)
        p=self.run_cli('Music0 {Track0,0 L [2 vr$7F]}',success=False)
        self.assertIn('63 commands',p.stderr)

    def test_track_register_playback(self):
        sys.path.insert(0,str(ROOT/'Driver/tests'))
        from test_driver import Player
        output=ROOT/'Driver/build/track-register.gb'
        for cgb in (False,True):
            for device,register in [(0,2),(1,7),(3,17)]:
                with self.subTest(cgb=cgb,device=device):
                    source=f'Music0 {{Track0,{device} vr$F1 a%2 vr$A9 &a%2 vr$A9 &a%2 vr$09 &a%4 v0 &a%2 vr$C2 &a%2 he* &a%2}}'
                    self.run_cli(source,['-g','-o',str(output)])
                    player=Player('track-register',cgb=cgb)
                    try:
                        f=player.run(0,16)
                        self.assertTrue(all(x['error']==0 for x in f))
                        self.assertEqual([x['regs'][register] for x in f],
                                         [0xF1]*2+[0xA9]*4+[9]*4+[8]*2+[0xC2]*2+[8]*2)
                        self.assertEqual([i for i,x in enumerate(f) if x['envelope_writes']], [0,2,4,6,12])
                        self.assertEqual([i for i,x in enumerate(f) if (device,1) in x['writes']], [0,2,4,6,12])
                    finally:
                        player.close()
        source='@E0 {| 6 | vr$52 F0} Music0 {Track0,0 v10 @v0 a%2 vr$A4 c%2 vr$A9 d%2 @v0 a%2 vr$A4 c%2 @v* d%2}'
        self.run_cli(source,['-g','-o',str(output)])
        player=Player('track-register')
        try:
            f=player.run(0,12)
            self.assertEqual([x['regs'][2] for x in f],
                             [0x40]*2+[0xA4]*2+[0xA9]*2+[0x40]*2+[0xA4]*2+[0xA0]*2)
        finally:
            player.close()
        self.run_cli('Music0 {Track0,0 vr$09 u4 a%8}', ['-g','-o',str(output)])
        player=Player('track-register')
        try:
            self.assertEqual([x['owners'][0] for x in player.run(0,8)],[0]*4+[255]*4)
        finally:
            player.close()
        self.run_cli('Music0 {Track0,0 vr$09 pd1,8,32 a%8 a%8}', ['-g','-o',str(output)])
        player=Player('track-register')
        try:
            f=player.run(0,16)
            self.assertTrue(all(x['owners'][0]==0 and x['error']==0 for x in f))
            self.assertEqual([f[i]['tracks'][0][39]&1 for i in [0,8]],[1,1])
        finally:
            player.close()

    def test_gbs_track_register_attack_and_decay(self):
        from gbs_player import GbsPlayer
        sys.path.insert(0,str(ROOT/'Driver/.tools/test-python'))
        import numpy as np
        output=self.folder/'track-register.gbs'
        source=''
        for device in [0,1,3]:
            for attack in [0,1]:
                register='09' if attack else 'F1'
                source+=f'Music{device*2+attack} {{Track0,{device} vr${register} a%60}} '
        self.run_cli(source,['-o',str(output)])
        with GbsPlayer(output.read_bytes()) as player:
            for song in range(6):
                with self.subTest(song=song):
                    player.start(song)
                    samples=np.frombuffer(player.render(1.3),dtype='<i2').reshape(-1,2)[:,0].astype(float)
                    early=float(np.std(samples[round(44100*0.03):round(44100*0.08)]))
                    late=float(np.std(samples[round(44100*0.35):round(44100*0.45)]))
                    if song%2:
                        self.assertGreater(late,early*2)
                    else:
                        self.assertGreater(early,100)
                        self.assertLess(late,early/8)
                    self.assertLess(float(np.std(samples[round(44100*1.1):])),5)

    def test_envelope_hardware_diagnostics(self):
        invalid=[
            ('@E0 {he1,0 15}', 'follow'),
            ('@E0 {15 | he1,0 10 | 0}', 'follow'),
            ('@E0 {15 he8,0}', 'pace'),
            ('@E0 {15 he1,2}', 'direction'),
            ('@E0 {15 he1}', 'Expected'),
            ('@E0 {15 he1,0 he*}', 'Duplicate'),
            ('@E0 {16 he1,0} Music0 {Track0,0 @v0 a}', '0..15'),
        ]
        for source,message in invalid:
            with self.subTest(source=source):
                if 'Music' not in source: source+=' Music0 {Track0,0 @v0 a}'
                p=self.run_cli(source,success=False)
                self.assertIn(message,p.stderr)
        for body in ['Track0,2 @v0 a','Track0,0 @f0 a','Track0,0 @n0 a',
                     'Track0,0 @t0 a','Track0,2 @M0 a','Track0,2 \\0']:
            with self.subTest(body=body):
                p=self.run_cli('@E0 {1 he*} @M0 {a4 @v0} \\0 {@v0 a} Music0 {'+body+'}',success=False)
                self.assertIn('pulse/noise volume envelope',p.stderr)

    def test_envelope_hardware_register_timing(self):
        sys.path.insert(0,str(ROOT/'Driver/tests'))
        from test_driver import Player
        output=ROOT/'Driver/build/envelope-hardware.gb'
        definition='@E0 {15 he1,0 F2 15 he2,0 F2 15 he2,0 F2 | 7 he* F0 | 4 he1,1 F2 0 he*} '
        for cgb in (False,True):
            for device,register in [(0,2),(1,7),(3,17)]:
                with self.subTest(cgb=cgb,device=device):
                    self.run_cli(definition+f'Music0 {{Track0,{device} v10 he7,1 @v0 u8 a%14}}',
                                 ['-g','-o',str(output)])
                    player=Player('envelope-hardware',cgb=cgb)
                    try:
                        f=player.run(0,14)
                        self.assertTrue(all(x['error']==0 for x in f))
                        self.assertEqual([x['regs'][register] for x in f],
                                         [0xA1]*2+[0xA2]*4+[0x50]*2+[0x39]*2+[8]*4)
                        self.assertEqual([i for i,x in enumerate(f) if x['envelope_writes']], [0,2,4,6,8])
                        self.assertEqual([i for i,x in enumerate(f) if (device,1) in x['writes']], [0,2,4,6,8])
                        self.assertEqual([x['tracks'][0][23] for x in f],[15]*14)
                        self.assertEqual([x['tracks'][0][36] for x in f], [1]*2+[2]*4+[0]*2+[9]*2+[0]*4)
                    finally:
                        player.close()
        # A one-frame stage switches once per video frame even at two sequence ticks/frame.
        for tempo in [40,299]:
            self.run_cli('@E0 {| 15 he1,0 15 he1,0 | 0} Music0 {Track0,0 t'+str(tempo)+' @v0 a%255}',
                         ['-g','-o',str(output)])
            player=Player('envelope-hardware')
            try:
                f=player.run(0,12)
                self.assertEqual([x['envelope_writes'] for x in f],[[(0,0xF1)]]*12)
            finally:
                player.close()
        # Selecting an envelope on the second sequence pass of a slur must start entry 1.
        source='@E0 {15 he1,0 F0} @E1 {15 he2,0 F0} Music0 {Track0,0 t299 @v0 a%2 @v1 &a%10}'
        self.run_cli(source,['-g','-o',str(output)])
        player=Player('envelope-hardware')
        try:
            f=player.run(0,3)
            self.assertTrue(all(x['error']==0 for x in f))
            self.assertEqual(f[0]['envelope_writes'],[(0,0xF1)])
            self.assertEqual(f[1]['envelope_writes'],[(0,0xF2)])
            self.assertEqual(f[2]['envelope_writes'],[])
        finally:
            player.close()
        # A plain stage inherits the track-level he instead of the previous stage's setting.
        self.run_cli('@E0 {15 he1,0 15 F0} Music0 {Track0,0 he7,1 @v0 a%10}', ['-g','-o',str(output)])
        player=Player('envelope-hardware')
        try:
            f=player.run(0,4)
            self.assertEqual([x['regs'][2] for x in f],[0xF1,0xFF,0xFF,0xFF])
            self.assertEqual([x['envelope_writes'] for x in f],[[(0,0xF1)],[(0,0xFF)],[],[]])
        finally:
            player.close()
        # Entry-specific delay, same-note ties and clearing @v preserve the base he.
        source='@E0 {| 15 he1,0 F2 15 he2,0 F2 | 0} Music0 {Track0,0 he7,1 @v0,3 a%3 &a%5 @v* &a%4}'
        self.run_cli(source,['-g','-o',str(output)])
        player=Player('envelope-hardware')
        try:
            f=player.run(0,12)
            self.assertEqual([x['regs'][2] for x in f],[0xF1]*5+[0xF2]*2+[0xF1]+[0xFF]*4)
            self.assertEqual([i for i,x in enumerate(f) if x['envelope_writes']], [0,5,7,8])
        finally:
            player.close()

    def test_envelope_hardware_long_tables_and_zero_attack(self):
        sys.path.insert(0,str(ROOT/'Driver/tests'))
        from test_driver import Player
        output=ROOT/'Driver/build/envelope-hardware.gb'
        long='@E0 {| '+'15 he1,0 '*126+'} Music0 {Track0,0 @v0 Q6 a%168}'
        self.run_cli(long,['-g','-o',str(output)])
        player=Player('envelope-hardware')
        try:
            f=player.run(0,130)
            self.assertTrue(all(x['error']==0 for x in f))
            self.assertEqual([x['tracks'][0][43] for x in f[:126]],list(range(1,127)))
            self.assertEqual([x['tracks'][0][43] for x in f[126:]],[127]*4)
            self.assertEqual([x['regs'][2] for x in f[126:]],[8]*4)
        finally:
            player.close()
        for cgb in (False,True):
            for body,owners in [('@v0 u4 a%8',[0]*4+[255]*4),
                                ('v0 @v0 a%8',[255]*8),
                                ('o0 @v0 a%8',[255]*8)]:
                self.run_cli('@E0 {0 he1,1 F0} Music0 {Track0,0 '+body+'}', ['-g','-o',str(output)])
                player=Player('envelope-hardware',cgb=cgb)
                try:
                    f=player.run(0,8)
                    self.assertTrue(all(x['error']==0 for x in f))
                    self.assertEqual([x['owners'][0] for x in f],owners)
                    if owners[0]==0:
                        self.assertEqual([x['regs'][2] for x in f[:4]],[9]*4)
                finally:
                    player.close()

        # Hardware attacks claim priority at volume zero and restore after a higher-priority note.
        source='@E0 {0 he1,1 F0} Music0 {Track0,0 r%2 a%2 Track1,0 @v0 a%12}'
        self.run_cli(source,['-g','-o',str(output)])
        player=Player('envelope-hardware')
        try:
            f=player.run(0,7)
            self.assertEqual([x['owners'][0] for x in f],[1,1,0,0,1,1,1])
            self.assertEqual([x['regs'][2] for x in f],[9,9,0xF0,0xF0,9,9,9])
        finally:
            player.close()
        self.run_cli('@E0 {0 he0,1 F0} Music0 {Track0,0 @v0 a%8}', ['-g','-o',str(output)])
        player=Player('envelope-hardware')
        try:
            self.assertEqual([x['owners'][0] for x in player.run(0,4)],[255]*4)
        finally:
            player.close()

    def test_gbs_envelope_hardware_attack_and_decay(self):
        from gbs_player import GbsPlayer
        sys.path.insert(0,str(ROOT/'Driver/.tools/test-python'))
        import numpy as np
        output=self.folder/'envelope-hardware.gbs'
        source='@E0 {15 he1,0 F0} @E1 {0 he1,1 F0} '
        for device in [0,1,3]:
            for envelope in [0,1]:
                source+=f'Music{device*2+envelope} {{Track0,{device} @v{envelope} a%60}} '
        self.run_cli(source,['-o',str(output)])
        with GbsPlayer(output.read_bytes()) as player:
            for song in range(6):
                with self.subTest(song=song):
                    player.start(song)
                    samples=np.frombuffer(player.render(1.3),dtype='<i2').reshape(-1,2)[:,0].astype(float)
                    early=float(np.std(samples[round(44100*0.03):round(44100*0.08)]))
                    late=float(np.std(samples[round(44100*0.35):round(44100*0.45)]))
                    if song%2:
                        self.assertGreater(late,early*2)
                    else:
                        self.assertGreater(early,100)
                        self.assertLess(late,early/8)
                    self.assertLess(float(np.std(samples[round(44100*1.1):])),5)

    def test_default_gbs_and_format_selection(self):
        source='Music10 {Track0,0 a} Music2 {Track0,2 v3 a}'
        self.run_cli(source,[])
        gbs_path=self.source.with_suffix('.gbs')
        data=gbs_path.read_bytes()
        self.assertEqual(data[:6],b'GBS\1\2\1')
        self.assertEqual([word(data,p) for p in (6,8,10,12)],[0x400,0x400,0x403,0xDFFF])
        self.assertEqual(data[14:16],b'\0\0')
        self.assertEqual(data[0x10:0x30],b'?'+bytes(31))
        raw=self.binary(source)
        music_offset=GBS_MUSIC
        self.assertEqual(data[music_offset:],raw)
        self.assertEqual(len(data),music_offset+len(raw))
        self.assertFalse(self.source.with_suffix('.gb').exists())
        self.assertFalse(self.source.with_suffix('.sym').exists())
        self.run_cli(source,['--gbs'])
        self.assertEqual(gbs_path.read_bytes(),data)
        for suffix,magic in [('.gbs',b'GBS'),('.gb',bytes([0,0xC3])),('.bin',b'GBD'),('.asm',b'; Generated')]:
            with self.subTest(extension=suffix):
                output=self.folder/('selected'+suffix)
                self.run_cli(source,['-o',str(output)])
                payload=output.read_bytes()
                if suffix=='.gb':
                    self.assertEqual(len(payload),32768)
                    self.assertEqual(payload[ROM_MUSIC:ROM_MUSIC+3],b'GBD')
                else:
                    self.assertTrue(payload.startswith(magic))
        explicit=self.folder/'explicit.data'
        self.run_cli(source,['-s','-o',str(explicit)])
        self.assertTrue(explicit.read_bytes().startswith(b'GBS'))
        import shutil
        isolated=self.folder/'standalone.exe'
        shutil.copyfile(EXE,isolated)
        output=self.folder/'standalone.gbs'
        process=subprocess.run([str(isolated),str(self.source),'-o',str(output)],cwd=self.folder,capture_output=True)
        self.assertEqual(process.returncode,0,process.stderr)
        self.assertEqual(output.read_bytes(),data)

    def test_gbs_metadata_fields(self):
        output=self.folder/'metadata.gbs'
        source='#Title "'+('T'*40)+'"\n#Artist "'+('A'*32)+'"\n#Copyright "2026"\nMusic0 {Track0,0 a}'
        self.run_cli(source,['-s','-o',str(output)])
        data=output.read_bytes()
        self.assertEqual(data[0x10:0x30],b'T'*32)
        self.assertEqual(data[0x30:0x50],b'A'*32)
        self.assertEqual(data[0x50:0x70],b'2026'+bytes(28))
        # GBS strings are CP932; a double-byte character is never split at the 32-byte limit.
        self.run_cli('#Title "a'+('あ'*16)+'"\nMusic0 {Track0,0 a}',['-s','-o',str(output)])
        title=output.read_bytes()[0x10:0x30]
        self.assertEqual(title,('a'+'あ'*15).encode('cp932')+b'\0')

    def test_source_numbers_up_to_int_max(self):
        # Source numbers never reach the output, so large ones compile to the same data.
        source=('@E%d {15 F2 | 10 F0 | 0}\n@M%d {c4 d4}\n\\%d {c}\n'
                'Music0 {Track0,0 @v%d c \\%d @p%d} Music%d {Track0,0 @m%d c}')
        big=2147483647
        self.assertEqual(self.binary(source%((big,)*8)),self.binary(source%((1,)*8)))
        for kind in 'VFNT':
            device=3 if kind=='N' else 0
            text='#Offset%s %d\n@E%d {1 F2 | 0}\nMusic0 {Track0,%d @%s%d c}'
            low=kind.lower()
            with self.subTest(offset=kind):
                expected=self.binary(text%(kind,0,1,device,low,1))
                self.assertEqual(self.binary(text%(kind,big,big,device,low,0)),expected)
                self.assertEqual(self.binary(text%(kind,-big+1,1,device,low,big)),expected)
        for bad in ['Music2147483648 {Track0,0 c}','Music0 {Track0,0 @p2147483648}',
                    f'#OffsetV 1\n@E1 {{15 F2 | 0}}\nMusic0 {{Track0,0 @v{big} c}}']:
            with self.subTest(source=bad):
                self.assertIn('too large',self.run_cli(bad,success=False).stderr)
        text=f'Music0 {{Track0,0 c}} Music{big} {{Track0,0 l1 c d}}'
        p=self.run_cli(text,['--start',f'{big}:2','-r','-o',str(self.output)])
        self.assertIn(f'Start: Music{big} ',p.stdout)
        for value in ['2147483648:1','9999999999:1']:
            with self.subTest(start=value):
                p=self.run_cli(text,['--start',value,'-r','-o',str(self.output)],success=False)
                self.assertIn('0..2147483647',p.stderr)

    def test_gbs_song_count_limit(self):
        output=self.folder/'many.gbs'
        source='\n'.join(f'Music{i} {{Track0,0 a}}' for i in range(255))
        self.run_cli(source,['-s','-o',str(output)])
        data=output.read_bytes()
        self.assertEqual(data[4:6],bytes([255,1]))
        self.run_cli(source+'\nMusic255 {Track0,0 a}',['-s','-o',str(output)],success=False)
        self.assertEqual(output.read_bytes(),data)

    def test_gbs_playback_with_libgme(self):
        from gbs_player import GbsPlayer
        sys.path.insert(0,str(ROOT/'Driver/.tools/test-python'))
        import numpy as np
        output=self.folder/'playback.gbs'
        metadata='#Title "GBS Test"\n#Artist "Composer"\n#Copyright "2026"\n'
        source=metadata+'Music10 {Track0,0 o5 L a%255} Music2 {Track0,0 o4 L a%255}'
        self.run_cli(source,['-o',str(output)])
        with GbsPlayer(output.read_bytes()) as player:
            self.assertEqual(player.count,2)
            self.assertEqual(player.metadata(0),{'game':'GBS Test','author':'Composer','copyright':'2026'})
            for index,frequency in [(0,440),(1,880),(0,440)]:
                with self.subTest(subsong=index):
                    player.start(index)
                    pcm=np.frombuffer(player.render(2),dtype='<i2').reshape(-1,2)
                    samples=pcm[4410:48510,0].astype(float)
                    self.assertGreater(float(np.max(np.abs(samples))),100)
                    spectrum=np.abs(np.fft.rfft(samples*np.hanning(len(samples))))
                    measured=float(np.argmax(spectrum)) # 44100 samples: one Hz per bin.
                    self.assertLess(abs(measured-frequency),5)
        # Run the original four-channel MML and independently hear each APU voice.
        process=subprocess.run([str(EXE),str(ROOT/'examples/demo.mml'),'-o',str(output)],capture_output=True)
        self.assertEqual(process.returncode,0,process.stderr)
        with GbsPlayer(output.read_bytes()) as player:
            for voice in range(4):
                with self.subTest(voice=voice):
                    player.start(0,muted=15^(1<<voice))
                    pcm=np.frombuffer(player.render(2),dtype='<i2')
                    self.assertGreater(int(np.max(np.abs(pcm.astype(np.int32)))),20)
        # The in-sequence @p request also works with a returning GBS play callback.
        self.run_cli('Music0 {Track0,0 @p10} Music10 {Track0,0 o5 L a%255}',['-s','-o',str(output)])
        with GbsPlayer(output.read_bytes()) as player:
            player.start(0)
            pcm=np.frombuffer(player.render(2),dtype='<i2').reshape(-1,2)[4410:48510,0].astype(float)
            self.assertLess(abs(int(np.argmax(np.abs(np.fft.rfft(pcm*np.hanning(len(pcm))))))-880),5)

    def test_gbs_rapid_wave_switches_and_stereo(self):
        from gbs_player import GbsPlayer
        sys.path.insert(0,str(ROOT/'Driver/.tools/test-python'))
        import numpy as np
        output=self.folder/'wave-switch.gbs'
        waves='@W1 {'+' '.join(str(x) for x in [0]*16+[15]*16)+'}\n'
        source=waves+'@E0 {| 0 F1 1 F1 | 0}\nMusic0 {Track0,2 o4 v3 @t0 p1 a%60 p2 a%60 p3 a%60}'
        self.run_cli(source,['-o',str(output)])
        with GbsPlayer(output.read_bytes()) as player:
            player.start(0)
            pcm=np.frombuffer(player.render(3.6),dtype='<i2').reshape(-1,2).astype(float)
            # Each 60-tick note lasts about one second at the default tempo.
            for seconds,active in [(0.5,[False,True]),(1.5,[True,False]),(2.5,[True,True])]:
                samples=pcm[round(44100*(seconds-0.1)):round(44100*(seconds+0.1))]
                for channel,sounding in enumerate(active):
                    level=float(np.sqrt(np.mean(samples[:,channel]**2)))
                    if sounding:
                        self.assertGreater(level,100)
                    else:
                        self.assertLess(level,5)
            # Frequent RAM replacement must not produce frame-sized dropouts.
            for at in range(4410,round(44100*2.9),441):
                samples=pcm[at:at+441]
                self.assertGreater(float(np.max(np.std(samples,axis=0))),20)

    def start_entry(self,text,args=None,song=0,number=0):
        """Partial-playback entry of a track: state bytes, then the jump into the original."""
        data=self.binary(text) if args is None else (self.run_cli(text,args+['-r','-o',str(self.output)]),self.output.read_bytes())[1]
        code,_=track(data,song,number)
        self.assertEqual(code[-6:-4],bytes([0x6D,1]))
        self.assertEqual(code[-1],0x6F)
        return data,code[:-6],far(code,len(code)-4)

    def test_start_marker_state_and_jump(self):
        data,head,target=self.start_entry('Music0 { Track0,0 t120 v10 v+2 k2 k-5 @1 @v0 @v* l4 c d ! e f }\n@E0 {15}')
        # Shared tempo first, then the latest state in order: volume, absolute key, tone, cleared envelope.
        self.assertEqual(head,bytes([0x75,0xBC,0xCD,0,0xEF,12,0x72,0xFD,0x74,1,0x78]))
        self.assertEqual(data[target:target+3],bytes([0x34,0x35,0x7F]))
        # The entry restores the default length that the original set before the start.
        _,head,target=self.start_entry('Music0 { Track0,0 l8 c c ! d d }')
        self.assertEqual(head,bytes([0xEE,12]))

    def test_start_unrolls_loops_and_subroutines(self):
        _,head,target=self.start_entry('Music0 { Track0,0 [3 c d ! e] f }')
        head=long_form(head)
        self.assertEqual(list(head[1::2]),[24]*7)
        self.assertEqual(list(head[::2]),[0xB4,0xB0,0xB2,0xB4,0xB0,0xB2,0xB4])
        data,head,target=self.start_entry('\\1 { c d ! e } Music0 { Track0,0 [2 \\1 f] g }')
        # The rest of the subroutine and the loop pass, then the loop's last pass calls it again.
        head=long_form(head)
        self.assertEqual(head[:4],bytes([0xB4,24,0xB5,24]))
        self.assertEqual(head[4],0xF8)
        self.assertEqual(data[far(head,5):far(head,5)+4],bytes([0x30,0x32,0x34,0x6E]))
        self.assertEqual(head[8:],bytes([0xB5,24]))
        self.assertEqual(data[target:target+2],bytes([0x37,0x7F]))
        # A loop break on the final pass is unrolled too.
        _,head,_=self.start_entry('Music0 { Track0,0 [2 ! c : d] e }')
        self.assertEqual(long_form(head),bytes([0xB0,24,0xB2,24,0xB0,24]))

    def test_start_after_forever_loop(self):
        data,head,target=self.start_entry('Music0 { Track0,0 c L d ! e f }')
        self.assertEqual(head,b'')
        self.assertEqual(data[target:target+2],bytes([0x34,0x35]))
        # The original end jumps back to its L, which the entry skipped.
        end=data[target+2:target+8]
        self.assertEqual(end[:2],bytes([0x6D,1]))
        self.assertEqual(end[5],0x6F)
        self.assertEqual(data[far(end,2):far(end,2)+2],bytes([0xED,0x32]))
        # A start before L keeps the original end.
        _,_,target=self.start_entry('Music0 { Track0,0 c ! d L e }')
        self.assertEqual(self.output.read_bytes()[target:target+4],bytes([0x32,0xED,0x34,0x7F]))

    def test_start_bar_cuts_notes_and_shares_tempo(self):
        args=['--start','2']
        source='Music0 { Track0,0 c2 d2 e2 Track1,1 t150 vr$A1 l1 c d Track2,3 r8 g1 a Track3,2 c4 }'
        p=self.run_cli(source,args+['-r','-o',str(self.output)])
        self.assertIn('Start: Music0 from tick 96',p.stdout)
        data=self.output.read_bytes()
        _,head,_=self.start_entry(source,args,number=0)
        self.assertEqual(head,bytes([0x75,0x2B,0x01,0x01])) # Track1's tempo, set by the first track
        _,head,_=self.start_entry(source,args,number=1)
        self.assertEqual(long_form(head),bytes([0xFB,0xA1]))
        _,head,_=self.start_entry(source,args,number=2)
        self.assertEqual(head,bytes([0xB7,12])) # the rest of the cut g1
        self.assertEqual(track(data,0,3)[0],bytes([0x7F])) # finished before the start
        _,head,_=self.start_entry('#Timebase 192\nMusic0 { Track0,0 l2 c d e }',['--start','1'])
        self.assertEqual(long_form(head,48),b'')

    def test_start_song_order_and_play_requests(self):
        source='Music0 { Track0,0 c } Music5 { Track0,0 c ! d @p0 }'
        p=self.run_cli(source)
        self.assertIn('0->5 1->0',p.stdout)
        data=self.output.read_bytes()
        _,head,target=self.start_entry(source)
        self.assertEqual(data[target:target+3],bytes([0x32,0x76,1])) # Music0 is now index 1
        self.assertEqual(track(data,1)[0][:2],bytes([0x30,0x7F]))
        # The CLI overrides markers and selects a Music.
        p=self.run_cli(source,['--start','0:1','-r','-o',str(self.output)])
        self.assertIn('Start: Music0 from tick 0',p.stdout)
        # The earliest marker wins, also from a subroutine.
        p=self.run_cli('\\1 { ! e } Music0 { Track0,0 c d \\1 Track1,1 c ! d }')
        self.assertIn('Start: Music0 from tick 24',p.stdout)

    def test_start_diagnostics(self):
        cases=[('Music0 { Track0,0 c d }',['--start','5'],'after the end'),
               ('Music0 { Track0,0 c d }',['--start','3:1'],'undefined Music3'),
               ('Music0 { Track0,0 @p1 c } Music1 { Track0,0 c }',['--start','2'],'Music change'),
               ('Music0 { Track0,0 c @p1 ! d } Music1 { Track0,0 c }',[],'never reached'),
               ('@M0 { c4 ! }\nMusic0 { Track0,0 @M0 c }',[],'note-map'),
               ('Music0 { Track0,0 c }',['--start','0'],'1..1000000'),
               ('Music0 { Track0,0 c }',['--start','x'],'--start expects'),
               ('Music0 { Track0,0 c }',['--start'],'Missing bar'),
               ('Music0 { Track0,0 c }',['--start','1','--start','1'],'more than once')]
        for source,args,message in cases:
            with self.subTest(source=source,args=args):
                p=self.run_cli(source,['-r','-o',str(self.output)]+args,success=False)
                self.assertIn(message,p.stderr)

    def test_start_gbs_playback_and_rom(self):
        from gbs_player import GbsPlayer
        sys.path.insert(0,str(ROOT/'Driver/.tools/test-python'))
        import numpy as np
        output=self.folder/'start.gbs'
        # 60 ticks are about one second; after o5 a the L loop returns to o4 a.
        self.run_cli('Music0 {Track0,0 o3 c%60 L o4 a%60 [2 ! o5 a%60]}',['-o',str(output)])
        with GbsPlayer(output.read_bytes()) as player:
            player.start(0)
            pcm=np.frombuffer(player.render(4),dtype='<i2').reshape(-1,2)[:,0].astype(float)
            for seconds,frequency in [(0.5,880),(1.5,880),(2.5,440),(3.5,880)]:
                with self.subTest(seconds=seconds):
                    samples=pcm[round(44100*(seconds-0.3)):round(44100*(seconds+0.3))]
                    spectrum=np.abs(np.fft.rfft(samples*np.hanning(len(samples))))
                    measured=float(np.argmax(spectrum))*44100/len(samples)
                    self.assertLess(abs(measured-frequency),10)
        sys.path.insert(0,str(ROOT/'Driver/tests'))
        from test_driver import Player
        rom=ROOT/'Driver/build/compiler-start-e2e.gb'
        p=subprocess.run([str(EXE),str(ROOT/'examples/demo.mml'),'--start','9','-o',str(rom)],capture_output=True)
        self.assertEqual(p.returncode,0,p.stderr)
        player=Player('compiler-start-e2e')
        try:
            player.frames.clear()
            for _ in range(600):
                player.p.tick(1,False,True)
            self.assertTrue(player.frames)
            self.assertTrue(all(f['error']==0 for f in player.frames))
            self.assertLess(max(player.costs[-600:]),70224)
        finally:
            player.close()

    def test_invalid_input_preserves_existing_output(self):
        self.output.write_bytes(b'keep existing file')
        self.run_cli('Music0 {Track0,0 @v999 c}',success=False)
        self.assertEqual(self.output.read_bytes(),b'keep existing file')
        self.run_cli('Music0 {Track0,0 c}',['-o',str(self.source)],success=False)
        self.assertIn(b'Music0',self.source.read_bytes())

    def test_invalid_cli(self):
        for args in [['--unknown'],['-o'],['-r','-a'],['-s','-g']]:
            with self.subTest(args=args):
                self.run_cli('Music0 {}',args,success=False)
        p=subprocess.run([str(EXE),'--help'],capture_output=True)
        self.assertEqual(p.returncode,0)

    def test_emulator_end_to_end(self):
        sys.path.insert(0,str(ROOT/'Driver/tests'))
        from test_driver import Player
        sample=ROOT/'examples/demo.mml'
        output=ROOT/'Driver/build/compiler-e2e.gb'
        p=subprocess.run([str(EXE),str(sample),'-o',str(output)],capture_output=True)
        self.assertEqual(p.returncode,0,p.stderr)
        for cgb in [False,True]:
            with self.subTest(cgb=cgb):
                player=Player('compiler-e2e',cgb=cgb)
                try:
                    player.frames.clear()
                    for _ in range(1000):
                        player.p.tick(1,False,True)
                    self.assertTrue(player.frames)
                    self.assertTrue(all(f['error']==0 for f in player.frames))
                    self.assertTrue(all(any(f['owners'][i]==i for f in player.frames) for i in range(4)))
                    self.assertLess(max(player.costs[-1000:]),70224)
                    frames=player.run(1,300)
                    self.assertTrue(all(f['error']==0 for f in frames))
                    self.assertEqual(frames[-1]['owners'],[255]*4)
                finally:
                    player.close()


if __name__=='__main__':
    parser=argparse.ArgumentParser()
    parser.add_argument('--compiler',type=Path,default=EXE)
    args,unknown=parser.parse_known_args()
    EXE=args.compiler.resolve()
    if not EXE.is_file():
        parser.error('Compiler executable is missing. Build with MSBuild first.')
    unittest.main(argv=[sys.argv[0]]+unknown,verbosity=2)
