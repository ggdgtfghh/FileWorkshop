#include "fw_dex.h"
#include "fw_crypto.h"
#include <stdlib.h>
#include <string.h>
#include <stdio.h>
#include <stdarg.h>

static uint32_t rd32(const uint8_t *p){ return (uint32_t)p[0]|((uint32_t)p[1]<<8)|((uint32_t)p[2]<<16)|((uint32_t)p[3]<<24); }
static uint16_t rd16(const uint8_t *p){ return (uint16_t)(p[0]|(p[1]<<8)); }
static void seterr(char *err,size_t n,const char *fmt,...){ if(!err||!n) return; va_list ap; va_start(ap,fmt); vsnprintf(err,n,fmt,ap); va_end(ap); }

static uint32_t read_uleb(const uint8_t *p, size_t max, size_t *used){
    uint32_t v=0; int shift=0; size_t n=0;
    while(n<max && n<5){ uint8_t b=p[n++]; v|=(uint32_t)(b&0x7f)<<shift; if(!(b&0x80)) break; shift+=7; }
    *used=n; return v;
}

static uint32_t read_mutf8_char(const uint8_t *p, size_t max, size_t *used){
    *used=0;
    if(max<1) return 0xFFFD;
    uint8_t c=p[0];
    if(c<0x80){ *used=1; return c; }
    if((c&0xE0)==0xC0 && max>=2 && (p[1]&0xC0)==0x80){ *used=2; return ((uint32_t)(c&0x1F)<<6)|(p[1]&0x3F); }
    if((c&0xF0)==0xE0 && max>=3 && (p[1]&0xC0)==0x80 && (p[2]&0xC0)==0x80){ *used=3; return ((uint32_t)(c&0x0F)<<12)|((uint32_t)(p[1]&0x3F)<<6)|(p[2]&0x3F); }
    if((c&0xF8)==0xF0 && max>=4 && (p[1]&0xC0)==0x80 && (p[2]&0xC0)==0x80 && (p[3]&0xC0)==0x80){ *used=4; return ((uint32_t)(c&0x07)<<18)|((uint32_t)(p[1]&0x3F)<<12)|((uint32_t)(p[2]&0x3F)<<6)|(p[3]&0x3F); }
    *used=1; return 0xFFFD;
}
static void append_utf8_cp(char *s, size_t *o, uint32_t cp){
    if(cp==0) cp=0x20; /* modified NUL -> space */
    if(cp<0x80){ s[(*o)++]=(char)cp; }
    else if(cp<0x800){ s[(*o)++]=(char)(0xC0|(cp>>6)); s[(*o)++]=(char)(0x80|(cp&0x3F)); }
    else if(cp<0x10000){ s[(*o)++]=(char)(0xE0|(cp>>12)); s[(*o)++]=(char)(0x80|((cp>>6)&0x3F)); s[(*o)++]=(char)(0x80|(cp&0x3F)); }
    else { cp=cp>0x10FFFF?0xFFFD:cp; if(cp<0x10000){ append_utf8_cp(s,o,cp); return; } s[(*o)++]=(char)(0xF0|(cp>>18)); s[(*o)++]=(char)(0x80|((cp>>12)&0x3F)); s[(*o)++]=(char)(0x80|((cp>>6)&0x3F)); s[(*o)++]=(char)(0x80|(cp&0x3F)); }
}
static char *decode_mutf8(const uint8_t *p, size_t max){
    /* 只按当前字符串到 NUL 的实际长度分配。此前用 max（从该字符串直到 DEX 末尾）
       乘以 3 分配，大 DEX 里每个字符串都会申请几百 MB，几十个字符串后 malloc 返回
       NULL，随后写 s[o] 就会空指针崩溃。 */
    const uint8_t *nul=(const uint8_t*)memchr(p,0,max);
    size_t inLen=nul?(size_t)(nul-p):max;
    if(inLen>(SIZE_MAX-8)/3) return NULL;
    size_t cap=inLen*3+8, o=0; char *s=(char*)malloc(cap);
    if(!s) return NULL;
    size_t i=0;
    while(i<inLen){
        size_t used=0; uint32_t cp=read_mutf8_char(p+i,inLen-i,&used);
        if(used==0) break;
        i+=used;
        if(cp>=0xD800 && cp<=0xDBFF){
            /* MUTF-8 用两个 3 字节代理项表示增补平面字符（如 emoji），合并成合法 UTF-8 */
            if(i<inLen){
                size_t used2=0; uint32_t lo=read_mutf8_char(p+i,inLen-i,&used2);
                if(used2==3 && lo>=0xDC00 && lo<=0xDFFF){ cp=0x10000+((cp-0xD800)<<10)+(lo-0xDC00); i+=used2; }
                else cp=0xFFFD;
            } else cp=0xFFFD;
        } else if(cp>=0xDC00 && cp<=0xDFFF){ cp=0xFFFD; }
        append_utf8_cp(s,&o,cp);
    }
    s[o]=0;
    char *shrunk=(char*)realloc(s,o+1);
    return shrunk?shrunk:s;
}

