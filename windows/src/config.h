#pragma once
#include "common.h"

struct Config
{
    std::string code;
    int port = kDefaultPort;
    bool lockAllowed = true;

    static Config Load();
    bool Save() const;
    bool HasCode() const { return Normalize(code).size() >= kMinCode; }

    static constexpr size_t kMinCode = 10;
    static std::string NewCode();
    static std::string Normalize(std::string_view code);
    static void LockDownDataDir();
};
