// System headers Swift's Glibc and Musl modules leave out. On Linux, <sys/xattr.h> gives
// the extended-attribute calls (lgetxattr, lsetxattr) that keep item IDs on files, and
// <sys/inotify.h> the change watching. The image builds against Musl (the static SDK).
#ifndef CATTICSYSTEM_H
#define CATTICSYSTEM_H

#if defined(__linux__)
#include <sys/types.h>
#include <sys/xattr.h>
#include <sys/inotify.h>
#include <sys/statvfs.h>
#endif

#endif
