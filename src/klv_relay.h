// Puts KLV metadata (MISB ST 0601) into ffmpeg's live MPEG-TS. ffmpeg can't
// do it itself: a data input on its command line is muxed as unmarked private
// data, which players don't read. So ffmpeg sends to a port on this PC, and
// the relay adds a 'KLVA' stream to the program map, slips each packet in once
// beside the pictures (asynchronous KLV: no time stamp of the stream's on the
// wire; see Injector) and sends it all on.
// No Lua and no DCS here, so it builds and is tested on its own.
#pragma once
#include <cstddef>
#include <cstdint>
#include <string>
#include <vector>

namespace klv {

constexpr uint16_t KLV_PID = 0x01F0;

class Injector {
public:
    // stamp: give each packet the picture's PTS. Only for a second ffmpeg: with
    // -c copy it holds the video back without one, and takes it off again.
    explicit Injector(bool stamp = false) : stamp_(stamp) {}
    // The packet to send once, at the next picture; empty: none.
    void set(const std::string& packet) { klv_ = packet; }
    // One datagram of whole 188-byte TS packets -> the same with the metadata
    // added. Anything that is not whole TS packets comes back unchanged.
    std::vector<uint8_t> process(const uint8_t* data, size_t n);

private:
    void readPat(const uint8_t* p);
    bool rewritePmt(const uint8_t* p, std::vector<uint8_t>& out);
    void addKlv(const uint8_t* pts, std::vector<uint8_t>& out);
    bool stamp_ = false;
    std::string klv_;
    int pmtPid_ = -1, videoPid_ = -1;
    bool announced_ = false;     // a program map with the KLV stream has gone out
    uint8_t cc_ = 0;
};

// A thread that receives on 127.0.0.1 and forwards through an Injector.
struct Relay;
// -> the relay and the local port ffmpeg must send to; nullptr and `err` on failure.
// iface: the local address to send multicast from ('' = the default route).
// port 0: a free port on 127.0.0.1 is chosen and put in `port` (for a second
// ffmpeg on this PC that takes the stream on, e.g. to an SRT server).
Relay* open(const std::string& host, int& port, int ttl, const std::string& iface, int& localPort, std::string& err);
void set(Relay* r, const std::string& packet);
void close(Relay* r);   // joins the thread and frees r

}  // namespace klv
