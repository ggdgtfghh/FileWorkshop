#include "fw_arsc.h"
#include <stdlib.h>
#include <string.h>
#include <stdio.h>

static uint16_t rd16(const uint8_t *p){ return (uint16_t)(p[0] | (p[1]<<8)); }
static uint32_t rd32(const uint8_t *p){ return (uint32_t)p[0] | ((uint32_t)p[1]<<8) | ((uint32_t)p[2]<<16) | ((uint32_t)p[3]<<24); }
static void wr16(uint8_t *p,uint16_t v){ p[0]=v&255; p[1]=v>>8; }
static void wr32(uint8_t *p,uint32_t v){ p[0]=v&255; p[1]=(v>>8)&255; p[2]=(v>>16)&255; p[3]=(v>>24)&255; }

static void seterr(char *err,size_t errsz,const char *msg){ if(err&&errsz){ snprintf(err,errsz,"%s",msg); } }

static int read_len8(const uint8_t *p, size_t max, size_t *used, uint32_t *out){
    if(max<1) return -1;
    if(p[0]&0x80){
        if(max<2) return -1;
        *out=((uint32_t)(p[0]&0x7f)<<8)|p[1]; *used=2;
    } else { *out=p[0]; *used=1; }
    return 0;
}
static int read_len16(const uint8_t *p, size_t max, size_t *used, uint32_t *out){
    if(max<2) return -1;
    uint32_t v=rd16(p);
    if(v&0x8000){
        if(max<4) return -1;
        *out=((v&0x7fff)<<16)|rd16(p+2); *used=4;
    } else { *out=v; *used=2; }
    return 0;
}

static int utf8_to_units(const char *s, uint32_t *units){
    const unsigned char *p=(const unsigned char*)s; uint32_t n=0;
    while(*p){
        uint32_t cp=0; int extra=0;
        if(*p<0x80){ cp=*p++; }
        else if((*p&0xE0)==0xC0){ cp=*p++&0x1F; extra=1; }
        else if((*p&0xF0)==0xE0){ cp=*p++&0x0F; extra=2; }
        else if((*p&0xF8)==0xF0){ cp=*p++&0x07; extra=3; }
        else { cp=0xFFFD; p++; }
        for(int i=0;i<extra && (*p&0xC0)==0x80;i++){ cp=(cp<<6)|(*p++&0x3F); }
        if(cp>0xFFFF){ n+=2; } else { n++; }
    }
    *units=n; return 0;
}

static size_t utf8_to_utf16le(const char *s, uint8_t *out, size_t cap){
    const unsigned char *p=(const unsigned char*)s; size_t n=0;
    while(*p){
        uint32_t cp=0; int extra=0;
        if(*p<0x80){ cp=*p++; }
        else if((*p&0xE0)==0xC0){ cp=*p++&0x1F; extra=1; }
        else if((*p&0xF0)==0xE0){ cp=*p++&0x0F; extra=2; }
        else if((*p&0xF8)==0xF0){ cp=*p++&0x07; extra=3; }
        else { cp=0xFFFD; p++; }
        for(int i=0;i<extra && (*p&0xC0)==0x80;i++){ cp=(cp<<6)|(*p++&0x3F); }
        if(cp<=0xFFFF){
            if(n+2<=cap){ out[n]=cp&255; out[n+1]=(cp>>8)&255; } n+=2;
        } else {
            cp-=0x10000; uint32_t hi=0xD800+(cp>>10), lo=0xDC00+(cp&0x3FF);
            if(n+4<=cap){ out[n]=hi&255; out[n+1]=hi>>8; out[n+2]=lo&255; out[n+3]=lo>>8; } n+=4;
        }
    }
    return n;
}

static char *utf16le_to_utf8(const uint8_t *p, uint32_t units){
    size_t cap=(size_t)units*4+2; char *out=(char*)malloc(cap); size_t o=0;
    uint32_t i=0;
    while(i<units){
        uint32_t c=rd16(p+i*2); i++;
        if(c>=0xD800 && c<=0xDBFF && i<units){
            uint32_t lo=rd16(p+i*2);
            if(lo>=0xDC00 && lo<=0xDFFF){ c=0x10000+((c-0xD800)<<10)+(lo-0xDC00); i++; }
        }
        if(c<0x80){ out[o++]=(char)c; }
        else if(c<0x800){ out[o++]=(char)(0xC0|(c>>6)); out[o++]=(char)(0x80|(c&0x3F)); }
        else if(c<0x10000){ out[o++]=(char)(0xE0|(c>>12)); out[o++]=(char)(0x80|((c>>6)&0x3F)); out[o++]=(char)(0x80|(c&0x3F)); }
        else { out[o++]=(char)(0xF0|(c>>18)); out[o++]=(char)(0x80|((c>>12)&0x3F)); out[o++]=(char)(0x80|((c>>6)&0x3F)); out[o++]=(char)(0x80|(c&0x3F)); }
    }
    out[o]=0; return out;
}

