#pragma once
#include "common.h"

namespace modern_menu
{
    bool Enabled();
    std::wstring Install();
    void Uninstall();
}

namespace classic_menu
{
    void Set(bool on);
}
