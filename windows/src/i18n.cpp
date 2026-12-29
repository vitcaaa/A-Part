#include "common.h"
#include "i18n.h"

static const wchar_t* const kTable[][kLangCount] = {
#define X(id, en, ru, es, pt) { en, ru, es, pt },
#include "strings.inc"
#undef X
};

static constexpr wchar_t kKey[] = L"SOFTWARE\\APart";
static std::atomic<Lang> g_lang{ Lang::En };

const std::vector<LangInfo>& Languages()
{
    static const std::vector<LangInfo> list = {
        { Lang::En, "en", L"en-US", L"English" },
        { Lang::Es, "es", L"es-ES", L"Español" },
        { Lang::Pt, "pt", L"pt-BR", L"Português" },
        { Lang::Ru, "ru", L"ru-RU", L"Русский" },
    };
    return list;
}

const LangInfo& Info(Lang l)
{
    for (auto& i : Languages()) if (i.lang == l) return i;
    return Languages()[0];
}

bool ParseLang(const std::string& code, Lang& out)
{
    for (auto& i : Languages())
        if (code.size() >= 2 && _strnicmp(code.c_str(), i.code, 2) == 0 && (code.size() == 2 || code[2] == '-' || code[2] == '_'))
        {
            out = i.lang;
            return true;
        }
    return false;
}

Lang UiLang() { return g_lang; }
void SetUiLang(Lang l) { g_lang = l; }

bool UiLangSaved()
{
    Lang l;
    return ParseLang(Utf8(RegString(HKEY_LOCAL_MACHINE, kKey, L"Language")), l);
}

void LoadUiLang()
{
    Lang l;
    if (ParseLang(Utf8(RegString(HKEY_LOCAL_MACHINE, kKey, L"Language")), l)) { g_lang = l; return; }
    wchar_t name[LOCALE_NAME_MAX_LENGTH] = {};
    LCIDToLocaleName(MAKELCID(GetUserDefaultUILanguage(), SORT_DEFAULT), name, ARRAYSIZE(name), 0);
    g_lang = ParseLang(Utf8(name), l) ? l : Lang::En;
}

bool SaveUiLang(Lang l)
{
    g_lang = l;
    return RegSet(HKEY_LOCAL_MACHINE, kKey, L"Language", Wide(Info(l).code));
}

std::wstring T(Lang l, S id, std::initializer_list<std::wstring> args)
{
    std::wstring_view src = kTable[(int)id][(int)l];
    std::wstring out;
    out.reserve(src.size() + 32);
    for (size_t i = 0; i < src.size(); i++)
    {
        if (src[i] == L'{' && i + 2 < src.size() && src[i + 2] == L'}' && src[i + 1] >= L'0' && src[i + 1] <= L'9')
        {
            size_t n = src[i + 1] - L'0';
            if (n < args.size()) out += args.begin()[n];
            i += 2;
        }
        else out += src[i];
    }
    return out;
}

std::wstring T(S id, std::initializer_list<std::wstring> args) { return T(UiLang(), id, args); }