typedef struct {
    char **items;
    uint32_t count;
} PoolStrings;

static void pool_free(PoolStrings *ps){
    if(!ps) return;
    for(uint32_t i=0;i<ps->count;i++) free(ps->items?ps->items[i]:NULL);
    free(ps->items); ps->items=NULL; ps->count=0;
}

static int parse_pool_at(const uint8_t *data, size_t len, size_t off, PoolStrings *ps){
    memset(ps,0,sizeof(*ps));
    if(off+28>len) return -1;
    const uint8_t *p=data+off;
    if(rd16(p)!=0x0001) return -1;
    uint32_t hs=rd16(p+2), size=rd32(p+4);
    if(hs<28 || off+size>len || off+size<off+hs) return -1;
    uint32_t count=rd32(p+8), flags=rd32(p+16), sstart=rd32(p+20);
    int utf8=(flags&0x100)!=0;
    if((uint64_t)hs+(uint64_t)count*4>(uint64_t)size || sstart>=size) return -1;
    if(count>2000000 || hs>size) return -1;
    ps->items=(char**)calloc(count?count:1,sizeof(char*));
    if(!ps->items) return -1;
    ps->count=count;
    for(uint32_t i=0;i<count;i++){
        uint32_t so=rd32(p+hs+i*4);
        if((uint64_t)sstart+(uint64_t)so>=(uint64_t)size) { ps->items[i]=strdup(""); continue; }
        size_t pos=off+sstart+so;
        size_t used=0; uint32_t slen=0;
        if(utf8){
            uint32_t u8len=0, dummy=0;
            if(read_len8(data+pos,(off+size)-pos,&used,&dummy)!=0){ ps->items[i]=strdup(""); continue; }
            pos+=used;
            if(read_len8(data+pos,(off+size)-pos,&used,&u8len)!=0){ ps->items[i]=strdup(""); continue; }
            pos+=used;
            if(pos+u8len>off+size) u8len=(uint32_t)((off+size)-pos);
            char *s=(char*)malloc(u8len+1); if(u8len) memcpy(s,data+pos,u8len); s[u8len]=0;
            ps->items[i]=s;
        } else {
            if(read_len16(data+pos,(off+size)-pos,&used,&slen)!=0){ ps->items[i]=strdup(""); continue; }
            pos+=used;
            size_t bytes=(size_t)slen*2;
            if(pos+bytes>off+size) bytes=((off+size)-pos)&~1u;
            ps->items[i]=utf16le_to_utf8(data+pos,(uint32_t)(bytes/2));
        }
    }
    return 0;
}

static char *format_value(const uint8_t *data, size_t len, uint32_t type, uint32_t val, int *isStr, int *strIndex){
    *isStr=0; *strIndex=-1;
    char buf[128];
    switch(type){
        case 0x03: *isStr=1; *strIndex=(int)val; snprintf(buf,sizeof(buf),"id=#%u",val); break;
        case 0x01: snprintf(buf,sizeof(buf),"@0x%08X",val); break;
        case 0x10: snprintf(buf,sizeof(buf),"%d",(int32_t)val); break;
        case 0x11: snprintf(buf,sizeof(buf),"0x%08X",val); break;
        case 0x12: snprintf(buf,sizeof(buf),"%s",val?"true":"false"); break;
        case 0x04: { float f; memcpy(&f,&val,4); snprintf(buf,sizeof(buf),"%g",f); break; }
        case 0x05: snprintf(buf,sizeof(buf),"dim(0x%08X)",val); break;
        case 0x1C: case 0x1D: case 0x1E: case 0x1F: snprintf(buf,sizeof(buf),"#%08X",val); break;
        default: snprintf(buf,sizeof(buf),"0x%08X (type 0x%02X)",val,type); break;
    }
    return strdup(buf);
}

