#include "crypto.h"

#pragma comment(lib, "bcrypt.lib")
#pragma comment(lib, "ws2_32.lib")

#define NT_OK(s) ((s) >= 0)

namespace crypto
{
    void Random(void* p, size_t n)
    {
        if (!NT_OK(BCryptGenRandom(nullptr, (PUCHAR)p, (ULONG)n, BCRYPT_USE_SYSTEM_PREFERRED_RNG)))
            throw Error(L"BCryptGenRandom");
    }

    Key HmacSha256(const void* key, size_t keyLen, const void* data, size_t len)
    {
        Key out;
        if (!NT_OK(BCryptHash(BCRYPT_HMAC_SHA256_ALG_HANDLE, (PUCHAR)key, (ULONG)keyLen, (PUCHAR)data, (ULONG)len, out.data(), (ULONG)out.size())))
            throw Error(L"BCryptHash");
        return out;
    }

    Key Hkdf(std::string_view ikm, const Bytes& salt, std::string_view info)
    {
        Key prk = HmacSha256(salt.data(), salt.size(), ikm.data(), ikm.size());
        std::string t(info);
        t += '\x01';
        return HmacSha256(prk.data(), prk.size(), t.data(), t.size());
    }

    std::string StretchCode(const std::string& code)
    {
        static std::mutex lock;
        static std::string last, result;
        std::lock_guard g(lock);
        if (code != last || result.empty())
        {
            static const char salt[] = "apart-v2";
            std::string out(32, '\0');
            if (!NT_OK(BCryptDeriveKeyPBKDF2(BCRYPT_HMAC_SHA256_ALG_HANDLE, (PUCHAR)code.data(), (ULONG)code.size(),
                                             (PUCHAR)salt, sizeof(salt) - 1, 600'000, (PUCHAR)out.data(), (ULONG)out.size(), 0)))
                throw Error(L"BCryptDeriveKeyPBKDF2");
            last = code;
            result = out;
        }
        return result;
    }

    std::wstring Sha256Hex(const void* data, size_t len)
    {
        uint8_t h[32];
        if (!NT_OK(BCryptHash(BCRYPT_SHA256_ALG_HANDLE, nullptr, 0, (PUCHAR)data, (ULONG)len, h, sizeof(h)))) return {};
        std::wstring r;
        for (uint8_t b : h) { wchar_t x[3]; swprintf_s(x, L"%02X", b); r += x; }
        return r;
    }

    bool FixedTimeEquals(std::string_view a, std::string_view b)
    {
        if (a.size() != b.size()) return false;
        volatile uint8_t d = 0;
        for (size_t i = 0; i < a.size(); i++) d = d | (uint8_t)(a[i] ^ b[i]);
        return d == 0;
    }

    AesGcm::AesGcm(const Key& k)
    {
        if (!NT_OK(BCryptGenerateSymmetricKey(BCRYPT_AES_GCM_ALG_HANDLE, &key_, nullptr, 0, (PUCHAR)k.data(), (ULONG)k.size(), 0)))
            throw Error(L"BCryptGenerateSymmetricKey");
    }

    AesGcm::~AesGcm() { if (key_) BCryptDestroyKey(key_); }

    static void Init(BCRYPT_AUTHENTICATED_CIPHER_MODE_INFO& info, uint8_t (&nonce)[12], uint64_t ctr, const uint8_t* tag)
    {
        memset(nonce, 0, sizeof(nonce));
        for (int i = 0; i < 8; i++) nonce[4 + i] = (uint8_t)(ctr >> (56 - 8 * i));
        BCRYPT_INIT_AUTH_MODE_INFO(info);
        info.pbNonce = nonce;
        info.cbNonce = sizeof(nonce);
        info.pbTag = (PUCHAR)tag;
        info.cbTag = 16;
    }

    void AesGcm::Seal(uint64_t ctr, uint8_t* data, size_t len, uint8_t* tag)
    {
        BCRYPT_AUTHENTICATED_CIPHER_MODE_INFO info;
        uint8_t nonce[12];
        Init(info, nonce, ctr, tag);
        ULONG n = 0;
        if (!NT_OK(BCryptEncrypt(key_, data, (ULONG)len, &info, nullptr, 0, data, (ULONG)len, &n, 0))) throw Error(L"BCryptEncrypt");
    }

    bool AesGcm::Open(uint64_t ctr, uint8_t* data, size_t len, const uint8_t* tag)
    {
        BCRYPT_AUTHENTICATED_CIPHER_MODE_INFO info;
        uint8_t nonce[12];
        Init(info, nonce, ctr, tag);
        ULONG n = 0;
        return NT_OK(BCryptDecrypt(key_, data, (ULONG)len, &info, nullptr, 0, data, (ULONG)len, &n, 0));
    }
}

static constexpr uint32_t kMaxFrame = 32 * 1024 * 1024;

static void SendAll(SOCKET s, const uint8_t* p, size_t n)
{
    while (n > 0)
    {
        int w = send(s, (const char*)p, (int)std::min<size_t>(n, 1 << 20), 0);
        if (w <= 0) throw ClosedError();
        p += w;
        n -= w;
    }
}

static bool RecvAll(SOCKET s, uint8_t* p, size_t n)
{
    while (n > 0)
    {
        int r = recv(s, (char*)p, (int)std::min<size_t>(n, 1 << 20), 0);
        if (r <= 0) return false;
        p += r;
        n -= r;
    }
    return true;
}

static uint32_t Be32(const uint8_t* p) { return (uint32_t)p[0] << 24 | p[1] << 16 | p[2] << 8 | p[3]; }
static void PutBe32(uint8_t* p, uint32_t v) { p[0] = (uint8_t)(v >> 24); p[1] = (uint8_t)(v >> 16); p[2] = (uint8_t)(v >> 8); p[3] = (uint8_t)v; }

SecureChannel::Handshake SecureChannel::Accept(SOCKET s, const std::string& code, std::unique_ptr<SecureChannel>& out)
{
    const uint8_t version = code.size() < 16 ? 2 : 1;
    const uint8_t magic[5] = { 'A', 'P', 'R', 'T', version };
    uint8_t in[4 + 37], reply[4 + 37];
    if (!RecvAll(s, in, 4)) return Handshake::Gone;
    if (Be32(in) != 37) return Handshake::Garbage;
    if (!RecvAll(s, in + 4, 37)) return Handshake::Gone;
    if (memcmp(in + 4, magic, 4) != 0) return Handshake::Garbage;
    if (in[8] != version) return in[8] == 1 || in[8] == 2 ? Handshake::Outdated : Handshake::Garbage;

    PutBe32(reply, 37);
    memcpy(reply + 4, magic, 5);
    crypto::Random(reply + 9, 32);
    SendAll(s, reply, sizeof(reply));

    Bytes salt(in + 9, in + 41);
    salt.insert(salt.end(), reply + 9, reply + 41);
    const std::string ikm = version == 2 ? crypto::StretchCode(code) : code;
    const std::string label = version == 2 ? "apart-v2 " : "apart-v1 ";
    out = std::make_unique<SecureChannel>(s, crypto::Hkdf(ikm, salt, label + "s2c"), crypto::Hkdf(ikm, salt, label + "c2s"));
    return Handshake::Ok;
}

void SecureChannel::Send(const void* data, size_t len)
{
    std::lock_guard g(sendLock_);
    frame_.resize(4 + len + 16);
    PutBe32(frame_.data(), (uint32_t)(len + 16));
    memcpy(frame_.data() + 4, data, len);
    enc_.Seal(sendCtr_++, frame_.data() + 4, len, frame_.data() + 4 + len);
    SendAll(s_, frame_.data(), frame_.size());
}

void SecureChannel::Send(uint8_t type, std::string_view body)
{
    Bytes b;
    b.reserve(1 + body.size());
    b.push_back(type);
    b.insert(b.end(), body.begin(), body.end());
    Send(b);
}

bool SecureChannel::Receive(Bytes& out)
{
    uint8_t hdr[4];
    if (!RecvAll(s_, hdr, 4)) return false;
    uint32_t len = Be32(hdr);
    if (len > kMaxFrame || len < 16) throw CryptoError();
    out.resize(len);
    if (!RecvAll(s_, out.data(), len)) return false;
    size_t plain = len - 16;
    uint8_t tag[16];
    memcpy(tag, out.data() + plain, 16);
    if (!dec_.Open(recvCtr_++, out.data(), plain, tag)) throw CryptoError();
    out.resize(plain);
    return true;
}
