#include "ArchiveReader.h"
#include <zlib.h>
#include <stdlib.h>
#include <string.h>
#define NBT_MAX_LOG (32ULL * 1024 * 1024)
#define NBT_MAX_INFLATED (1024ULL * 1024 * 1024)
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
