#include "MMLReader.h"
#include <Windows.h>
#include <algorithm>
#include <array>
#include <cctype>
#include <deque>
#include <fstream>
#include <functional>
#include <limits>
#include <map>
#include <numeric>
#include <optional>
#include <set>
#include <sstream>
#include <stdexcept>
#include <tuple>

namespace gb {
std::string utf8(const std::wstring& value) {
    if (value.empty()) return {};
    const int size = WideCharToMultiByte(CP_UTF8, WC_ERR_INVALID_CHARS, value.data(),
        static_cast<int>(value.size()), nullptr, 0, nullptr, nullptr);
    if (!size) throw std::runtime_error("Invalid Unicode text.");
    std::string result(size, '\0');
    WideCharToMultiByte(CP_UTF8, WC_ERR_INVALID_CHARS, value.data(),
        static_cast<int>(value.size()), result.data(), size, nullptr, nullptr);
    return result;
}
namespace {
using Byte = std::uint8_t;
struct Location {
    std::string file;
    int line = 1, column = 1;
    [[noreturn]] void error(const std::string& message) const {
        throw std::runtime_error(file + "(" + std::to_string(line) + "," +
            std::to_string(column) + "): error: " + message);
    }
};
// Thrown when exact tick arithmetic would overflow 64 bits; reported with a
// location by timed().
struct TimingOverflow {};
long long checkedAdd(long long a,long long b) {
    if ((b>0 && a>(std::numeric_limits<long long>::max)()-b) ||
        (b<0 && a<(std::numeric_limits<long long>::min)()-b)) throw TimingOverflow{};
    return a+b;
}
long long checkedMul(long long a,long long b) {
    if (a==0 || b==0) return 0;
    const auto limit=(std::numeric_limits<long long>::max)();
    const unsigned long long ua=a<0?0ULL-static_cast<unsigned long long>(a):a;
    const unsigned long long ub=b<0?0ULL-static_cast<unsigned long long>(b):b;
    if (ua>static_cast<unsigned long long>(limit)/ub) throw TimingOverflow{};
    return a*b;
}
// An exact rational number of ticks, kept reduced with a positive denominator.
struct Ticks {
    long long num=0,den=1;
    Ticks()=default;
    Ticks(long long n) : num(n) {}
    Ticks(long long n,long long d) : num(n),den(d) {
        if (den==0) throw std::runtime_error("Internal error: zero denominator.");
        if (den<0) { num=checkedMul(num,-1); den=checkedMul(den,-1); }
        const long long g=std::gcd(num<0?-num:num,den);
        if (g>1) { num/=g; den/=g; }
    }
    friend Ticks operator+(const Ticks& a,const Ticks& b) {
        const long long g=std::gcd(a.den,b.den);
        return {checkedAdd(checkedMul(a.num,b.den/g),checkedMul(b.num,a.den/g)),checkedMul(a.den/g,b.den)};
    }
    friend Ticks operator-(const Ticks& a,const Ticks& b) { return a+Ticks(checkedMul(b.num,-1),b.den); }
    friend Ticks operator*(long long k,const Ticks& a) {
        const long long g=std::gcd(k<0?-k:k,a.den);
        if (g==0) return {};
        return {checkedMul(k/g,a.num),a.den/g};
    }
    friend Ticks operator/(const Ticks& a,long long k) { return {a.num,checkedMul(a.den,k)}; }
    Ticks& operator+=(const Ticks& b) { return *this=*this+b; }
    Ticks& operator-=(const Ticks& b) { return *this=*this-b; }
    Ticks& operator/=(long long k) { return *this=*this/k; }
    // Largest whole tick count not above this value.
    long long floor() const { return num>=0?num/den:-((-num+den-1)/den); }
    friend bool operator<(const Ticks& a,const Ticks& b) { return (a-b).num<0; }
    friend bool operator>(const Ticks& a,const Ticks& b) { return b<a; }
    friend bool operator>=(const Ticks& a,const Ticks& b) { return !(a<b); }
};
// Runs exact timing arithmetic, reporting an overflow at the given location.
template<class F> decltype(auto) timed(const Location& at,F&& f) {
    try { return f(); }
    catch (const TimingOverflow&) {
        at.error("Note lengths are too finely divided to time exactly; use fewer different note lengths.");
    }
}
struct Block { std::string text; Location location; };
struct Cursor {
    std::string text;
    Location location;
    std::size_t pos = 0;
    explicit Cursor(const Block& b) : text(b.text), location(b.location) {}
    bool eof() const { return pos == text.size(); }
    char peek() const { return eof() ? '\0' : text[pos]; }
    char take() {
        const char c = peek();
        if (!eof()) {
            ++pos;
            if (c == '\n') { ++location.line; location.column = 1; }
            else ++location.column;
        }
        return c;
    }
    bool starts(const std::string& word) const {
        if (pos + word.size() > text.size()) return false;
        for (std::size_t i = 0; i < word.size(); ++i)
            if (std::tolower(static_cast<unsigned char>(text[pos+i])) !=
                std::tolower(static_cast<unsigned char>(word[i]))) return false;
        return true;
    }
    bool word(const std::string& value) {
        skip();
        if (!starts(value)) return false;
        for (std::size_t i = 0; i < value.size(); ++i) take();
        return true;
    }
    void skip() {
        for (;;) {
            while (std::isspace(static_cast<unsigned char>(peek()))) take();
            if (starts("//") || peek() == ';') {
                while (!eof() && take() != '\n') {}
            } else if (starts("/*")) {
                const auto at = location;
                take(); take();
                while (!eof() && !starts("*/")) take();
                if (eof()) at.error("Unterminated block comment.");
                take(); take();
            } else break;
        }
    }
    bool eat(char c) { skip(); if (peek() != c) return false; take(); return true; }
    void require(char c) { if (!eat(c)) location.error(std::string("Expected '") + c + "'."); }
    bool hasNumber() {
        skip();
        const char c = peek();
        return std::isdigit(static_cast<unsigned char>(c)) || c=='+' || c=='-' || c=='$' || c=='%';
    }
    // "0b" is binary only when binary digits follow and no decimal digit continues them,
    // so "o0b", "@0b8" and "@0b c" keep reading 0 followed by the note b.
    bool binaryPrefix() const {
        if (!starts("0b")) return false;
        std::size_t p=pos+2;
        while (p<text.size() && (text[p]=='0' || text[p]=='1')) ++p;
        return p>pos+2 && (p==text.size() || !std::isdigit(static_cast<unsigned char>(text[p])));
    }
    // maxHexDigits limits $/0x values before a letter, e.g. one register byte, so "vr$F1c" is $F1 then c.
    int number(int maxHexDigits=0) {
        skip();
        const auto at = location;
        int sign = 1;
        if (peek()=='+' || peek()=='-') { if (take()=='-') sign=-1; }
        int base = 10;
        if (peek()=='$') { take(); base=16; }
        else if (peek()=='%') { take(); base=2; }
        else if (starts("0x") && pos+2<text.size() && std::isxdigit(static_cast<unsigned char>(text[pos+2]))) { take(); take(); base=16; }
        else if (binaryPrefix()) { take(); take(); base=2; }
        std::int64_t value=0;
        int digits=0;
        while (!eof()) {
            const unsigned char c = static_cast<unsigned char>(peek());
            const int n = std::isdigit(c) ? c-'0' :
                (c>='a' && c<='f') ? c-'a'+10 : (c>='A' && c<='F') ? c-'A'+10 : 99;
            // A decimal digit cannot start a note or F, so "$100" stays one out-of-range value.
            if (n>=base || (base==16 && maxHexDigits && digits>=maxHexDigits && !std::isdigit(c))) break;
            take(); ++digits;
            value=value*base+n;
            if (value > std::numeric_limits<int>::max()) at.error("Integer is too large.");
        }
        if (!digits) at.error("Expected a number.");
        return static_cast<int>(value)*sign;
    }
    int range(int low, int high, const std::string& name, int maxHexDigits=0) {
        const auto at=location;
        const int n=number(maxHexDigits);
        if (n<low || n>high) at.error(name+" must be "+std::to_string(low)+".."+std::to_string(high)+".");
        return n;
    }
    std::string identifier() {
        skip(); std::string s;
        while (std::isalnum(static_cast<unsigned char>(peek())) || peek()=='_') s+=take();
        if (s.empty()) location.error("Expected a name.");
        return s;
    }
    std::string quoted() {
        require('"'); std::string result;
        while (!eof() && peek()!='"') {
            char c=take();
            if (c=='\n' || c=='\r') location.error("Unterminated string.");
            if (c=='\\' && (peek()=='"' || peek()=='\\')) c=take();
            result+=c;
        }
        require('"'); return result;
    }
    Block block() {
        require('{');
        const auto start=location;
        const auto begin=pos;
        int depth=1;
        while (!eof()) {
            if (starts("//") || starts("/*") || peek()==';') { skip(); continue; }
            if (peek()=='"') { quoted(); continue; }
            const char c=take();
            if (c=='{') ++depth;
            if (c=='}' && --depth==0) return {text.substr(begin,pos-begin-1),start};
        }
        start.error("Missing '}'.");
    }
};

void maskComments(std::string& text,const std::string& file) {
    Location loc{file},start{file};
    bool quoted=false,escaped=false,line=false,block=false;
    for (std::size_t i=0;i<text.size();++i) {
        const char c=text[i];
        if (line) {
            if (c=='\n') line=false;
            else if (c!='\r') text[i]=' ';
        } else if (block) {
            if (c=='*' && i+1<text.size() && text[i+1]=='/') {
                text[i]=text[i+1]=' '; ++i; ++loc.column; block=false;
            } else if (c!='\n' && c!='\r') text[i]=' ';
        } else if (quoted) {
            if (!escaped && c=='"') quoted=false;
            if (!escaped && c=='\\') escaped=true; else escaped=false;
        } else if (c=='"') quoted=true;
        else if (c==';') { line=true; text[i]=' '; }
        else if (c=='/' && i+1<text.size() && (text[i+1]=='/' || text[i+1]=='*')) {
            start=loc;
            line=text[i+1]=='/'; block=!line;
            text[i]=text[i+1]=' '; ++i; ++loc.column;
        }
        if (c=='\n') { ++loc.line; loc.column=1; } else ++loc.column;
    }
    if (block) start.error("Unterminated block comment.");
}

std::string loadSource(const std::filesystem::path& path, std::string& encoding) {
    std::ifstream in(path,std::ios::binary);
    if (!in) throw std::runtime_error("Cannot open input: "+utf8(path.wstring()));
    std::string data((std::istreambuf_iterator<char>(in)),{});
    if (data.size()>2*1024*1024) throw std::runtime_error("MML input exceeds 2 MiB.");
    if (data.size()>=2 && ((static_cast<Byte>(data[0])==0xFF && static_cast<Byte>(data[1])==0xFE) ||
                          (static_cast<Byte>(data[0])==0xFE && static_cast<Byte>(data[1])==0xFF))) {
        if (data.size()%2) throw std::runtime_error("Invalid UTF-16 input length.");
        const bool little=static_cast<Byte>(data[0])==0xFF;
        std::wstring wide;
        for (std::size_t i=2;i<data.size();i+=2) {
            const auto a=static_cast<Byte>(data[i]), b=static_cast<Byte>(data[i+1]);
            wide+=static_cast<wchar_t>(little ? a+(b<<8) : b+(a<<8));
        }
        encoding=little ? "UTF-16LE" : "UTF-16BE";
        data=utf8(wide);
    } else {
        const bool bom=data.starts_with("\xEF\xBB\xBF");
        if (bom) data.erase(0,3);
        encoding=bom ? "UTF-8 BOM" : "UTF-8";
        if (!data.empty()) {
            int length=MultiByteToWideChar(CP_UTF8,MB_ERR_INVALID_CHARS,data.data(),static_cast<int>(data.size()),nullptr,0);
            if (!length) {
                if (bom) throw std::runtime_error("Invalid UTF-8 input.");
                length=MultiByteToWideChar(932,MB_ERR_INVALID_CHARS,data.data(),static_cast<int>(data.size()),nullptr,0);
                if (!length) throw std::runtime_error("Input must be UTF-8, UTF-16 with BOM, or CP932.");
                std::wstring wide(length,L'\0');
                MultiByteToWideChar(932,MB_ERR_INVALID_CHARS,data.data(),static_cast<int>(data.size()),wide.data(),length);
                data=utf8(wide); encoding="CP932";
            }
        }
    }
    if (data.find('\0')!=std::string::npos) throw std::runtime_error("NUL in MML input.");
    maskComments(data,utf8(path.wstring()));
    return data;
}
struct Envelope {
    std::vector<int> values, hardwareModes;
    std::vector<Byte> bytes;
    Location location;
    bool hardware = false, noiseRegister = false;
};
struct MapEntry { std::optional<int> note; Block commands; };
struct Track { int id=0,device=0; Block body; };
// timebase: the last #Timebase before the Music definition.
struct Song { int id=0,timebase=96; std::map<int,Track> tracks; Location location; };
// Original: an offset in the original sequence of a partial-playback entry.
enum class RefKind { Envelope, Sub, Song, Local, Original };
struct NoteLength {
    int value=4;
    bool raw=false;
};
// Number, device and the caller's default length in ticks. Only the first one
// compiled for a number is output (see Reader::subPlayed); the others only
// check the commands for their device and tell their callers how long the call
// is meant to take.
using SubKey=std::tuple<int,int,int>;
struct Ref { std::size_t pos=0; RefKind kind; int id=0; Location location; };
struct Code {
    std::vector<Byte> bytes;
    std::vector<Ref> refs;
    int requiredDepth=0;
    std::vector<std::size_t> markers; // offsets of ! start markers
    // A subroutine's played ticks per call and its ideal (fractional) length.
    long long ticks=0;
    Ticks ideal;
    // A subroutine's driver default length on return: devUnchanged when it
    // never sets one, devUnknown when it cannot be known.
    int exitDev=-2;
    std::optional<NoteLength> exitLength; // the l a subroutine leaves, if it sets one
    bool usesDefault=false; // a subroutine relies on its caller's default length
};
// No note that a pass may round (see roundPass).
constexpr std::size_t noNote=static_cast<std::size_t>(-1);
// Compile-time view of the driver's default length ($EE, tDefLen): a value
// 1..255, or one of these. Notes use the short form only for a known value.
constexpr int devUnknown=-1;
constexpr int devUnchanged=-2; // in a subroutine: whatever the caller had
// Driver control-flow state used to find a partial-playback start.
struct Frame { bool call=false; int count=0; const Code* code=nullptr; std::size_t body=0,exit=0; };
struct Sim {
    const Code* code=nullptr;
    std::size_t pc=0;
    std::vector<Frame> stack;
    std::optional<std::size_t> forever;
    long long tick=0,seq=0;
    int defaultLength=1;
};
enum class Halt { Stopped, Ended, Song };
// One instruction copied out of a sequence, with its pointer if it has one.
struct Item { long long seq=0; std::vector<Byte> bytes; const Ref* ref=nullptr; std::size_t refOffset=0; };
// Timing at the loop start and at its ':' (fraction carried, ticks played,
// and the last note length byte before ':').
struct Loop {
    std::size_t patch; int octave; int length; bool raw; int count;
    Ticks startFraction; long long startTicks;
    bool hasBreak=false;
    Ticks breakFraction; long long breakTicks=0; std::size_t breakNote=noNote;
    int breakLength=0;
    int startDev=devUnknown,breakDev=devUnknown; // driver default length at '[' and ':'
    // devSet: the body has set the default length since '['; breakSet: by ':'.
    // depends: a short note relies on the default length at '['.
    bool devSet=false,breakSet=false,depends=false;
    int startInherited=0,breakInherited=0; // State::inherited at '[' and ':'
};
struct State {
    int device=0,octave=4,length=4,volume=15,map=-1,sweepStart=0,grace=0,registerEnvelope=-1;
    bool rawLength=false,forever=false,pdelay=false;
    // A subroutine without a v so far: its volume is the maximum of whichever
    // channel plays it. The driver limits 15 to that.
    bool maxVolume=false;
    int delayDistance=4,delayVolume=0,delayLength=16;
    // fraction: ideal minus played ticks, carried to the next note.
    // ticks: ticks played so far, loops and subroutine calls counted in full.
    // lastNote: the opcode of the last note since the latest loop/call
    // boundary, and lastLength its ticks.
    Ticks fraction;
    long long ticks=0;
    std::size_t lastNote=noNote;
    int lastLength=0;
    Ticks foreverFraction; long long foreverTicks=0;
    // devLen: the driver default length here (see devUnknown). foreverSet
    // and foreverDepends are Loop::devSet and Loop::depends for the L loop.
    int devLen=devUnknown,foreverDev=devUnknown;
    bool foreverSet=false,foreverDepends=false;
    // inherited: in a subroutine, the caller's default length in ticks until
    // an l replaces it, else 0. usesInherited: some length relies on it.
    // plainDefault: the last duration was that length alone.
    int inherited=0;
    bool usesInherited=false,plainDefault=false;
    void setDev(int value) {
        devLen=value; foreverSet=true;
        for (auto& loop:loops) loop.devSet=true;
    }
    // A short note relies on the default length from the innermost loop
    // start (or L) that has not set its own since.
    void useDev() {
        for (auto loop=loops.rbegin();loop!=loops.rend();++loop) {
            if (loop->devSet) return;
            loop->depends=true;
        }
        if (forever && !foreverSet) foreverDepends=true;
    }
    std::deque<int> history;
    std::vector<Loop> loops;
    std::vector<std::string> macroStack;
};

class Reader {
    MusicImage result;
    std::string file;
    // The #Timebase in effect: while reading, the last one so far; while
    // compiling, the one of the Music or subroutine being compiled.
    int timebase=96;
    std::array<int,4> envOffsets{};
    std::map<int,Song> songs;
    std::map<int,Envelope> envelopes;
    std::map<int,std::array<Byte,16>> waves;
    std::map<int,Block> subDefs;
    std::map<int,int> subTimebases; // the last #Timebase before each subroutine
    std::map<SubKey,Code> subCodes;
    std::map<int,SubKey> subPlayed; // the one code output per number
    std::set<std::pair<int,int>> subBuilding;
    std::map<std::string,Block> macros;
    std::map<int,std::map<int,MapEntry>> noteMaps;
    std::size_t expansionSteps=0;
    StartOption startOption;
    std::map<const Code*,std::map<std::size_t,const Ref*>> refIndex;
    static void op(Code& code,int value) { code.bytes.push_back(static_cast<Byte>(value)); }
    static void word(Code& code,int value) { op(code,value); op(code,value>>8); }
    static void emit(Code& code,int cmd,int value) { op(code,cmd); op(code,value); }
    static void reference(Code& code,RefKind kind,int id,const Location& at) {
        // Far pointer placeholder; a song reference is a single index byte.
        code.refs.push_back({code.bytes.size(),kind,id,at}); op(code,0);
        if (kind!=RefKind::Song) word(code,0);
    }
    void readDefinitions(Cursor& c);
    void readSong(int id,Block body,const Location& at);
    void readEnvelope(int id,Block body);
    void readWave(int id,Block body);
    void readMap(int id,Block body);
    Code compile(const Block& body,int device,bool sub,int inherited=0);
    Code& subroutine(int id,int device,int inherited,const Location& at);
    const Code& playedSub(int id) const { return subCodes.at(subPlayed.at(id)); }
    void sequence(Cursor& c,State& state,Code& code,bool controlsOnly=false);
    void atCommand(Cursor& c,State& s,Code& out,bool controlsOnly);
    int noteNumber(Cursor& c);
    int duration(Cursor& c,State& state,bool& grace);
    void emitNote(Code& out,State& state,int note,int length,bool plainDefault=false);
    void note(Cursor& c,State& state,Code& out,int number,bool rest);
    void validateTone(int device,int tone,const Location& at);
    void validateEnvelope(int id,int type,int device,const Location& at);
    void validateRuns(const std::vector<std::size_t>& starts);
    const Ref* refAt(const Code& code,std::size_t pos);
    Item instruction(const Code& code,std::size_t pc,long long seq);
    Halt simulate(Sim& s,int device,const std::function<bool(Sim&,Byte)>& visit);
    int prepareStart(std::map<std::pair<int,int>,Code>& tracks,std::map<std::pair<int,int>,Code>& entries);
    void link();
public:
    MusicImage read(const std::filesystem::path& path,const StartOption& start) {
        startOption=start;
        file=utf8(path.wstring());
        Cursor c({loadSource(path,result.inputEncoding),{file}});
        readDefinitions(c);
        if (songs.empty()) c.location.error("No Music definition.");
        if (songs.size()>255) c.location.error("At most 255 songs are supported.");
        link();
        return result;
    }
};

void Reader::readDefinitions(Cursor& c) {
    while (true) {
        c.skip(); if (c.eof()) return;
        const auto at=c.location;
        if (c.eat('#')) {
            std::string name=c.identifier();
            std::transform(name.begin(),name.end(),name.begin(),[](unsigned char x){return static_cast<char>(std::tolower(x));});
            if (name=="title") result.title=c.quoted();
            else if (name=="artist") result.artist=c.quoted();
            else if (name=="copyright") result.copyright=c.quoted();
            else if (name=="timebase") timebase=c.range(1,65535,"Timebase");
            else if (name=="offsetv") envOffsets[0]=c.range(-maxId,maxId,"Envelope offset");
            else if (name=="offsetf") envOffsets[1]=c.range(-maxId,maxId,"Envelope offset");
            else if (name=="offsetn") envOffsets[2]=c.range(-maxId,maxId,"Envelope offset");
            else if (name=="offsett") envOffsets[3]=c.range(-maxId,maxId,"Envelope offset");
            else at.error("Unsupported GB setting #"+name+".");
        } else if (c.word("music")) {
            const int id=c.range(0,maxId,"Music number");
            if (songs.contains(id)) at.error("Duplicate Music number.");
            readSong(id,c.block(),at);
        } else if (c.eat('$')) {
            const auto name=c.identifier();
            if (macros.contains(name)) at.error("Duplicate macro $"+name+".");
            macros.emplace(name,c.block());
        } else if (c.eat('\\')) {
            const int id=c.range(0,maxId,"Subroutine number");
            if (subDefs.contains(id)) at.error("Duplicate subroutine.");
            subDefs.emplace(id,c.block());
            subTimebases.emplace(id,timebase);
        } else if (c.eat('@')) {
            if (c.word("gbw") || c.word("wave") || c.word("w")) {
                const int id=c.range(0,254,"Wave number");
                if (waves.contains(id)) at.error("Duplicate wave.");
                readWave(id,c.block());
            } else if (c.word("e")) {
                const int id=c.range(0,maxId,"Envelope number");
                if (envelopes.contains(id)) at.error("Duplicate envelope.");
                readEnvelope(id,c.block());
            } else if (c.word("m")) {
                const int id=c.range(0,maxId,"Note map number");
                if (noteMaps.contains(id)) at.error("Duplicate note map.");
                readMap(id,c.block());
            } else at.error("Unsupported GB definition. Use @E, @W, or @M.");
        } else at.error("Expected Music, #setting, @E, @W, @M, $macro, or \\subroutine.");
    }
}

void Reader::readSong(int id,Block body,const Location& at) {
    Cursor c(body); Song song; song.id=id; song.timebase=timebase; song.location=at;
    while (true) {
        c.skip(); if (c.eof()) break;
        const auto trackAt=c.location;
        if (!c.word("track")) c.location.error("Expected Track in Music.");
        const int track=c.range(0,7,"Track number"); c.require(',');
        const int device=c.range(0,3,"GB device number");
        if (song.tracks.contains(track)) trackAt.error("Duplicate Track number.");
        c.skip(); Block trackBody;
        if (c.peek()=='{') trackBody=c.block();
        else {
            const auto begin=c.pos; const auto loc=c.location;
            const auto nextTrack=[&]() {
                if (!c.starts("track")) return false;
                if (c.pos && (std::isalnum(static_cast<unsigned char>(c.text[c.pos-1])) ||
                    c.text[c.pos-1]=='_' || c.text[c.pos-1]=='$')) return false;
                auto p=c.pos+5;
                while (p<c.text.size() && std::isspace(static_cast<unsigned char>(c.text[p]))) ++p;
                return p<c.text.size() && (std::isdigit(static_cast<unsigned char>(c.text[p])) || c.text[p]=='$' || c.text[p]=='%');
            };
            while (!c.eof() && !nextTrack()) {
                if (c.starts("//") || c.starts("/*") || c.peek()==';') c.skip();
                else c.take();
            }
            trackBody={c.text.substr(begin,c.pos-begin),loc};
        }
        song.tracks.emplace(track,Track{track,device,trackBody});
    }
    songs.emplace(id,std::move(song));
}

void Reader::readEnvelope(int id,Block body) {
    Cursor c(body); Envelope env; env.location=body.location;
    std::vector<int> durations,marks;
    while (true) {
        c.skip(); if (c.eof()) break;
        if (c.eat('|')) {
            if (marks.size()==2) c.location.error("At most two envelope '|' markers are allowed.");
            marks.push_back(static_cast<int>(env.values.size())+1);
        } else if (c.word("he")) {
            if (env.values.empty() || (!marks.empty() && marks.back()==env.values.size()+1))
                c.location.error("he must follow an envelope value.");
            if (env.hardwareModes.back()!=-1) c.location.error("Duplicate he setting on an envelope value.");
            int mode=0;
            if (!c.eat('*')) {
                const int pace=c.range(0,7,"GB envelope pace"); c.require(',');
                const int direction=c.range(0,1,"Envelope direction (0=decrease, 1=increase)");
                mode=(direction<<3)|pace;
            }
            env.hardwareModes.back()=mode;
            env.hardware=true;
            c.eat(',');
        } else if (c.word("f")) {
            if (durations.empty()) c.location.error("F must follow an envelope value.");
            durations.back()=c.range(0,255,"Envelope duration");
        } else {
            const bool rawNoise=c.word("nr");
            const bool rawHardware=!rawNoise && c.word("vr");
            if (rawHardware || rawNoise) c.eat('=');
            const int value=c.range(rawHardware || rawNoise?0:-128,255,
                rawNoise?"Noise register value":rawHardware?"Envelope register value":"Envelope value",
                rawHardware || rawNoise?2:0);
            env.values.push_back(rawHardware?value>>4:value); durations.push_back(1);
            env.hardwareModes.push_back(rawNoise?0x10:rawHardware?value&15:-1);
            env.hardware|=rawHardware;
            env.noiseRegister|=rawNoise;
            if (env.values.size()>126) c.location.error("Envelope has too many entries (maximum 126).");
            c.eat(',');
        }
    }
    if (env.values.empty()) body.location.error("Empty envelope.");
    if (env.hardware && env.noiseRegister) body.location.error("Cannot mix nr with vr/he in one envelope.");
    int loop=marks.empty()?1:marks[0];
    int release=0;
    if (marks.size()<2) {
        loop|=0x80;
        release=static_cast<int>(env.values.size())+1;
        env.values.push_back(0); durations.push_back(0); env.hardwareModes.push_back(-1);
    } else {
        release=marks[1]; durations.back()=0;
    }
    if ((loop&127)<1 || (loop&127)>=release || release>static_cast<int>(env.values.size()))
        body.location.error("Envelope needs values before and after the release marker and a valid loop position.");
    const bool extended=env.hardware || env.noiseRegister;
    env.bytes={static_cast<Byte>(loop),static_cast<Byte>(release|(extended?0x80:0))};
    for (std::size_t i=0;i<env.values.size();++i) {
        env.bytes.push_back(static_cast<Byte>(env.values[i])); env.bytes.push_back(static_cast<Byte>(durations[i]));
        if (extended) env.bytes.push_back(static_cast<Byte>(env.hardwareModes[i]));
    }
    envelopes.emplace(id,std::move(env));
}

void Reader::readWave(int id,Block body) {
    Cursor c(body); std::vector<int> samples;
    while (true) { c.skip(); if (c.eof()) break; samples.push_back(c.range(0,15,"Wave sample")); c.eat(','); }
    if (samples.size()!=32) body.location.error("A GB wave must contain exactly 32 samples (0..15).");
    std::array<Byte,16> wave{};
    for (int i=0;i<16;++i) wave[i]=static_cast<Byte>((samples[2*i]<<4)|samples[2*i+1]);
    waves.emplace(id,wave);
}

int Reader::noteNumber(Cursor& c) {
    c.skip(); const auto at=c.location;
    const char ch=static_cast<char>(std::tolower(static_cast<unsigned char>(c.take())));
    static constexpr int offsets[]={9,11,0,2,4,5,7};
    if (ch<'a' || ch>'g') at.error("Expected a note such as c4 or d+5.");
    int pitch=offsets[ch-'a'];
    while (c.peek()=='+' || c.peek()=='-' || c.peek()=='#') pitch+=(c.take()=='-'?-1:1);
    const int octave=c.range(0,8,"Octave");
    pitch+=12*octave;
    if (pitch<0 || pitch>107) at.error("Note is outside o0c..o8b.");
    return pitch;
}

void Reader::readMap(int id,Block body) {
    Cursor source(body); std::map<int,MapEntry> entries;
    while (true) {
        source.skip(); if (source.eof()) break;
        const auto at=source.location; const auto begin=source.pos;
        while (!source.eof() && source.peek()!='\n') source.take();
        Cursor c({source.text.substr(begin,source.pos-begin),at});
        const int target=noteNumber(c);
        std::optional<int> converted;
        c.skip();
        const char next=static_cast<char>(std::tolower(static_cast<unsigned char>(c.peek())));
        if (next>='a' && next<='g') converted=noteNumber(c);
        else if (next=='r') { c.take(); converted=-1; }
        c.skip();
        if (entries.contains(target)) at.error("Duplicate note-map target.");
        entries.emplace(target,MapEntry{converted,{c.text.substr(c.pos),c.location}});
    }
    noteMaps.emplace(id,std::move(entries));
}

int Reader::duration(Cursor& c,State& s,bool& grace) {
    Ticks total;
    grace=false;
    s.plainDefault=false;
    bool first=true;
    for (;;) {
        c.skip();
        const bool markerPresent=c.peek()=='%' || c.peek()=='~';
        if (markerPresent) {
            const char marker=c.take();
            if (marker=='~') {
                if (!first) c.location.error("A grace note cannot follow '^'.");
                grace=true;
            }
        }
        const bool explicitLength=std::isdigit(static_cast<unsigned char>(c.peek()))!=0;
        if (markerPresent && !explicitLength) c.location.error("Expected a length after % or ~.");
        // l% applies only to the default length; an explicit c8 is still a note value.
        const bool raw=markerPresent || (!explicitLength && s.rawLength);
        const int length=explicitLength?c.range(1,1000000,"Note length"):s.length;
        Ticks value=raw?Ticks(length):Ticks(timebase,length);
        Ticks part=value;
        if (!explicitLength && s.inherited) s.usesInherited=true;
        int dots=0;
        while (c.eat('.')) {
            if (++dots>8) c.location.error("At most eight dots are supported.");
            part/=2; value+=part;
        }
        total+=value;
        if (total>Ticks(1000000)) c.location.error("Joined duration exceeds 1,000,000 ticks.");
        if (!c.eat('^')) {
            s.plainDefault=first && !explicitLength && s.inherited && dots==0;
            break;
        }
        first=false;
    }
    // A subroutine is output once for all its callers, so this note always
    // plays the driver default length; later notes take the carried fraction.
    if (s.plainDefault) return s.inherited;
    const Ticks carried=s.fraction;
    const Ticks withFraction=timed(c.location,[&] { return total+carried; });
    const long long ticks=withFraction.floor();
    s.fraction=timed(c.location,[&] { return withFraction-Ticks(ticks); });
    if (ticks<1) {
        if (carried>=Ticks(0)) c.location.error("Note duration is shorter than one tick; increase #Timebase.");
        c.location.error("Note duration is shorter than one tick after the timing correction of the preceding loop or subroutine; increase #Timebase.");
    }
    return static_cast<int>(ticks);
}

// Rounds one pass of a repeated part (loop, subroutine or L loop) to the
// nearest whole tick by adjusting its last note, if that note is in the part
// and the adjusted length still fits one length byte.
// Inserts one byte at pos, moving every code position at or after it.
static void insertByte(Code& out,State& s,std::size_t pos,Byte value) {
    out.bytes.insert(out.bytes.begin()+static_cast<std::ptrdiff_t>(pos),value);
    const auto move=[pos](std::size_t& at) { if (at!=noNote && at>=pos) ++at; };
    for (auto& ref:out.refs) {
        move(ref.pos);
        if (ref.kind==RefKind::Local && static_cast<std::size_t>(ref.id)>=pos) ++ref.id;
    }
    for (auto& marker:out.markers) move(marker);
    for (auto& loop:s.loops) { move(loop.patch); move(loop.breakNote); }
    move(s.lastNote);
}

// note is the opcode of a note of length ticks. A short note ($00..$6C)
// plays the default length in force, so it first gets a length byte.
static void roundPass(Code& out,State& s,std::size_t note,int length,const Ticks& ideal,long long& ticks) {
    if (note==noNote) return;
    const long long target=(ideal+Ticks(1,2)).floor();
    const long long delta=target-ticks;
    if (delta==0 || delta<-255 || delta>255) return;
    const long long amount=length+delta;
    if (amount<1 || amount>255) return;
    const Byte cmd=out.bytes[note];
    if (cmd<0x80) {
        out.bytes[note]=static_cast<Byte>(cmd==0x6C?0xEC:0x80+cmd);
        insertByte(out,s,note+1,static_cast<Byte>(length));
    }
    out.bytes[note+1]=static_cast<Byte>(amount);
    ticks=target;
}

// A note of the driver default length ($EE, set by l) is one byte
// ($00..$6C), whether its length is written or not.
void Reader::emitNote(Code& out,State& s,int pitch,int length,bool plainDefault) {
    if (length<1) throw std::runtime_error("Internal error: invalid note duration.");
    while (length>0) {
        const int amount=(std::min)(length,255);
        s.lastNote=out.bytes.size(); s.lastLength=amount;
        if (plainDefault && s.devLen==devUnchanged) {
            // Its length is the caller's, so no pass may round it.
            op(out,pitch<0?0x6C:pitch); s.useDev(); s.lastNote=noNote;
        } else if (amount==s.devLen) { op(out,pitch<0?0x6C:pitch); s.useDev(); }
        else emit(out,pitch<0?0xEC:0x80+pitch,amount);
        length-=amount;
        if (length && pitch>=0) op(out,0x73);
    }
}

void Reader::note(Cursor& c,State& s,Code& out,int pitch,bool rest) {
    const auto at=c.location;
    bool grace=false;
    int ticks=duration(c,s,grace);
    if (grace) s.grace+=ticks;
    else if (s.grace) {
        ticks-=s.grace; s.grace=0; s.plainDefault=false;
        if (ticks<1) at.error("Grace notes consume the following note's entire length.");
    }
    if (!rest && s.map>=0) {
        const auto& map=noteMaps.at(s.map);
        if (const auto found=map.find(pitch);found!=map.end()) {
            if (found->second.note) pitch=*found->second.note;
            Cursor commands(found->second.commands);
            sequence(commands,s,out,true);
        }
    }
    if (rest) pitch=-1;
    if (pitch>=0) {
        pitch+=s.sweepStart;
        if (pitch<0 || pitch>107) at.error("Note including sweep start is outside o0c..o8b.");
    }
    if (s.pdelay && pitch>=0) {
        const int echo=timebase/s.delayLength;
        if (echo<1 || echo>=ticks) at.error("Pseudo-delay tail must be shorter than the note and at least one tick.");
        emitNote(out,s,pitch,ticks-echo);
        while (s.history.size()>static_cast<std::size_t>(s.delayDistance)) s.history.pop_front();
        const int delayed=s.history.empty()?pitch:s.history.front();
        if (s.delayVolume<0) op(out,0x73);
        else if (s.registerEnvelope>=0) emit(out,0xFB,(s.delayVolume<<4)|(s.registerEnvelope&15));
        else emit(out,0xEF,s.delayVolume);
        emitNote(out,s,delayed,echo);
        if (s.delayVolume>=0) {
            if (s.registerEnvelope>=0) emit(out,0xFB,s.registerEnvelope);
            else emit(out,0xEF,s.maxVolume?15:s.volume);
        }
    } else emitNote(out,s,pitch,ticks,s.plainDefault);
    s.ticks+=ticks;
    if (pitch>=0) {
        s.history.push_back(pitch);
        if (s.history.size()>20) s.history.pop_front();
    }
}

void Reader::validateTone(int device,int tone,const Location& at) {
    if (device==2) {
        if (tone<0 || tone>254 || (tone!=0 && !waves.contains(tone))) at.error("Undefined GB wave "+std::to_string(tone)+".");
    } else if (tone<0 || tone>(device==3?1:3)) at.error(device==3?"Noise tone must be 0 or 1.":"Pulse duty must be 0..3.");
}
void Reader::validateEnvelope(int id,int type,int device,const Location& at) {
    if (!envelopes.contains(id)) at.error("Undefined envelope "+std::to_string(id)+".");
    if (type==1 && device==3) at.error("Noise has no period envelope; use @n instead.");
    const auto& envelope=envelopes.at(id);
    if (envelope.hardware && (type!=0 || device==2))
        at.error("Envelope he settings require a pulse/noise volume envelope (@v).");
    if (envelope.noiseRegister && (type!=3 || device!=3))
        at.error("Envelope nr values require a noise tone envelope (@t).");
    const int volumeMax=device==2?3:15;
    for (std::size_t i=0;i<envelope.values.size();++i) {
        const int value=envelope.values[i];
        if (type==0 && (value<0 || value>volumeMax)) at.error("Volume envelope values must be 0.."+std::to_string(volumeMax)+" for this channel.");
        // $80..$FF are also valid signed-byte bit patterns for pitch/note values.
        if (type==3 && envelope.hardwareModes[i]!=0x10) validateTone(device,value,at);
    }
}

void Reader::atCommand(Cursor& c,State& s,Code& out,bool controlsOnly) {
    const auto at=c.location;
    if (c.hasNumber()) {
        const int tone=c.range(0,254,"Tone"); validateTone(s.device,tone,at); emit(out,0x74,tone);
    } else if (c.word("pan")) emit(out,0xF9,c.range(0,3,"Panning"));
    else if (c.word("master") || c.word("mv")) {
        const int left=c.range(0,7,"Left master volume"); c.require(',');
        const int right=c.range(0,7,"Right master volume"); emit(out,0xFA,(left<<4)|right);
    } else if (c.word("fs")) {
        if (s.device==3) at.error("Noise has no frequency envelope shift.");
        emit(out,0xF0,c.range(0,7,"Frequency envelope shift"));
    } else if (c.word("d")) {
        if (s.device==3) at.error("Noise has no detune; use @n instead.");
        emit(out,0xF1,c.range(-128,127,"Detune"));
    } else if (c.word("p")) {
        op(out,0x76); reference(out,RefKind::Song,c.range(0,maxId,"Music number"),at);
    } else if (c.word("m")) {
        if (controlsOnly) at.error("A note-map entry cannot select another note map.");
        if (c.eat('*')) s.map=-1;
        else {
            s.map=c.range(0,maxId,"Note map number");
            if (!noteMaps.contains(s.map)) at.error("Undefined note map.");
        }
    } else {
        c.skip(); const char kind=static_cast<char>(std::tolower(static_cast<unsigned char>(c.take())));
        const auto which=std::string("vfnt").find(kind);
        if (which==std::string::npos) at.error("Unknown @ command.");
        const int type=static_cast<int>(which);
        if (type==0) s.registerEnvelope=-1;
        const int command=0x77+2*type;
        if (c.eat('*')) { op(out,command+1); return; }
        const auto shifted=static_cast<std::int64_t>(c.range(0,maxId,"Envelope number"))+envOffsets[type];
        if (shifted>maxId) at.error("Envelope number plus its #Offset is too large.");
        const int id=static_cast<int>(shifted);
        const int delay=c.eat(',')?c.range(0,255,"Envelope delay"):0;
        validateEnvelope(id,type,s.device,at);
        op(out,command); reference(out,RefKind::Envelope,id,at); op(out,delay);
    }
}

void Reader::sequence(Cursor& c,State& s,Code& out,bool controlsOnly) {
    while (true) {
        c.skip(); if (c.eof()) return;
        const auto at=c.location;
        if (++expansionSteps>1000000) at.error("MML expansion is too large.");
        if (out.bytes.size()>maxMusicBanks*musicBankSize) at.error("Track exceeds the music data limit.");
        if (c.peek()=='$') {
            c.take();
            // Longest declared prefix keeps the original macro syntax usable.
            std::string name;
            for (const auto& [candidate,body]:macros) {
                (void)body;
                if (c.text.compare(c.pos,candidate.size(),candidate)==0 && candidate.size()>name.size()) name=candidate;
            }
            if (name.empty()) at.error("Undefined macro.");
            if (std::find(s.macroStack.begin(),s.macroStack.end(),name)!=s.macroStack.end()) at.error("Recursive macro $"+name+".");
            if (s.macroStack.size()>=32) at.error("Macro nesting exceeds 32 levels.");
            for (std::size_t i=0;i<name.size();++i) c.take();
            s.macroStack.push_back(name);
            Cursor macro(macros.at(name)); sequence(macro,s,out,controlsOnly);
            s.macroStack.pop_back(); continue;
        }
        if (c.peek()=='@') { c.take(); atCommand(c,s,out,controlsOnly); continue; }
        if (c.word("nr")) {
            if (s.device!=3) at.error("nr requires the noise channel.");
            c.eat('=');
            emit(out,0xFC,c.range(0,255,"Noise register value",2));
            continue;
        }
        if (c.word("vr")) {
            if (s.device==2) at.error("The GB wave channel has no hardware volume envelope.");
            c.eat('=');
            const int value=c.range(0,255,"Envelope register value",2);
            s.registerEnvelope=value;
            emit(out,0xFB,value);
            continue;
        }
        if (c.starts("pd")) {
            c.take(); c.take();
            if (controlsOnly) at.error("Pseudo-delay cannot be changed inside a note map.");
            if (c.eat('*')) s.pdelay=false;
            else {
                s.delayDistance=c.range(1,20,"Pseudo-delay distance"); c.require(',');
                s.delayVolume=c.range(-1,s.device==2?3:15,"Pseudo-delay volume"); c.require(',');
                s.delayLength=c.range(1,65535,"Pseudo-delay length denominator"); s.pdelay=true;
            }
            continue;
        }
        const char cmd=c.take();
        const char low=static_cast<char>(std::tolower(static_cast<unsigned char>(cmd)));
        if (low>='a' && low<='g') {
            if (controlsOnly) at.error("Notes are not allowed in note-map commands.");
            static constexpr int offsets[]={9,11,0,2,4,5,7};
            int pitch=12*s.octave+offsets[low-'a'];
            while (c.peek()=='+' || c.peek()=='-' || c.peek()=='#') pitch+=(c.take()=='-'?-1:1);
            if (pitch<0 || pitch>107) at.error("Note is outside o0c..o8b.");
            note(c,s,out,pitch,false); continue;
        }
        if (low=='r') {
            if (controlsOnly) at.error("Use r as the note-map destination, before its commands.");
            if (c.eat('-')) op(out,0xF6);
            note(c,s,out,-1,true); continue;
        }
        if (cmd=='[') {
            if (controlsOnly) at.error("Loops are not allowed in a note map.");
            if (s.loops.size()>=3) at.error("Loop/call nesting exceeds three levels.");
            const int count=c.range(1,255,"Loop count");
            op(out,0x6D); op(out,count);
            const auto patch=out.bytes.size(); word(out,0); op(out,0); // far exit pointer
            s.loops.push_back({patch,s.octave,s.length,s.rawLength,count,s.fraction,s.ticks});
            s.loops.back().startDev=s.devLen;
            s.loops.back().devSet=false;
            s.loops.back().startInherited=s.inherited;
            s.lastNote=noNote;
            out.requiredDepth=(std::max)(out.requiredDepth,static_cast<int>(s.loops.size()));
        } else if (cmd==']') {
            if (controlsOnly) at.error("Loops are not allowed in a note map.");
            if (s.loops.empty()) at.error("Unexpected ']'.");
            const auto loop=s.loops.back(); s.loops.pop_back();
            const long long n=loop.count;
            // A pass whose short notes rely on the default length at '[' must
            // start with it again. If that is not known, there are none.
            const int endDev=s.devLen;
            // The caller's default length is the one of the first caller here.
            const int startDev=loop.startDev==devUnchanged && loop.startInherited?loop.startInherited:loop.startDev;
            const bool restore=n>=2 && loop.depends && startDev>0 && endDev!=loop.startDev;
            if (restore) { emit(out,0xEE,startDev); s.setDev(startDev); }
            op(out,0x6E);
            out.refs.push_back({loop.patch,RefKind::Local,static_cast<int>(out.bytes.size()),at});
            if (loop.hasBreak) { s.octave=loop.octave; s.length=loop.length; s.rawLength=loop.raw; s.inherited=loop.breakInherited; }
            // The body was compiled once with the fraction carried in source
            // order, but plays count times. Round each repeated part (before
            // and after ':') to whole ticks per pass, then carry what the
            // whole loop is off from its ideal length to the following notes,
            // so the error does not grow with the count.
            long long first,second=0;
            timed(at,[&] {
                Ticks firstIdeal,secondIdeal;
                if (loop.hasBreak) {
                    first=loop.breakTicks-loop.startTicks;
                    firstIdeal=loop.breakFraction-loop.startFraction+first;
                    second=s.ticks-loop.breakTicks;
                    secondIdeal=s.fraction-loop.breakFraction+second;
                    if (n>=2) roundPass(out,s,loop.breakNote,loop.breakLength,firstIdeal,first);
                    if (n>=3) roundPass(out,s,s.lastNote,s.lastLength,secondIdeal,second);
                } else {
                    first=s.ticks-loop.startTicks;
                    firstIdeal=s.fraction-loop.startFraction+first;
                    if (n>=2) roundPass(out,s,s.lastNote,s.lastLength,firstIdeal,first);
                }
                const long long played=n*first+(n-1)*second;
                s.fraction=loop.startFraction+n*firstIdeal+(n-1)*secondIdeal-played;
                s.ticks=loop.startTicks+played;
            });
            s.lastNote=noNote;
            // The last pass leaves at ':' if there is one. Without a restore,
            // a pass after the first starts with the default length of the
            // previous pass's end, which ':' still has unless the part before
            // it sets its own.
            if (!loop.hasBreak) s.devLen=restore?startDev:endDev;
            else if (restore && loop.breakDev==devUnchanged) s.devLen=startDev;
            else s.devLen=(n==1 || restore || loop.breakSet)?loop.breakDev:endDev;
        } else if (cmd==':') {
            if (controlsOnly) at.error("Loops are not allowed in a note map.");
            if (s.loops.empty()) at.error("':' must be inside a loop.");
            auto& loop=s.loops.back();
            if (loop.hasBreak) at.error("Only one ':' is allowed per loop.");
            loop.hasBreak=true; loop.octave=s.octave; loop.length=s.length; loop.raw=s.rawLength;
            loop.breakFraction=s.fraction; loop.breakTicks=s.ticks; loop.breakNote=s.lastNote;
            loop.breakLength=s.lastLength; loop.breakDev=s.devLen; loop.breakSet=loop.devSet;
            loop.breakInherited=s.inherited;
            s.lastNote=noNote;
            op(out,0x6F);
        } else if (cmd=='\\') {
            if (controlsOnly) at.error("Subroutine calls are not allowed in a note map.");
            const int id=c.range(0,maxId,"Subroutine number");
            // The subroutine takes l as the driver default length: whole ticks.
            const Ticks value=s.rawLength?Ticks(s.length):Ticks(timebase,s.length);
            const long long nearest=timed(at,[&] { return (value+Ticks(1,2)).floor(); });
            const int inherited=static_cast<int>(std::clamp(nearest,1LL,255LL));
            const auto& sub=subroutine(id,s.device,inherited,at);
            const auto& played=playedSub(id);
            if (sub.usesDefault) {
                if (nearest!=inherited) at.error("Subroutine \\"+std::to_string(id)+" uses the caller's default length, which must be 1..255 ticks here; change l or #Timebase.");
                if (s.inherited) s.usesInherited=true;
                if (s.devLen==inherited || (s.inherited && s.devLen==devUnchanged)) s.useDev();
                else { emit(out,0xEE,inherited); s.setDev(inherited); }
            }
            const int depth=static_cast<int>(s.loops.size())+1+sub.requiredDepth;
            if (depth>3) at.error("Combined loop/subroutine nesting exceeds three levels.");
            out.requiredDepth=(std::max)(out.requiredDepth,depth);
            op(out,0xF8); reference(out,RefKind::Sub,id,at);
            // The call plays the subroutine's rounded ticks; carry its error.
            s.ticks+=sub.ticks;
            timed(at,[&] { s.fraction+=sub.ideal-sub.ticks; });
            if (sub.exitLength) { s.length=sub.exitLength->value; s.rawLength=sub.exitLength->raw; s.inherited=0; }
            if (played.exitDev!=devUnchanged) s.setDev(played.exitDev);
            s.lastNote=noNote;
        } else if (cmd=='!') {
            if (controlsOnly) at.error("The start marker ! is not a note-map command.");
            out.markers.push_back(out.bytes.size());
        } else if (cmd=='&') {
            if (controlsOnly) at.error("Slur is not a note-map command.");
            op(out,0x73);
        } else if (cmd=='L') {
            if (controlsOnly || !s.loops.empty()) at.error("L must be outside finite loops and note maps.");
            if (s.forever) at.error("Only one L is allowed per track.");
            s.forever=true; op(out,0xED);
            s.foreverFraction=s.fraction; s.foreverTicks=s.ticks; s.lastNote=noNote;
            s.foreverDev=s.devLen; s.foreverSet=false;
        } else if (low=='l') {
            if (controlsOnly) at.error("Length is not a note-map command.");
            s.rawLength=c.eat('%'); s.length=c.range(1,1000000,"Default length");
            s.inherited=0;
            // The driver default length follows l when it is whole ticks
            // that fit a length byte.
            const Ticks value=s.rawLength?Ticks(s.length):Ticks(timebase,s.length);
            const long long whole=value.floor();
            if (!(Ticks(whole)<value) && whole>=1 && whole<=255 && whole!=s.devLen) {
                emit(out,0xEE,static_cast<int>(whole)); s.setDev(static_cast<int>(whole));
            }
        } else if (low=='o' || cmd=='<' || cmd=='>') {
            if (controlsOnly) at.error("Octave is not a note-map command.");
            if (low=='o') s.octave=c.range(0,8,"Octave");
            else s.octave+=(cmd=='>'?1:-1);
            if (s.octave<0 || s.octave>8) at.error("Octave is outside 0..8.");
        } else if (cmd=='Q' || low=='q' || low=='u') {
            const int value=c.range(0,cmd=='Q'?8:63,"Gate");
            emit(out,0x70,value==0||(cmd=='Q'&&value==8)?0:value|(cmd=='Q'?0xC0:low=='q'?0x40:0x80));
        } else if (low=='k') {
            emit(out,cmd=='K'?0x72:0x71,c.range(-128,127,"Key shift"));
        } else if (low=='v') {
            const int maximum=s.device==2?3:15;
            s.maxVolume=false;
            c.skip(); const char sign=c.peek();
            if (sign=='+' || sign=='-') {
                c.take(); const int value=c.range(0,maximum,"Relative volume");
                if (value) { emit(out,0xEF,sign=='+'?0x10|value:-value); s.registerEnvelope=-1; }
                s.volume=std::clamp(s.volume+(sign=='+'?value:-value),0,maximum);
            } else { s.volume=c.range(0,maximum,"Volume"); emit(out,0xEF,s.volume); s.registerEnvelope=-1; }
        } else if (low=='t') {
            const int bpm=c.range(1,65535,"Tempo BPM");
            // 8.16 fixed-point ticks/frame; below the driver's MAX_TEMPO of 16.
            // Frames per second are 4194304/70224, so ticks per frame are
            // bpm*timebase/240 * 70224/4194304; round it to the nearest step.
            const Ticks scale(65536LL*70224,240LL*4194304);
            const long long increment=timed(at,[&] {
                return (static_cast<long long>(bpm)*timebase*scale+Ticks(1,2)).floor();
            });
            if (increment<1 || increment>0xFFFFF) at.error("Tempo exceeds the driver's range of up to 16 ticks per frame for this #Timebase.");
            op(out,0x75); word(out,static_cast<int>(increment)); op(out,static_cast<int>(increment>>16));
        } else if (low=='p') emit(out,0xF9,c.range(0,3,"Panning"));
        else if (low=='s') {
            if (c.eat('*')) { op(out,0xF5); s.sweepStart=0; continue; }
            if (s.device==3) at.error("Noise does not support software period sweeps.");
            const int start=c.range(-128,127,"Sweep start"); c.require(',');
            const int end=c.range(-128,127,"Sweep end"); c.require(',');
            const int delay=c.range(0,255,"Sweep delay"); c.require(',');
            const int speed=c.range(-7,7,"Software sweep speed");
            if (speed==0) at.error("Software sweep speed must be -7..-1 or 1..7.");
            // Tagged values keep the original v1 fixed-increment bytecode valid.
            const int step=speed>0 ? 0x8000|speed : 0x4000|(-speed);
            if (end-start<-128 || end-start>127) at.error("Sweep end minus start must be -128..127.");
            op(out,0xF4); op(out,end-start); op(out,delay); word(out,step); s.sweepStart=start;
        } else if (low=='w') {
            const int address=c.range(0,65535,"Write address"); c.require(',');
            const int value=c.range(0,255,"Write value"); op(out,0xF7); word(out,address); op(out,value);
        } else if (low=='h') {
            c.skip(); const char kind=static_cast<char>(std::tolower(static_cast<unsigned char>(c.take())));
            if (kind=='s') {
                if (s.device!=0) at.error("Hardware sweep hs is available only on GB channel 1 (device 0).");
                if (c.eat('*')) { emit(out,0xF2,0); continue; }
                const int pace=c.range(0,7,"Sweep pace"); c.require(',');
                const int direction=c.range(0,1,"Sweep direction (0=down, 1=up)"); c.require(',');
                const int shift=c.range(0,7,"Sweep shift");
                emit(out,0xF2,(pace<<4)|((direction==0?1:0)<<3)|shift);
            } else if (kind=='e') {
                s.registerEnvelope=-1;
                if (s.device==2) at.error("The GB wave channel has no hardware volume envelope.");
                if (c.eat('*')) { emit(out,0xF3,0); continue; }
                const int pace=c.range(0,7,"GB envelope pace"); c.require(',');
                const int direction=c.range(0,1,"Envelope direction (0=decrease, 1=increase)");
                emit(out,0xF3,(direction<<3)|pace);
            } else at.error("Unknown hardware command; use hs or he.");
        } else at.error(std::string("Unknown MML command '")+cmd+"'.");
    }
}

Code Reader::compile(const Block& body,int device,bool sub,int inherited) {
    State state; state.device=device; state.volume=device==2?3:15; Code code;
    if (sub) { state.length=state.inherited=inherited; state.rawLength=true; state.maxVolume=true; }
    // A track starts with the default length of its song descriptor; a
    // subroutine with its caller's.
    state.devLen=sub?devUnchanged:std::clamp(timebase/4,1,255);
    Cursor c(body); sequence(c,state,code);
    if (!state.loops.empty()) c.location.error("Missing ']'.");
    if (state.grace) c.location.error("A grace note needs a following note or rest.");
    if (sub && state.forever) c.location.error("L is not allowed in a subroutine.");
    // Each subroutine call and each pass of the L loop plays the same bytes:
    // round one pass to whole ticks, as for a finite loop.
    timed(c.location,[&] {
        if (sub) {
            code.ideal=state.fraction+state.ticks;
            code.ticks=state.ticks;
            roundPass(code,state,state.lastNote,state.lastLength,code.ideal,code.ticks);
        } else if (state.forever) {
            long long ticks=state.ticks-state.foreverTicks;
            roundPass(code,state,state.lastNote,state.lastLength,state.fraction-state.foreverFraction+ticks,ticks);
        }
    });
    // The L loop plays again with the default length it was compiled with.
    if (state.forever && state.foreverDepends && state.foreverDev>0 && state.devLen!=state.foreverDev) emit(code,0xEE,state.foreverDev);
    code.exitDev=state.devLen;
    if (!state.inherited) code.exitLength=NoteLength{state.length,state.rawLength};
    code.usesDefault=state.usesInherited;
    op(code,sub?0x6E:0x7F);
    return code;
}
Code& Reader::subroutine(int id,int device,int inherited,const Location& at) {
    const auto active=std::pair{id,device};
    const SubKey key{id,device,inherited};
    if (subBuilding.contains(active)) at.error("Recursive subroutine \\"+std::to_string(id)+".");
    if (subCodes.contains(key)) return subCodes.at(key);
    if (!subDefs.contains(id)) at.error("Undefined subroutine \\"+std::to_string(id)+".");
    if (subBuilding.size()>=3) at.error("Subroutine call nesting exceeds three levels.");
    subBuilding.insert(active);
    // A subroutine keeps the #Timebase it was defined under, whoever calls it.
    const int callerTimebase=timebase;
    timebase=subTimebases.at(id);
    auto code=compile(subDefs.at(id),device,true,inherited);
    timebase=callerTimebase;
    subBuilding.erase(active);
    subPlayed.emplace(id,key); // keeps the first
    return subCodes.emplace(key,std::move(code)).first->second;
}

// Length of a v2 bytecode instruction, including its arguments.
int instructionLength(Byte cmd) {
    if (cmd<=0x6C) return 1;
    if (cmd>=0x80 && cmd<=0xEC) return 2;
    switch (cmd) {
    case 0x6E: case 0x6F: case 0x73: case 0x78: case 0x7A: case 0x7C: case 0x7E: case 0x7F:
    case 0xED: case 0xF5: case 0xF6: case 0xFD: return 1;
    case 0x70: case 0x71: case 0x72: case 0x74: case 0x76: case 0xEE: case 0xEF: case 0xF0:
    case 0xF1: case 0xF2: case 0xF3: case 0xF9: case 0xFA: case 0xFB: case 0xFC: return 2;
    case 0x75: case 0xF7: case 0xF8: return 4;
    case 0x6D: case 0x77: case 0x79: case 0x7B: case 0x7D: case 0xF4: return 5;
    default: throw std::runtime_error("Internal bytecode length error.");
    }
}

const Ref* Reader::refAt(const Code& code,std::size_t pos) {
    auto [index,added]=refIndex.try_emplace(&code);
    if (added) for (const auto& ref:code.refs) index->second.emplace(ref.pos,&ref);
    const auto found=index->second.find(pos);
    return found==index->second.end()?nullptr:found->second;
}

Item Reader::instruction(const Code& code,std::size_t pc,long long seq) {
    const auto length=static_cast<std::size_t>(instructionLength(code.bytes.at(pc)));
    if (pc+length>code.bytes.size()) throw std::runtime_error("Internal bytecode length error.");
    Item item{seq,{code.bytes.begin()+static_cast<std::ptrdiff_t>(pc),code.bytes.begin()+static_cast<std::ptrdiff_t>(pc+length)}};
    for (std::size_t k=1;k<length && !item.ref;++k)
        if ((item.ref=refAt(code,pc+k))) item.refOffset=k;
    return item;
}

bool isEvent(Byte cmd) { return cmd<=0x6C || (cmd>=0x80 && cmd<=0xEC); }

// Run a sequence through the driver's control flow without sound. visit sees
// every instruction before it executes and returns true to stop there.
Halt Reader::simulate(Sim& s,int device,const std::function<bool(Sim&,Byte)>& visit) {
    for (int steps=0;;++steps) {
        if (steps>2000000) throw std::runtime_error("The start position is too far into the song to simulate.");
        const auto& bytes=s.code->bytes;
        if (s.pc>=bytes.size()) throw std::runtime_error("Internal start simulation error.");
        const Byte cmd=bytes[s.pc];
        if (visit(s,cmd)) return Halt::Stopped;
        ++s.seq;
        if (isEvent(cmd)) {
            s.tick+=cmd>=0x80?bytes.at(s.pc+1):s.defaultLength;
            s.pc+=cmd>=0x80?2:1;
        } else if (cmd==0x6D) {
            const auto* exit=refAt(*s.code,s.pc+2);
            if (!exit) throw std::runtime_error("Internal loop relocation error.");
            s.stack.push_back({false,bytes.at(s.pc+1),s.code,s.pc+5,static_cast<std::size_t>(exit->id)});
            s.pc+=5;
        } else if (cmd==0x6E) {
            if (s.stack.empty()) throw std::runtime_error("Internal bytecode stack error.");
            auto& top=s.stack.back();
            if (top.call) { s.code=top.code; s.pc=top.body; s.stack.pop_back(); }
            else if (--top.count==0) { s.stack.pop_back(); ++s.pc; }
            else s.pc=top.body;
        } else if (cmd==0x6F) {
            if (!s.stack.empty() && !s.stack.back().call && s.stack.back().count==1) { s.pc=s.stack.back().exit; s.stack.pop_back(); }
            else ++s.pc;
        } else if (cmd==0xF8) {
            const auto* sub=refAt(*s.code,s.pc+1);
            if (!sub) throw std::runtime_error("Internal subroutine relocation error.");
            s.stack.push_back({true,0,s.code,s.pc+4});
            s.code=&playedSub(sub->id); s.pc=0;
        } else if (cmd==0xED) s.forever=++s.pc; // L is only in a track, outside loops
        else if (cmd==0x7F) { if (!s.forever) return Halt::Ended; s.pc=*s.forever; }
        else if (cmd==0x76) return Halt::Song;
        else {
            if (cmd==0xEE) s.defaultLength=bytes.at(s.pc+1);
            s.pc+=static_cast<std::size_t>(instructionLength(cmd));
        }
    }
}

// Partial playback. Each track of the chosen song gets an entry sequence: the
// state in effect at the start tick, the rest of a note the start cuts, the
// remainder of every loop and subroutine the start lies in (unrolled), then a
// jump into the untouched original sequence. A one-pass loop that breaks at
// once ($6D 1,far $6F) is the jump, so the driver needs no new command.
// Returns the song number, or -1 when the whole music plays normally.
int Reader::prepareStart(std::map<std::pair<int,int>,Code>& tracks,std::map<std::pair<int,int>,Code>& entries) {
    const auto initialLength=[&](int id) { return std::clamp(songs.at(id).timebase/4,1,255); };
    const auto fresh=[&](const Code& code,int id) { Sim s; s.code=&code; s.defaultLength=initialLength(id); return s; };
    int song=-1;
    long long target=0;
    if (startOption.bar) {
        song=startOption.hasMusic?startOption.music:songs.begin()->first;
        if (!songs.contains(song)) throw std::runtime_error("--start names undefined Music"+std::to_string(song)+".");
        target=static_cast<long long>(startOption.bar-1)*songs.at(song).timebase;
    } else {
        bool marked=false;
        for (const auto& [key,code]:tracks) marked|=!code.markers.empty();
        for (const auto& [key,code]:subCodes) marked|=!code.markers.empty();
        if (!marked) return -1;
        for (const auto& [id,music]:songs) {
            std::optional<long long> found;
            for (const auto& [number,track]:music.tracks) {
                auto s=fresh(tracks.at({id,number}),id);
                // Search one pass: the end of the track stops an L loop too.
                bool hit=false;
                simulate(s,track.device,[&hit](Sim& state,Byte cmd) {
                    const auto& m=state.code->markers;
                    hit=std::find(m.begin(),m.end(),state.pc)!=m.end();
                    return hit || cmd==0x7F;
                });
                if (hit && (!found || s.tick<*found)) found=s.tick;
            }
            if (found) { song=id; target=*found; break; }
        }
        if (song<0) throw std::runtime_error("The start marker ! is never reached.");
    }

    struct Global { long long tick=-1; int track=0; long long seq=0; Item item; };
    std::optional<Global> tempo,master;
    struct Outcome { Code entry; bool ended=false; std::optional<std::size_t> patchForever; };
    std::map<int,Outcome> outcomes;
    bool anyPlays=false;
    for (const auto& [number,track]:songs.at(song).tracks) {
        const auto& original=tracks.at({song,number});
        const int device=track.device;
        const int volumeMax=device==2?3:15;
        std::map<int,Item> slots;
        std::map<int,Item> writes;
        int key=0,volume=volumeMax,hEnv=0;
        bool keySeen=false,volumeSeen=false,hEnvSeen=false;
        long long keySeq=0,volumeSeq=0;
        int partialPitch=-2,partialLength=0;
        const auto global=[&](std::optional<Global>& best,const Sim& s,Item item) {
            if (!best || std::tuple(s.tick,number,s.seq)>std::tuple(best->tick,best->track,best->seq))
                best=Global{s.tick,number,s.seq,std::move(item)};
        };
        auto s=fresh(original,song);
        const auto halt=simulate(s,device,[&](Sim& state,Byte cmd) {
            const auto& bytes=state.code->bytes;
            if (isEvent(cmd)) {
                const int length=cmd>=0x80?bytes.at(state.pc+1):state.defaultLength;
                if (state.tick+length<=target) return false;
                if (state.tick<target) {
                    partialPitch=cmd==0x6C || cmd==0xEC?-1:cmd>=0x80?cmd-0x80:cmd;
                    partialLength=static_cast<int>(state.tick+length-target);
                }
                return true;
            }
            const auto arg=[&]() { return bytes.at(state.pc+1); };
            switch (cmd) {
            case 0x70: case 0xEE: case 0xF0: case 0xF1: case 0xF2: case 0xF9:
                slots[cmd]=instruction(*state.code,state.pc,state.seq); break;
            case 0x74: case 0xFC: slots[0x74]=instruction(*state.code,state.pc,state.seq); break;
            case 0x77: case 0x78:
                slots.erase(0xFB);
                [[fallthrough]];
            case 0x79: case 0x7A: case 0x7B: case 0x7C: case 0x7D: case 0x7E:
                slots[0x77+((cmd-0x77)&~1)]=instruction(*state.code,state.pc,state.seq); break;
            case 0xF4: case 0xF5: slots[0xF4]=instruction(*state.code,state.pc,state.seq); break;
            case 0x71: key=static_cast<std::int8_t>(key+arg()); keySeen=true; keySeq=state.seq; break;
            case 0x72: key=static_cast<std::int8_t>(arg()); keySeen=true; keySeq=state.seq; break;
            case 0xEF: {
                const int value=arg();
                if (value<16) volume=(std::min)(value,volumeMax);
                else volume=std::clamp(volume+(value<0x20?value&15:static_cast<std::int8_t>(value)),0,volumeMax);
                slots.erase(0xFB); volumeSeen=true; volumeSeq=state.seq; break;
            }
            case 0xF3: hEnv=arg()&15; slots.erase(0xFB); hEnvSeen=true; volumeSeq=state.seq; break;
            case 0xFB:
                slots.erase(0x77);
                slots[cmd]=instruction(*state.code,state.pc,state.seq); break;
            case 0xF7: writes[bytes.at(state.pc+1)|bytes.at(state.pc+2)<<8]=instruction(*state.code,state.pc,state.seq); break;
            case 0x75: global(tempo,state,instruction(*state.code,state.pc,state.seq)); break;
            case 0xFA: global(master,state,instruction(*state.code,state.pc,state.seq)); break;
            default: break; // control flow, slurs and r- do not carry over
            }
            return false;
        });
        Outcome outcome;
        if (halt==Halt::Song)
            throw std::runtime_error("The start position of Music"+std::to_string(song)+" comes after a Music change (@p) in Track"+std::to_string(number)+".");
        if (halt==Halt::Ended) { outcome.ended=true; outcomes.emplace(number,std::move(outcome)); continue; }
        anyPlays=true;
        auto& entry=outcome.entry;
        const auto put=[&](const Item& item) {
            const auto base=entry.bytes.size();
            entry.bytes.insert(entry.bytes.end(),item.bytes.begin(),item.bytes.end());
            if (item.ref) { Ref ref=*item.ref; ref.pos=base+item.refOffset; entry.refs.push_back(ref); }
        };
        // Restore the state in the order its commands last appeared.
        std::vector<Item> state;
        for (auto& [slot,item]:slots) state.push_back(std::move(item));
        for (auto& [address,item]:writes) state.push_back(std::move(item));
        if (keySeen) state.push_back({keySeq,{0x72,static_cast<Byte>(key)}});
        if (hEnvSeen) state.push_back({volumeSeq,{0xF3,static_cast<Byte>(hEnv)}});
        if (volumeSeen) state.push_back({volumeSeq,{0xEF,static_cast<Byte>(volume)}});
        std::stable_sort(state.begin(),state.end(),[](const Item& a,const Item& b) { return a.seq<b.seq; });
        for (const auto& item:state) put(item);
        // A note the start cuts sounds again for its remaining length.
        if (partialPitch>-2) {
            s.pc+=static_cast<std::size_t>(instructionLength(s.code->bytes[s.pc]));
            entry.bytes.push_back(partialPitch<0?0xEC:static_cast<Byte>(0x80+partialPitch));
            entry.bytes.push_back(static_cast<Byte>(partialLength));
        }
        // Unroll what is left of the loops and subroutines around the start.
        while (!s.stack.empty()) {
            const Byte cmd=s.code->bytes.at(s.pc);
            if (cmd==0x6D || cmd==0x6E || cmd==0x6F) {
                Sim step=s;
                simulate(step,device,[first=true](Sim&,Byte) mutable { const bool stop=!first; first=false; return stop; });
                s=std::move(step);
            } else if (cmd==0x7F || cmd==0xED) throw std::runtime_error("Internal start unrolling error.");
            else {
                put(instruction(*s.code,s.pc,0));
                s.pc+=static_cast<std::size_t>(instructionLength(cmd));
            }
            if (entry.bytes.size()>maxMusicBanks*musicBankSize)
                throw std::runtime_error("Unrolling the loops around the start position exceeds the music data limit.");
        }
        op(entry,0x6D); op(entry,1);
        entry.refs.push_back({entry.bytes.size(),RefKind::Original,static_cast<int>(s.pc),{}});
        word(entry,0); op(entry,0); op(entry,0x6F);
        // The original L was skipped: the end of the track jumps back to it.
        if (s.forever) outcome.patchForever=*s.forever-1;
        outcomes.emplace(number,std::move(outcome));
    }
    if (!anyPlays) throw std::runtime_error("The start position is after the end of Music"+std::to_string(song)+".");

    // Tempo and master volume are shared: the first track sets the latest ones.
    Code globals;
    for (const auto* best:{&tempo,&master}) if (*best) {
        const auto& item=(*best)->item;
        globals.bytes.insert(globals.bytes.end(),item.bytes.begin(),item.bytes.end());
    }
    refIndex.clear(); // the patches below move the original references
    for (auto& [number,outcome]:outcomes) {
        Code entry=std::move(globals); globals={};
        if (outcome.ended) op(entry,0x7F);
        else {
            const auto base=entry.bytes.size();
            entry.bytes.insert(entry.bytes.end(),outcome.entry.bytes.begin(),outcome.entry.bytes.end());
            for (auto ref:outcome.entry.refs) { ref.pos+=base; entry.refs.push_back(ref); }
        }
        if (outcome.patchForever) {
            auto& original=tracks.at({song,number});
            if (original.bytes.empty() || original.bytes.back()!=0x7F) throw std::runtime_error("Internal track end error.");
            original.bytes.pop_back();
            op(original,0x6D); op(original,1);
            original.refs.push_back({original.bytes.size(),RefKind::Local,static_cast<int>(*outcome.patchForever),{}});
            word(original,0); op(original,0); op(original,0x6F);
        }
        entries.emplace(std::pair{song,number},std::move(entry));
    }
    result.startMusic=song;
    result.startTick=target;
    return song;
}

// Lay the music out in 16 KiB ROM banks. The header starts bank 0 (MusicData,
// $4000). Tables never cross a bank; sequences continue in the next bank after
// a CMD_BANK byte, so no instruction is split. Pointers are far: the address
// in the $4000..$7FFF window, then the bank relative to MusicData.
void Reader::link() {
    std::map<std::pair<int,int>,Code> tracks,entries;
    for (const auto& [id,song]:songs) {
        timebase=song.timebase;
        for (const auto& [number,track]:song.tracks) tracks.emplace(std::pair{id,number},compile(track.body,track.device,false));
    }
    // A partial-playback song becomes player index 0; @p uses this order too.
    const int startSong=prepareStart(tracks,entries);
    if (startSong>=0) result.musicNumbers.push_back(startSong);
    for (const auto& [id,song]:songs) if (id!=startSong) result.musicNumbers.push_back(id);
    auto& data=result.data;
    const auto bankOf=[](std::size_t pos) { return pos/musicBankSize; };
    const auto putFar=[&](std::size_t pos,std::size_t target) {
        if (pos+2>=data.size() || bankOf(target)>=maxMusicBanks) throw std::runtime_error("Internal relocation overflow.");
        const auto address=0x4000+target%musicBankSize;
        data[pos]=static_cast<Byte>(address); data[pos+1]=static_cast<Byte>(address>>8);
        data[pos+2]=static_cast<Byte>(bankOf(target));
    };
    // Start a table of the given size where it does not cross a bank.
    const auto table=[&](std::size_t size,const std::string& what) {
        if (size>musicBankSize) throw std::runtime_error(what+" exceeds a 16 KiB ROM bank.");
        const auto used=data.size()%musicBankSize;
        if (used+size>musicBankSize) data.resize(data.size()+musicBankSize-used,0xFF);
        return data.size();
    };
    const int waveCount=waves.empty()?1:waves.rbegin()->first+1;
    data={'G','B','D',2,static_cast<Byte>(songs.size()),static_cast<Byte>(waveCount)};
    data.resize(9+3*songs.size(),0);
    std::map<std::pair<int,int>,std::size_t> trackPatches,trackPositions;
    std::map<int,std::size_t> subPositions;
    std::map<int,std::size_t> envPositions;
    std::vector<std::size_t> starts;
    std::size_t index=0;
    for (const int id:result.musicNumbers) {
        const auto& song=songs.at(id);
        const auto pos=table(6*song.tracks.size()+1,"A song descriptor");
        putFar(9+3*index++,pos);
        result.symbols.emplace_back("Music"+std::to_string(id),pos);
        for (const auto& [number,track]:song.tracks) {
            data.push_back(static_cast<Byte>(number)); data.push_back(static_cast<Byte>(track.device));
            trackPatches[{id,number}]=data.size(); data.resize(data.size()+3);
            data.push_back(static_cast<Byte>(std::clamp(song.timebase/4,1,255)));
        }
        data.push_back(0xFF);
    }
    for (const auto& [id,env]:envelopes) {
        envPositions[id]=table(env.bytes.size(),"An envelope");
        result.symbols.emplace_back("Envelope"+std::to_string(id),data.size());
        data.insert(data.end(),env.bytes.begin(),env.bytes.end());
    }
    const std::array<Byte,16> triangle={0x01,0x23,0x45,0x67,0x89,0xAB,0xCD,0xEF,0xFE,0xDC,0xBA,0x98,0x76,0x54,0x32,0x10};
    putFar(6,table(16*static_cast<std::size_t>(waveCount),"The wave table"));
    for (int i=0;i<waveCount;++i) {
        result.symbols.emplace_back("Wave"+std::to_string(i),data.size());
        const auto& wave=waves.contains(i)?waves.at(i):triangle;
        data.insert(data.end(),wave.begin(),wave.end());
    }
    // Final position of every code byte (and of the end) of a placed sequence.
    std::map<const Code*,std::vector<std::size_t>> placed;
    const auto place=[&](const Code& code) {
        auto& at=placed[&code];
        at.assign(code.bytes.size()+1,0);
        for (std::size_t i=0;i<code.bytes.size();) {
            const auto length=static_cast<std::size_t>(instructionLength(code.bytes[i]));
            if (i+length>code.bytes.size()) throw std::runtime_error("Internal bytecode length error.");
            const auto used=data.size()%musicBankSize;
            if (i==0) table(length,"An instruction");
            else if (used+length>musicBankSize-1) { // keep the last byte for CMD_BANK
                data.push_back(0xFD);
                data.resize(data.size()+musicBankSize-1-used,0xFF);
            }
            for (std::size_t k=0;k<length;++k) at[i+k]=data.size()+k;
            data.insert(data.end(),code.bytes.begin()+static_cast<std::ptrdiff_t>(i),code.bytes.begin()+static_cast<std::ptrdiff_t>(i+length));
            i+=length;
        }
        at.back()=data.size();
        if (bankOf(data.size()-1)>=maxMusicBanks)
            throw std::runtime_error("Music data exceeds "+std::to_string(maxMusicBanks)+" ROM banks ("+
                                     std::to_string(maxMusicBanks*musicBankSize/1024)+" KiB).");
        return at.front();
    };
    for (const auto& [id,played]:subPlayed) {
        subPositions[id]=place(subCodes.at(played));
        result.symbols.emplace_back("Sub"+std::to_string(id),subPositions[id]);
    }
    for (const auto& [key,code]:tracks) {
        const auto pos=place(code); trackPositions[key]=pos; starts.push_back(pos);
        if (!entries.contains(key)) putFar(trackPatches.at(key),pos);
        result.symbols.emplace_back("Music"+std::to_string(key.first)+"_Track"+std::to_string(key.second),pos);
    }
    for (const auto& [key,code]:entries) {
        const auto pos=place(code); starts.push_back(pos);
        putFar(trackPatches.at(key),pos);
        result.symbols.emplace_back("Music"+std::to_string(key.first)+"_Track"+std::to_string(key.second)+"_Start",pos);
    }
    auto relocate=[&](const Code& code,const Code* original=nullptr) {
        const auto& at=placed.at(&code);
        for (const auto& ref:code.refs) {
            std::size_t value=0;
            if (ref.kind==RefKind::Envelope) value=envPositions.at(ref.id);
            else if (ref.kind==RefKind::Sub) value=subPositions.at(ref.id);
            else if (ref.kind==RefKind::Local) value=at.at(static_cast<std::size_t>(ref.id));
            else if (ref.kind==RefKind::Original) value=placed.at(original).at(static_cast<std::size_t>(ref.id));
            else {
                const auto found=std::find(result.musicNumbers.begin(),result.musicNumbers.end(),ref.id);
                if (found==result.musicNumbers.end()) ref.location.error("Undefined Music"+std::to_string(ref.id)+".");
                data[at.at(ref.pos)]=static_cast<Byte>(found-result.musicNumbers.begin()); continue;
            }
            putFar(at.at(ref.pos),value);
        }
    };
    for (const auto& [id,played]:subPlayed) relocate(subCodes.at(played));
    for (const auto& [key,code]:tracks) relocate(code);
    for (const auto& [key,code]:entries) relocate(code,&tracks.at(key));
    validateRuns(starts);
}

// Execute bytecode control flow without audio, including the shared loop stack.
// This catches zero-time infinite loops and command runs which the driver rejects.
void Reader::validateRuns(const std::vector<std::size_t>& starts) {
    const auto& data=result.data;
    struct Frame { int count; std::size_t body,exit; bool hadEvent=false; };
    auto farAt=[&](std::size_t p) -> std::size_t {
        if (p+2>=data.size()) throw std::runtime_error("Internal bytecode pointer error.");
        return data[p+2]*musicBankSize+(data[p]+256*data[p+1]-0x4000);
    };
    for (const auto start:starts) {
        std::size_t pc=start,forever=0;
        std::vector<Frame> stack;
        std::set<std::vector<std::size_t>> seen;
        int commands=0;
        bool complete=false;
        for (int steps=0;steps<1000000;++steps) {
            if (pc>=data.size()) throw std::runtime_error("Internal bytecode end error.");
            const int cmd=data[pc++];
            if (cmd==0xFD) { pc=((pc-1)/musicBankSize+1)*musicBankSize; continue; } // not a command
            if (++commands>63) throw std::runtime_error("A sequence executes more than 63 commands without a note/rest; simplify command-only loops or macros.");
            if (cmd<0x6C || (cmd>=0x80 && cmd<0xEC) || cmd==0x6C || cmd==0xEC) {
                if (cmd>=0x80) ++pc;
                commands=0;
                for (auto& f:stack) f.hadEvent=true;
                std::vector<std::size_t> key={pc,forever};
                for (const auto& f:stack) { key.push_back(f.count); key.push_back(f.body); key.push_back(f.exit); }
                if (!seen.insert(std::move(key)).second) { complete=true; break; }
            } else if (cmd==0x6D) {
                const int count=data.at(pc++); const auto exit=farAt(pc); pc+=3;
                stack.push_back({count,pc,exit});
            } else if (cmd==0x6E) {
                if (stack.empty()) throw std::runtime_error("Internal bytecode stack error.");
                auto& f=stack.back();
                if (f.count==0) { pc=f.body; stack.pop_back(); }
                else if (f.count>3 && f.hadEvent) { f.count=2; pc=f.body; }
                else if (--f.count==0) stack.pop_back();
                else pc=f.body;
            } else if (cmd==0x6F) {
                if (!stack.empty() && stack.back().count==1) { pc=stack.back().exit; stack.pop_back(); }
            } else if (cmd==0xF8) {
                const auto target=farAt(pc); stack.push_back({0,pc+3,0}); pc=target;
            } else if (cmd==0xED) forever=pc;
            else if (cmd==0x7F) { if (!forever) { complete=true; break; } pc=forever; }
            else if (cmd==0x76) { complete=true; break; } // Song request ends this invocation.
            else pc+=static_cast<std::size_t>(instructionLength(static_cast<Byte>(cmd))-1);
        }
        if (!complete) throw std::runtime_error("Control-flow validation exceeds 1,000,000 steps; simplify repeated calls.");
    }
}
} // namespace
MusicImage readMML(const std::filesystem::path& path,const StartOption& start) { return Reader().read(path,start); }
} // namespace gb
