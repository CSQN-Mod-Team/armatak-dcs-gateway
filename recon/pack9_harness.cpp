// Offline harness: load DCS's wRadio.dll outside the game and call
// SADL_msgsPacker::pack9Liner / packMissionAssignment with marker values,
// to learn the parameter order and the J-message string format.
// usage: pack9_harness.exe "D:\DCS World\bin"
#include <windows.h>
#include <cstdio>
#include <string>
#include "edstr.h"

using Pack9Fn = int (*)(const EdStr&, const EdStr&, const EdStr&, double, double, double,
                        const EdStr&, double, double, const EdStr&, double, const EdStr&, EdStr&);
using PackMAFn = int (*)(const EdStr&, const EdStr&, double, double, double, double, double, int, EdStr&);

static void dump(const char* label, const EdStr& s) {
    printf("%s (len %zu):\n", label, s.size);
    const char* p = s.c_str();
    for (size_t i = 0; i < s.size; ++i) {
        unsigned char c = (unsigned char)p[i];
        if (c >= 32 && c < 127) putchar(c); else printf("<%02X>", c);
    }
    printf("\n\n");
}

int main(int argc, char** argv) {
    const char* bin = argc > 1 ? argv[1] : "D:\\DCS World\\bin";
    SetDllDirectoryA(bin);
    std::string path = std::string(bin) + "\\wRadio.dll";
    HMODULE h = LoadLibraryExA(path.c_str(), nullptr, LOAD_WITH_ALTERED_SEARCH_PATH);
    if (!h) { printf("LoadLibrary failed: %lu\n", GetLastError()); return 1; }
    printf("wRadio.dll loaded at %p\n", (void*)h);

    auto pack9 = (Pack9Fn)GetProcAddress(h,
        "?pack9Liner@SADL_msgsPacker@@SAHAEBV?$basic_string@D@ed@@00NNN0NN0N0AEAV23@@Z");
    auto packMA = (PackMAFn)GetProcAddress(h,
        "?packMissionAssignment@SADL_msgsPacker@@SAHAEBV?$basic_string@D@ed@@0NNNNNHAEAV23@@Z");
    printf("pack9Liner=%p packMissionAssignment=%p\n\n", (void*)pack9, (void*)packMA);
    if (!pack9) return 2;

    EdStr a("S_ARG1"), b("S_ARG2"), c("S_ARG3_IP"), g("S_ARG7_DESC"), j("S_ARG10_MARK"), l("S_ARG12_EGRESS");
    EdStr out;
    int rc = pack9(a, b, c, 111.0, 2.5, 333.0, g, 33.5, 36.25, j, 999.0, l, out);
    printf("pack9Liner rc=%d\n", rc);
    dump("pack9Liner out", out);

    if (packMA) {
        EdStr ma1("S_MA1"), ma2("S_MA2"), out2;
        rc = packMA(ma1, ma2, 33.5, 36.25, 444.0, 5.0, 6.0, 7, out2);
        printf("packMissionAssignment rc=%d\n", rc);
        dump("packMissionAssignment out", out2);
        double probes[][5] = {{33.5, 36.25, 1000.0, 0.0, 0.0}, {33.5, 36.25, 0.0, 1000.0, 0.0},
                              {33.5, 36.25, 0.0, 0.0, 1000.0}, {33.5, 36.25, 0.0, 0.0, 0.0}};
        for (auto& p : probes) {
            for (int k : {0, 1, 3}) {
                EdStr o;
                packMA(ma1, ma2, p[0], p[1], p[2], p[3], p[4], k, o);
                printf("MA(e=%g,f=%g,g=%g,int=%d): %s\n", p[2], p[3], p[4], k, o.c_str());
            }
        }
    }
    return 0;
}