int fw_dex_parse(const uint8_t *buf, size_t len, FWDexDoc **outDoc, char *err, size_t errsz){
    if(!buf || len<0x70 || memcmp(buf,"dex\n",4)!=0){ seterr(err,errsz,"不是有效的 DEX 文件"); return -1; }
    if(outDoc) *outDoc=NULL;
    FWDexDoc *doc=(FWDexDoc*)calloc(1,sizeof(FWDexDoc));
    if(!doc){ seterr(err,errsz,"内存不足"); return -1; }
    doc->data=(uint8_t*)malloc(len);
    if(!doc->data){ free(doc); seterr(err,errsz,"内存不足"); return -1; }
    memcpy(doc->data,buf,len); doc->len=len;
    char ver[16]; snprintf(ver,sizeof(ver),"DEX %d.%d", buf[4]-'0', buf[5]-'0');
    doc->magic=strdup(ver);
    char hex[64];
    snprintf(hex,sizeof(hex),"%02X%02X%02X%02X",buf[8],buf[9],buf[10],buf[11]);
    doc->checksum=strdup(hex);
    /* SHA-1 signature bytes 12..31 */
    char sig[64]; size_t so=0;
    for(int i=12;i<32 && so+3<sizeof(sig);i++) so+=snprintf(sig+so,sizeof(sig)-so,"%02x",buf[i]);
    doc->signature=strdup(sig);
    if(!doc->magic || !doc->checksum || !doc->signature){ fw_dex_free(doc); seterr(err,errsz,"内存不足"); return -1; }
    uint32_t stringIdsSize=rd32(buf+0x38), stringIdsOff=rd32(buf+0x3c);
    uint32_t typeIdsSize=rd32(buf+0x40), typeIdsOff=rd32(buf+0x44);
    uint32_t methodIdsSize=rd32(buf+0x58), methodIdsOff=rd32(buf+0x5c);
    uint32_t classDefsSize=rd32(buf+0x60), classDefsOff=rd32(buf+0x64);
    if(stringIdsSize>5000000 || typeIdsSize>5000000 || classDefsSize>1000000 || methodIdsSize>5000000 ||
       (uint64_t)stringIdsOff+(uint64_t)stringIdsSize*4>len ||
       (uint64_t)typeIdsOff+(uint64_t)typeIdsSize*4>len ||
       (uint64_t)classDefsOff+(uint64_t)classDefsSize*32>len ||
       (uint64_t)methodIdsOff+(uint64_t)methodIdsSize*8>len){
        fw_dex_free(doc); seterr(err,errsz,"DEX 头部信息异常"); return -1;
    }
    doc->stringCount=stringIdsSize;
    doc->strings=(char**)calloc(stringIdsSize?stringIdsSize:1,sizeof(char*));
    if(!doc->strings){ fw_dex_free(doc); seterr(err,errsz,"内存不足"); return -1; }
    size_t capstr=0;
    for(uint32_t i=0;i<stringIdsSize;i++){
        uint32_t off=rd32(buf+stringIdsOff+i*4);
        if(off>=len){ doc->strings[i]=strdup(""); continue; }
        size_t u=0; read_uleb(buf+off,len-off,&u);
        char *decoded=decode_mutf8(buf+off+u,len-off-u);
        if(!decoded){ fw_dex_free(doc); seterr(err,errsz,"内存不足，无法解析 DEX 字符串"); return -1; }
        doc->strings[i]=decoded;
        capstr++;
    }
    (void)capstr;
    doc->typeCount=typeIdsSize;
    doc->classCount=classDefsSize;
    doc->classes=(FWDexClass*)calloc(classDefsSize?classDefsSize:1,sizeof(FWDexClass));
    if(!doc->classes){ fw_dex_free(doc); seterr(err,errsz,"内存不足"); return -1; }
    for(uint32_t i=0;i<classDefsSize;i++){
        const uint8_t *cd=buf+classDefsOff+i*32;
        uint32_t classIdx=rd32(cd), access=rd32(cd+4), superIdx=rd32(cd+8), classDataOff=rd32(cd+24);
        FWDexClass *c=&doc->classes[i];
        c->accessFlags=access;
        c->descriptor=strdup("?");
        c->superDescriptor=strdup("");
        if(classIdx<typeIdsSize){
            uint32_t sidx=rd32(buf+typeIdsOff+classIdx*4);
            if(sidx<stringIdsSize){ free(c->descriptor); c->descriptor=strdup(doc->strings[sidx]); }
        }
        if(superIdx!=0xFFFFFFFFu && superIdx<typeIdsSize){
            uint32_t sidx=rd32(buf+typeIdsOff+superIdx*4);
            if(sidx<stringIdsSize){ free(c->superDescriptor); c->superDescriptor=strdup(doc->strings[sidx]); }
        }
        size_t mcap=128, mlen=0; char *mlist=(char*)malloc(mcap);
        if(!mlist){ fw_dex_free(doc); seterr(err,errsz,"内存不足"); return -1; }
        mlist[0]=0;
        if(classDataOff && classDataOff<len){
            size_t pos=classDataOff, u=0;
            uint32_t sf=read_uleb(buf+pos,len-pos,&u); pos+=u;
            uint32_t inf=read_uleb(buf+pos,len-pos,&u); pos+=u;
            uint32_t dm=read_uleb(buf+pos,len-pos,&u); pos+=u;
            uint32_t vm=read_uleb(buf+pos,len-pos,&u); pos+=u;
            for(uint32_t k=0;k<sf+inf && pos<len;k++){ read_uleb(buf+pos,len-pos,&u); pos+=u; read_uleb(buf+pos,len-pos,&u); pos+=u; }
            uint32_t total=dm+vm;
            for(uint32_t k=0;k<total && pos<len;k++){
                uint32_t diff=read_uleb(buf+pos,len-pos,&u); pos+=u;
                read_uleb(buf+pos,len-pos,&u); pos+=u;
                uint32_t codeoff=read_uleb(buf+pos,len-pos,&u); pos+=u; (void)codeoff;
                if(k < dm) {
                    /* method index diffs are per-list; for simplicity we cannot reuse diff across lists easily, just approximate */
                }
                uint32_t midx = diff; /* placeholder if first; better compute running separately */
                (void)midx;
            }
        }
        /* parse methods more carefully with two running indexes */
        free(mlist); mlist=NULL; mlen=0; mcap=256;
        c->methodCount=0;
        if(classDataOff && classDataOff<len){
            mlist=(char*)malloc(mcap);
            if(!mlist){ fw_dex_free(doc); seterr(err,errsz,"内存不足"); return -1; }
            mlist[0]=0;
            size_t pos=classDataOff, u=0;
            uint32_t sf=read_uleb(buf+pos,len-pos,&u); pos+=u;
            uint32_t inf=read_uleb(buf+pos,len-pos,&u); pos+=u;
            uint32_t dm=read_uleb(buf+pos,len-pos,&u); pos+=u;
            uint32_t vm=read_uleb(buf+pos,len-pos,&u); pos+=u;
            for(uint32_t k=0;k<sf+inf && pos<len;k++){ read_uleb(buf+pos,len-pos,&u); pos+=u; read_uleb(buf+pos,len-pos,&u); pos+=u; }
            uint32_t lists[2]={dm,vm};
            for(int li=0; li<2; li++){
                uint32_t run=0;
                for(uint32_t k=0;k<lists[li] && pos<len;k++){
                    uint32_t diff=read_uleb(buf+pos,len-pos,&u); pos+=u; run+=diff;
                    read_uleb(buf+pos,len-pos,&u); pos+=u;
                    read_uleb(buf+pos,len-pos,&u); pos+=u;
                    if(run<methodIdsSize){
                        uint32_t nameIdx=rd32(buf+methodIdsOff+run*8+4);
                        if(nameIdx<stringIdsSize){
                            const char *mn=doc->strings[nameIdx];
                            if(!mn) mn="";
                            size_t need=strlen(mn)+3;
                            if(mlen+need>=mcap){
                                size_t newcap=mcap;
                                while(mlen+need>=newcap){
                                    if(newcap>(SIZE_MAX/2)-32){ free(mlist); fw_dex_free(doc); seterr(err,errsz,"内存不足"); return -1; }
                                    newcap*=2;
                                }
                                char *tmp=(char*)realloc(mlist,newcap);
                                if(!tmp){ free(mlist); fw_dex_free(doc); seterr(err,errsz,"内存不足"); return -1; }
                                mlist=tmp; mcap=newcap;
                            }
                            if(mlen){ mlist[mlen++]=','; }
                            memcpy(mlist+mlen,mn,strlen(mn)); mlen+=strlen(mn); mlist[mlen]=0; c->methodCount++;
                        }
                    }
                }
            }
        }
        if(!mlist){ mlist=strdup(""); }
        c->methods=mlist;
    }
    *outDoc=doc; return 0;
}

