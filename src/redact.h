// Takes stream passwords out of what ffmpeg prints, before it reaches a log file.
// ffmpeg quotes the whole address when a server does not answer. The same three
// forms as M.redact in lua\armatak_tgp_video.lua:
//   srt://...?streamid=publish:<path>:<user>:<password>
//   scheme://user:<password>@host
//   ?pass= / &passphrase= / &password= / &pwd= / &token= in any address
#pragma once
#include <cctype>
#include <string>

namespace redact {

inline bool ends_value(char c) {
    return c == '&' || c == '"' || std::isspace(static_cast<unsigned char>(c));
}

// Replaces s[from, to) with *** and returns the position after it.
inline size_t mask(std::string& s, size_t from, size_t to) {
    if (to <= from) return to;
    s.replace(from, to - from, "***");
    return from + 3;
}

inline std::string secrets(std::string s) {
    const std::string sid = "streamid=publish:";
    for (size_t at = s.find(sid); at != std::string::npos; at = s.find(sid, at)) {
        size_t i = at + sid.size();
        int colons = 0;                       // after the path, after the user
        while (i < s.size() && !ends_value(s[i]) && colons < 2)
            if (s[i++] == ':') ++colons;
        size_t end = i;
        while (end < s.size() && !ends_value(s[end])) ++end;
        at = colons == 2 ? mask(s, i, end) : end;
    }
    for (size_t at = s.find("://"); at != std::string::npos; at = s.find("://", at)) {
        const size_t from = at + 3;
        size_t end = from, colon = std::string::npos, atSign = std::string::npos;
        for (; end < s.size(); ++end) {
            const char c = s[end];
            if (c == '/' || c == '?' || c == '#' || c == '"' || std::isspace(static_cast<unsigned char>(c))) break;
            if (c == ':' && colon == std::string::npos) colon = end;
            if (c == '@') atSign = end;
        }
        at = from;
        if (atSign != std::string::npos && colon != std::string::npos && colon < atSign) mask(s, colon + 1, atSign);
    }
    for (size_t at = s.find_first_of("?&"); at != std::string::npos; at = s.find_first_of("?&", at)) {
        size_t i = ++at;
        std::string key;
        while (i < s.size() && std::isalpha(static_cast<unsigned char>(s[i])))
            key += static_cast<char>(std::tolower(static_cast<unsigned char>(s[i++])));
        if (i >= s.size() || s[i] != '=') continue;
        if (key != "pass" && key != "passphrase" && key != "password" && key != "pwd" && key != "token") continue;
        size_t end = ++i;
        while (end < s.size() && !ends_value(s[end])) ++end;
        at = mask(s, i, end);
    }
    return s;
}

}  // namespace redact
