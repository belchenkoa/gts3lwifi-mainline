/* Single-purpose offline vendor receiver; no remote command execution. */
#define _GNU_SOURCE
#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <netinet/in.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/time.h>
#include <unistd.h>
static void die(const char *s) { perror(s); exit(1); }
static void reject(const char *s) { fprintf(stderr,"%s\n",s); exit(1); }
static void rd(int fd, void *buf, size_t n) {
    unsigned char *p=buf;
    while(n) {
        ssize_t k=read(fd,p,n);
        if(k<0 && errno==EINTR) continue;
        if(k<=0) reject("Short read or timeout");
        p+=k; n-=(size_t)k;
    }
}
static void wr(int fd,const void *buf,size_t n) {
    const unsigned char *p=buf;
    while(n) {
        ssize_t k=write(fd,p,n);
        if(k<0 && errno==EINTR) continue;
        if(k<=0) die("write");
        p+=k; n-=(size_t)k;
    }
}
int main(int argc,char **argv) {
    if(argc!=4 || strlen(argv[3])!=64 || strspn(argv[3],"0123456789abcdef")!=64) reject("Invalid arguments");
    char *end=NULL; errno=0;
    unsigned long long size=strtoull(argv[2],&end,10);
    if(errno || !end || *end || size==0 || size>4ULL*1024*1024*1024) reject("Invalid size");
    alarm(1200); signal(SIGPIPE,SIG_IGN);
    int srv=socket(AF_INET,SOCK_STREAM|SOCK_CLOEXEC,0);
    if(srv<0) die("socket");
    if(setsockopt(srv,SOL_SOCKET,SO_BINDTODEVICE,"gsi0",5)<0) die("bind interface");
    struct sockaddr_in addr={0},peer={0};
    addr.sin_family=AF_INET; addr.sin_port=htons(8765);
    if(inet_pton(AF_INET,"172.16.42.1",&addr.sin_addr)!=1) reject("local address");
    if(bind(srv,(struct sockaddr*)&addr,sizeof addr)<0) die("bind");
    if(listen(srv,1)<0) die("listen");
    socklen_t plen=sizeof peer;
    int fd=accept4(srv,(struct sockaddr*)&peer,&plen,SOCK_CLOEXEC);
    if(fd<0) die("accept");
    close(srv);
    struct in_addr expected;
    if(inet_pton(AF_INET,"172.16.42.2",&expected)!=1 || peer.sin_addr.s_addr!=expected.s_addr) reject("Wrong peer");
    struct timeval timeout={.tv_sec=60,.tv_usec=0};
    if(setsockopt(fd,SOL_SOCKET,SO_RCVTIMEO,&timeout,sizeof timeout)<0) die("receive timeout");
    if(setsockopt(fd,SOL_SOCKET,SO_SNDTIMEO,&timeout,sizeof timeout)<0) die("send timeout");
    char hdr[73],want[74];
    if(snprintf(want,sizeof want,"T825V20\n%s\n",argv[3])!=73) reject("header size");
    rd(fd,hdr,sizeof hdr);
    if(memcmp(hdr,want,sizeof hdr)) reject("Wrong protocol/image identity");
    int out=open(argv[1],O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW|O_CLOEXEC,0600);
    if(out<0) die("pending image");
    unsigned char buf[65536]; unsigned long long left=size;
    while(left) {
        size_t n=left>sizeof buf?sizeof buf:(size_t)left;
        rd(fd,buf,n); wr(out,buf,n); left-=n;
    }
    unsigned char extra; ssize_t last;
    do { last=read(fd,&extra,1); } while(last<0 && errno==EINTR);
    if(last!=0) reject("Unexpected trailing bytes or missing EOF");
    if(fsync(out)<0) die("fsync");
    if(close(out)<0) die("close");
    wr(fd,"RECEIVED\n",9); close(fd); return 0;
}
