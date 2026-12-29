#include "json.h"
#include "common.h"
#include <charconv>

namespace
{
    struct Parser
    {
        const char* p;
        const char* e;

        void Ws() { while (p < e && (*p == ' ' || *p == '\t' || *p == '\n' || *p == '\r')) p++; }
        bool Lit(std::string_view s)
        {
            if ((size_t)(e - p) < s.size() || std::string_view(p, s.size()) != s) return false;
            p += s.size();
            return true;
        }

        static void Append(std::string& s, uint32_t c)
        {
            if (c < 0x80) s += (char)c;
            else if (c < 0x800) { s += (char)(0xC0 | c >> 6); s += (char)(0x80 | (c & 63)); }
            else if (c < 0x10000) { s += (char)(0xE0 | c >> 12); s += (char)(0x80 | (c >> 6 & 63)); s += (char)(0x80 | (c & 63)); }
            else { s += (char)(0xF0 | c >> 18); s += (char)(0x80 | (c >> 12 & 63)); s += (char)(0x80 | (c >> 6 & 63)); s += (char)(0x80 | (c & 63)); }
        }

        bool Hex4(uint32_t& v)
        {
            if (e - p < 4) return false;
            auto r = std::from_chars(p, p + 4, v, 16);
            if (r.ptr != p + 4) return false;
            p += 4;
            return true;
        }

        bool Str(std::string& out)
        {
            if (p >= e || *p != '"') return false;
            p++;
            while (p < e && *p != '"')
            {
                if (*p != '\\') { out += *p++; continue; }
                if (++p >= e) return false;
                char c = *p++;
                switch (c)
                {
                case 'n': out += '\n'; break;
                case 't': out += '\t'; break;
                case 'r': out += '\r'; break;
                case 'b': out += '\b'; break;
                case 'f': out += '\f'; break;
                case 'u':
                {
                    uint32_t u;
                    if (!Hex4(u)) return false;
                    if (u >= 0xD800 && u < 0xDC00 && e - p >= 6 && p[0] == '\\' && p[1] == 'u')
                    {
                        p += 2;
                        uint32_t lo;
                        if (!Hex4(lo)) return false;
                        u = 0x10000 + ((u - 0xD800) << 10) + (lo - 0xDC00);
                    }
                    Append(out, u);
                    break;
                }
                default: out += c;
                }
            }
            if (p >= e) return false;
            p++;
            return true;
        }

        bool Value(Json& v, int depth)
        {
            if (depth > 32) return false;
            Ws();
            if (p >= e) return false;
            switch (*p)
            {
            case '{':
                v.type = Json::Object;
                p++;
                Ws();
                if (p < e && *p == '}') { p++; return true; }
                for (;;)
                {
                    Ws();
                    std::pair<std::string, Json> f;
                    if (!Str(f.first)) return false;
                    Ws();
                    if (p >= e || *p++ != ':') return false;
                    if (!Value(f.second, depth + 1)) return false;
                    v.fields.push_back(std::move(f));
                    Ws();
                    if (p >= e) return false;
                    if (*p == ',') { p++; continue; }
                    return *p++ == '}';
                }
            case '[':
                v.type = Json::Array;
                p++;
                Ws();
                if (p < e && *p == ']') { p++; return true; }
                for (;;)
                {
                    Json item;
                    if (!Value(item, depth + 1)) return false;
                    v.items.push_back(std::move(item));
                    Ws();
                    if (p >= e) return false;
                    if (*p == ',') { p++; continue; }
                    return *p++ == ']';
                }
            case '"': v.type = Json::String; return Str(v.string);
            case 't': v.type = Json::Bool; v.boolean = true; return Lit("true");
            case 'f': v.type = Json::Bool; return Lit("false");
            case 'n': return Lit("null");
            default:
            {
                auto r = std::from_chars(p, e, v.number);
                if (r.ec != std::errc()) return false;
                v.type = Json::Number;
                p = r.ptr;
                return true;
            }
            }
        }
    };
}

bool Json::Parse(std::string_view text, Json& out)
{
    if (text.starts_with("\xEF\xBB\xBF")) text.remove_prefix(3);
    out = Json();
    Parser p{ text.data(), text.data() + text.size() };
    return p.Value(out, 0);
}

const Json* Json::Get(std::string_view name) const
{
    for (auto& f : fields) if (f.first == name) return &f.second;
    return nullptr;
}

std::string Json::Str(std::string_view name, std::string def) const
{
    auto* v = Get(name);
    return v && v->type == String ? v->string : def;
}

double Json::Num(std::string_view name, double def) const
{
    auto* v = Get(name);
    return v && v->type == Number ? v->number : def;
}

bool Json::Flag(std::string_view name, bool def) const
{
    auto* v = Get(name);
    return v && v->type == Bool ? v->boolean : def;
}

std::string JsonStr(std::string_view s)
{
    std::string r = "\"";
    for (unsigned char c : s)
    {
        if (c == '"' || c == '\\') { r += '\\'; r += (char)c; }
        else if (c < 0x20) { char b[8]; sprintf_s(b, "\\u%04x", c); r += b; }
        else r += (char)c;
    }
    return r + '"';
}

std::string JsonStr(std::wstring_view s) { return JsonStr(Utf8(s)); }
