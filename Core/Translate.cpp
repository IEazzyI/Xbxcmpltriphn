#include "Archive.hpp"
#include "Bridge.h"
#include "builder/builder_context.h"
#include <ppc/disasm.h>
#include <ppc/opcode.h>
#include <cstdio>
#include <map>
#include <unordered_set>
namespace power {
using std::format;
static std::string number(Word x){return format("0x{:08X}u",x);}
static std::string branch(Word pc,Word x){
  const Word op=x>>26, xo=(x>>1)&1023, bo=(x>>21)&31,bi=(x>>16)&31;
  if(op!=16 && op!=18 && !(op==19&&(xo==16||xo==528)))return {};
  if(op==19&&xo==528&&!(bo&4))return {};
  std::string target;
  if(op==19) target=xo==16?"u32(ctx.lr)&~3u":"ctx.ctr.u32&~3u";
  else {
    Word mask=op==18?0x03fffffcu:0xfffcu,sign=op==18?0x02000000u:0x8000u;
    Word delta=((x&mask)^sign)-sign;
    target=number(((x&2)?0:pc)+delta);
  }
  auto next=number(pc+4);
  std::string s="const u32 dst="+target+";\n",cond;
  if(op!=18){
    if(!(bo&4)){
      s+="--ctx.ctr.u64;\n";
      cond=(bo&2)?"!ctx.ctr.u64":"ctx.ctr.u64";
    }
    if(!(bo&16)){
      if(!cond.empty())cond+=" && ";
      cond+=format("{}(ctx.GetCR() & {})",(bo&8)?"":"!",number(0x80000000u>>bi));
    }
  }
  if(x&1)s+="ctx.lr="+next+";\n";
  return s+"return "+(cond.empty()?"dst":cond+" ? dst : "+next)+";\n";
}
static bool body(const Image& i,Word pc,Word x,std::string& out){
  if((out=branch(pc,x)).size())return true;
  ppc_insn insn{};
  using namespace rex::codegen;
  if(detail::Disassemble(i.memory.data()+(pc-i.base),4,pc,insn)!=4 || !insn.opcode)return false;
  int id=detail::ResolveID(insn);
  BuilderContext context{out,insn,pc};
  return id && DispatchInstruction(id,context);
}
static std::string load(const Path& p){
  std::ifstream f(p,std::ios::binary);
  check(bool(f),"Отсутствует файл шаблона "+p.filename().string());
  return {std::istreambuf_iterator<char>(f),{}};
}
static std::string clean(std::string name){
  for(auto& c:name)if(!((c>='a'&&c<='z')||(c>='A'&&c<='Z')||(c>='0'&&c<='9')||c=='.'||c=='_'))c='_';
  return name;
}
struct Compiler {
  RPResult& stats;
  void* opaque;
  RPProgress callback;
  std::unordered_set<Word> thunks;
  std::string unknown="pc\tword\n";
  void tell(double n,const char* message){
    if(callback && !callback(opaque,n,message))throw std::runtime_error("Отменено.");
  }
  void emit(const Image& i,const Path& output,const Path& res){
    stats.entry=i.entry;stats.title=i.title;
    Archive zip(output);
    for(auto name:{"Power.hpp","build.sh","README.md"})zip.add(name,load(res/name));
    std::string imports="library\taddress\ttype\tordinal\n";
    for(auto& lib:i.imports){
      auto name=clean(lib.name);
      for(auto pc:lib.slots){
        auto val=be(i.memory,pc-i.base);
        if((val>>24)==1)thunks.insert(pc);
        imports+=format("{}\t{:08X}\t{}\t{}\n",name,pc,val>>24,val&65535);
        check(++stats.imports<=65536 && imports.size()<=8*1024*1024,"Превышен лимит импортов.");
      }
    }
    zip.add("imports.tsv",imports);
    std::string module="#include \"Power.hpp\"\nnamespace rp {\n",blocks,part;
    Word total=0,done=0,n=0;
    for(auto r:i.code)total+=(r.limit-r.first)/4;
    auto flush=[&](){
      if(part.empty())return;
      part+="}\n";
      zip.add(format("units/part_{:05}.cpp",n++),part);
      part.clear();
      tell(.05+.90*double(done)/total,"Генерация C++");
    };
    tell(.05,"Генерация C++");
    for(auto range:i.code){
      for(Word pc=range.first;pc<range.limit;){
        Word start=pc,lim=pc+std::min<Word>(range.limit-pc,1024);
        // Zero-filled alignment and end-of-section space is never silently executed.
        while(lim>start && !be(i.memory,lim-i.base-4))lim-=4;
        if(start==lim){
          Word skip=std::min<Word>(range.limit-pc,1024);
          pc+=skip;done+=skip/4;stats.padding+=skip/4;
          if(!(done%16384))tell(.05+.90*double(done)/total,"Проверка секций");
          continue;
        }
        if(part.empty()) part="#include \"Power.hpp\"\nnamespace rp {\n";
        auto name=format("block_{:08X}",pc);
        std::string decl="u32 "+name+"(PPCContext& ctx,Host& host,u32 pc)";
        module+=decl+";\n";
        blocks+=format("{{{},{},{}}},\n",number(pc),number(lim),name);
        part+=decl+"{\nPPCRegister temp{}; PPCVRegister vTemp{}; u32 ea{};\nswitch(pc){\n";
        bool falls=false;
        for(;pc<lim;pc+=4,++done){
          auto x=be(i.memory,pc-i.base);
          if(falls)part+="[[fallthrough]];\n";
          part+="case "+number(pc)+": {\n";
          std::string line;
          falls=false;
          if(thunks.contains(pc)){
            line="host.invoke(ctx,"+number(pc)+");return u32(ctx.lr)&~3u;\n";
          } else if(!x||!body(i,pc,x,line)){
            if(!x)++stats.padding;
            else if(++stats.missing<=4096)unknown+=format("{:08X}\t{:08X}\n",pc,x);
            line="throw Missing{"+number(pc)+","+number(x)+"};\n";
          }else{
            ++stats.emitted;
            falls=line.find("return ")==std::string::npos;
          }
          part+=line+"}\n";
        }
        part+="}\nreturn "+number(pc)+";\n}\n";
        if(part.size()>=400000 || done%4096==0)flush();
      }
    }
    flush();
    check(stats.emitted,"Нет распознанных инструкций PowerPC.");
    tell(.96,"Упаковка проекта");
    module+="static constexpr Block blocks[]={\n"+blocks+"};\n";
    module+="u32 entry(){return "+number(i.entry)+";}\n";
    module+=R"(void run(PPCContext& ctx,Host& host,u32 pc,u32 stop,u64 budget){
  while(pc!=stop){
    if(!budget--)throw Limit{pc};
    const auto* b=std::lower_bound(std::begin(blocks),std::end(blocks),pc,
                            [](auto& x,u32 p){return x.limit<=p;});
    if((pc&3)||b==std::end(blocks)||pc<b->first)throw Missing{pc,0};
    pc=b->call(ctx,host,pc);
  }
}
}
)";
    zip.add("Module.cpp",module);
    zip.add("unsupported.tsv",unknown);
    zip.add("report.json",format(
      "{{\n  \"format\": 1, \"title\": \"{:08X}\", \"media\": \"{:08X}\",\n"
      "  \"base\": \"{:08X}\", \"entry\": \"{:08X}\", \"code_words\": {},\n"
      "  \"translated\": {}, \"unsupported\": {}, \"zero_words\": {}, \"imports\": {},\n"
      "  \"units\": {}, \"native_bytes\": {}\n}}\n",
      i.title,i.media,i.base,i.entry,total,stats.emitted,stats.missing,stats.padding,stats.imports,n,stats.nativeBytes));
    zip.finish();
  }
};
} // namespace power
extern "C" int32_t rp_compile(const char* input,const char* output,const char* resources,
                     RPResult* stats,void* opaque,RPProgress callback,char* error,uint32_t cap){
  using namespace power;
  if(!input||!output||!resources||!stats||!error||!cap)return 0;
  *stats={}; *error=0;
  Path tmp;
  try{
    Path to(output);
    check(!std::filesystem::exists(to),"Файл с таким именем уже есть.");
    auto pending=to;pending+=".partial";
    check(!std::filesystem::exists(pending),"Обнаружен незаконченный архив.");
    tmp=pending;
    Compiler c{*stats,opaque,callback};
    c.tell(.01,"Чтение модуля");
    auto i=read(input);
    c.emit(i,tmp,Path(resources));
    c.tell(1,"Проект готов");
    std::filesystem::rename(tmp,to);
    return 1;
  }catch(const std::ios_base::failure&){
    std::snprintf(error,cap,"Ошибка записи. Проверь свободное место.");
  }catch(const std::exception& ex){
    std::snprintf(error,cap,"%s",ex.what());
  }catch(...){std::snprintf(error,cap,"Ошибка компиляции.");}
  std::error_code ec;
  if(!tmp.empty())std::filesystem::remove(tmp,ec);
  return 0;
}