void fw_dex_free(FWDexDoc *doc){
    if(!doc) return;
    if(doc->strings){ for(uint32_t i=0;i<doc->stringCount;i++) free(doc->strings[i]); free(doc->strings); }
    if(doc->classes){ for(uint32_t i=0;i<doc->classCount;i++){ free(doc->classes[i].descriptor); free(doc->classes[i].superDescriptor); free(doc->classes[i].methods); } free(doc->classes); }
    free(doc->magic); free(doc->checksum); free(doc->signature); free(doc->data); free(doc);
}


/* ---------- editing ---------- */

static size_t uleb_size(uint32_t v){ size_t n=1; while(v>=0x80){ v>>=7; n++; } return n; }
static size_t put_uleb(uint8_t *out, uint32_t v){
    size_t n=0;
    do { uint8_t b=(uint8_t)(v&0x7f); v>>=7; if(v) b|=0x80; out[n++]=b; } while(v);
    return n;
}

static int string_slot(const FWDexDoc *doc, uint32_t idx, size_t *offOut, size_t *totalOut){
    if(!doc || !doc->data || idx>=doc->stringCount) return -1;
    uint32_t idsOff=rd32(doc->data+0x3c);
    if((uint64_t)idsOff+(uint64_t)(idx+1)*4>doc->len) return -1;
    uint32_t off=rd32(doc->data+idsOff+idx*4);
    if(off>=doc->len) return -1;
    size_t u=0; read_uleb(doc->data+off,doc->len-off,&u);
    size_t p=off+u;
    while(p<doc->len && doc->data[p]!=0) p++;
    if(p>=doc->len) return -1;
    if(offOut) *offOut=off;
    if(totalOut) *totalOut=u+(p-(off+u))+1;
    return 0;
}

