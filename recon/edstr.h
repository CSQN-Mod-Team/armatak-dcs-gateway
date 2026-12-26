// Minimal binary-compatible stand-in for DCS's ed::basic_string<char>.
// Layout matches MSVC std::string (x64): 16-byte SSO buffer / heap pointer,
// size at +0x10, capacity at +0x18 (15 when using the SSO buffer).
// DCS allocates string storage with the shared UCRT malloc/free, so a module
// built with /MD can free strings that DCS code filled in.
#pragma once
#include <cstdlib>
#include <cstring>
#include <string>

struct EdStr {
    union { char buf[16]; char* ptr; };
    size_t size;
    size_t cap;

    EdStr() { buf[0] = 0; size = 0; cap = 15; }
    explicit EdStr(const char* s) : EdStr() { assign(s, strlen(s)); }
    explicit EdStr(const std::string& s) : EdStr() { assign(s.data(), s.size()); }
    EdStr(const EdStr&) = delete;
    EdStr& operator=(const EdStr&) = delete;
    ~EdStr() { release(); }

    const char* c_str() const { return cap > 15 ? ptr : buf; }
    std::string str() const { return std::string(c_str(), size); }

    void assign(const char* s, size_t n) {
        release();
        if (n <= 15) { memcpy(buf, s, n); buf[n] = 0; cap = 15; }
        else {
            char* p = static_cast<char*>(malloc(n + 1));
            memcpy(p, s, n); p[n] = 0; ptr = p; cap = n;
        }
        size = n;
    }
    void release() {
        if (cap > 15) free(ptr);
        buf[0] = 0; size = 0; cap = 15;
    }
};
static_assert(sizeof(EdStr) == 32, "EdStr must be 32 bytes");
