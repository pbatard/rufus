// GPL-2.0-or-later. Glue for the Rufus Syslinux installer, operating on a private FAT32 file.
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stddef.h>
#include <sys/stat.h>
#include "syslinux.h"
#include "syslxint.h"
#include "syslxfs.h"
uint8_t *syslinux_ldlinux_buf[2];
uint32_t syslinux_ldlinux_len[2], SECTOR_SHIFT=9,SECTOR_SIZE=512;
void uprintf(const char* format, ...){fputs(format,stderr);}
static unsigned char buf[131072],bs[512],vbr[512],entry[32];
static unsigned get(unsigned char *p,int n){unsigned x=0;while(n)x=x*256+p[--n];return x;}
static int readat(FILE*f,long off,void*p,int n){return !fseek(f,off,SEEK_SET)&&fread(p,1,n,f)==n;}
static int putat(FILE*f,long off,void*p,int n){return !fseek(f,off,SEEK_SET)&&fwrite(p,1,n,f)==n;}
#define ensure(x) if(!(x)){fprintf(stderr,"Syslinux check %d failed\n",__LINE__);return 1;}
int main(int argc,char**argv){
    struct stat st;
    ensure(argc==5 && !lstat(argv[1],&st) && S_ISREG(st.st_mode));
    FILE *f=fopen(argv[1],"rb+"),*image=fopen(argv[2],"rb"),*boot=fopen(argv[3],"rb");
    ensure(f && image && boot && readat(f,0,vbr,512) && readat(boot,0,bs,512));
    unsigned len=fread(buf,1,sizeof(buf),image);
    ensure(len>1024 && len<sizeof(buf)-2048);
    int nsec=(len+511)/512+2;
    syslinux_ldlinux_buf[0]=buf;syslinux_ldlinux_buf[1]=bs;
    syslinux_ldlinux_len[0]=len;syslinux_ldlinux_len[1]=512;
    unsigned long fat=get(vbr+14,2),start=fat+vbr[16]*get(vbr+36,4),c=vbr[13],root=get(vbr+44,4);
    ensure(get(vbr+11,2)==512 && c && root>=2);
    int found=0;
    for(unsigned i=0;i<c*16;i++){
        ensure(readat(f,(start+(root-2)*c)*512+i*32,entry,32));
        if(!memcmp(entry,"LDLINUX SYS",11)){found=1;break;}
    }
    ensure(found && get(entry+28,4)>=nsec*512);
    unsigned long cl=(get(entry+20,2)<<16)|get(entry+26,2);
    sector_t sectors[260];
    for(int i=0;i<nsec;){
        ensure(cl>=2 && cl<0xffffff0);
        for(unsigned j=0;j<c && i<nsec;j++){
            unsigned long sec=start+(cl-2)*c+j;
            ensure((sec+1)*512<=st.st_size);
            sectors[i++]=sec;
        }
        ensure(readat(f,fat*512+cl*4,entry,4));cl=get(entry,4)&0xfffffff;
    }
    ensure(syslinux_patch(sectors,nsec,0,0,argv[4],NULL)>0);
    syslinux_reset_adv(buf+(nsec-2)*512);
    syslinux_make_bootsect(vbr,VFAT);
    for(int i=0;i<nsec;i++){ensure(putat(f,sectors[i]*512,buf+i*512,512));}
    ensure(putat(f,0,vbr,512) && putat(f,6*512,vbr,512));
    return fclose(f)!=0;
}
