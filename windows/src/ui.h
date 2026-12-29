#pragma once
#include "common.h"
#include "i18n.h"

namespace ui
{
    enum class Icon { App, Warning, Error };

    void Message(const std::wstring& title, const std::wstring& text, Icon icon = Icon::App);
    bool Ask(const std::wstring& title, const std::wstring& text, Icon icon = Icon::App);
    bool AskNumber(const std::wstring& title, const std::wstring& text, const std::wstring& note, const std::wstring& button, int& value, int min, int max);
    bool ChooseLanguage(Lang& current);
    void Progress(const std::wstring& title, const std::wstring& text, std::function<void()> work);

    HICON AppIcon(int size);
}
