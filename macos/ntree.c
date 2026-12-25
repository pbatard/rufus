// GPL-3.0-or-later. Copy a manifest into a freshly formatted local NTFS file.
#include "config.h"
#include <stdio.h>
#include <stdlib.h>
#include <locale.h>
#include <sys/stat.h>
#include <unistd.h>
#include <errno.h>
#include <string.h>
#include "types.h"
#include "attrib.h"
#include "volume.h"
#include "dir.h"
#include "unistr.h"
static unsigned char buf[1048576],check[1048576];
static int add(ntfs_volume *v,char *name,const char *src) {
    char *last=strrchr(name,'/');
    if (!last || !last[1]) return 1;
    *last++=0;
    ntfs_inode *parent=ntfs_pathname_to_inode(v,NULL,*name?name:"/");
    if (!parent) return 1;
    ntfschar *u=NULL;
    int len=ntfs_mbstoucs(last,&u);
    if(len<=0 || len>255) return 1;
    ntfs_inode *item=ntfs_create(parent,const_cpu_to_le32(0),u,len,*src?S_IFREG:S_IFDIR);
    free(u);
    if(!item) return 1;
    if(*src) {
        FILE *in=fopen(src,"rb");
        ntfs_attr *a=ntfs_attr_open(item,AT_DATA,AT_UNNAMED,0);
        if(!in || !a) return 1;
        s64 off=0;
        for(;;){
            size_t n=fread(buf,1,sizeof(buf),in);
            if(!n) break;
            if(ntfs_attr_pwrite(a,off,n,buf)!=(s64)n || ntfs_attr_pread(a,off,n,check)!=(s64)n || memcmp(buf,check,n))return 1;
            off+=n;
        }
        if(ferror(in))return 1;
        fclose(in);ntfs_attr_close(a);
    }
    if(ntfs_inode_close_in_dir(item,parent) || ntfs_inode_close(parent))return 1;
    return 0;
}
int main(int argc,char **argv) {
    struct stat st;
    if(argc!=3 || lstat(argv[1],&st)|| !S_ISREG(st.st_mode))return 1;
    setlocale(LC_ALL,"en_US.UTF-8");
    FILE *fp=fopen(argv[2],"rb");
    ntfs_volume *vol=ntfs_mount(argv[1],0);
    if(!vol||!fp){perror("NTFS image");return 1;}
    char *name=NULL,*src=NULL;size_t n=0,s=0;
    while(getdelim(&name,&n,0,fp)>0) {
        if(getdelim(&src,&s,0,fp)<1 || add(vol,name,src)){fprintf(stderr,"NTFS copy failed at %s (%s)\n",src,strerror(errno));return 1;}
    }
    return ferror(fp) || ntfs_umount(vol,FALSE);
}
