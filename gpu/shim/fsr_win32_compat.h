#pragma once
#ifdef _WIN32
#include <math.h>
#include <stddef.h>
#include <stdio.h>
#include <wchar.h>
#ifndef _countof
#define _countof(arr) (sizeof(arr) / sizeof((arr)[0]))
#endif
#if defined(__cplusplus)
#include <mutex>
#include <new>
#endif
#if defined(__MINGW32__) && !defined(swprintf_s)
#define swprintf_s(buf, cnt, fmt, ...) _snwprintf((buf), (cnt), (fmt), ##__VA_ARGS__)
#endif
#endif
