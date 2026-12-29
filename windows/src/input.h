#pragma once
#include "capture.h"
#include <condition_variable>
#include <deque>

class InputInjector
{
public:
    InputInjector();
    void Post(std::function<void()> action);

    void MoveBy(double dx, double dy, const MonitorInfo& clampTo);
    static void MoveTo(double x, double y);
    static void Button(int button, bool down);
    static void Wheel(int dy, int dx);
    static void Key(uint16_t vk, bool down);
    static void TypeText(const std::wstring& text);
    static void SecureAttention();

private:
    void Loop();
    std::mutex lock_;
    std::condition_variable cv_;
    std::deque<std::function<void()>> queue_;
    double fracX_ = 0, fracY_ = 0;
};
