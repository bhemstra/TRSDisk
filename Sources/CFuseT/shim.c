#include "CFuseT.h"

int dmkfs_fuse_main(int argc, char *argv[], const struct fuse_operations *op) {
    return fuse_main_real(argc, argv, op, sizeof(*op), NULL);
}
