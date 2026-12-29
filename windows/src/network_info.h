#pragma once
#include "common.h"

struct Nic { std::wstring mac, name, ip; bool wired = true, up = false; };
std::vector<Nic> NetworkAdapters();
std::string NetworkAdaptersJson();
