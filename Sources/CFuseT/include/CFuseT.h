// FUSE-T (https://www.fuse-t.org) with the libfuse 2.6 high-level API.
// The headers are included textually, not as the fuse_t framework module,
// so that FUSE_USE_VERSION applies to them.
#define FUSE_USE_VERSION 26
#define _FILE_OFFSET_BITS 64
#include <fuse.h>

/// fuse_main is a macro; this is what it expands to.
int dmkfs_fuse_main(int argc, char *argv[], const struct fuse_operations *op);
