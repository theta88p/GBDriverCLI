"""Exercise generated GBS files through the independent Game_Music_Emu player.

Set GME_LIBRARY to libgme's shared library if it is not installed in a standard
location. The MSYS2 library already installed on this machine is also detected.
"""
import ctypes as C
import ctypes.util
import os
from pathlib import Path
import unittest


class Info(C.Structure):
    _fields_ = [('times',C.c_int*16)] + [(name,C.c_char_p) for name in
        ('system','game','song','author','copyright','comment','dumper')] + [('reserved',C.c_char_p*9)]


class GbsPlayer:
    def __init__(self,data):
        location=os.environ.get('GME_LIBRARY')
        if not location:
            msys=Path('C:/msys64/mingw64/bin/libgme.dll')
            location=str(msys) if msys.is_file() else ctypes.util.find_library('gme')
        if not location:
            raise unittest.SkipTest('GBS playback requires libgme; set GME_LIBRARY to its shared library.')
        self.search_dir=None
        if os.name=='nt' and Path(location).is_file():
            self.search_dir=os.add_dll_directory(str(Path(location).resolve().parent))
        self.lib=C.CDLL(location)
        signatures={
            'gme_open_data':([C.c_void_p,C.c_long,C.POINTER(C.c_void_p),C.c_int],C.c_char_p),
            'gme_delete':([C.c_void_p],None),
            'gme_track_count':([C.c_void_p],C.c_int),
            'gme_start_track':([C.c_void_p,C.c_int],C.c_char_p),
            'gme_play':([C.c_void_p,C.c_int,C.POINTER(C.c_short)],C.c_char_p),
            'gme_warning':([C.c_void_p],C.c_char_p),
            'gme_ignore_silence':([C.c_void_p,C.c_int],None),
            'gme_mute_voices':([C.c_void_p,C.c_int],None),
            'gme_track_info':([C.c_void_p,C.POINTER(C.POINTER(Info)),C.c_int],C.c_char_p),
            'gme_free_info':([C.POINTER(Info)],None),
        }
        for name,(args,result) in signatures.items():
            function=getattr(self.lib,name)
            function.argtypes=args
            function.restype=result
        self.emu=C.c_void_p()
        payload=C.create_string_buffer(data)
        self.check(self.lib.gme_open_data(payload,len(data),C.byref(self.emu),44100))
        self.lib.gme_ignore_silence(self.emu,1)
        self.check(self.lib.gme_warning(self.emu))

    @staticmethod
    def check(error):
        if error:
            raise AssertionError(error.decode('utf-8',errors='replace'))

    @property
    def count(self):
        return self.lib.gme_track_count(self.emu)

    def start(self,index,muted=0):
        self.check(self.lib.gme_start_track(self.emu,index))
        self.lib.gme_mute_voices(self.emu,muted)

    def render(self,seconds):
        count=round(44100*seconds)*2
        samples=(C.c_short*count)()
        self.check(self.lib.gme_play(self.emu,count,samples))
        self.check(self.lib.gme_warning(self.emu))
        return bytes(samples)

    def metadata(self,index):
        info=C.POINTER(Info)()
        self.check(self.lib.gme_track_info(self.emu,C.byref(info),index))
        try:
            return {name:getattr(info.contents,name).decode('utf-8',errors='replace')
                    for name in ('game','author','copyright')}
        finally:
            self.lib.gme_free_info(info)

    def close(self):
        if self.emu:
            self.lib.gme_delete(self.emu)
            self.emu=C.c_void_p()
        if self.search_dir:
            self.search_dir.close()
            self.search_dir=None

    def __enter__(self):
        return self

    def __exit__(self,*_):
        self.close()
