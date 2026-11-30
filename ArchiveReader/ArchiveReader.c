#include "ArchiveReader.h"
#include <zlib.h>
#include <stdlib.h>
#include <string.h>
#include <stdio.h>
#define NBT_MAX_LOG (32ULL * 1024 * 1024)
#define NBT_MAX_INFLATED (4ULL * 1024 * 1024 * 1024)
#define NBT_MAX_MEMBERS 100000
#define NBT_MAX_LOGS 8

static int check_gzip_stream(const char *path,nbt_cancel_callback cb,void *ctx);
/* gzread transparently accepts a gzip stream followed by non-gzip garbage.
 * Use the same strict compressed-member validation as the container checker
 * before any provisional log callback. Plain TAR padding is still validated
 * by the TAR reader; genuine concatenated gzip members remain supported. */
static int check_optional_gzip(const char *path,nbt_cancel_callback cb,void *ctx) {
    if(cb && cb(ctx))return -4;
    FILE *f=fopen(path,"rb");if(!f)return -1;
    uint8_t magic[2];size_t n=fread(magic,1,sizeof magic,f);
    int error=ferror(f);fclose(f);
    if(error)return -1;
    if(n!=sizeof magic)return -2;
    return magic[0]==0x1f && magic[1]==0x8b ? check_gzip_stream(path,cb,ctx) : 0;
}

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
    int validation=check_optional_gzip(path,NULL,NULL);if(validation)return validation;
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
static int check_cancel(nbt_cancel_callback cb,void *ctx);
static int check_skip(gzFile f,uint64_t count,uint64_t *total,nbt_cancel_callback cb,void *ctx);
static int stream_drain_padding(gzFile file,uint64_t *total,nbt_cancel_callback cb,void *ctx){
    uint8_t bytes[32768];
    for(;;){
        if(check_cancel(cb,ctx))return -4;
        int n=gzread(file,bytes,sizeof bytes);if(n<0)return -1;
        if(!n){int err=Z_OK;(void)gzerror(file,&err);return gzeof(file)&&(err==Z_OK||err==Z_STREAM_END)?0:-1;}
        if((uint64_t)n>NBT_MAX_INFLATED-*total)return -3;
        *total+=(uint64_t)n;
        for(int i=0;i<n;i++)if(bytes[i])return -2;
    }
}
int nbt_stream_pklg_cancel(const char *path,nbt_stream_callback callback,void *context,nbt_cancel_callback cancelled,void *cancel_context) {
    if(!path||!callback) return -1;
    int validation=check_optional_gzip(path,cancelled,cancel_context);if(validation)return validation;
    gzFile file=gzopen(path,"rb");if(!file) return -1;
    uint8_t h[512],buffer[65536];char name[4096]={0};
    uint64_t total=0,pax_size=0;int has_size=0,pending=0,found=0,result=-3;
    for(unsigned member=0;member<NBT_MAX_MEMBERS;member++) {
        if(check_cancel(cancelled,cancel_context)){result=-4;break;}
        result=read_exact(file,h,512,&total);if(result) break;
        int zero=1;for(size_t i=0;i<512;i++) if(h[i]) {zero=0;break;}
        if(zero) {
            if(pending){result=-2;break;}
            result=read_exact(file,h,512,&total);if(result) break;
            for(size_t i=0;i<512;i++) if(h[i]){result=-2;break;}
            if(!result)result=stream_drain_padding(file,&total,cancelled,cancel_context);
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
            result=check_skip(file,(512-size%512)%512,&total,cancelled,cancel_context);if(result)break;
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
                if(check_cancel(cancelled,cancel_context)){result=-4;break;}
                size_t part=left>sizeof buffer?sizeof buffer:(size_t)left;
                result=read_exact(file,buffer,part,&total);if(result)break;
                if(callback(1,buffer,part,context)){result=-4;break;}
                left-=part;
            }
            if(result)break;
            if(callback(2,NULL,0,context)){result=-4;break;}
        } else {result=check_skip(file,size,&total,cancelled,cancel_context);if(result)break;}
        result=check_skip(file,(512-size%512)%512,&total,cancelled,cancel_context);if(result)break;
        result=-3;
    }
    if(gzclose(file)!=Z_OK&&result==0)result=-1;
    return result;
}
int nbt_stream_pklg(const char *path,nbt_stream_callback callback,void *context){
    return nbt_stream_pklg_cancel(path,callback,context,NULL,NULL);
}

