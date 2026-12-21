#include "Image.hpp"
#include <filesystem/xex_image.h>
namespace power {
Image parse(Span raw){
  check(raw.size()>=24 && be(raw,0)==0x58455832,"Нужен исполняемый модуль Xbox 360 формата XEX2.");
  auto header=be(raw,8), count=be(raw,20);
  check(header<=raw.size() && header>=24 && count<=(header-24)/8 && count<=8192,
        "Повреждена таблица XEX.");
  Image i;
  for(Word k=0;k<count;k++){
    Word tag=be(raw,24+k*8),value=be(raw,28+k*8);
    if(tag==0x10100)i.entry=value;
    if(tag==0x10201)i.base=value;
    if(tag==0x40006){
      check(value<=header-24,"Повреждён заголовок версии.");
      i.media=be(raw,value); i.title=be(raw,value+12);
    }
  }
  // Use the upstream SDK's normal image loader as a single unit.
  auto module=rex::filesystem::XEXImage::Parse(raw);
  if(!module)throw std::runtime_error("ReXGlue • "+module.error().message);
  check(!module->IsPatch(),"Выбран пакет обновления. Нужен default.xex.");
  auto& info=module->GetSecurity();
  if(!i.base)i.base=info.load_address;
  uint64_t unit=(info.image_flags&rex::kernel::kXEXImagePageSize4KB)?4096:65536;
  uint64_t total=0;
  for(auto page:info.pages){
    auto begin=total;
    total+=unit*page.page_count;
    check(total<=(128ull<<20)&&i.base+total<=UINT32_MAX,"Модуль превышает лимит 128 МиБ.");
    if(page.type!=rex::kernel::kXEXSectionCode||begin==total)continue;
    Word start=i.base+Word(begin),end=i.base+Word(total);
    if(!i.code.empty() && i.code.back().limit==start) i.code.back().limit=end;
    else i.code.push_back({start,end});
  }
  check((i.base&3)==0 && total && total==module->GetImageSize() &&
        info.image_size<=total && i.contains(i.entry),"Неверная карта кода или точка входа XEX.");
  i.memory.resize(total);
  auto result=module->Decode(raw,i.memory);
  if(!result)throw std::runtime_error("Загрузчик ReXGlue • "+result.error().message);
  for(auto& lib:module->GetImports()){
    for(auto p:lib.records)check(p>=i.base && p-i.base<=total-4 && (p&3)==0,"Неверный адрес импорта.");
    i.imports.push_back({lib.name,lib.records});
  }
  return i;
}
} // namespace power
