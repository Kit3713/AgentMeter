#include "PhoneServer.h"
#include <stdio.h>
#include <string.h>
#ifdef _WIN32
#include <winsock2.h>
#include <ws2tcpip.h>
#include <windows.h>
typedef SOCKET channel;
#define drop closesocket
#else
#include <sys/types.h>
#include <sys/socket.h>
#include <sys/select.h>
#include <arpa/inet.h>
#include <unistd.h>
#include <fcntl.h>
typedef int channel;
#define drop close
#define INVALID_SOCKET (-1)
#endif
#ifndef MSG_NOSIGNAL
#define MSG_NOSIGNAL 0
#endif

static void private_socket(channel s) {
#ifdef _WIN32
    SetHandleInformation((HANDLE)s,HANDLE_FLAG_INHERIT,0);
#else
    fcntl(s,F_SETFD,FD_CLOEXEC);
#ifdef SO_NOSIGPIPE
    int one=1;
    setsockopt(s,SOL_SOCKET,SO_NOSIGPIPE,&one,sizeof(one));
#endif
#endif
}
void am_phone_close(intptr_t listener) {
    if (listener!=-1) drop((channel)listener);
#ifdef _WIN32
    WSACleanup();
#endif
}
intptr_t am_phone_open(uint16_t port) {
#ifdef _WIN32
    WSADATA data;
    if (WSAStartup(MAKEWORD(2,2),&data)) return -1;
#endif
    channel s=socket(AF_INET,SOCK_STREAM,0);
    if (s==INVALID_SOCKET) { am_phone_close(-1); return -1; }
#ifndef _WIN32
    if (s>=FD_SETSIZE) { drop(s); return -1; }
#endif
    private_socket(s);
    int opt=1;
#ifdef _WIN32
    setsockopt(s,SOL_SOCKET,SO_EXCLUSIVEADDRUSE,(const char*)&opt,sizeof(opt));
#else
    setsockopt(s,SOL_SOCKET,SO_REUSEADDR,&opt,sizeof(opt));
#endif
    struct sockaddr_in a={0};
    a.sin_family=AF_INET;
    a.sin_addr.s_addr=htonl(INADDR_LOOPBACK);
    a.sin_port=htons(port);
    if (bind(s,(struct sockaddr*)&a,sizeof(a)) || listen(s,8)) {
        am_phone_close((intptr_t)s); return -1;
    }
    return (intptr_t)s;
}

static int ready(channel s, struct timeval *timeout) {
#ifndef _WIN32
    if (s<0 || s>=FD_SETSIZE) return 0;
#endif
    fd_set f;
    FD_ZERO(&f);
    FD_SET(s,&f);
    return select((int)s+1,&f,NULL,NULL,timeout)>0;
}
// At most one client at a time. Bound header bytes, reads and wait time.
intptr_t am_phone_accept(intptr_t listener,const char *key) {
    struct timeval wait={1,0};
    if (!key || strlen(key)!=32 || !ready((channel)listener,&wait)) return -1;
    channel c=accept((channel)listener,NULL,NULL);
    if (c==INVALID_SOCKET) return -1;
    private_socket(c);
#ifdef _WIN32
    DWORD timeout=1500;
#else
    struct timeval timeout={1,500000};
#endif
    setsockopt(c,SOL_SOCKET,SO_SNDTIMEO,(const char*)&timeout,sizeof(timeout));
    char header[8193],expected[80];
    snprintf(expected,sizeof(expected),"GET /%s/feed.json HTTP/1.",key);
    size_t len=strlen(expected);
    int used=0;
    for (int i=0;i<12 && used<8192;i++) {
        struct timeval slice={0,200000};
        if (!ready(c,&slice)) break;
        int n=(int)recv(c,header+used,8192-used,0);
        if (n<=0 || memchr(header+used,0,n)) break;
        used+=n; header[used]=0;
        if (!strstr(header,"\r\n\r\n")) continue;
        if ((size_t)used>=len+5 && !memcmp(header,expected,len) &&
            (header[len]=='0'||header[len]=='1') && !memcmp(header+len+1,"\r\n",2))
            return (intptr_t)c;
        break;
    }
    const char missing[]="HTTP/1.1 404 Not Found\r\nConnection: close\r\nContent-Length: 0\r\n\r\n";
    send(c,missing,sizeof(missing)-1,MSG_NOSIGNAL);
    drop(c);
    return -1;
}
static int send_bytes(channel c,const char *p,int count) {
    for (int i=0;i<16 && count>0;i++) {
        int n=(int)send(c,p,count,MSG_NOSIGNAL);
        if (n<=0) return 0;
        p+=n; count-=n;
    }
    return count==0;
}
void am_phone_reply(intptr_t client,const void *json,size_t count) {
    channel c=(channel)client;
    char header[256];
    if (!json || count>1000000) count=0;
    int n=snprintf(header,sizeof(header),"HTTP/1.1 %s\r\nContent-Type: application/json\r\n"
        "Cache-Control: no-store\r\nX-Content-Type-Options: nosniff\r\nConnection: close\r\nContent-Length: %d\r\n\r\n",
        count?"200 OK":"503 Service Unavailable",(int)count);
    if (send_bytes(c,header,n) && count) send_bytes(c,(const char*)json,(int)count);
    drop(c);
}

// One automatic polling owner per profile, even if the CLI runs at login and
// the user later opens the GUI. OS releases the handle on process exit.
#ifndef _WIN32
#include <sys/file.h>
#endif
int am_claim_watcher(const char *path) {
#ifdef _WIN32
    wchar_t wide[4096];
    if (!MultiByteToWideChar(CP_UTF8,MB_ERR_INVALID_CHARS,path,-1,wide,4096)) return 0;
    HANDLE file=CreateFileW(wide,GENERIC_WRITE,0,NULL,OPEN_ALWAYS,FILE_ATTRIBUTE_NORMAL,NULL);
    return file!=INVALID_HANDLE_VALUE;
#else
    int fd=open(path,O_WRONLY|O_CREAT|O_NOFOLLOW|O_CLOEXEC,0600);
    if (fd<0) return 0;
    if (flock(fd,LOCK_EX|LOCK_NB)==0) return 1;
    close(fd);
    return 0;
#endif
}
