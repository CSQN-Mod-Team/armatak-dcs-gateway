// Offline harness: calls DCS's other SADL packers in wRadio.dll (packLandTrack,
// packSurfaceTrack, packAirTrack, packMiniSPI, packGroundPPLI, packAirPPLI)
// with marker values, to learn the J3.x / J12.6 / K05.01 / J2.2 text layouts.
// usage: pack_tracks_harness.exe  (expects DCS in D:/DCS World)
#include <windows.h>
#include <cstdio>
#include "edstr.h"
using S = const EdStr&;
using LandFn = int(*)(S,S,int,int,int,double,double,double,double,double,EdStr&);
using MiniSPIFn = int(*)(S,int,int,int,int,double,double,double,EdStr&);
using GPPLIFn = int(*)(S,int,double,double,double,double,double,EdStr&);
using APPLIFn = int(*)(S,int,double,double,double,double,double,S,EdStr&);
using LatFn = void(*)(double, EdStr&);
static void dump(const char* l, const EdStr& s){ printf("%s: %s\n", l, s.c_str()); }
int main(){
  const char* bin="D:/DCS World/bin"; SetDllDirectoryA(bin);
  HMODULE h=LoadLibraryExA("D:/DCS World/bin/wRadio.dll",nullptr,LOAD_WITH_ALTERED_SEARCH_PATH);
  if(!h){printf("load fail %lu\n",GetLastError());return 1;}
  auto land=(LandFn)GetProcAddress(h,"?packLandTrack@SADL_msgsPacker@@SAHAEBV?$basic_string@D@ed@@0HHHNNNNNAEAV23@@Z");
  auto surf=(LandFn)GetProcAddress(h,"?packSurfaceTrack@SADL_msgsPacker@@SAHAEBV?$basic_string@D@ed@@0HHHNNNNNAEAV23@@Z");
  auto air=(LandFn)GetProcAddress(h,"?packAirTrack@SADL_msgsPacker@@SAHAEBV?$basic_string@D@ed@@0HHHNNNNNAEAV23@@Z");
  auto spi=(MiniSPIFn)GetProcAddress(h,"?packMiniSPI@SADL_msgsPacker@@SAHAEBV?$basic_string@D@ed@@HHHHNNNAEAV23@@Z");
  auto gp=(GPPLIFn)GetProcAddress(h,"?packGroundPPLI@SADL_msgsPacker@@SAHAEBV?$basic_string@D@ed@@HNNNNNAEAV23@@Z");
  auto ap=(APPLIFn)GetProcAddress(h,"?packAirPPLI@SADL_msgsPacker@@SAHAEBV?$basic_string@D@ed@@HNNNNN0AEAV23@@Z");
  EdStr a("SA"),b("SB"),o1,o2,o3,o4,o5,o6;
  printf("land rc=%d\n", land(a,b,11,22,33,33.5,36.25,1111,2222,3333,o1)); dump("J3.5?",o1);
  printf("surf rc=%d\n", surf(a,b,11,22,33,33.5,36.25,1111,2222,3333,o2)); dump("surf",o2);
  printf("air rc=%d\n", air(a,b,11,22,33,33.5,36.25,1111,2222,3333,o3)); dump("air",o3);
  printf("spi rc=%d\n", spi(a,11,22,33,44,33.5,36.25,1111,o4)); dump("spi",o4);
  printf("gppli rc=%d\n", gp(a,11,33.5,36.25,1111,2222,3333,o5)); dump("gppli",o5);
  printf("appli rc=%d\n", ap(a,11,33.5,36.25,1111,2222,3333,b,o6)); dump("appli",o6);
  // vary ints for land track
  for(int i=0;i<3;i++) for(int v: {0,1,2,5,7,100}){ int x[3]={0,0,0}; x[i]=v; EdStr o; land(a,b,x[0],x[1],x[2],-33.5,-36.25,0,0,0,o); printf("land int%d=%d: %s\n",i,v,o.c_str()); }
  return 0;
}

