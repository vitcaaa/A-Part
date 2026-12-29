#pragma once
#include <string>
#include <string_view>
#include <utility>
#include <vector>

struct Json
{
    enum Type { Null, Bool, Number, String, Array, Object } type = Null;
    bool boolean = false;
    double number = 0;
    std::string string;
    std::vector<Json> items;
    std::vector<std::pair<std::string, Json>> fields;

    static bool Parse(std::string_view text, Json& out);

    const Json* Get(std::string_view name) const;
    std::string Str(std::string_view name, std::string def = {}) const;
    double Num(std::string_view name, double def = 0) const;
    bool Flag(std::string_view name, bool def = false) const;
};

std::string JsonStr(std::string_view s);
std::string JsonStr(std::wstring_view s);
