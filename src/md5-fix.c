#define _POSIX_C_SOURCE 200809L
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include <unistd.h>
#include <fcntl.h>
#include <sys/stat.h>
#include <errno.h>
#include <openssl/md5.h>

#define SAFELOADER_PREAMBLE_SIZE	0x14

/**
   Salt for the MD5 hash

   Fortunately, TP-LINK seems to use the same salt for most devices which use
   the new image format.
*/
static const uint8_t md5_salt[16] = {
        0x7a, 0x2b, 0x15, 0xed,
        0x9b, 0x98, 0x59, 0x6d,
        0xe5, 0x04, 0xab, 0x44,
        0xac, 0x2a, 0x9f, 0x4e,
};

static int put_md5(uint8_t *md5, uint8_t *buffer, unsigned int len) {
        MD5_CTX ctx;

        return MD5_Init(&ctx) == 1 &&
            MD5_Update(&ctx, md5_salt, sizeof(md5_salt)) == 1 &&
            MD5_Update(&ctx, buffer, len) == 1 && MD5_Final(md5, &ctx) == 1;
}

/** Stores a uint32 as big endian */
static inline void put32(uint8_t *buf, uint32_t val) {
        buf[0] = val >> 24;
        buf[1] = val >> 16;
        buf[2] = val >> 8;
        buf[3] = val;
}


int main(int argc, char *argv[]) {
    int fd = -1, outfd = -1, rc = 1;
    FILE *fp = NULL, *out = NULL;
    uint8_t *image = NULL;
    char *tmp = NULL;
    struct stat st, now;
    size_t size;
    int created = 0;
    if (argc != 2) {
        fprintf(stderr, "Usage: %s <firmware>\n", argv[0]);
        return 1;
    }
    fd = open(argv[1], O_RDONLY | O_NOFOLLOW | O_NONBLOCK);
    if (fd < 0 || fstat(fd, &st) != 0 || !S_ISREG(st.st_mode) ||
        st.st_size <= SAFELOADER_PREAMBLE_SIZE || (uintmax_t)st.st_size > UINT32_MAX) {
        fprintf(stderr, "Invalid regular firmware image or size\n");
        goto done;
    }
    size = (size_t)st.st_size;
    fp = fdopen(fd, "rb");
    if (!fp) goto done;
    fd = -1;
    image = malloc(size);
    if (!image || fread(image, 1, size, fp) != size || ferror(fp) ||
        fgetc(fp) != EOF || ferror(fp)) goto done;
    if (fclose(fp) != 0) { fp = NULL; goto done; }
    fp = NULL;
    put32(image, (uint32_t)size);
    if (!put_md5(image + 4, image + SAFELOADER_PREAMBLE_SIZE,
                 (unsigned int)(size - SAFELOADER_PREAMBLE_SIZE))) goto done;
    if (strlen(argv[1]) > SIZE_MAX - sizeof(".md5fix.XXXXXX")) goto done;
    tmp = malloc(strlen(argv[1]) + sizeof(".md5fix.XXXXXX"));
    if (!tmp) goto done;
    sprintf(tmp, "%s.md5fix.XXXXXX", argv[1]);
    outfd = mkstemp(tmp);
    if (outfd < 0) goto done;
    created = 1;
    out = fdopen(outfd, "wb");
    if (!out) goto done;
    outfd = -1;
    if (fwrite(image, 1, size, out) != size || fflush(out) != 0 ||
        fchmod(fileno(out), st.st_mode & 0777) != 0 || fsync(fileno(out)) != 0) goto done;
    if (fclose(out) != 0) { out = NULL; goto done; }
    out = NULL;
    /* The build directory must be private. Refuse replacement if the source
       path was swapped or its size/timestamps changed while computing MD5. */
    if (lstat(argv[1], &now) != 0 || now.st_dev != st.st_dev ||
        now.st_ino != st.st_ino || now.st_size != st.st_size ||
        now.st_mtim.tv_sec != st.st_mtim.tv_sec || now.st_mtim.tv_nsec != st.st_mtim.tv_nsec ||
        now.st_ctim.tv_sec != st.st_ctim.tv_sec || now.st_ctim.tv_nsec != st.st_ctim.tv_nsec) goto done;
    if (rename(tmp, argv[1]) != 0) goto done;
    created = 0;
    rc = 0;
done:
    if (fp) fclose(fp);
    if (out) fclose(out);
    if (fd >= 0) close(fd);
    if (outfd >= 0) close(outfd);
    if (created) unlink(tmp);
    free(image);
    free(tmp);
    if (rc) fprintf(stderr, "Firmware checksum update failed; original not replaced\n");
    return rc;
}
