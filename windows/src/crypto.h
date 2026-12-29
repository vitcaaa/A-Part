#pragma once
#include "common.h"
#include <bcrypt.h>
#include <array>
#include <cstring>

namespace crypto
{
    void Random(void* p, size_t n);
    using Key = std::array<uint8_t, 32>;
    Key HmacSha256(const void* key, size_t keyLen, const void* data, size_t len);
    Key Hkdf(std::string_view ikm, const Bytes& salt, std::string_view info);
    std::string StretchCode(const std::string& code);
    std::wstring Sha256Hex(const void* data, size_t len);
    bool FixedTimeEquals(std::string_view a, std::string_view b);

    class AesGcm
    {
        BCRYPT_KEY_HANDLE key_ = nullptr;
    public:
        explicit AesGcm(const Key& k);
        ~AesGcm();
        AesGcm(const AesGcm&) = delete;
        AesGcm& operator=(const AesGcm&) = delete;
        void Seal(uint64_t counter, uint8_t* data, size_t len, uint8_t* tag);
        bool Open(uint64_t counter, uint8_t* data, size_t len, const uint8_t* tag);
    };
}

struct ClosedError : std::exception { const char* what() const noexcept override { return "connection closed"; } };
struct CryptoError : std::exception { const char* what() const noexcept override { return "bad frame"; } };

class SecureChannel
{
public:
    enum class Handshake { Ok, Gone, Garbage, Outdated };

    static Handshake Accept(SOCKET s, const std::string& code, std::unique_ptr<SecureChannel>& out);

    SecureChannel(SOCKET s, const crypto::Key& send, const crypto::Key& recv) : s_(s), enc_(send), dec_(recv) {}

    void Send(const void* data, size_t len);
    void Send(const Bytes& b) { Send(b.data(), b.size()); }
    void Send(uint8_t type, std::string_view body);

    bool Receive(Bytes& out);

private:
    SOCKET s_;
    crypto::AesGcm enc_, dec_;
    uint64_t sendCtr_ = 0, recvCtr_ = 0;
    std::mutex sendLock_;
    Bytes frame_;
};

namespace msg
{
    enum : uint8_t
    {
        Info = 0x01, Frame = 0x02, Cursor = 0x03, Pong = 0x04, Notice = 0x05, Bye = 0x06,
        FileBegin = 0x07, FileChunk = 0x08, FileEnd = 0x09, UploadResult = 0x0A, Video = 0x0B, VideoEx = 0x0C, Status = 0x0D,
        Hello = 0x10, Settings = 0x11, Ack = 0x12, Refresh = 0x13, FileCancel = 0x14,
        UploadBegin = 0x15, UploadChunk = 0x16, UploadEnd = 0x17, StatusQuery = 0x18,
        MouseAbs = 0x20, MouseRel = 0x21, MouseButton = 0x22, Wheel = 0x23,
        Key = 0x30, Text = 0x31, Sas = 0x32,
        Power = 0x40, Ping = 0x50,
    };
}

struct Writer
{
    Bytes b;
    explicit Writer(uint8_t type, size_t reserve = 32) { b.reserve(reserve); b.push_back(type); }
    Writer& U8(uint8_t v) { b.push_back(v); return *this; }
    Writer& U16(uint16_t v) { return U8((uint8_t)(v >> 8)).U8((uint8_t)v); }
    Writer& U32(uint32_t v) { return U16((uint16_t)(v >> 16)).U16((uint16_t)v); }
    Writer& U64(uint64_t v) { return U32((uint32_t)(v >> 32)).U32((uint32_t)v); }
    Writer& Raw(const void* p, size_t n) { auto* c = (const uint8_t*)p; b.insert(b.end(), c, c + n); return *this; }
    Writer& Str(std::string_view s) { return Raw(s.data(), s.size()); }
};

struct ByteReader
{
    const uint8_t* p;
    const uint8_t* e;
    ByteReader(const Bytes& b, size_t at) : p(b.data() + std::min(at, b.size())), e(b.data() + b.size()) {}
    size_t Left() const { return e - p; }
    const uint8_t* Take(size_t n) { if (Left() < n) throw CryptoError(); auto* r = p; p += n; return r; }
    uint8_t U8() { return *Take(1); }
    uint16_t U16() { auto* b = Take(2); return (uint16_t)(b[0] << 8 | b[1]); }
    uint32_t U32() { auto* b = Take(4); return (uint32_t)b[0] << 24 | b[1] << 16 | b[2] << 8 | b[3]; }
    uint64_t U64() { uint64_t hi = U32(); return hi << 32 | U32(); }
    float F32() { uint32_t v = U32(); float f; memcpy(&f, &v, 4); return f; }
    std::string Rest() { std::string s((const char*)p, Left()); p = e; return s; }
};