static uint8_t *utf8_to_mutf8(const char *s, size_t *outLen, uint32_t *outUnits){
    const unsigned char *p=(const unsigned char*)(s?s:"");
    size_t cap=strlen(s?s:"")*3+8, o=0; uint8_t *out=(uint8_t*)malloc(cap);
    uint32_t units=0;
    while(*p){
        uint32_t cp=0; int extra=0;
        if(*p<0x80){ cp=*p++; }
        else if((*p&0xE0)==0xC0){ cp=*p++&0x1F; extra=1; }
        else if((*p&0xF0)==0xE0){ cp=*p++&0x0F; extra=2; }
        else if((*p&0xF8)==0xF0){ cp=*p++&0x07; extra=3; }
        else { cp=0xFFFD; p++; }
        for(int i=0;i<extra && (*p&0xC0)==0x80;i++){ cp=(cp<<6)|(*p++&0x3F); }
        if(cp>0x10FFFF) cp=0xFFFD;
        if(cp==0){ out[o++]=0xC0; out[o++]=0x80; units++; }
        else if(cp<0x80){ out[o++]=(uint8_t)cp; units++; }
        else if(cp<0x800){ out[o++]=(uint8_t)(0xC0|(cp>>6)); out[o++]=(uint8_t)(0x80|(cp&0x3F)); units++; }
        else if(cp<0x10000){ out[o++]=(uint8_t)(0xE0|(cp>>12)); out[o++]=(uint8_t)(0x80|((cp>>6)&0x3F)); out[o++]=(uint8_t)(0x80|(cp&0x3F)); units++; }
        else {
            uint32_t v=cp-0x10000; uint32_t hi=0xD800+(v>>10), lo=0xDC00+(v&0x3FF);
            out[o++]=(uint8_t)(0xE0|(hi>>12)); out[o++]=(uint8_t)(0x80|((hi>>6)&0x3F)); out[o++]=(uint8_t)(0x80|(hi&0x3F));
            out[o++]=(uint8_t)(0xE0|(lo>>12)); out[o++]=(uint8_t)(0x80|((lo>>6)&0x3F)); out[o++]=(uint8_t)(0x80|(lo&0x3F));
            units+=2;
        }
    }
    out[o]=0;
    if(outLen) *outLen=o;
    if(outUnits) *outUnits=units;
    return out;
}

