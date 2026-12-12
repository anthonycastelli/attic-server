// System headers Swift's Glibc module leaves out. On Linux, <sys/xattr.h> gives the
// extended-attribute calls (lgetxattr, lsetxattr) that keep item IDs on files.
#ifndef CATTICSYSTEM_H
#define CATTICSYSTEM_H

#if defined(__linux__)
#include <sys/types.h>
#include <sys/xattr.h>
#endif

#endif
