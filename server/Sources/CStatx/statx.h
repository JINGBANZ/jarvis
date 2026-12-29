// glibc declares statx only under _GNU_SOURCE, which Swift's Glibc module does not define.
#pragma once
#include <linux/stat.h>

int statx(int directory, const char *path, int flags, unsigned int mask, struct statx *status);
