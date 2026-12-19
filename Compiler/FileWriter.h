#pragma once
#include "MMLReader.h"
namespace gb {
enum class OutputFormat { Gbs, Rom, Binary, Assembly };

// meter: show the CPU meter row on the DSP screen (Rom only).
// color: mark the ROM as Game Boy Color enhanced, so the DSP screen is drawn in
// colour on a CGB (Rom only; a Game Boy still shows it in black and white).
void writeMusic(const std::filesystem::path& output, const MusicImage& music, OutputFormat format, bool meter=false, bool color=false);
}
