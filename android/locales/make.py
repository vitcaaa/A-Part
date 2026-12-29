import json
import os
import re
from xml.sax.saxutils import escape

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
LANGS = ["en", "ru", "es", "pt"]


def load(platform):
    with open(os.path.join(HERE, "app.json"), encoding="utf-8") as f:
        raw = json.load(f)
    out = {}
    for key, texts in raw.items():
        assert len(texts) == len(LANGS), key
        holes = [sorted(set(re.findall(r"\{\d\}", t))) for t in texts]
        assert all(h == holes[0] for h in holes), f"{key}: подстановки не совпадают"
        name, _, only = key.partition("@")
        if only in ("", platform):
            out[name] = texts
    return out


def write(text, *path):
    path = os.path.join(ROOT, *path)
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w", encoding="utf-8", newline="\n") as f:
        f.write(text)


def holes(text, spec):
    return re.sub(r"\{(\d)\}", lambda m: f"%{int(m[1]) + 1}${spec}", text.replace("%", "%%") if "{0}" in text else text)


def ios():
    table = load("ios")
    for i, lang in enumerate(LANGS):
        lines = []
        for key, texts in table.items():
            t = holes(texts[i], "@").replace("\\", "\\\\").replace('"', '\\"').replace("\n", "\\n")
            lines.append(f'"{key}" = "{t}";')
        write("\n".join(lines) + "\n", "ios", "APart", "Resources", f"{lang}.lproj", "Localizable.strings")
        write(f'"NSLocalNetworkUsageDescription" = "{table["local_network"][i]}";\n', "ios", "APart", "Resources", f"{lang}.lproj", "InfoPlist.strings")
    camel = lambda k: re.sub(r"_(\w)", lambda m: m[1].upper(), k)
    body = "\n".join(f'    case {camel(k)} = "{k}"' for k in table)
    write(f"enum S: String {{\n{body}\n}}\n", "ios", "APart", "Sources", "Strings.swift")


def android():
    table = load("android")
    for i, lang in enumerate(LANGS):
        lines = ['<?xml version="1.0" encoding="utf-8"?>', "<resources>"]
        if i == 0:
            lines.append('    <string name="app_name" translatable="false">A/Part</string>')
        for key, texts in table.items():
            t = holes(texts[i], "s")
            t = escape(t).replace("\\", "\\\\").replace("'", "\\'").replace('"', '\\"').replace("\n", "\\n")
            lines.append(f'    <string name="{key}">{t}</string>')
        lines.append("</resources>")
        write("\n".join(lines) + "\n", "android", "app", "src", "main", "res", "values" if i == 0 else f"values-{lang}", "strings.xml")


if __name__ == "__main__":
    ios()
    android()
    print("ok")
