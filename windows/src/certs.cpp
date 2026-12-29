#include "certs.h"
#include "resources.h"
#include <wincrypt.h>

#pragma comment(lib, "crypt32.lib")

namespace certs
{
    static constexpr const wchar_t* kStores[] = { L"TrustedPeople", L"Root", L"TrustedPublisher" };

    static void Replace(const wchar_t* storeName, std::string_view cert)
    {
        auto fail = [&](DWORD err) { throw Error(std::wstring(storeName) + L": " + WinError(err)); };
        HCERTSTORE store = CertOpenStore(CERT_STORE_PROV_SYSTEM_W, 0, 0, CERT_SYSTEM_STORE_LOCAL_MACHINE, storeName);
        if (!store) fail(GetLastError());
        for (PCCERT_CONTEXT c = nullptr; (c = CertEnumCertificatesInStore(store, c)) != nullptr;)
        {
            wchar_t name[256] = {};
            CertNameToStrW(X509_ASN_ENCODING, &c->pCertInfo->Subject, CERT_X500_NAME_STR, name, ARRAYSIZE(name));
            if (IEquals(name, L"CN=APart")) CertDeleteCertificateFromStore(CertDuplicateCertificateContext(c));
        }
        BOOL ok = cert.empty() || CertAddEncodedCertificateToStore(store, X509_ASN_ENCODING, (const BYTE*)cert.data(), (DWORD)cert.size(),
                                                                   CERT_STORE_ADD_REPLACE_EXISTING, nullptr);
        DWORD err = GetLastError();
        CertCloseStore(store, 0);
        if (!ok) fail(err);
    }

    void Install()
    {
        auto cert = Resource(RES_CERT);
        if (!cert.empty()) for (auto* s : kStores) Replace(s, cert);
    }

    void Remove()
    {
        for (auto* s : kStores)
            try { Replace(s, {}); }
            catch (const Error& e) { Log(L"certificate: %s", e.text.c_str()); }
    }
}
