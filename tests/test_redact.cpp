// src\redact.h: no stream password may reach ffmpeg's log.
//   out\test_redact.exe
#include <cstdio>
#include <string>
#include "../src/redact.h"

static int passed = 0, failed = 0;

static void check(const char* name, const std::string& in, const std::string& want) {
    const std::string got = redact::secrets(in);
    if (got == want) { ++passed; return; }
    ++failed;
    printf("FAIL %s\n  got  %s\n  want %s\n", name, got.c_str(), want.c_str());
}

int main() {
    // The lines ffmpeg 6 prints when an SRT server does not answer.
    check("srt, connection failed",
          "[srt @ 0x55] Connection to srt://h:8890?streamid=publish:p1:bob:S3cret&pkt_size=1316 failed: Input/output error\n",
          "[srt @ 0x55] Connection to srt://h:8890?streamid=publish:p1:bob:***&pkt_size=1316 failed: Input/output error\n");
    check("srt, end of line",
          "Error opening output file srt://h:8890?streamid=publish:p1:bob:S3cret.\r\nError opening output files\r\n",
          "Error opening output file srt://h:8890?streamid=publish:p1:bob:***\r\nError opening output files\r\n");
    check("a colon in the password", "srt://h?streamid=publish:p:u:a:b@c&x=1", "srt://h?streamid=publish:p:u:***&x=1");
    check("no password", "srt://h?streamid=publish:p1&pkt_size=1316", "srt://h?streamid=publish:p1&pkt_size=1316");
    check("login in the address", "rtsp://bob:S3cret@h:8554/p: refused", "rtsp://bob:***@h:8554/p: refused");
    check("@ in the password", "rtsp://bob:S3@cret@h/p", "rtsp://bob:***@h/p");
    check("a port is not a password", "srt://h:8890?streamid=publish:p1 a@b", "srt://h:8890?streamid=publish:p1 a@b");
    check("query password", "rtmp://h/p?user=bob&pass=S3cret: Connection refused",
          "rtmp://h/p?user=bob&pass=*** Connection refused");
    check("srt passphrase", "srt://h:1?passphrase=S3cretS3cret&latency=1", "srt://h:1?passphrase=***&latency=1");
    check("two on one line", "rtsp://a:x@h/p rtsp://b:y@h/q", "rtsp://a:***@h/p rtsp://b:***@h/q");
    check("already masked", "rtsp://a:***@h/p", "rtsp://a:***@h/p");
    check("ordinary text", "[h264_nvenc @ 0x1] a & b? key=value", "[h264_nvenc @ 0x1] a & b? key=value");
    check("nothing", "", "");
    printf("%d passed, %d failed\n", passed, failed);
    return failed ? 1 : 0;
}
