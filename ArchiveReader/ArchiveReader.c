#include "ArchiveReader.h"
#include <zlib.h>
#include <stdlib.h>
#include <string.h>
#define NBT_MAX_LOG (32ULL * 1024 * 1024)
#define NBT_MAX_INFLATED (4ULL * 1024 * 1024 * 1024)
#define NBT_MAX_MEMBERS 100000
#define NBT_MAX_LOGS 8

static int read_exact(gzFile file, uint8_t *dst, size_t count, uint64_t *total) {
    if (count > NBT_MAX_INFLATED - *total) return -3;
    while (count) {
        unsigned part = count > 65536 ? 65536 : (unsigned)count;
        int got = gzread(file,dst,part);
        if (got <= 0) return -1;
        dst += got; count -= (size_t)got; *total += (uint64_t)got;
    }
    return 0;
}
static int skip_bytes(gzFile file,uint64_t count,uint64_t *total) {
    uint8_t buffer[32768];
    if (count > NBT_MAX_INFLATED - *total) return -3;
    while (count) {
        size_t n = count > sizeof buffer ? sizeof buffer : (size_t)count;
        int r = read_exact(file,buffer,n,total);
        if (r) return r;
        count -= n;
    }
    return 0;
}
static int octal(const uint8_t *p,size_t n,uint64_t *out) {
    uint64_t value=0; size_t i=0; int digits=0;
    while (i<n && p[i]==' ') ++i;
    while (i<n && p[i]>='0' && p[i]<='7') {
        if (value > (UINT64_MAX-7)/8) return -1;
        value=value*8+(p[i++]-'0'); digits=1;
    }
    while (i<n && (p[i]==0 || p[i]==' ')) ++i;
    if (!digits || i!=n) return -1;
    *out=value; return 0;
}
static int is_pklg(const uint8_t *name,size_t n) {
    size_t len=0; while(len<n && name[len]) ++len;
    const char suffix[]=".pklg";
    if (len<5) return 0;
    for(size_t i=0;i<5;i++) {
        uint8_t c=name[len-5+i];
        if(c>='A' && c<='Z') c=(uint8_t)(c+32);
        if(c!=(uint8_t)suffix[i]) return 0;
    }
    return 1;
}
static int drain_zero_padding(gzFile file,uint64_t *total) {
    uint8_t bytes[32768];
    for (;;) {
        int n=gzread(file,bytes,sizeof bytes);
        if(n<0) return -1;
        if(n==0) {
            int err=Z_OK; (void)gzerror(file,&err);
            return (gzeof(file) && (err==Z_OK || err==Z_STREAM_END)) ? 0 : -1;
        }
        if((uint64_t)n>NBT_MAX_INFLATED-*total) return -3;
        *total+=(uint64_t)n;
        for(int i=0;i<n;i++) if(bytes[i]!=0) return -2;
    }
}
int nbt_visit_pklg(const char *path,nbt_pklg_callback callback,void *context) {
    if(!path || !callback) return -1;
    gzFile file=gzopen(path,"rb"); if(!file) return -1;
    uint8_t header[512]; uint64_t total=0; unsigned found=0;
    int result=-3;
    for(unsigned member=0;member<NBT_MAX_MEMBERS;member++) {
        result=read_exact(file,header,sizeof header,&total); if(result) break;
        int zero=1; for(size_t i=0;i<512;i++) if(header[i]) { zero=0; break; }
        if(zero) {
            // Require standard two zero end blocks; never trust a partial archive.
            result=read_exact(file,header,sizeof header,&total);
            if(result) break;
            for(size_t i=0;i<512;i++) if(header[i]) { result=-2; break; }
            if(!result) result=drain_zero_padding(file,&total);
            break;
        }
        uint64_t size=0,check=0,sum=0;
        for(size_t i=0;i<512;i++) sum += i>=148 && i<156 ? 32 : header[i];
        if(octal(header+148,8,&check) || sum!=check || octal(header+124,12,&size)) { result=-2; break; }
        if(size>NBT_MAX_INFLATED-total) { result=-3; break; }
        int regular=header[156]==0 || header[156]=='0';
        if(regular && is_pklg(header,100)) {
            if(size==0 || size>NBT_MAX_LOG) { result=-3; break; }
            if(++found>NBT_MAX_LOGS) { result=-3; break; }
            uint8_t *bytes=malloc((size_t)size);
            if(!bytes) { result=-3; break; }
            result=read_exact(file,bytes,(size_t)size,&total);
            if(!result && callback(bytes,(size_t)size,context)!=0) result=-4;
            // Raw contents were never written to disk or passed to network code.
            free(bytes);
            if(result) break;
        } else {
            result=skip_bytes(file,size,&total); if(result) break;
        }
        result=skip_bytes(file,(512-(size%512))%512,&total); if(result) break;
        result=-3; // No valid end-of-archive yet.
    }
    if(gzclose(file)!=Z_OK && result==0) result=-1;
    return result;
}

