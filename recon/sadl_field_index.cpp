// Prints, for each SADL message wRadio.dll can parse, the column of every
// field id (SADL_msgsParser::<msg>::getIdx). See docs/DCS-SADL-FIELDS.md.
// usage: sadl_field_index.exe  (expects DCS in D:/DCS World)
#include <windows.h>
#include <cstdio>
using IdxFn = int(*)(int);
int main(){
  SetDllDirectoryA("D:/DCS World/bin");
  HMODULE h=LoadLibraryExA("D:/DCS World/bin/wRadio.dll",nullptr,LOAD_WITH_ALTERED_SEARCH_PATH);
  const char* names[]={"J12_0","J12_6","J3_5","J3_3","J3_2","J2_2","K05_01","K05_19","J28_2","J13_2","J2_0","J2_5"};
  for(auto n: names){
    char sym[128]; sprintf(sym,"?getIdx@%s@SADL_msgsParser@@SAHH@Z",n);
    char sym2[128]; sprintf(sym2,"?getLastIdx@%s@SADL_msgsParser@@SAHXZ",n);
    auto f=(IdxFn)GetProcAddress(h,sym); auto g=(int(*)())GetProcAddress(h,sym2);
    if(!f){printf("%s: no getIdx\n",n);continue;}
    printf("%s last=%d:",n,g?g():-1);
    for(int e=0;e<0x80;e++){ int c=f(e); if(c>=0) printf(" %02X->%d",e,c);} printf("\n");
  }
}