/* Local archive integrity inspection. No payloads or entry names leave this
 * function. It intentionally does not interpret the contents of any member. */
#include <stdio.h>
#define NBT_CHECK_MAX_COMPRESSED (512ULL * 1024 * 1024)
static int check_cancel(nbt_cancel_callback cb,void *ctx) { return cb && cb(ctx); }
static int check_skip(gzFile f,uint64_t count,uint64_t *total,nbt_cancel_callback cb,void *ctx) {
    uint8_t b[32768];
    while(count) {
        if(check_cancel(cb,ctx))return -4;
        size_t n=count>sizeof b?sizeof b:(size_t)count;
        int r=read_exact(f,b,n,total);if(r)return r;count-=n;
    }return 0;
}
/* gzread accepts some trailing non-gzip bytes. Validate all compressed
 * members separately, without extracting or exposing any member data. */
static int check_gzip_stream(const char *path,nbt_cancel_callback cb,void *ctx){
    FILE *f=fopen(path,"rb");if(!f)return -1;
    z_stream z;memset(&z,0,sizeof z);
    if(inflateInit2(&z,16+MAX_WBITS)!=Z_OK){fclose(f);return -3;}
    uint8_t in[32768],out[32768];uint64_t total=0,packed=0;unsigned streams=0;
    int r=-2,eof=0;
    for(;;){
        if(check_cancel(cb,ctx)){r=-4;break;}
        if(!z.avail_in&&!eof){
            size_t n=fread(in,1,sizeof in,f);
            if(ferror(f)){r=-1;break;}
            if(!n)eof=1;
            if(n>NBT_CHECK_MAX_COMPRESSED-packed){r=-3;break;}packed+=n;
            z.next_in=in;z.avail_in=(uInt)n;
        }
        z.next_out=out;z.avail_out=sizeof out;uInt previous=z.avail_in;
        int state=inflate(&z,Z_NO_FLUSH);size_t produced=sizeof out-z.avail_out;
        if(produced>NBT_MAX_INFLATED-total){r=-3;break;}total+=produced;
        if(state==Z_STREAM_END){
            if(++streams>NBT_MAX_MEMBERS){r=-3;break;}
            if(!z.avail_in){
                size_t n=fread(in,1,sizeof in,f);
                if(ferror(f)){r=-1;break;}
                if(!n){r=0;break;}
                if(n>NBT_CHECK_MAX_COMPRESSED-packed){r=-3;break;}packed+=n;
                z.next_in=in;z.avail_in=(uInt)n;
            }
            Bytef *remaining=z.next_in;uInt count=z.avail_in;
            if(inflateReset(&z)!=Z_OK){r=-3;break;}
            z.next_in=remaining;z.avail_in=count;
        }else if(state!=Z_OK||(!produced&&previous==z.avail_in))break;
    }
    inflateEnd(&z);fclose(f);return r;
}
static int check_tar(const char *path,int format,uint32_t *members,nbt_cancel_callback cb,void *ctx) {
    FILE *probe=fopen(path,"rb");if(!probe)return -1;
    uint8_t magic[2];size_t n=fread(magic,1,2,probe);fclose(probe);
    if(n!=2)return -2;
    if((magic[0]==0x1f&&magic[1]==0x8b)!=(format==2))return -2;
    if(format==2){int validation=check_gzip_stream(path,cb,ctx);if(validation)return validation;}
    gzFile f=gzopen(path,"rb");if(!f)return -1;
    uint8_t h[512],buffer[65536];char name[4096]={0};
    uint64_t total=0,pax_size=0;int has_size=0,pending=0,result=-3;
    for(unsigned i=0;i<NBT_MAX_MEMBERS;i++) {
        if(check_cancel(cb,ctx)){result=-4;break;}
        result=read_exact(f,h,512,&total);if(result)break;
        int zero=1;for(size_t j=0;j<512;j++)if(h[j]){zero=0;break;}
        if(zero){
            if(pending){result=-2;break;}
            result=read_exact(f,h,512,&total);if(result)break;
            for(size_t j=0;j<512;j++)if(h[j]){result=-2;break;}
            if(result)break;
            /* Validate padding and compressed stream trailer, cancellably. */
            for(;;){
                if(check_cancel(cb,ctx)){result=-4;break;}
                int got=gzread(f,buffer,sizeof buffer);
                if(got<0){result=-2;break;}
                if(!got){int err=Z_OK; (void)gzerror(f,&err);result=(gzeof(f)&&(err==Z_OK||err==Z_STREAM_END))?0:-2;break;}
                if((uint64_t)got>NBT_MAX_INFLATED-total){result=-3;break;}total+=(uint64_t)got;
                for(int j=0;j<got;j++)if(buffer[j]){result=-2;break;}
                if(result)break;
            }break;
        }
        uint64_t size=0,expected=0,sum=0;
        for(size_t j=0;j<512;j++)sum+=j>=148&&j<156?32:h[j];
        if(octal(h+148,8,&expected)||expected!=sum||octal(h+124,12,&size)){result=-2;break;}
        if(h[156]=='x'||h[156]=='g'||h[156]=='L') {
            if(!size||size>sizeof buffer){result=-3;break;}
            result=read_exact(f,buffer,(size_t)size,&total);if(result)break;
            if(h[156]=='L'){if(size>=sizeof name){result=-3;break;}pending=1;}
            else {result=pax(buffer,(size_t)size,name,&pax_size,&has_size,h[156]=='g');if(result)break;if(h[156]=='x')pending=1;}
        }else{
            if(has_size)size=pax_size;
            /* GNU sparse/unknown storage layouts are not claimed valid. */
            if(h[156]=='S'){result=-3;break;}
            result=check_skip(f,size,&total,cb,ctx);if(result)break;
            ++*members;has_size=0;pending=0;name[0]=0;
        }
        result=check_skip(f,(512-size%512)%512,&total,cb,ctx);if(result)break;
        result=-3;
    }
    if(gzclose(f)!=Z_OK&&result==0)result=-2;
    return result==-1?-2:result;
}
static uint16_t zip16(const uint8_t *p){return (uint16_t)(p[0]|((uint16_t)p[1]<<8));}
static uint32_t zip32(const uint8_t *p){return (uint32_t)p[0]|((uint32_t)p[1]<<8)|((uint32_t)p[2]<<16)|((uint32_t)p[3]<<24);}
static int zip_at(FILE *f,uint64_t at,void *dst,size_t n,uint64_t limit){
    if(at>limit||n>limit-at||at>0x7fffffffULL||fseek(f,(long)at,SEEK_SET))return -2;
    return fread(dst,1,n,f)==n?0:-2;
}
static int zip_crc(FILE *f,uint64_t at,uint64_t packed,uint64_t plain,uint16_t method,uint32_t expected,
                   uint64_t *work,nbt_cancel_callback cb,void *ctx,nbt_stream_callback stream,void *stream_ctx){
    if(plain>NBT_MAX_INFLATED-*work)return -3;
    if(fseek(f,(long)at,SEEK_SET))return -2;
    uint8_t in[32768],out[32768];uint64_t left=packed,count=0;uLong crc=crc32(0L,Z_NULL,0);
    if(stream && stream(0,NULL,0,stream_ctx))return -4;
    if(method==0){
        if(packed!=plain)return -2;
        while(left){if(check_cancel(cb,ctx))return -4;size_t n=left>sizeof in?sizeof in:(size_t)left;
            if(fread(in,1,n,f)!=n) return -2;
            crc=crc32(crc,in,(uInt)n);left-=n;count+=n;
            if(stream && stream(1,in,n,stream_ctx))return -4;}
    }else if(method==8){
        z_stream z;memset(&z,0,sizeof z);if(inflateInit2(&z,-MAX_WBITS)!=Z_OK)return -3;
        int status=Z_OK,result=-2;
        while(status==Z_OK){
            if(check_cancel(cb,ctx)){result=-4;break;}
            if(!z.avail_in&&left){size_t n=left>sizeof in?sizeof in:(size_t)left;
                if(fread(in,1,n,f)!=n) break;
                left-=n;z.next_in=in;z.avail_in=(uInt)n;}
            z.next_out=out;z.avail_out=sizeof out;
            uInt old_in=z.avail_in;status=inflate(&z,Z_NO_FLUSH);
            size_t produced=sizeof out-z.avail_out;
            if(produced>plain-count)break;
            count+=produced;crc=crc32(crc,out,(uInt)produced);
            if(produced && stream && stream(1,out,produced,stream_ctx)){result=-4;break;}
            if(status==Z_STREAM_END){if(!left&&!z.avail_in)result=0;break;}
            if(!produced&&old_in==z.avail_in)break;
        }
        inflateEnd(&z);if(result)return result;
    }else{return -3;}
    if(count!=plain||(uint32_t)crc!=expected)return -2;
    if(stream && stream(2,NULL,0,stream_ctx))return -4;
    *work+=count;return 0;
}
static int zip_has_zip64_extra(FILE *f,uint64_t at,uint16_t len,uint64_t limit){
    if(!len)return 0;
    uint8_t *ex=malloc(len);if(!ex)return -3;
    int r=0;
    if(zip_at(f,at,ex,len,limit)){r=-2;}
    else{
        size_t p=0;
        while(p+4<=len){
            uint16_t tag=zip16(ex+p),sz=zip16(ex+p+2);
            if(tag==0x0001){r=-3;break;}
            if(p+4+sz>len){r=-2;break;}
            p+=4+sz;
        }
        if(!r && p!=len)r=-2;
    }
    free(ex);return r;
}
struct zip_range {uint64_t start,end;};
static int zip_order(const void *a,const void *b){const struct zip_range *x=a,*y=b;return x->start<y->start?-1:x->start>y->start?1:0;}
static int check_zip(const char *path,uint32_t *members,nbt_cancel_callback cb,void *ctx,nbt_stream_callback stream,void *stream_ctx){
    FILE *f=fopen(path,"rb");if(!f)return -1;int r=-2;struct zip_range *ranges=NULL;
    if(fseek(f,0,SEEK_END))goto done;
    long end=ftell(f);if(end<22)goto done;
    if((uint64_t)end>NBT_CHECK_MAX_COMPRESSED){r=-3;goto done;}
    size_t tail=(size_t)end>65557?65557:(size_t)end;uint8_t *buf=malloc(tail);if(!buf){r=-3;goto done;}
    if(zip_at(f,(uint64_t)end-tail,buf,tail,(uint64_t)end)){free(buf);goto done;}
    size_t pos=tail-22;int found=0;
    for(;;){if(zip32(buf+pos)==0x06054b50&&pos+22+zip16(buf+pos+20)==tail){found=1;break;}if(!pos)break;--pos;}
    if(!found){free(buf);goto done;}
    const uint8_t *e=buf+pos;uint64_t eocd=(uint64_t)end-tail+pos;
    uint16_t count=zip16(e+10);uint64_t cdsize=zip32(e+12),cd=zip32(e+16);
    if(zip16(e+4)||zip16(e+6)||zip16(e+8)!=count||count==65535||cdsize==UINT32_MAX||cd==UINT32_MAX){free(buf);r=-3;goto done;}
    free(buf);if(cd>eocd||cdsize!=eocd-cd)goto done;
    ranges=calloc(count?count:1,sizeof *ranges);if(!ranges){r=-3;goto done;}
    uint64_t cursor=cd,work=0,packedWork=0;unsigned selected_count=0;
    for(uint32_t i=0;i<count;i++){
        if(check_cancel(cb,ctx)){r=-4;goto done;}
        uint8_t h[46],l[30],a[4096],b[4096];
        if(zip_at(f,cursor,h,sizeof h,eocd)||zip32(h)!=0x02014b50)goto done;
        uint16_t flags=zip16(h+8),method=zip16(h+10),nl=zip16(h+28),xl=zip16(h+30),cl=zip16(h+32);
        uint32_t crc=zip32(h+16),packed=zip32(h+20),plain=zip32(h+24),off=zip32(h+42);
        if(zip16(h+6)>=45||zip16(h+34)||packed==UINT32_MAX||plain==UINT32_MAX||off==UINT32_MAX||nl>sizeof a||flags&~(uint16_t)0x080e||(method!=0&&method!=8)){r=-3;goto done;}
        uint64_t next=cursor+46ULL+nl+xl+cl;
        if(!nl||next>eocd||zip_at(f,cursor+46,a,nl,eocd)||memchr(a,0,nl)||zip_at(f,off,l,sizeof l,cd)||zip32(l)!=0x04034b50)goto done;
        if(zip16(l+4)>=45){r=-3;goto done;}
        if(zip16(l+6)!=flags||zip16(l+8)!=method||zip16(l+26)!=nl||zip_at(f,(uint64_t)off+30,b,nl,cd)||memcmp(a,b,nl))goto done;
        uint16_t lxl=zip16(l+28);
        int z64c=zip_has_zip64_extra(f,cursor+46ULL+nl,xl,eocd);if(z64c){r=z64c;goto done;}
        int z64l=zip_has_zip64_extra(f,(uint64_t)off+30+nl,lxl,cd);if(z64l){r=z64l;goto done;}
        uint64_t data=(uint64_t)off+30+nl+lxl;
        if(data>cd||packed>cd-data)goto done;
        uint64_t finish=data+packed;
        if(flags&8){
            uint8_t descriptor[16];if(zip_at(f,finish,descriptor,12,cd))goto done;
            unsigned skip=0;
            if(zip32(descriptor)==0x08074b50){if(zip_at(f,finish,descriptor,16,cd))goto done;skip=4;}
            if(zip32(descriptor+skip)!=crc||zip32(descriptor+skip+4)!=packed||zip32(descriptor+skip+8)!=plain)goto done;
            finish+=12+skip;
        }else if(zip32(l+14)!=crc||zip32(l+18)!=packed||zip32(l+22)!=plain)goto done;
        ranges[i]=(struct zip_range){off,finish};
        if(packed>NBT_CHECK_MAX_COMPRESSED-packedWork){r=-3;goto done;}
        packedWork+=packed;
        uint32_t attributes=zip32(h+38),mode=(attributes>>16)&0170000U;
        int regular=!(attributes&0x10U) && (h[5]!=3 || mode==0 || mode==0100000U);
        int selected=stream && regular && is_pklg(a,nl);
        if(selected && (plain>256U*1024U*1024U || ++selected_count>64)){r=-3;goto done;}
        int c=zip_crc(f,data,packed,plain,method,crc,&work,cb,ctx,selected?stream:NULL,stream_ctx);if(c){r=c;goto done;}
        cursor=next;++*members;
    }
    if(cursor!=eocd)goto done;
    qsort(ranges,count,sizeof *ranges,zip_order);
    for(uint32_t i=0;i<count;i++)if((i&&ranges[i].start<ranges[i-1].end)||ranges[i].end>cd)goto done;
    r=0;
done: free(ranges);fclose(f);return r;
}
int nbt_validate_container(const char *path,int format,uint32_t *members,nbt_cancel_callback cb,void *ctx){
    if(!path||!members)return -1;
    *members=0;if(check_cancel(cb,ctx))return -4;
    FILE *f=fopen(path,"rb");if(!f)return -1;
    int seek=fseek(f,0,SEEK_END);long n=seek?-1:ftell(f);fclose(f);
    if(n<0) return -1;
    if(!n) return -2;
    if((uint64_t)n>NBT_CHECK_MAX_COMPRESSED) return -3;
    if(format==1||format==2)return check_tar(path,format,members,cb,ctx);
    if(format==3)return check_zip(path,members,cb,ctx,NULL,NULL);
    return -3;
}
int nbt_stream_zip_pklg(const char *path,nbt_stream_callback callback,void *context){
    if(!path||!callback)return -1;
    uint32_t members=0;
    return check_zip(path,&members,NULL,NULL,callback,context);
}
int nbt_stream_zip_pklg_cancel(const char *path,nbt_stream_callback callback,void *context,nbt_cancel_callback cancelled,void *cancel_context){
    if(!path||!callback)return -1;
    uint32_t members=0;
    return check_zip(path,&members,cancelled,cancel_context,callback,context);
}