static int decimal(const uint8_t *p,size_t n,uint64_t *out) {
    uint64_t value=0;
    if(!n) return -2;
    for(size_t i=0;i<n;i++) {
        if(p[i]<'0'||p[i]>'9'||value>(UINT64_MAX-9)/10) return -2;
        value=value*10+(p[i]-'0');
    }
    *out=value;return 0;
}
static int pax(const uint8_t *p,size_t n,char *name,uint64_t *size,int *has_size,int global) {
    size_t at=0;
    while(at<n) {
        size_t space=at;
        while(space<n && p[space]!=' ') space++;
        uint64_t len=0;
        if(space==n||decimal(p+at,space-at,&len)||len>n-at||len<=space-at+2) return -2;
        size_t end=at+(size_t)len;
        if(p[end-1]!='\n') return -2;
        size_t key=space+1,eq=key;
        while(eq<end-1 && p[eq]!='=') eq++;
        if(eq==end-1) return -2;
        size_t count=end-eq-2;
        if(eq-key==4 && !memcmp(p+key,"path",4)) {
            if(global||count==0||count>=4096||memchr(p+eq+1,0,count)) return -2;
            memcpy(name,p+eq+1,count);name[count]=0;
        }
        if(eq-key==4 && !memcmp(p+key,"size",4)) {
            if(global||decimal(p+eq+1,count,size)) return -2;
            *has_size=1;
        }
        /* Sparse files cannot be reconstructed by treating stored extents as a full log. */
        if(eq-key>=10 && !memcmp(p+key,"GNU.sparse",10)) return -2;
        at=end;
    }
    return 0;
}
int nbt_stream_pklg(const char *path,nbt_stream_callback callback,void *context) {
    if(!path||!callback) return -1;
    gzFile file=gzopen(path,"rb");if(!file) return -1;
    uint8_t h[512],buffer[65536];char name[4096]={0};
    uint64_t total=0,pax_size=0;int has_size=0,pending=0,found=0,result=-3;
    for(unsigned member=0;member<NBT_MAX_MEMBERS;member++) {
        result=read_exact(file,h,512,&total);if(result) break;
        int zero=1;for(size_t i=0;i<512;i++) if(h[i]) {zero=0;break;}
        if(zero) {
            if(pending){result=-2;break;}
            result=read_exact(file,h,512,&total);if(result) break;
            for(size_t i=0;i<512;i++) if(h[i]){result=-2;break;}
            if(!result)result=drain_zero_padding(file,&total);
            break;
        }
        uint64_t size=0,check=0,sum=0;
        for(size_t i=0;i<512;i++) sum+=i>=148&&i<156?32:h[i];
        if(octal(h+148,8,&check)||sum!=check||octal(h+124,12,&size)){result=-2;break;}
        if(h[156]=='x'||h[156]=='g'||h[156]=='L') {
            if(size==0||size>65536){result=-3;break;}
            result=read_exact(file,buffer,(size_t)size,&total);if(result)break;
            if(h[156]=='L') {
                if(size>=sizeof name){result=-3;break;}
                memcpy(name,buffer,(size_t)size);name[size]=0;pending=1;
            } else {
                result=pax(buffer,(size_t)size,name,&pax_size,&has_size,h[156]=='g');
                if(result)break;
                if(h[156]=='x')pending=1;
            }
            result=skip_bytes(file,(512-size%512)%512,&total);if(result)break;
            result=-3;continue;
        }
        if(has_size)size=pax_size;
        if(size>NBT_MAX_INFLATED-total){result=-3;break;}
        int selected=(h[156]==0||h[156]=='0') &&
            (name[0]?is_pklg((const uint8_t*)name,sizeof name):is_pklg(h,100));
        name[0]=0;has_size=0;pending=0;
        if(selected) {
            if(!size||size>256ULL*1024*1024||++found>64){result=-3;break;}
            if(callback(0,NULL,0,context)){result=-4;break;}
            uint64_t left=size;
            while(left) {
                size_t part=left>sizeof buffer?sizeof buffer:(size_t)left;
                result=read_exact(file,buffer,part,&total);if(result)break;
                if(callback(1,buffer,part,context)){result=-4;break;}
                left-=part;
            }
            if(result)break;
            if(callback(2,NULL,0,context)){result=-4;break;}
        } else {result=skip_bytes(file,size,&total);if(result)break;}
        result=skip_bytes(file,(512-size%512)%512,&total);if(result)break;
        result=-3;
    }
    if(gzclose(file)!=Z_OK&&result==0)result=-1;
    return result;
}
