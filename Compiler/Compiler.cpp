#include "MMLReader.h"
#include "FileWriter.h"
#include <Windows.h>
#include <algorithm>
#include <iostream>
#include <stdexcept>

namespace {
void help() {
    std::cout<<"GBDriverCLI MML Compiler 0.1\n"
        "Usage: gbdrvc <input.mml> [-o <output>] [-s | -g [-m] | -c [-m] | -r | -a]\n"
        "  -s, --gbs      Game Boy Sound file (default)\n"
        "  -g, --gb       Game Boy ROM with channel display, plus BGB symbols\n"
        "  -c, --gbc      Game Boy Color ROM (.gbc): the channel display in colour,\n"
        "                 black and white on a Game Boy\n"
        "  -m, --meter    With -g or -c, also show the CPU meter (idle time, minimum, drops)\n"
        "  -r, --raw      Driver v1 sequence binary (.bin)\n"
        "  -a, --asm      RGBDS music include (.asm)\n"
        "  -o, --output   Output path (relative to the current directory)\n"
        "  --start [<music>:]<bar>\n"
        "                 Play from a bar (1 = beginning, #Timebase ticks per bar) of a\n"
        "                 Music (default: the lowest number), instead of a ! marker\n"
        "  -h, --help     Show help\n"
        "  --version      Show version\n"
        "Input: UTF-8, UTF-16 with BOM, or CP932. Music0 { Track0,0 t120 o4 cdefg }\n";
}
std::wstring lower(std::wstring value) {
    std::transform(value.begin(),value.end(),value.begin(),[](wchar_t c){return static_cast<wchar_t>(towlower(c));});
    return value;
}
bool samePath(const std::filesystem::path& a,const std::filesystem::path& b) {
    if (lower(std::filesystem::absolute(a).lexically_normal().wstring())==lower(std::filesystem::absolute(b).lexically_normal().wstring())) return true;
    std::error_code error;
    return std::filesystem::exists(b) && std::filesystem::equivalent(a,b,error);
}
int startNumber(const std::wstring& text,int low,int high) {
    if (text.empty() || text.size()>10 || !std::all_of(text.begin(),text.end(),[](wchar_t c){return c>=L'0' && c<=L'9';}))
        throw std::runtime_error("--start expects [<music>:]<bar>, for example 17 or 2:17.");
    const long long value=std::stoll(text);
    if (value<low || value>high)
        throw std::runtime_error("--start value must be "+std::to_string(low)+".."+std::to_string(high)+".");
    return static_cast<int>(value);
}
gb::StartOption startOption(const std::wstring& text) {
    gb::StartOption start;
    const auto colon=text.find(L':');
    if (colon!=std::wstring::npos) {
        start.hasMusic=true;
        start.music=startNumber(text.substr(0,colon),0,gb::maxId);
    }
    start.bar=startNumber(colon==std::wstring::npos?text:text.substr(colon+1),1,1000000);
    return start;
}
}
int wmain(int argc,wchar_t* argv[]) {
    SetConsoleOutputCP(CP_UTF8);
    try {
        if (argc==1) { help(); return 0; }
        std::filesystem::path input,output;
        auto format=gb::OutputFormat::Gbs;
        bool explicitFormat=false,literal=false,meter=false,color=false;
        gb::StartOption start;
        for (int i=1;i<argc;++i) {
            const std::wstring arg=argv[i], option=lower(arg);
            if (!literal && option==L"--") { literal=true; continue; }
            if (!literal && (option==L"-h" || option==L"--help" || option==L"/?")) { help(); return 0; }
            if (!literal && option==L"--version") { std::cout<<"GBDriverCLI MML Compiler 0.1\n"; return 0; }
            if (!literal && (option==L"-o" || option==L"--output")) {
                if (++i>=argc || !argv[i][0] || argv[i][0]==L'-') throw std::runtime_error("Missing output filename after -o.");
                if (!output.empty()) throw std::runtime_error("Output path specified more than once.");
                output=argv[i]; continue;
            }
            if (!literal && option==L"--start") {
                if (++i>=argc) throw std::runtime_error("Missing bar after --start.");
                if (start.bar) throw std::runtime_error("--start specified more than once.");
                start=startOption(argv[i]); continue;
            }
            if (!literal && (option==L"-m" || option==L"--meter")) { meter=true; continue; }
            if (!literal && (option==L"-r" || option==L"--raw" || option==L"-a" || option==L"--asm" || option==L"-g" || option==L"--gb" ||
                             option==L"-c" || option==L"--gbc" || option==L"-s" || option==L"--gbs")) {
                if (explicitFormat) throw std::runtime_error("Choose exactly one output format.");
                explicitFormat=true;
                color=option==L"-c" || option==L"--gbc";
                format=(option==L"-r" || option==L"--raw")?gb::OutputFormat::Binary:
                       (option==L"-a" || option==L"--asm")?gb::OutputFormat::Assembly:
                       (option==L"-g" || option==L"--gb" || color)?gb::OutputFormat::Rom:gb::OutputFormat::Gbs;
                continue;
            }
            if (!literal && !arg.empty() && arg.front()==L'-') throw std::runtime_error("Unknown option: "+gb::utf8(arg));
            if (!input.empty()) throw std::runtime_error("Only one input MML file is allowed.");
            input=arg;
        }
        if (input.empty()) throw std::runtime_error("Input MML file is required.");
        if (output.empty()) {
            output=input;
            output.replace_extension(format==gb::OutputFormat::Binary?L".bin":format==gb::OutputFormat::Assembly?L".asm":
                                     format==gb::OutputFormat::Rom?(color?L".gbc":L".gb"):L".gbs");
        } else if (!explicitFormat) {
            const auto ext=lower(output.extension().wstring());
            if (ext==L".gbs") format=gb::OutputFormat::Gbs;
            else if (ext==L".gb") format=gb::OutputFormat::Rom;
            else if (ext==L".gbc") { format=gb::OutputFormat::Rom; color=true; }
            else if (ext==L".bin") format=gb::OutputFormat::Binary;
            else if (ext==L".asm" || ext==L".s") format=gb::OutputFormat::Assembly;
        }
        if (meter && format!=gb::OutputFormat::Rom) throw std::runtime_error("-m (--meter) needs Game Boy ROM output (-g or -c).");
        if (samePath(input,output)) throw std::runtime_error("Output must not overwrite the input MML.");
        if (format==gb::OutputFormat::Rom) {
            auto sym=output; sym.replace_extension(L".sym");
            if (samePath(input,sym) || samePath(output,sym)) throw std::runtime_error("ROM and symbol paths must differ from the input and each other.");
        }
        const auto music=gb::readMML(input,start);
        gb::writeMusic(output,music,format,meter,color);
        std::cout<<"Input: "<<gb::utf8(input.wstring())<<" ("<<music.inputEncoding<<")\n"
                 <<"Output: "<<gb::utf8(output.wstring())<<"\n"
                 <<"Sequence: "<<music.data.size()<<" bytes in "
                 <<(music.data.size()+gb::musicBankSize-1)/gb::musicBankSize<<" / "<<gb::maxMusicBanks<<" ROM banks\n"
                 <<"Songs (player index -> MML number):";
        for (std::size_t i=0;i<music.musicNumbers.size();++i) std::cout<<" "<<i<<"->"<<music.musicNumbers[i];
        if (music.startMusic>=0)
            std::cout<<"\nStart: Music"<<music.startMusic<<" from tick "<<music.startTick<<" (player index 0)";
        std::cout<<"\nFinished.\n";
        return 0;
    } catch (const std::exception& error) {
        std::cerr<<error.what()<<"\n"; return 1;
    }
}