int fw_dex_string_capacity(const FWDexDoc *doc, uint32_t idx){
    size_t off=0,total=0;
    if(string_slot(doc,idx,&off,&total)!=0) return -1;
    (void)off;
    int L=(int)(total>0?total-1:0);
    while(L>0 && uleb_size((uint32_t)L)+1+(size_t)L>total) L--;
    return L;
}

static uint32_t dex_next_cp(const unsigned char **pp){
    const unsigned char *p=*pp;
    unsigned char c=*p++;
    uint32_t cp=0xFFFD; int extra=0;
    if(c<0x80){ cp=c; }
    else if((c&0xE0)==0xC0){ cp=c&0x1F; extra=1; }
    else if((c&0xF0)==0xE0){ cp=c&0x0F; extra=2; }
    else if((c&0xF8)==0xF0){ cp=c&0x07; extra=3; }
    for(int k=0;k<extra && (*p&0xC0)==0x80;k++) cp=(cp<<6)|(*p++&0x3F);
    if(cp>0x10FFFF) cp=0xFFFD;
    *pp=p;
    return cp;
}
/* Compare two UTF-8 strings using UTF-16 code unit order (same as DEX string_ids ordering). */
static int dex_utf16_cmp(const char *a, const char *b){
    const unsigned char *pa=(const unsigned char*)(a?a:"");
    const unsigned char *pb=(const unsigned char*)(b?b:"");
    uint32_t pendA=0, pendB=0;
    while(1){
        int enda=(pendA==0 && *pa==0), endb=(pendB==0 && *pb==0);
        if(enda || endb){ if(enda&&endb) return 0; return enda?-1:1; }
        uint32_t ua=0, ub=0;
        if(pendA){ ua=pendA; pendA=0; }
        else { uint32_t cp=dex_next_cp(&pa); if(cp>0xFFFF){ uint32_t v=cp-0x10000; ua=0xD800+(v>>10); pendA=0xDC00+(v&0x3FF); } else ua=cp; }
        if(pendB){ ub=pendB; pendB=0; }
        else { uint32_t cp=dex_next_cp(&pb); if(cp>0xFFFF){ uint32_t v=cp-0x10000; ub=0xD800+(v>>10); pendB=0xDC00+(v&0x3FF); } else ub=cp; }
        if(ua!=ub) return ua<ub?-1:1;
    }
}
int fw_dex_string_replace_check(const FWDexDoc *doc, uint32_t idx, const char *utf8, char *err, size_t errsz){
    size_t off=0,total=0;
    if(string_slot(doc,idx,&off,&total)!=0){ seterr(err,errsz,"字符串索引无效"); return -1; }
    const char *ns=utf8?utf8:"";
    const char *os=doc->strings[idx]?doc->strings[idx]:"";
    if(strcmp(ns,os)==0) return 0;
    size_t mlen=0; uint32_t units=0;
    uint8_t *m=utf8_to_mutf8(ns,&mlen,&units); free(m);
    size_t need=uleb_size(units)+mlen+1;
    if(need>total){
        seterr(err,errsz,"内容过长：原位置总共 %d 字节（含长度前缀和结尾 0），新内容编码后需要 %d 字节。请写短一点。",(int)total,(int)need);
        return -1;
    }
    if(need<total){
        seterr(err,errsz,"DEX 字符串池要求每个字符串首尾相接、不能留空位：原位置共 %d 字节，新内容只占 %d 字节。可以让内容长度正好等于原位置（例如末尾补 %d 个空格），或者换一条刚好占满的写法。",(int)total,(int)need,(int)(total-need));
        return -1;
    }
    if(idx>0 && doc->strings[idx-1] && dex_utf16_cmp(doc->strings[idx-1],ns)>0){
        seterr(err,errsz,"会打乱 DEX 字符串池的字典顺序（新内容排到了前一条字符串前面）。请换一个排序位置相同的内容，或改其他字符串。");
        return -1;
    }
    if(idx+1<doc->stringCount && doc->strings[idx+1] && dex_utf16_cmp(ns,doc->strings[idx+1])>0){
        seterr(err,errsz,"会打乱 DEX 字符串池的字典顺序（新内容排到了后一条字符串后面）。请换一个排序位置相同的内容，或改其他字符串。");
        return -1;
    }
    return 0;
}
int fw_dex_string_fits(const FWDexDoc *doc, uint32_t idx, const char *utf8){
    return fw_dex_string_replace_check(doc,idx,utf8,NULL,0)==0;
}

