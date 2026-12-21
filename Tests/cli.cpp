#include "Bridge.h"
#include <cstdio>
#include <cstdlib>
int main(int argc,char** argv){
  if(argc!=4)return 2;
  RPResult s{};
  char err[2048]{};
  auto report=[](void*,double fraction,const char* label)->int32_t{
    std::fprintf(stderr,"%.2f %s\n",fraction,label);
    return !std::getenv("TEST_CANCEL") || fraction<.5;
  };
  if(!rp_compile(argv[1],argv[2],argv[3],&s,nullptr,report,err,sizeof(err))){
    std::fprintf(stderr,"%s\n",err);return 1;
  }
  std::printf("entry=%08X translated=%u missing=%u\n",s.entry,s.emitted,s.missing);
}
