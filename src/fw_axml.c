#include "fw_axml.h"
#include <stdlib.h>
#include <string.h>
#include <stdio.h>
#include <stdarg.h>

static uint16_t rd16(const uint8_t *p){ return (uint16_t)(p[0] | (p[1]<<8)); }
static uint32_t rd32(const uint8_t *p){ return (uint32_t)p[0] | ((uint32_t)p[1]<<8) | ((uint32_t)p[2]<<16) | ((uint32_t)p[3]<<24); }
static void wr16(uint8_t *p,uint16_t v){ p[0]=v&255; p[1]=v>>8; }
static void wr32(uint8_t *p,uint32_t v){ p[0]=v&255; p[1]=(v>>8)&255; p[2]=(v>>16)&255; p[3]=(v>>24)&255; }
static void seterr(char *err,size_t n,const char *fmt,...){
    if(!err||!n) return;
    va_list ap; va_start(ap,fmt); vsnprintf(err,n,fmt,ap); va_end(ap);
}

static int read_len8(const uint8_t *p, size_t max, size_t *used, uint32_t *out){
    if(max<1) return -1;
    if(p[0]&0x80){ if(max<2) return -1; *out=((uint32_t)(p[0]&0x7f)<<8)|p[1]; *used=2; }
    else { *out=p[0]; *used=1; }
    return 0;
}
static int read_len16(const uint8_t *p, size_t max, size_t *used, uint32_t *out){
    if(max<2) return -1;
    uint32_t v=rd16(p);
    if(v&0x8000){ if(max<4) return -1; *out=((v&0x7fff)<<16)|rd16(p+2); *used=4; }
    else { *out=v; *used=2; }
    return 0;
}
static size_t put_len8(uint8_t *out, uint32_t v){
    if(v>0x7fff) v=0x7fff;
    if(v>0x7f){ out[0]=(uint8_t)(0x80|(v>>8)); out[1]=(uint8_t)(v&255); return 2; }
    out[0]=(uint8_t)v; return 1;
}
static size_t put_len16(uint8_t *out, uint32_t v){
    if(v>0x7fffffff) v=0x7fffffff;
    if(v>0x7fff){ wr16(out,(uint16_t)(0x8000|(v>>16))); wr16(out+2,(uint16_t)(v&0xffff)); return 4; }
    wr16(out,(uint16_t)v); return 2;
}
static uint32_t utf8_to_units(const char *s){
    const unsigned char *p=(const unsigned char*)s; uint32_t n=0;
    while(*p){
        uint32_t cp=0; int extra=0;
        if(*p<0x80){ cp=*p++; }
        else if((*p&0xE0)==0xC0){ cp=*p++&0x1F; extra=1; }
        else if((*p&0xF0)==0xE0){ cp=*p++&0x0F; extra=2; }
        else if((*p&0xF8)==0xF0){ cp=*p++&0x07; extra=3; }
        else { cp=0xFFFD; p++; }
        for(int i=0;i<extra && (*p&0xC0)==0x80;i++){ cp=(cp<<6)|(*p++&0x3F); }
        n += (cp>0xFFFF) ? 2 : 1;
    }
    return n;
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

/* Growable string buffer */
typedef struct { char *p; size_t len, cap; } ABuf;
static int ab_reserve(ABuf *b, size_t extra){
    if(b->len+extra+1<=b->cap) return 0;
    size_t nc=b->cap?b->cap*2:256; while(nc<b->len+extra+1) nc*=2;
    char *np=(char*)realloc(b->p,nc); if(!np) return -1; b->p=np; b->cap=nc; return 0;
}
static void ab_putn(ABuf *b, const char *s, size_t n){ if(ab_reserve(b,n)==0){ memcpy(b->p+b->len,s,n); b->len+=n; b->p[b->len]=0; } }
static void ab_puts(ABuf *b, const char *s){ if(s) ab_putn(b,s,strlen(s)); }
static void ab_putc(ABuf *b, char c){ ab_putn(b,&c,1); }

static int parse_pool(const uint8_t *data, size_t len, size_t off, FWAxmlDoc *doc, char *err, size_t errsz){
    if(off+28>len){ seterr(err,errsz,"字符串池越界"); return -1; }
    const uint8_t *p=data+off;
    if(rd16(p)!=0x0001){ seterr(err,errsz,"不是字符串池"); return -1; }
    uint32_t hs=rd16(p+2), size=rd32(p+4);
    if(hs<28 || off+size>len || size<hs){ seterr(err,errsz,"字符串池大小异常"); return -1; }
    uint32_t count=rd32(p+8), styleCount=rd32(p+12), flags=rd32(p+16);
    uint32_t sstart=rd32(p+20), ststart=rd32(p+24);
    int utf8=(flags&0x100)!=0;
    if((uint64_t)hs+((uint64_t)count+(uint64_t)styleCount)*4 > size){ seterr(err,errsz,"字符串池索引越界"); return -1; }
    if(count>2000000 || styleCount>2000000){ seterr(err,errsz,"字符串数量异常"); return -1; }
    if(count>0 && sstart>=size){ seterr(err,errsz,"字符串池起始偏移异常"); return -1; }
    doc->poolOff=off; doc->poolSize=size; doc->utf8=utf8;
    doc->stringCount=count; doc->styleCount=styleCount;
    doc->strings=(char**)calloc(count?count:1,sizeof(char*));
    if(!doc->strings){ seterr(err,errsz,"内存不足"); return -1; }
    for(uint32_t i=0;i<count;i++){
        uint32_t so=rd32(p+hs+i*4);
        if((uint64_t)sstart+(uint64_t)so>=size){ doc->strings[i]=strdup(""); continue; }
        size_t pos=off+(uint64_t)sstart+(uint64_t)so, end=off+size;
        if(utf8){
            uint32_t dummy=0,u8len=0; size_t used=0;
            if(read_len8(data+pos,end-pos,&used,&dummy)!=0){ doc->strings[i]=strdup(""); continue; }
            pos+=used;
            if(read_len8(data+pos,end-pos,&used,&u8len)!=0){ doc->strings[i]=strdup(""); continue; }
            pos+=used;
            if(pos+u8len>end) u8len=(uint32_t)(end-pos);
            char *s=(char*)malloc(u8len+1); memcpy(s,data+pos,u8len); s[u8len]=0; doc->strings[i]=s;
        } else {
            uint32_t units=0; size_t used=0;
            if(read_len16(data+pos,end-pos,&used,&units)!=0){ doc->strings[i]=strdup(""); continue; }
            pos+=used;
            if(pos+(size_t)units*2>end) units=(uint32_t)((end-pos)/2);
            doc->strings[i]=utf16le_to_utf8(data+pos,units);
        }
    }
    if(styleCount>0 && styleCount<1000000){
        doc->styleOffsets=(uint32_t*)calloc(styleCount,sizeof(uint32_t));
        for(uint32_t i=0;i<styleCount && (uint64_t)hs+((uint64_t)count+(uint64_t)i+1)*4<=size;i++) doc->styleOffsets[i]=rd32(p+hs+((size_t)count+i)*4);
        doc->stylesStartRel=ststart;
        if(ststart<size){ doc->stylesLen=size-ststart; doc->stylesData=(uint8_t*)malloc(doc->stylesLen); memcpy(doc->stylesData,data+off+ststart,doc->stylesLen); }
    }
    return 0;
}

void fw_axml_free(FWAxmlDoc *doc){
    if(!doc) return;
    if(doc->strings){ for(uint32_t i=0;i<doc->stringCount;i++) free(doc->strings[i]); free(doc->strings); }
    free(doc->styleOffsets); free(doc->stylesData); free(doc->resIds);
    if(doc->elements){
        for(int i=0;i<doc->elementCount;i++){
            FWAxmlElement *e=&doc->elements[i]; free(e->tag);
            for(int k=0;k<e->attrCount;k++){ free(e->attrs[k].name); free(e->attrs[k].ns); }
            free(e->attrs);
        }
        free(doc->elements);
    }
    free(doc->data); free(doc);
}

int fw_axml_parse(const uint8_t *buf, size_t len, FWAxmlDoc **outDoc, char *err, size_t errsz){
    if(!buf || len<8 || rd16(buf)!=0x0003 || rd16(buf+2)<8){ seterr(err,errsz,"不是有效的二进制 XML（AXML）文件"); return -1; }
    uint32_t total=rd32(buf+4);
    if(total>len) total=(uint32_t)len;
    if(total<8){ seterr(err,errsz,"AXML 大小异常"); return -1; }
    FWAxmlDoc *doc=(FWAxmlDoc*)calloc(1,sizeof(FWAxmlDoc));
    doc->data=(uint8_t*)malloc(total); memcpy(doc->data,buf,total); doc->len=total;
    int depth=0, cap=64, count=0;
    FWAxmlElement *els=(FWAxmlElement*)calloc(cap,sizeof(FWAxmlElement));
    int rc=0;
    size_t off=rd16(buf+2);
    while(off+8<=total){
        uint16_t type=rd16(buf+off), hs=rd16(buf+off+2); uint32_t cs=rd32(buf+off+4);
        if(cs<8 || off+cs>total){ rc=-1; seterr(err,errsz,"AXML 块大小异常（偏移 0x%zx）",off); break; }
        if(type==0x0001){
            if(parse_pool(buf,total,off,doc,err,errsz)!=0){ rc=-1; break; }
        } else if(type==0x0180){
            uint32_t n=(cs>hs)?(cs-hs)/4:0;
            if(n>0 && n<1000000){
                free(doc->resIds); doc->resIds=NULL; doc->resIdCount=0;
                doc->resIds=(uint32_t*)calloc(n,sizeof(uint32_t));
                if(doc->resIds){
                    doc->resIdCount=(int)n;
                    for(uint32_t i=0;i<n;i++) doc->resIds[i]=rd32(buf+off+hs+i*4);
                }
            }
        } else if(type==0x0102){
            if(!doc->strings){ rc=-1; seterr(err,errsz,"AXML 缺少字符串池"); break; }
            if(hs<16 || off+hs+20>off+cs){ rc=-1; seterr(err,errsz,"元素头大小异常"); break; }
            size_t ext=off+hs;
            uint32_t nameIdx=rd32(buf+ext+4);
            uint16_t attrStart=rd16(buf+ext+8), attrSize=rd16(buf+ext+10), attrCount=rd16(buf+ext+12);
            if(attrSize<20) attrSize=20;
            FWAxmlElement e; memset(&e,0,sizeof(e));
            e.chunkOff=(uint32_t)off; e.depth=depth;
            e.tag = (nameIdx<doc->stringCount) ? strdup(doc->strings[nameIdx]) : strdup("?");
            e.attrCount=0;
            e.attrs=attrCount?(FWAxmlAttr*)calloc(attrCount,sizeof(FWAxmlAttr)):NULL;
            uint16_t parsedAttrs=0;
            for(uint16_t k=0;k<attrCount;k++){
                size_t aoff=off+hs+(size_t)attrStart+(size_t)k*attrSize;
                if(aoff+20>off+cs) break;
                FWAxmlAttr *a=&e.attrs[parsedAttrs];
                a->attrOff=(uint32_t)aoff;
                uint32_t ans=rd32(buf+aoff), anm=rd32(buf+aoff+4), raw=rd32(buf+aoff+8);
                a->nameIdx=anm; a->rawIdx=raw; a->dataType=buf[aoff+15]; a->data=rd32(buf+aoff+16);
                a->name=(anm<doc->stringCount)?strdup(doc->strings[anm]):strdup("?");
                a->ns=(ans!=0xFFFFFFFFu && ans<doc->stringCount)?strdup(doc->strings[ans]):strdup("");
                a->nameResId=(anm<(uint32_t)doc->resIdCount)?doc->resIds[anm]:0;
                parsedAttrs++;
            }
            e.attrCount=parsedAttrs;
            if(parsedAttrs==0 && e.attrs){ free(e.attrs); e.attrs=NULL; }
            if(count>=cap){ cap*=2; els=(FWAxmlElement*)realloc(els,(size_t)cap*sizeof(FWAxmlElement)); }
            els[count++]=e;
            depth++;
            if(depth>4096){ rc=-1; seterr(err,errsz,"AXML 嵌套层级过深"); break; }
        } else if(type==0x0103){
            if(depth>0) depth--;
        }
        off+=cs;
    }
    if(rc!=0){ doc->elements=els; doc->elementCount=count; fw_axml_free(doc); return -1; }
    if(!doc->strings){ free(els); fw_axml_free(doc); seterr(err,errsz,"AXML 缺少字符串池"); return -1; }
    doc->elements=els; doc->elementCount=count;
    *outDoc=doc; return 0;
}

/* ---------- rendering ---------- */

static const char *fix_ns(const FWAxmlAttr *a){
    if(!a->ns || !a->ns[0]) return "";
    if(strcmp(a->ns,"http://schemas.android.com/apk/res/android")==0) return "android";
    if(strcmp(a->ns,"http://schemas.android.com/apk/res-auto")==0) return "app";
    if(strcmp(a->ns,"http://schemas.android.com/apk/tools")==0 || strcmp(a->ns,"http://schemas.android.com/tools")==0) return "tools";
    return "";
}
static char *attr_value_string(const FWAxmlDoc *doc, const FWAxmlAttr *a){
    char tmp[64];
    if(a->dataType==0x03){
        if(a->data<doc->stringCount) return strdup(doc->strings[a->data]);
        if(a->rawIdx<doc->stringCount) return strdup(doc->strings[a->rawIdx]);
        return strdup("");
    }
    switch(a->dataType){
        case 0x01: snprintf(tmp,sizeof(tmp),"@0x%08X",a->data); break;
        case 0x02: snprintf(tmp,sizeof(tmp),"?0x%08X",a->data); break;
        case 0x10: snprintf(tmp,sizeof(tmp),"%d",(int32_t)a->data); break;
        case 0x11: snprintf(tmp,sizeof(tmp),"0x%X",a->data); break;
        case 0x12: return strdup(a->data?"true":"false");
        case 0x04: { float f; memcpy(&f,&a->data,4); snprintf(tmp,sizeof(tmp),"%.7g",f); break; }
        default: snprintf(tmp,sizeof(tmp),"0x%08X",a->data); break;
    }
    return strdup(tmp);
}
static void append_escaped(ABuf *b, const char *s){
    for(const unsigned char *p=(const unsigned char*)(s?s:""); *p; p++){
        switch(*p){
            case '&': ab_puts(b,"&amp;"); break;
            case '<': ab_puts(b,"&lt;"); break;
            case '>': ab_puts(b,"&gt;"); break;
            case '"': ab_puts(b,"&quot;"); break;
            case '\n': ab_puts(b,"&#10;"); break;
            case '\r': ab_puts(b,"&#13;"); break;
            case '\t': ab_puts(b,"&#9;"); break;
            default: ab_putc(b,(char)*p); break;
        }
    }
}
static void append_comment_text(ABuf *b, const char *s){
    for(const char *p=s; p && *p; p++){
        if(*p=='\n' || *p=='\r'){
            if(*p=='\r' && p[1]=='\n') p++;
            ab_putc(b,' ');
            continue;
        }
        if(p[0]=='-' && p[1]=='-'){ ab_puts(b,"- "); p++; continue; }
        ab_putc(b,*p);
    }
}
static void emit_hint_comment(const FWAxmlElement *e, int depth, FWAxmlHintFn hintFn, void *ctx, ABuf *b){
    if(!hintFn) return;
    int any=0;
    for(int k=0;k<e->attrCount;k++){
        const FWAxmlAttr *a=&e->attrs[k];
        char *h=hintFn(ctx,e,a);
        if(!h || !h[0]){ free(h); continue; }
        if(!any){
            for(int t=0;t<depth*4;t++) ab_putc(b,' ');
            ab_puts(b,"<!-- 自动注释（保存时忽略）：");
            any=1;
        } else ab_puts(b,"； ");
        const char *pfx=fix_ns(a);
        if(pfx[0]){ ab_puts(b,pfx); ab_putc(b,':'); }
        ab_puts(b,a->name);
        ab_puts(b,"：");
        append_comment_text(b,h);
        free(h);
    }
    if(any) ab_puts(b," -->\n");
}
static void render_element(const FWAxmlDoc *doc, int *ip, int depth, ABuf *b, FWAxmlHintFn hintFn, void *ctx){
    int i=(*ip)++;
    const FWAxmlElement *e=&doc->elements[i];
    emit_hint_comment(e,depth,hintFn,ctx,b);
    for(int k=0;k<depth*4;k++) ab_putc(b,' ');
    ab_putc(b,'<'); ab_puts(b,e->tag);
    for(int k=0;k<e->attrCount;k++){
        const FWAxmlAttr *a=&e->attrs[k];
        ab_putc(b,'\n');
        for(int s=0;s<depth*4+8;s++) ab_putc(b,' ');
        const char *pfx=fix_ns(a);
        if(pfx[0]){ ab_puts(b,pfx); ab_putc(b,':'); }
        ab_puts(b,a->name);
        ab_puts(b,"=\"");
        char *v=attr_value_string(doc,a);
        append_escaped(b,v); free(v);
        ab_putc(b,'"');
    }
    if(*ip<doc->elementCount && doc->elements[*ip].depth>e->depth){
        ab_puts(b,">\n");
        while(*ip<doc->elementCount && doc->elements[*ip].depth>e->depth) render_element(doc,ip,depth+1,b,hintFn,ctx);
        for(int k=0;k<depth*4;k++) ab_putc(b,' ');
        ab_puts(b,"</"); ab_puts(b,e->tag); ab_puts(b,">\n");
    } else {
        ab_puts(b," />\n");
    }
}

char *fw_axml_to_text(const FWAxmlDoc *doc){
    if(!doc) return NULL;
    ABuf b; memset(&b,0,sizeof(b));
    ab_puts(&b,"<?xml version=\"1.0\" encoding=\"utf-8\"?>\n");
    int ip=0;
    while(ip<doc->elementCount) render_element(doc,&ip,0,&b,NULL,NULL);
    if(!b.p) b.p=strdup("");
    return b.p;
}

char *fw_axml_to_text_annotated(const FWAxmlDoc *doc, FWAxmlHintFn hintFn, void *ctx){
    if(!doc) return NULL;
    ABuf b; memset(&b,0,sizeof(b));
    ab_puts(&b,"<?xml version=\"1.0\" encoding=\"utf-8\"?>\n");
    ab_puts(&b,"<!-- 自动注释：本文件由二进制 AXML 转成可读文本，可以直接修改属性值（字符串 / 数字 / true·false / @0x 资源引用）；不能增删节点、属性或改标签名。下面的注释仅用于提示，保存时会被自动忽略，留着或删掉都可以。 -->\n");
    int ip=0;
    while(ip<doc->elementCount) render_element(doc,&ip,0,&b,hintFn,ctx);
    if(!b.p) b.p=strdup("");
    return b.p;
}

/* ---------- parsing edited XML text ---------- */

typedef struct {
    char *tag;
    int attrCount;
    char **attrNames;
    char **attrVals;
} FWAxmlPNode;

static void pnodes_free(FWAxmlPNode *n, int count){
    if(!n) return;
    for(int i=0;i<count;i++){
        free(n[i].tag);
        for(int k=0;k<n[i].attrCount;k++){ free(n[i].attrNames[k]); free(n[i].attrVals[k]); }
        free(n[i].attrNames); free(n[i].attrVals);
    }
    free(n);
}
static int is_ws(char c){ return c==' '||c=='\t'||c=='\r'||c=='\n'; }
static const char *xml_local_name(const char *s){
    const char *c=strrchr(s,':'); return c?c+1:s;
}
static void append_unescaped(ABuf *b, const char **pp, char quote){
    const char *p=*pp;
    while(*p && *p!=quote){
        if(*p=='&'){
            const char *semi=strchr(p,';');
            if(semi){
                size_t n=(size_t)(semi-(p+1));
                char ent[16]; if(n<sizeof(ent)){
                    memcpy(ent,p+1,n); ent[n]=0;
                    if(strcmp(ent,"amp")==0) ab_putc(b,'&');
                    else if(strcmp(ent,"lt")==0) ab_putc(b,'<');
                    else if(strcmp(ent,"gt")==0) ab_putc(b,'>');
                    else if(strcmp(ent,"quot")==0) ab_putc(b,'"');
                    else if(strcmp(ent,"apos")==0) ab_putc(b,'\'');
                    else if(ent[0]=='#'){ unsigned long cp=(ent[1]=='x'||ent[1]=='X')?strtoul(ent+2,NULL,16):strtoul(ent+1,NULL,10); if(cp>0x10FFFF || (cp>=0xD800 && cp<=0xDFFF)) cp=0xFFFD; if(cp<0x80) ab_putc(b,(char)cp); else if(cp<0x800){ ab_putc(b,(char)(0xC0|(cp>>6))); ab_putc(b,(char)(0x80|(cp&0x3F))); } else if(cp<0x10000){ ab_putc(b,(char)(0xE0|(cp>>12))); ab_putc(b,(char)(0x80|((cp>>6)&0x3F))); ab_putc(b,(char)(0x80|(cp&0x3F))); } else { ab_putc(b,(char)(0xF0|(cp>>18))); ab_putc(b,(char)(0x80|((cp>>12)&0x3F))); ab_putc(b,(char)(0x80|((cp>>6)&0x3F))); ab_putc(b,(char)(0x80|(cp&0x3F))); } }
                    else { ab_putn(b,p,(size_t)(semi-p+1)); }
                    p=semi+1; continue;
                }
            }
        }
        ab_putc(b,*p++);
    }
    *pp=p;
}

static int parse_xml_text(const char *text, FWAxmlPNode **outNodes, int *outCount, char *err, size_t errsz){
    const char *p=text; int cap=64, count=0;
    FWAxmlPNode *nodes=(FWAxmlPNode*)calloc((size_t)cap,sizeof(FWAxmlPNode));
    int depth=0, openCount=0;
    while(*p){
        if(*p!='<'){
            p++;
            continue;
        }
        if(p[1]=='?'){
            const char *e=strstr(p+2,"?>"); if(!e){ pnodes_free(nodes,count); seterr(err,errsz,"XML 处理指令未闭合"); return -1; }
            p=e+2; continue;
        }
        if(p[1]=='!'){
            if(strncmp(p,"<!--",4)==0){ const char *e=strstr(p+4,"-->"); if(!e){ pnodes_free(nodes,count); seterr(err,errsz,"XML 注释未闭合"); return -1; } p=e+3; continue; }
            const char *e=strchr(p,'>'); if(!e) break; p=e+1; continue;
        }
        if(p[1]=='/'){
            p+=2;
            while(is_ws(*p)) p++;
            const char *ns=p; while(*p && *p!='>' && !is_ws(*p)) p++;
            (void)ns;
            while(*p && *p!='>') p++;
            if(*p=='>') p++;
            if(depth>0){ depth--; openCount--; }
            continue;
        }
        p++; /* '<' */
        if(count>=cap){ cap*=2; if(cap>500000){ pnodes_free(nodes,count); seterr(err,errsz,"节点数量过多"); return -1; } nodes=(FWAxmlPNode*)realloc(nodes,(size_t)cap*sizeof(FWAxmlPNode)); }
        FWAxmlPNode *nd=&nodes[count]; memset(nd,0,sizeof(*nd));
        const char *ts=p; while(*p && !is_ws(*p) && *p!='>' && *p!='/' && *p!='<') p++;
        size_t tlen=(size_t)(p-ts);
        char *rawtag=(char*)malloc(tlen+1); memcpy(rawtag,ts,tlen); rawtag[tlen]=0;
        nd->tag=strdup(xml_local_name(rawtag)); free(rawtag);
        int ac=0, acap=4;
        char **names=(char**)calloc((size_t)acap,sizeof(char*));
        char **vals=(char**)calloc((size_t)acap,sizeof(char*));
        int selfClose=0; int bad=0;
        while(*p){
            while(is_ws(*p)) p++;
            if(*p=='>'){ p++; break; }
            if(*p=='/' && p[1]=='>'){ p+=2; selfClose=1; break; }
            if(!*p){ bad=1; break; }
            const char *as=p; while(*p && !is_ws(*p) && *p!='=' && *p!='>' && *p!='/') p++;
            size_t alen=(size_t)(p-as);
            if(alen==0){ bad=1; break; }
            char *rawname=(char*)malloc(alen+1); memcpy(rawname,as,alen); rawname[alen]=0;
            while(is_ws(*p)) p++;
            if(*p!='='){ free(rawname); bad=1; break; }
            p++; while(is_ws(*p)) p++;
            if(*p!='"' && *p!='\''){ free(rawname); bad=1; break; }
            char q=*p++;
            ABuf vb; memset(&vb,0,sizeof(vb));
            append_unescaped(&vb,&p,q);
            if(*p!=q){ free(rawname); free(vb.p); bad=1; break; }
            p++;
            if(ac>=acap){ acap*=2; names=(char**)realloc(names,(size_t)acap*sizeof(char*)); vals=(char**)realloc(vals,(size_t)acap*sizeof(char*)); }
            names[ac]=strdup(xml_local_name(rawname)); free(rawname);
            vals[ac]=vb.p?vb.p:strdup("");
            ac++;
        }
        if(bad){
            char badtag[160];
            snprintf(badtag,sizeof(badtag),"%s",nd->tag?nd->tag:"?");
            free(nd->tag); nd->tag=NULL;
            for(int k=0;k<ac;k++){ free(names[k]); free(vals[k]); }
            free(names); free(vals);
            pnodes_free(nodes,count);
            seterr(err,errsz,"XML 语法错误（第 %d 个节点 <%s> 附近）",count+1,badtag);
            return -1;
        }
        nd->attrCount=ac; nd->attrNames=names; nd->attrVals=vals;
        count++;
        if(!selfClose){ depth++; openCount++; }
        if(openCount>10000){ pnodes_free(nodes,count); seterr(err,errsz,"XML 嵌套过深"); return -1; }
    }
    *outNodes=nodes; *outCount=count; return 0;
}

/* ---------- rebuilding string pool ---------- */

static uint32_t find_or_add_string(char ***arr, uint32_t *count, uint32_t *cap, const char *s){
    for(uint32_t i=0;i<*count;i++) if(strcmp((*arr)[i],s)==0) return i;
    if(*count>=*cap){ *cap=*cap?*cap*2:64; *arr=(char**)realloc(*arr,(size_t)*cap*sizeof(char*)); }
    (*arr)[*count]=strdup(s);
    (*count)++;
    return *count-1;
}

static int build_pool(const FWAxmlDoc *doc, char **strings, uint32_t count, uint8_t **outPool, size_t *outLen, char *err, size_t errsz){
    size_t sdataCap=256, sdataLen=0;
    uint8_t *sdata=(uint8_t*)malloc(sdataCap);
    uint32_t *offs=(uint32_t*)calloc(count?count:1,sizeof(uint32_t));
    for(uint32_t i=0;i<count;i++){
        const char *s=strings[i]?strings[i]:"";
        offs[i]=(uint32_t)sdataLen;
        if(doc->utf8){
            uint32_t u16=utf8_to_units(s);
            size_t nb=strlen(s);
            if(sdataCap<sdataLen+12+nb){ while(sdataCap<sdataLen+12+nb) sdataCap*=2; sdata=(uint8_t*)realloc(sdata,sdataCap); }
            sdataLen+=put_len8(sdata+sdataLen,u16);
            sdataLen+=put_len8(sdata+sdataLen,(uint32_t)nb);
            memcpy(sdata+sdataLen,s,nb); sdataLen+=nb; sdata[sdataLen++]=0;
        } else {
            uint32_t units=utf8_to_units(s);
            if(sdataCap<sdataLen+8+(size_t)units*4){ while(sdataCap<sdataLen+8+(size_t)units*4) sdataCap*=2; sdata=(uint8_t*)realloc(sdata,sdataCap); }
            sdataLen+=put_len16(sdata+sdataLen,units);
            size_t w=utf8_to_utf16le(s,sdata+sdataLen,(size_t)units*2); sdataLen+=w;
            sdata[sdataLen++]=0; sdata[sdataLen++]=0;
        }
    }
    while(sdataLen%4){ if(sdataLen+1>sdataCap){ sdataCap*=2; sdata=(uint8_t*)realloc(sdata,sdataCap); } sdata[sdataLen++]=0; }
    uint32_t styleCount=doc->styleCount;
    size_t stringsStart=28+((size_t)count+styleCount)*4;
    size_t stylesStart=stringsStart+sdataLen;
    size_t stylesLen=(styleCount>0 && doc->stylesData)?doc->stylesLen:0;
    size_t poolLen=stylesStart+stylesLen;
    while(poolLen%4) poolLen++;
    uint8_t *pool=(uint8_t*)calloc(1,poolLen);
    if(!pool){ free(sdata); free(offs); seterr(err,errsz,"内存不足"); return -1; }
    wr16(pool,0x0001); wr16(pool+2,28); wr32(pool+4,(uint32_t)poolLen);
    wr32(pool+8,count); wr32(pool+12,styleCount); wr32(pool+16,doc->utf8?0x100:0);
    wr32(pool+20,(uint32_t)stringsStart); wr32(pool+24,(uint32_t)(styleCount>0?stylesStart:0));
    for(uint32_t i=0;i<count;i++) wr32(pool+28+i*4,offs[i]);
    for(uint32_t i=0;i<styleCount;i++) wr32(pool+28+((size_t)count+i)*4, doc->styleOffsets?doc->styleOffsets[i]:0);
    memcpy(pool+stringsStart,sdata,sdataLen);
    if(stylesLen) memcpy(pool+stylesStart,doc->stylesData,stylesLen);
    free(sdata); free(offs);
    *outPool=pool; *outLen=poolLen; return 0;
}

static int apply_nodes(const FWAxmlDoc *doc, FWAxmlPNode *pnodes, int pcount, uint8_t **outData, size_t *outLen, char *err, size_t errsz){
    if(pcount!=doc->elementCount){
        pnodes_free(pnodes,pcount);
        seterr(err,errsz,"节点数量不一致（原有 %d 个节点，现在 %d 个）：这里只能修改属性值，不能增删节点",doc->elementCount,pcount);
        return -1;
    }
    uint8_t *base=(uint8_t*)malloc(doc->len); memcpy(base,doc->data,doc->len);
    uint32_t cap=doc->stringCount+32, scount=doc->stringCount;
    char **strings=(char**)calloc(cap,sizeof(char*));
    for(uint32_t i=0;i<doc->stringCount;i++) strings[i]=strdup(doc->strings[i]?doc->strings[i]:"");
    int rc=0;
    for(int i=0;i<doc->elementCount && rc==0;i++){
        const FWAxmlElement *e=&doc->elements[i]; FWAxmlPNode *n=&pnodes[i];
        if(strcmp(n->tag,e->tag)!=0){
            seterr(err,errsz,"第 %d 个节点标签不一致：原 <%s>，现 <%s>（不支持改标签名）",i+1,e->tag,n->tag); rc=-1; break;
        }
        if(n->attrCount!=e->attrCount){
            seterr(err,errsz,"节点 <%s> 的属性数量不一致（原 %d 个，现 %d 个）：不支持增删属性",e->tag,e->attrCount,n->attrCount); rc=-1; break;
        }
        for(int k=0;k<e->attrCount && rc==0;k++){
            const FWAxmlAttr *a=&e->attrs[k];
            if(strcmp(n->attrNames[k],a->name)!=0){
                seterr(err,errsz,"节点 <%s> 第 %d 个属性名不一致：原 %s，现 %s",e->tag,k+1,a->name,n->attrNames[k]); rc=-1; break;
            }
            char *oldv=attr_value_string(doc,a);
            int changed=(strcmp(oldv,n->attrVals[k])!=0);
            free(oldv);
            if(!changed) continue;
            const char *nv=n->attrVals[k];
            uint32_t newData=a->data; int ok=1; char *end=NULL;
            switch(a->dataType){
                case 0x03: {
                    uint32_t idx=find_or_add_string(&strings,&scount,&cap,nv);
                    wr32(base+a->attrOff+8,idx);
                    wr32(base+a->attrOff+16,idx);
                    continue;
                }
                case 0x01: {
                    const char *s=nv; while(is_ws(*s)) s++;
                    if(*s!='@' && (*s<'0'||*s>'9')){   /* 引用改成直接文字 */
                        uint32_t idx=find_or_add_string(&strings,&scount,&cap,nv);
                        wr32(base+a->attrOff+8,idx); base[a->attrOff+15]=0x03; wr32(base+a->attrOff+16,idx); continue;
                    }
                    if(*s=='@') s++;
                    if(*s=='+') ok=0;
                    else { unsigned long long v=strtoull(s,&end,0); if(!end || *end || (end==s)) ok=0; else newData=(uint32_t)v; }
                    break;
                }
                case 0x02: {
                    const char *s=nv; while(is_ws(*s)) s++;
                    if(*s=='?') s++;
                    unsigned long long v=strtoull(s,&end,0); if(!end || *end || end==s) ok=0; else newData=(uint32_t)v;
                    break;
                }
                case 0x10: {
                    char *s=(char*)nv; while(is_ws(*s)) s++;
                    long long v=strtoll(s,&end,0); if(!end || *end || end==s) ok=0; else newData=(uint32_t)(int32_t)v;
                    break;
                }
                case 0x11: {
                    char *s=(char*)nv; while(is_ws(*s)) s++;
                    unsigned long long v=strtoull(s,&end,0); if(!end || *end || end==s) ok=0; else newData=(uint32_t)v;
                    break;
                }
                case 0x12: {
                    char *s=(char*)nv; while(is_ws(*s)) s++;
                    if(strcmp(s,"true")==0 || strcmp(s,"1")==0) newData=1;
                    else if(strcmp(s,"false")==0 || strcmp(s,"0")==0) newData=0;
                    else ok=0;
                    break;
                }
                case 0x04: {
                    char *s=(char*)nv; while(is_ws(*s)) s++;
                    float f=strtof(s,&end); if(!end || *end || end==s) ok=0;
                    else { uint32_t u; memcpy(&u,&f,4); newData=u; }
                    break;
                }
                default: {
                    char *s=(char*)nv; while(is_ws(*s)) s++;
                    unsigned long long v=strtoull(s,&end,0); if(!end || *end || end==s) ok=0; else newData=(uint32_t)v;
                    break;
                }
            }
            if(!ok){
                seterr(err,errsz,"节点 <%s> 的属性 %s 的值 \"%s\" 格式无效（类型 0x%02X）",e->tag,a->name,nv,a->dataType);
                rc=-1; break;
            }
            uint32_t rawIdx=find_or_add_string(&strings,&scount,&cap,nv);
            wr32(base+a->attrOff+8,rawIdx);
            wr32(base+a->attrOff+16,newData);
        }
    }
    uint8_t *out=NULL; size_t outSize=0;
    if(rc==0){
        uint8_t *pool=NULL; size_t poolLen=0;
        if(build_pool(doc,strings,scount,&pool,&poolLen,err,errsz)!=0){ rc=-1; }
        else {
            size_t newLen=doc->len-doc->poolSize+poolLen;
            out=(uint8_t*)malloc(newLen);
            memcpy(out,base,doc->poolOff);
            memcpy(out+doc->poolOff,pool,poolLen);
            memcpy(out+doc->poolOff+poolLen,base+doc->poolOff+doc->poolSize,doc->len-(doc->poolOff+doc->poolSize));
            wr32(out+4,(uint32_t)newLen);
            outSize=newLen; free(pool);
        }
    }
    free(base);
    for(uint32_t i=0;i<scount;i++) free(strings[i]);
    free(strings);
    pnodes_free(pnodes,pcount);
    if(rc!=0) return -1;
    *outData=out; *outLen=outSize; return 0;
}

int fw_axml_apply_text(const FWAxmlDoc *doc, const char *newText, uint8_t **outData, size_t *outLen, char *err, size_t errsz){
    if(!doc || !newText || !doc->data || doc->poolOff+doc->poolSize>doc->len){ seterr(err,errsz,"AXML 文档无效"); return -1; }
    FWAxmlPNode *pnodes=NULL; int pcount=0;
    if(parse_xml_text(newText,&pnodes,&pcount,err,errsz)!=0) return -1;
    return apply_nodes(doc,pnodes,pcount,outData,outLen,err,errsz);
}
char *fw_axml_value(const FWAxmlDoc *doc, int element, int attr){ return attr_value_string(doc,&doc->elements[element].attrs[attr]); }
/* 按下标改属性值，不经过文本解析 */
int fw_axml_apply_edits(const FWAxmlDoc *doc, const FWAxmlEdit *edits, int count, uint8_t **outData, size_t *outLen, char *err, size_t errsz){
    int n=doc->elementCount; FWAxmlPNode *p=(FWAxmlPNode*)calloc(n,sizeof(*p));
    for(int i=0;i<n;i++){ const FWAxmlElement *e=&doc->elements[i]; p[i].tag=strdup(e->tag); p[i].attrCount=e->attrCount;
        p[i].attrNames=(char**)calloc(e->attrCount+1,sizeof(char*)); p[i].attrVals=(char**)calloc(e->attrCount+1,sizeof(char*));
        for(int k=0;k<e->attrCount;k++){ p[i].attrNames[k]=strdup(e->attrs[k].name); p[i].attrVals[k]=attr_value_string(doc,&e->attrs[k]); } }
    for(int i=0;i<count;i++){ char **v=&p[edits[i].element].attrVals[edits[i].attr]; free(*v); *v=strdup(edits[i].value); }
    return apply_nodes(doc,p,n,outData,outLen,err,errsz);
}

/* ---------- manifest icon / references ---------- */

static void scan_refs(const FWAxmlDoc *doc, uint32_t *out, int cap, int *count, int filterIcon){
    for(int i=0;i<doc->elementCount;i++){
        const FWAxmlElement *e=&doc->elements[i];
        if(filterIcon && strcmp(e->tag,"application")!=0) continue;
        for(int k=0;k<e->attrCount;k++){
            const FWAxmlAttr *a=&e->attrs[k];
            if(filterIcon){
                int isIcon=(a->nameResId==0x01010002u) || (a->name && strcmp(a->name,"icon")==0);
                if(!isIcon) continue;
                if(a->dataType==0x01 && a->data!=0){
                    int dup=0; for(int j=0;j<*count;j++) if(out[j]==a->data){ dup=1; break; }
                    if(!dup && *count<cap) out[(*count)++]=a->data;
                }
                continue;
            }
            if(a->dataType==0x01 && a->data!=0){
                int dup=0; for(int j=0;j<*count;j++) if(out[j]==a->data){ dup=1; break; }
                if(!dup && *count<cap) out[(*count)++]=a->data;
            }
        }
    }
}
uint32_t fw_axml_manifest_icon(const uint8_t *buf, size_t len){
    FWAxmlDoc *doc=NULL; char err[256]={0};
    if(fw_axml_parse(buf,len,&doc,err,sizeof(err))!=0) return 0;
    uint32_t refs[4]; int n=0;
    scan_refs(doc,refs,4,&n,1);
    fw_axml_free(doc);
    return n>0?refs[0]:0;
}
int fw_axml_collect_ref_values(const uint8_t *buf, size_t len, uint32_t *out, int cap){
    FWAxmlDoc *doc=NULL; char err[256]={0};
    if(!out || cap<=0 || fw_axml_parse(buf,len,&doc,err,sizeof(err))!=0) return 0;
    int n=0; scan_refs(doc,out,cap,&n,0);
    fw_axml_free(doc);
    return n;
}
