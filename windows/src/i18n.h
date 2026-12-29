#pragma once
#include <initializer_list>
#include <string>
#include <vector>

enum class Lang { En, Ru, Es, Pt };
inline constexpr int kLangCount = 4;

enum class S
{
#define X(id, en, ru, es, pt) id,
#include "strings.inc"
#undef X
    Count_
};

struct LangInfo { Lang lang; const char* code; const wchar_t* locale; const wchar_t* name; };
const std::vector<LangInfo>& Languages();
const LangInfo& Info(Lang l);

bool ParseLang(const std::string& code, Lang& out);

Lang UiLang();
void SetUiLang(Lang l);
void LoadUiLang();
bool UiLangSaved();
bool SaveUiLang(Lang l);

std::wstring T(S id, std::initializer_list<std::wstring> args = {});
std::wstring T(Lang l, S id, std::initializer_list<std::wstring> args = {});
