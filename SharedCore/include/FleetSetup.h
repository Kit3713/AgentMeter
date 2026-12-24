#ifndef AM_FLEET_SETUP_H
#define AM_FLEET_SETUP_H
#include <stddef.h>
#ifdef __cplusplus
extern "C" {
#endif
// Closed set of operations. The controller must supply one explicit trusted
// SSH alias. No discovery, arbitrary arguments, supplied URLs or remote recursion.
int am_setup(char *out,size_t capacity,const char *os,const char *target,
             const char *hub,const char *peer,int install,int phone,int share,
             int link,int windows,int start);
#ifdef __cplusplus
}
#endif
#endif