int fw_dex_save(const FWDexDoc *doc, const char *const *newStrings, int newCount,
                uint8_t **outData, size_t *outLen, char *err, size_t errsz){
    if(!doc || !doc->data || doc->len<0x70 || !outData || !outLen){ seterr(err,errsz,"DEX 文档无效"); return -1; }
    uint8_t *buf=(uint8_t*)malloc(doc->len); memcpy(buf,doc->data,doc->len);
    int n=newCount<(int)doc->stringCount?newCount:(int)doc->stringCount;
    for(int i=0;i<n;i++){
        const char *ns=newStrings?newStrings[i]:NULL;
        if(!ns) continue;
        const char *os=doc->strings[i]?doc->strings[i]:"";
        if(strcmp(ns,os)==0) continue;
        size_t off=0,total=0;
        if(string_slot(doc,(uint32_t)i,&off,&total)!=0){ free(buf); seterr(err,errsz,"字符串 #%d 的偏移无效",i); return -1; }
        char cerr[512]={0};
        if(fw_dex_string_replace_check(doc,(uint32_t)i,ns,cerr,sizeof(cerr))!=0){
            free(buf);
            seterr(err,errsz,"字符串 #%d：%s",i,cerr[0]?cerr:"这个修改不安全");
            return -1;
        }
        /* also verify sorted order against the already-produced neighbour strings */
        const char *prev = (i>0) ? ((newStrings && newStrings[i-1]) ? newStrings[i-1] : doc->strings[i-1]) : NULL;
        const char *next = (i+1<(int)doc->stringCount) ? ((newStrings && newStrings[i+1]) ? newStrings[i+1] : doc->strings[i+1]) : NULL;
        if((prev && dex_utf16_cmp(prev,ns)>0) || (next && dex_utf16_cmp(ns,next)>0)){
            free(buf);
            seterr(err,errsz,"字符串 #%d 的修改会打乱 DEX 字符串池顺序，已拒绝保存（不会写出坏 DEX）",i);
            return -1;
        }
        size_t mlen=0; uint32_t units=0;
        uint8_t *m=utf8_to_mutf8(ns,&mlen,&units);
        size_t need=uleb_size(units)+mlen+1;
        if(need!=total){ free(m); free(buf); seterr(err,errsz,"字符串 #%d 修改后的长度与原位置不一致，已拒绝保存（不会写出坏 DEX）",i); return -1; }
        size_t pos=off;
        pos+=put_uleb(buf+pos,units);
        memcpy(buf+pos,m,mlen); pos+=mlen;
        buf[pos++]=0;
        if(pos!=off+total){ free(m); free(buf); seterr(err,errsz,"字符串 #%d 写入长度异常，已拒绝保存",i); return -1; }
        free(m);
    }
    /* SHA-1 signature over bytes[32..] then Adler-32 checksum over bytes[12..] */
    fw_sha1(buf+32,doc->len-32,buf+12);
    uint32_t adler=fw_adler32_raw(1,buf+12,doc->len-12);
    buf[8]=(uint8_t)(adler&255); buf[9]=(uint8_t)((adler>>8)&255); buf[10]=(uint8_t)((adler>>16)&255); buf[11]=(uint8_t)((adler>>24)&255);
    *outData=buf; *outLen=doc->len;
    return 0;
}