int fw_arsc_parse(const uint8_t *buf, size_t len, FWArscDoc **outDoc, char *err, size_t errsz){
    if(!buf || len<12 || rd16(buf)!=0x0002){ seterr(err,errsz,"不是有效的 resources.arsc 文件"); return -1; }
    uint32_t total=rd32(buf+4);
    if(total>len) { seterr(err,errsz,"ARSC 文件长度不完整"); return -1; }
    FWArscDoc *doc=(FWArscDoc*)calloc(1,sizeof(FWArscDoc));
    doc->data=(uint8_t*)malloc(len); memcpy(doc->data,buf,len); doc->len=len;
    size_t topH=rd16(buf+2); if(topH<12) topH=12;
    /* locate global string pool */
    size_t off=topH; int found=0;
    while(off+8<=total){
        uint16_t t=rd16(buf+off); uint32_t cs=rd32(buf+off+4);
        if(cs<8 || off+cs>total) break;
        if(t==0x0001){
            uint32_t hs=rd16(buf+off+2), flags=rd32(buf+off+16), sc=rd32(buf+off+12), ss=rd32(buf+off+24);
            doc->poolOff=off; doc->poolSize=cs; doc->utf8=(flags&0x100)!=0;
            doc->stringCount=rd32(buf+off+8); doc->styleCount=sc;
            if(doc->stringCount>2000000 || doc->styleCount>2000000 || hs>cs ||
               (uint64_t)hs+((uint64_t)doc->stringCount+(uint64_t)doc->styleCount)*4>(uint64_t)cs) { fw_arsc_free(doc); seterr(err,errsz,"ARSC 字符串池异常"); return -1; }
            if(sc && ss && ss<cs){
                doc->styleOffsets=(uint32_t*)calloc(sc?sc:1,sizeof(uint32_t));
                for(uint32_t i=0;i<sc;i++){
                    size_t o=off+hs+i*4; if(o+4>off+cs) break; doc->styleOffsets[i]=rd32(buf+o);
                }
                doc->stylesLen=cs-ss;
                if(doc->stylesLen){ doc->stylesData=(uint8_t*)malloc(doc->stylesLen); memcpy(doc->stylesData,buf+off+ss,doc->stylesLen); }
            }
            PoolStrings ps={0};
            if(parse_pool_at(buf,len,off,&ps)!=0){ fw_arsc_free(doc); seterr(err,errsz,"解析 ARSC 字符串池失败"); return -1; }
            doc->strings=ps.items; doc->stringCount=ps.count;
            found=1; break;
        }
        off+=cs;
    }
    if(!found){ fw_arsc_free(doc); seterr(err,errsz,"未找到 ARSC 字符串池"); return -1; }

    int cap=32, n=0;
    doc->entries=(FWArscEntry*)calloc(cap,sizeof(FWArscEntry));
    /* iterate top-level packages */
    off=topH;
    while(off+8<=total){
        uint16_t t=rd16(buf+off); uint32_t cs=rd32(buf+off+4);
        if(cs<8 || off+cs>total) break;
        if(t==0x0200 && cs>=284){
            const uint8_t *pkg=buf+off; uint32_t pkgId=rd32(pkg+8);
            uint32_t pkgH=rd16(pkg+2);
            if(pkgH<284 || pkgH>cs || cs<284){ off+=cs; continue; }
            uint32_t typeStrOff=rd32(pkg+268), keyStrOff=rd32(pkg+276);
            uint32_t typeIdOffset=(pkgH>=288) ? rd32(pkg+284) : 0; /* 旧版资源表（Android 5.0 前）包头只有 284 字节，没有 typeIdOffset */
            PoolStrings tps={0}, kps={0};
            int tok = (typeStrOff && typeStrOff<cs) ? parse_pool_at(buf,len,off+typeStrOff,&tps) : -1;
            int kok = (keyStrOff && keyStrOff<cs) ? parse_pool_at(buf,len,off+keyStrOff,&kps) : -1;
            size_t po=off+pkgH;
            while(po+8<=off+cs){
                uint16_t tt=rd16(buf+po); uint32_t tcs=rd32(buf+po+4);
                if(tcs<8 || po+tcs>off+cs) break;
                if(tt==0x0201){
                    const uint8_t *tc=buf+po; uint32_t ths=rd16(tc+2);
                    uint32_t typeId=tc[8]; uint8_t flags=tc[9];
                    uint32_t entryCount=rd32(tc+12), entriesStart=rd32(tc+16);
                    int sparse=(flags&0x01)!=0, off16=(flags&0x02)!=0;
                    if(ths<=tcs && entriesStart<=tcs){
                        for(uint32_t idx=0; idx<entryCount; idx++){
                            uint32_t eoff=0xFFFFFFFFu; uint32_t realIdx=idx;
                            if(sparse){
                                size_t o=po+ths+(size_t)idx*4; if(o+4>po+tcs) break;
                                realIdx=rd16(buf+o); uint32_t v=rd16(buf+o+2); eoff= v==0xFFFF ? 0xFFFFFFFFu : v*4u;
                            } else if(off16){
                                size_t o=po+ths+(size_t)idx*2; if(o+2>po+tcs) break;
                                uint32_t v=rd16(buf+o); eoff= v==0xFFFF ? 0xFFFFFFFFu : v*4u;
                            } else {
                                size_t o=po+ths+(size_t)idx*4; if(o+4>po+tcs) break;
                                eoff=rd32(buf+o);
                            }
                            if(eoff==0xFFFFFFFFu) continue;
                            size_t ep=po+entriesStart+eoff;
                            if(ep+8>po+tcs) continue;
                            uint16_t esize=rd16(buf+ep), eflags=rd16(buf+ep+2);
                            uint32_t keyIdx=rd32(buf+ep+4);
                            if(eflags&0x0001) continue; /* complex bag entry */
                            if(esize<8 || ep+esize+8>po+tcs) continue;
                            const uint8_t *rv=buf+ep+esize;
                            uint8_t dtype=rv[3]; uint32_t dval=rd32(rv+4);
                            if(n==cap){ cap*=2; doc->entries=(FWArscEntry*)realloc(doc->entries,cap*sizeof(FWArscEntry)); }
                            FWArscEntry *e=&doc->entries[n]; memset(e,0,sizeof(*e));
                            e->resId=(pkgId<<24)|((typeId+typeIdOffset)<<16)|realIdx;
                            e->typeId=typeId; e->entryIndex=realIdx; e->valueType=dtype; e->valueData=dval;
                            e->valueDataOffset=(uint32_t)((rv+4)-doc->data);
                            e->valueStringIndex=-1;
                            uint32_t ti=(typeId>=1?typeId-1:typeId);
                            if(tok==0 && ti<tps.count && tps.items[ti]) e->typeName=strdup(tps.items[ti]); else e->typeName=strdup("?");
                            if(kok==0 && keyIdx<kps.count && kps.items[keyIdx]) e->keyName=strdup(kps.items[keyIdx]); else e->keyName=strdup("?");
                            int isStr=0, si=-1;
                            e->valueText=format_value(buf,len,dtype,dval,&isStr,&si);
                            if(isStr){ e->valueStringIndex=si; }
                            n++;
                        }
                    }
                }
                po+=tcs;
            }
            pool_free(&tps); pool_free(&kps);
        }
        off+=cs;
    }
    doc->entryCount=n;
    *outDoc=doc;
    return 0;
}

