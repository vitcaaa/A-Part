#include "network_info.h"
#include "json.h"
#include <iphlpapi.h>

#pragma comment(lib, "iphlpapi.lib")

std::vector<Nic> NetworkAdapters()
{
    static const wchar_t* skip[] = { L"virtual", L"hyper-v", L"vmware", L"virtualbox", L"tap-", L"tunnel", L"bluetooth", L"loopback",
                                     L"wireguard", L"tailscale", L"zerotier", L"wan miniport", L"vpn" };
    ULONG size = 64 * 1024;
    Bytes buf;
    ULONG rc;
    do
    {
        buf.resize(size);
        rc = GetAdaptersAddresses(AF_INET, GAA_FLAG_INCLUDE_GATEWAYS | GAA_FLAG_SKIP_ANYCAST | GAA_FLAG_SKIP_MULTICAST | GAA_FLAG_SKIP_DNS_SERVER,
                                  nullptr, (IP_ADAPTER_ADDRESSES*)buf.data(), &size);
    } while (rc == ERROR_BUFFER_OVERFLOW);
    struct Item { Nic nic; int rank; };
    std::vector<Item> list;
    if (rc != ERROR_SUCCESS) return {};
    for (auto* a = (IP_ADAPTER_ADDRESSES*)buf.data(); a; a = a->Next)
    {
        if ((a->IfType != IF_TYPE_ETHERNET_CSMACD && a->IfType != IF_TYPE_IEEE80211) || a->PhysicalAddressLength != 6) continue;
        std::wstring desc = Lower(std::wstring(a->Description) + L" " + a->FriendlyName);
        if (std::any_of(std::begin(skip), std::end(skip), [&](auto s) { return desc.find(s) != std::wstring::npos; })) continue;
        Item i;
        auto* m = a->PhysicalAddress;
        wchar_t mac[24];
        swprintf_s(mac, L"%02X:%02X:%02X:%02X:%02X:%02X", m[0], m[1], m[2], m[3], m[4], m[5]);
        i.nic.mac = mac;
        i.nic.name = a->Description;
        i.nic.wired = a->IfType != IF_TYPE_IEEE80211;
        i.nic.up = a->OperStatus == IfOperStatusUp;
        if (a->FirstUnicastAddress)
        {
            wchar_t ip[64];
            InetNtopW(AF_INET, &((sockaddr_in*)a->FirstUnicastAddress->Address.lpSockaddr)->sin_addr, ip, ARRAYSIZE(ip));
            i.nic.ip = ip;
        }
        i.rank = (a->FirstGatewayAddress && i.nic.up ? 4 : 0) + (i.nic.wired ? 2 : 0) + (i.nic.ip.empty() ? 0 : 1);
        list.push_back(std::move(i));
    }
    std::stable_sort(list.begin(), list.end(), [](const Item& a, const Item& b) { return a.rank > b.rank; });
    std::vector<Nic> out;
    for (auto& i : list)
        if (std::none_of(out.begin(), out.end(), [&](const Nic& n) { return n.mac == i.nic.mac; })) out.push_back(i.nic);
    return out;
}

std::string NetworkAdaptersJson()
{
    std::string s = "[";
    for (auto& n : NetworkAdapters())
    {
        if (s.size() > 1) s += ',';
        s += "{\"mac\":" + JsonStr(n.mac) + ",\"name\":" + JsonStr(n.name) + ",\"ip\":" + JsonStr(n.ip) +
             ",\"wired\":" + (n.wired ? "true" : "false") + ",\"up\":" + (n.up ? "true" : "false") + "}";
    }
    return s + "]";
}
