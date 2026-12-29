#pragma once
#include "common.h"
#include <objidl.h>
#include <algorithm>
namespace Gdiplus { using std::min; using std::max; }
#include <gdiplus.h>

void EnsureGdiplus();
bool EncoderClsid(const wchar_t* mime, CLSID& out);