void fw_arsc_free(FWArscDoc *doc){
    if(!doc) return;
    if(doc->strings){ for(uint32_t i=0;i<doc->stringCount;i++) free(doc->strings[i]); free(doc->strings); }
    for(int i=0;i<doc->entryCount;i++){ free(doc->entries[i].typeName); free(doc->entries[i].keyName); free(doc->entries[i].valueText); }
    free(doc->entries); free(doc->styleOffsets); free(doc->stylesData); free(doc->data); free(doc);
}

static size_t put_len8(uint8_t *out, uint32_t v){
    if(v>0x7fff) v=0x7fff;
    if(v>0x7f){ out[0]=(uint8_t)(0x80|(v>>8)); out[1]=(uint8_t)(v&255); return 2; }
    out[0]=(uint8_t)v; return 1;
}
static size_t put_len16(uint8_t *out, uint32_t v){
    if(v>0x7fffffff) v=0x7fffffff;
    if(v>0x7fff){ uint32_t hi=0x8000|(v>>16); wr16(out,(uint16_t)hi); wr16(out+2,(uint16_t)(v&0xffff)); return 4; }
    wr16(out,(uint16_t)v); return 2;
}

int fw_arsc_save(const FWArscDoc *doc, const char *const *newStrings, int newCount,
                 const FWArscPatch *patches, int patchCount,
                 uint8_t **outData, size_t *outLen, char *err, size_t errsz){
    if(!doc || !doc->data || newCount<0 || newCount>2000000 || doc->styleCount>2000000 ||
       doc->poolOff+doc->poolSize>doc->len || doc->stringCount>2000000){ seterr(err,errsz,"ARSC 文档无效"); return -1; }
    uint8_t *base=(uint8_t*)malloc(doc->len); memcpy(base,doc->data,doc->len);
    for(int i=0;i<patchCount;i++){
        if((size_t)patches[i].offset+4>doc->len) continue;
        wr32(base+patches[i].offset,patches[i].value);
    }
    size_t scount=(size_t)newCount;
    size_t *soffs=(size_t*)calloc(scount?scount:1,sizeof(size_t));
    size_t *lens=(size_t*)calloc(scount?scount:1,sizeof(size_t));
    size_t dataCap=64, dataLen=0;
    uint8_t *sdata=(uint8_t*)malloc(dataCap);
    for(size_t i=0;i<scount;i++){
        const char *s=newStrings && newStrings[i] ? newStrings[i] : "";
        soffs[i]=dataLen;
        uint8_t tmp[8]; size_t need;
        if(doc->utf8){
            uint32_t u16=0; utf8_to_units(s,&u16);
            size_t nb=strlen(s);
            need=put_len8(tmp,u16); if(dataCap<dataLen+need+12){ dataCap=(dataLen+need+12)*2; sdata=(uint8_t*)realloc(sdata,dataCap); }
            memcpy(sdata+dataLen,tmp,need); dataLen+=need;
            need=put_len8(tmp,(uint32_t)nb);
            if(dataCap<dataLen+need+nb+14){ dataCap=(dataLen+need+nb+14)*2; sdata=(uint8_t*)realloc(sdata,dataCap); }
            memcpy(sdata+dataLen,tmp,need); dataLen+=need;
            memcpy(sdata+dataLen,s,nb); dataLen+=nb; sdata[dataLen++]=0;
        } else {
            uint32_t units=0; utf8_to_units(s,&units);
            need=put_len16(tmp,units);
            if(dataCap<dataLen+need+units*4+4){ dataCap=(dataLen+need+units*4+4)*2; sdata=(uint8_t*)realloc(sdata,dataCap); }
            memcpy(sdata+dataLen,tmp,need); dataLen+=need;
            size_t ub=units*2;
            if(ub){ size_t w=utf8_to_utf16le(s,sdata+dataLen,ub); dataLen+=w; sdata[dataLen++]=0; sdata[dataLen++]=0; } else { sdata[dataLen++]=0; sdata[dataLen++]=0; }
        }
        lens[i]=dataLen-soffs[i];
    }
    (void)lens;
    size_t pad1=(4-(dataLen%4))%4;
    size_t stringsStart=28+(scount+doc->styleCount)*4;
    size_t stringsSize=dataLen; /* style offsets point from stylesStart; stringsSize is bytes of string data */
    size_t stylesLen=doc->styleCount>0 && doc->stylesData ? doc->stylesLen : 0;
    size_t stylesStart=0;
    size_t poolLen=0;
    if (doc->styleCount>0) {
        stylesStart=stringsStart+stringsSize+pad1;
        poolLen=stylesStart+stylesLen;
    } else {
        poolLen=stringsStart+stringsSize;
    }
    size_t pad2=(4-(poolLen%4))%4;
    poolLen+=pad2;
    uint8_t *pool=(uint8_t*)calloc(1,poolLen);
    wr16(pool,0x0001); wr16(pool+2,28); wr32(pool+4,(uint32_t)poolLen);
    wr32(pool+8,(uint32_t)scount); wr32(pool+12,doc->styleCount);
    wr32(pool+16,doc->utf8?0x100:0); wr32(pool+20,(uint32_t)stringsStart); wr32(pool+24,(uint32_t)stylesStart);
    for(size_t i=0;i<scount;i++) wr32(pool+28+i*4,(uint32_t)soffs[i]);
    if(dataLen) memcpy(pool+stringsStart,sdata,dataLen);
    if(doc->styleCount>0 && doc->styleOffsets){
        for(uint32_t i=0;i<doc->styleCount;i++){
            size_t o=28+(scount+i)*4; if(o+4<=poolLen) wr32(pool+o,doc->styleOffsets[i]);
        }
    }
    if(stylesLen) memcpy(pool+stylesStart,doc->stylesData,stylesLen);
    size_t newLen=doc->len-doc->poolSize+poolLen;
    uint8_t *out=(uint8_t*)malloc(newLen);
    memcpy(out,base,doc->poolOff);
    memcpy(out+doc->poolOff,pool,poolLen);
    memcpy(out+doc->poolOff+poolLen,base+doc->poolOff+doc->poolSize,doc->len-(doc->poolOff+doc->poolSize));
    wr32(out+4,(uint32_t)newLen);
    free(sdata); free(soffs); free(lens); free(pool); free(base);
    *outData=out; *outLen=newLen;
    return 0;
}
