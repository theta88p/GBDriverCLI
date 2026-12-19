#include "FileWriter.h"
#include <Windows.h>
#include <algorithm>
#include <chrono>
#include <fstream>
#include <iomanip>
#include <sstream>
#include <stdexcept>

namespace gb {
namespace {
using Bytes=std::vector<std::uint8_t>;
Bytes resource(int id) {
    const HMODULE module=GetModuleHandleW(nullptr);
    const auto info=FindResourceW(module,MAKEINTRESOURCEW(id),RT_RCDATA);
    if (!info) throw std::runtime_error("Embedded GB player resource is missing; rebuild with MSBuild.");
    const auto data=LoadResource(module,info);
    const auto size=SizeofResource(module,info);
    const auto* pointer=static_cast<const std::uint8_t*>(LockResource(data));
    if (!pointer || !size) throw std::runtime_error("Cannot load embedded player.");
    return Bytes(pointer,pointer+size);
}
std::string crlf(const std::string& source) {
    std::string output;
    for (std::size_t i=0;i<source.size();++i) {
        if (source[i]=='\r') { if (i+1<source.size() && source[i+1]=='\n') ++i; output+="\r\n"; }
        else if (source[i]=='\n') output+="\r\n";
        else output+=source[i];
    }
    return output;
}
void save(const std::filesystem::path& path,const Bytes& data) {
    if (std::filesystem::is_directory(path)) throw std::runtime_error("Output is a directory: "+utf8(path.wstring()));
    if (!path.parent_path().empty()) std::filesystem::create_directories(path.parent_path());
    auto temporary=path;
    temporary+=L".tmp."+std::to_wstring(GetCurrentProcessId())+L"."+
        std::to_wstring(std::chrono::steady_clock::now().time_since_epoch().count());
    try {
        std::ofstream out(temporary,std::ios::binary|std::ios::trunc);
        if (!out) throw std::runtime_error("Cannot create output: "+utf8(path.wstring()));
        out.write(reinterpret_cast<const char*>(data.data()),static_cast<std::streamsize>(data.size()));
        out.close();
        if (!out) throw std::runtime_error("Failed writing output: "+utf8(path.wstring()));
        if (!MoveFileExW(temporary.c_str(),path.c_str(),MOVEFILE_REPLACE_EXISTING|MOVEFILE_WRITE_THROUGH))
            throw std::runtime_error("Cannot replace output: "+utf8(path.wstring()));
    } catch (...) { std::error_code ignored; std::filesystem::remove(temporary,ignored); throw; }
}
void saveText(const std::filesystem::path& path,const std::string& text) {
    const auto normalized=crlf(text);
    save(path,Bytes(normalized.begin(),normalized.end()));
}
std::string cp932(const std::string& value) {
    if (value.empty()) return {};
    const int wideLength=MultiByteToWideChar(CP_UTF8,0,value.data(),static_cast<int>(value.size()),nullptr,0);
    if (wideLength<=0) return value;
    std::wstring wide(static_cast<std::size_t>(wideLength),L'\0');
    MultiByteToWideChar(CP_UTF8,0,value.data(),static_cast<int>(value.size()),wide.data(),wideLength);
    const int length=WideCharToMultiByte(932,0,wide.data(),wideLength,nullptr,0,"?",nullptr);
    if (length<=0) return value;
    std::string result(static_cast<std::size_t>(length),'\0');
    WideCharToMultiByte(932,0,wide.data(),wideLength,result.data(),length,"?",nullptr);
    return result;
}
constexpr int romTemplate=101,romSymbols=102,gbsTemplate=103;
constexpr std::size_t bankSize=musicBankSize;
// ROM0 address of an exported label in the embedded ROM player symbols.
std::size_t playerSymbol(const std::string& name) {
    const auto embedded=resource(romSymbols);
    std::istringstream in(std::string(embedded.begin(),embedded.end()));
    std::string line;
    while (std::getline(in,line)) {
        if (!line.empty() && line.back()=='\r') line.pop_back();
        const auto space=line.find(' ');
        if (space==std::string::npos || line.compare(space+1,std::string::npos,name)!=0) continue;
        if (line.compare(0,3,"00:")!=0) break;
        return static_cast<std::size_t>(std::stoul(line.substr(3,space-3),nullptr,16));
    }
    throw std::runtime_error("Embedded GB player symbol is missing: "+name);
}
// Bank 0 of a player template followed by the music from bank 1 on.
Bytes withMusic(int id,const MusicImage& music) {
    auto image=resource(id);
    if (image.size()<bankSize) throw std::runtime_error("Invalid embedded GB player template.");
    if (music.data.empty() || music.data.size()>maxMusicBanks*bankSize) throw std::runtime_error("Invalid music data size.");
    image.resize(bankSize);
    image.insert(image.end(),music.data.begin(),music.data.end());
    return image;
}
// Number of music banks the image uses.
std::size_t musicBanks(const MusicImage& music) { return (music.data.size()+bankSize-1)/bankSize; }
// "BB:AAAA" of a music offset; MusicData is $4000 of bank 1 in GBS and ROM output.
std::string bankAddress(std::size_t offset) {
    std::ostringstream out;
    out<<std::hex<<std::setfill('0')<<std::setw(2)<<1+offset/bankSize<<':'<<std::setw(4)<<0x4000+offset%bankSize;
    return out.str();
}
Bytes gbsFile(const MusicImage& music) {
    constexpr std::size_t headerSize=0x70,load=0x0400;
    if (music.musicNumbers.empty() || music.musicNumbers.size()>255) throw std::runtime_error("Invalid GBS music layout.");
    // A GBS image is the ROM from the load address; bank n is file offset n*$4000-load.
    const auto image=withMusic(gbsTemplate,music);
    Bytes output(headerSize+image.size()-load,0);
    output[0]='G'; output[1]='B'; output[2]='S'; output[3]=1;
    output[4]=static_cast<std::uint8_t>(music.musicNumbers.size());
    output[5]=1; // First song is one-based; init receives a zero-based index.
    const auto word=[&](std::size_t pos,unsigned value) {
        output[pos]=static_cast<std::uint8_t>(value);
        output[pos+1]=static_cast<std::uint8_t>(value>>8);
    };
    word(6,load); word(8,0x0400); word(10,0x0403); word(12,0xDFFF);
    // TMA=0, TAC=0: normal-speed VBlank callbacks, matching the MML tempo clock.
    const auto text=[&](std::size_t pos,const std::string& value) {
        // GBS players read header strings as Shift-JIS (CP932), not UTF-8.
        const std::string field=cp932(value.empty()?std::string("?"):value);
        std::size_t length=0;
        while (length<field.size()) {
            const std::size_t step=IsDBCSLeadByteEx(932,static_cast<BYTE>(field[length]))?2:1;
            if (length+step>32) break; // Never split a double-byte character.
            length+=step;
        }
        std::copy_n(field.begin(),length,output.begin()+pos);
    };
    text(0x10,music.title); text(0x30,music.artist); text(0x50,music.copyright);
    std::copy(image.begin()+load,image.end(),output.begin()+headerSize);
    return output;
}
// Centered 20-column ASCII line for the DSP screen; one '?' per non-ASCII code point.
void dspText(Bytes& rom,const std::string& label,const std::string& value) {
    constexpr std::size_t width=20;
    std::string text;
    for (std::size_t i=0;i<value.size() && text.size()<width;++i) {
        const auto ch=static_cast<unsigned char>(value[i]);
        if ((ch&0xC0)==0x80) continue;
        text+=ch>=32 && ch<=126?static_cast<char>(ch):'?';
    }
    const auto address=playerSymbol(label);
    if (address+width>bankSize) throw std::runtime_error("Invalid DSP text address: "+label);
    std::fill_n(rom.begin()+address,width,static_cast<std::uint8_t>(' '));
    std::copy(text.begin(),text.end(),rom.begin()+address+(width-text.size())/2);
}
// DSP wave graphs: per wave, four tiles of eight low-plane rows from the top.
// A column of sample n is (n+1)/2 pixels high from the bottom (0 empty, 15 full).
Bytes waveGraphs(const Bytes& data) {
    if (data.size()<9 || data[5]==0) return {};
    const std::size_t count=data[5],table=data[8]*bankSize+(data[6]|(data[7]<<8))-0x4000;
    if (table+16*count>data.size()) throw std::runtime_error("Invalid wave table in music data.");
    Bytes graphs;
    graphs.reserve(32*count);
    for (std::size_t wave=0;wave<count;++wave) {
        const auto* samples=data.data()+table+16*wave;
        for (int tile=0;tile<4;++tile)
            for (int y=0;y<8;++y) {
                std::uint8_t row=0;
                for (int x=0;x<8;++x) {
                    const int sample=tile*8+x;
                    const int n=sample%2?samples[sample/2]&15:samples[sample/2]>>4;
                    if ((n+1)/2>=8-y) row|=static_cast<std::uint8_t>(0x80>>x);
                }
                graphs.push_back(row);
            }
    }
    return graphs;
}
std::string symbols(const MusicImage& music,std::size_t graphAddress) {
    const auto embedded=resource(romSymbols);
    std::string text(embedded.begin(),embedded.end());
    std::ostringstream out;
    out<<text<<"\n; MML sequence symbols (MBC5 ROM banks from 01)\n";
    for (const auto& [name,address]:music.symbols) out<<bankAddress(address)<<" "<<name<<"\n";
    out<<"00:"<<std::hex<<std::setfill('0')<<std::setw(4)<<graphAddress<<" DspWaveGraphData\n";
    return out.str();
}
std::string hexBytes(const Bytes& data,std::size_t begin,std::size_t end) {
    std::ostringstream out;
    for (std::size_t i=begin;i<end;i+=16) {
        out<<"    db ";
        for (std::size_t j=i;j<(std::min)(end,i+16);++j) {
            if (j!=i) out<<", ";
            out<<'$'<<std::hex<<std::uppercase<<std::setfill('0')<<std::setw(2)<<static_cast<int>(data[j]);
        }
        out<<'\n';
    }
    return out.str();
}
}
void writeMusic(const std::filesystem::path& output,const MusicImage& music,OutputFormat format,bool meter,bool color) {
    if (format==OutputFormat::Gbs) { save(output,gbsFile(music)); return; }
    if (format==OutputFormat::Binary) { save(output,music.data); return; }
    if (format==OutputFormat::Assembly) {
        std::ostringstream out;
        out<<"; Generated by GBDriverCLI. UTF-8 / CRLF. GBD v2 music data in "<<musicBanks(music)<<" ROM bank(s).\n"
           <<"; Title: "<<music.title<<"\n; Artist: "<<music.artist<<"\n; Copyright: "<<music.copyright<<"\n"
           <<"; The banks must be consecutive from GBD_MUSIC_BANK; call drv_sndreq with B = BANK(MusicData).\n"
           <<"IF !DEF(GBD_MUSIC_BANK)\n    DEF GBD_MUSIC_BANK EQU 1\nENDC\n";
        for (std::size_t bank=0;bank<musicBanks(music);++bank) {
            out<<"SECTION \"Compiled music "<<std::dec<<bank<<"\", ROMX[$4000], BANK[GBD_MUSIC_BANK + "<<bank<<"]\n";
            if (bank==0) out<<"MusicData::\n";
            out<<hexBytes(music.data,bank*bankSize,(std::min)(music.data.size(),(bank+1)*bankSize));
        }
        saveText(output,out.str()); return;
    }
    auto rom=withMusic(romTemplate,music);
    // ROM size: a power of two of at least two banks; MBC5 selects up to 256.
    std::size_t banks=2,sizeCode=0;
    while (banks<rom.size()/bankSize+(rom.size()%bankSize?1:0)) { banks*=2; ++sizeCode; }
    rom.resize(banks*bankSize,0xFF);
    rom[0x147]=0x19; // MBC5
    rom[0x148]=static_cast<std::uint8_t>(sizeCode);
    // The DSP player copies wave graphs from ROM0, whatever bank is selected.
    const auto graphs=waveGraphs(music.data);
    const std::size_t graphAddress=playerSymbol("DspGraphSpace");
    if (graphAddress+graphs.size()>bankSize)
        throw std::runtime_error("The DSP wave graphs ("+std::to_string(graphs.size())+" bytes) exceed the free ROM0 space ("+
                                 std::to_string(bankSize-graphAddress)+" bytes); use fewer waves.");
    std::copy(graphs.begin(),graphs.end(),rom.begin()+graphAddress);
    if (!graphs.empty()) {
        const auto pointer=playerSymbol("DspWaveGraphs");
        rom[pointer]=static_cast<std::uint8_t>(graphAddress);
        rom[pointer+1]=static_cast<std::uint8_t>(graphAddress>>8);
    }
    dspText(rom,"DspTitleText",music.title);
    dspText(rom,"DspArtistText",music.artist);
    dspText(rom,"DspCopyrightText",music.copyright);
    rom[playerSymbol("DspMeter")]=meter?1:0;
    // The title takes 15 bytes. $143: $80 for CGB enhanced (the player draws in
    // colour only with this flag), $00 for a Game Boy ROM.
    std::fill(rom.begin()+0x134,rom.begin()+0x144,0);
    rom[0x143]=color?0x80:0x00;
    const auto& title=music.title.empty()?std::string("GBDRIVER MUSIC"):music.title;
    std::size_t dest=0x134;
    for (std::size_t i=0;i<title.size() && dest<0x143;++i) {
        const auto ch=static_cast<unsigned char>(title[i]);
        if ((ch&0xC0)==0x80) continue; // One '?' per non-ASCII UTF-8 code point.
        rom[dest++]=ch>=32 && ch<=126?ch:static_cast<std::uint8_t>('?');
    }
    unsigned char checksum=0;
    for (std::size_t i=0x134;i<=0x14C;++i) checksum=static_cast<unsigned char>(checksum-rom[i]-1);
    rom[0x14D]=checksum;
    unsigned int global=0;
    for (std::size_t i=0;i<rom.size();++i) if (i!=0x14E && i!=0x14F) global+=rom[i];
    rom[0x14E]=static_cast<unsigned char>(global>>8); rom[0x14F]=static_cast<unsigned char>(global);
    // Prepare the companion symbols before committing the ROM.
    const auto symText=symbols(music,graphAddress);
    auto symPath=output; symPath.replace_extension(L".sym");
    saveText(symPath,symText);
    save(output,rom);
}
} // namespace gb
