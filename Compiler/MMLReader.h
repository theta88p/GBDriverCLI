#pragma once
#include <cstddef>
#include <cstdint>
#include <filesystem>
#include <string>
#include <utility>
#include <vector>

namespace gb {
// Music data (GBD v2) fills 16 KiB ROM banks from MusicData at $4000 of its
// first bank. Bank numbers are 8-bit, so with bank 0 for the code there are
// at most 255 music banks (a 4 MiB ROM).
inline constexpr std::size_t musicBankSize=0x4000, maxMusicBanks=255;
// Highest song, subroutine, envelope, and note map number in the source. These
// numbers never reach the output, so only the type limits them.
inline constexpr int maxId=2147483647;
struct MusicImage {
    // Linear image: offset n is bank n / 16384, address $4000 + n % 16384.
    std::vector<std::uint8_t> data;
    std::vector<int> musicNumbers;
    std::vector<std::pair<std::string, std::size_t>> symbols;
    std::string title, artist, copyright;
    std::string inputEncoding;
    // Partial playback: the song that starts at startTick (moved to player
    // index 0), or -1 when the whole music plays from the beginning.
    int startMusic=-1;
    long long startTick=0;
};
// Start playback part way through a song (an editing aid). bar 0 leaves the
// start to a ! marker in the MML, if any.
struct StartOption {
    int bar=0;
    bool hasMusic=false;
    int music=0;
};
MusicImage readMML(const std::filesystem::path& path, const StartOption& start={});
std::string utf8(const std::wstring& value);
}
