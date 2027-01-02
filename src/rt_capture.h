// In-game capture of a cockpit display picture (rt_capture.cpp). Prototype.
#pragma once
#include <cstdint>
#include <vector>

struct lua_State;

namespace rt {

// The size of the frames being copied now. false: none yet, or none lately.
bool frameSize(unsigned& w, unsigned& h);
// The newest frame (BGR0, w * h * 4 bytes). false: none, older than maxAgeMs,
// or not of that size.
bool latest(std::vector<uint8_t>& out, unsigned w, unsigned h, unsigned maxAgeMs);

}  // namespace rt

void rt_register(lua_State* L);   // rt_open, rt_status, rt_close, rt_probe, rt_watch
