#pragma once
#include "common.h"

class ScreenLock
{
public:
    explicit ScreenLock(std::function<std::string()> code);
    ~ScreenLock();

    std::function<void()> onUnlocked;
    std::function<void(std::function<std::wstring(int lang)>)> onFailed;

    void Set(bool on);
    bool Active() const;
    bool Shown() const;

    static int SelfTest(const std::wstring& outFile);

private:
    struct Impl;
    std::unique_ptr<Impl> d_;
};
