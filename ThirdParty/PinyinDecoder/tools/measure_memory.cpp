// macOS-only native-process measurement; does not measure the iOS extension.
#include <malloc/malloc.h>
#include <sys/resource.h>
#include <cstdio>
#include <cstring>
#include "../include/aict_pinyin.h"
int main(int argc,char**argv) {
 malloc_statistics_t before{}, after{}; malloc_zone_statistics(nullptr,&before);
 if(argc != 2)return 2;
 auto e=aict_py_open(argv[1]); if(!e)return 1;
 for(int i=0;i<100;i++) { aict_py_reset(e);const char *spelling="mingtianwanshangbadianwomenjianmianba";aict_py_search(e,spelling,strlen(spelling));uint16_t b[128];aict_py_candidate(e,0,b,128);aict_py_choose(e,0);}
 malloc_zone_statistics(nullptr,&after);struct rusage usage{};getrusage(RUSAGE_SELF,&usage);
 printf("{\"nativeHeapBefore\":%llu,\"nativeHeapAfter\":%llu,\"nativeHeapIncrement\":%llu,\"maxResidentBytes\":%ld}\n",(unsigned long long)before.size_in_use,(unsigned long long)after.size_in_use,(unsigned long long)(after.size_in_use-before.size_in_use),usage.ru_maxrss);
 aict_py_close(e);
}
