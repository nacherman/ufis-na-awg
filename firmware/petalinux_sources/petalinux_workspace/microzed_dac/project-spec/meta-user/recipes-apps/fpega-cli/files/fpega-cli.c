#include <errno.h>
#include <fcntl.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <dirent.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <linux/spi/spidev.h>

#define UIO_NAME_HINT "pl_top"
#define REG_SPI_CTRL 0x60u

static int read_file(const char *path, char *buf, size_t len) {
    int fd = open(path, O_RDONLY);
    if (fd < 0) return -1;
    ssize_t r = read(fd, buf, len - 1);
    close(fd);
    if (r < 0) return -1; buf[r] = '\0'; return 0;
}

static int find_uio(char *out_dev, size_t out_len) {
    const char *sys = "/sys/class/uio"; DIR *d = opendir(sys); if (!d) return -1;
    struct dirent *de; int rc = -1; char p[256], name[256];
    while ((de = readdir(d))) {
        if (strncmp(de->d_name, "uio", 3)) continue;
        snprintf(p, sizeof(p), "%s/%s/name", sys, de->d_name);
        if (read_file(p, name, sizeof(name)) == 0) {
            if (strstr(name, UIO_NAME_HINT)) { snprintf(out_dev, out_len, "/dev/%s", de->d_name); rc = 0; break; }
        }
    }
    closedir(d); return rc;
}

struct uio_map { int fd; volatile uint8_t *base; size_t size; };

static int uio_open(struct uio_map *m) {
    char dev[64]; if (find_uio(dev, sizeof(dev)) != 0) return -1;
    m->fd = open(dev, O_RDWR | O_SYNC); if (m->fd < 0) return -1;
    char sizep[256], name[64]; const char *base = strrchr(dev, '/'); if (!base) return -1; base++;
    snprintf(sizep, sizeof(sizep), "/sys/class/uio/%s/maps/map0/size", base);
    char buf[64]; if (read_file(sizep, buf, sizeof(buf)) != 0) { close(m->fd); return -1; }
    m->size = strtoull(buf, NULL, 0);
    m->base = (volatile uint8_t*)mmap(NULL, m->size, PROT_READ|PROT_WRITE, MAP_SHARED, m->fd, 0);
    if (m->base == MAP_FAILED) { close(m->fd); return -1; }
    return 0;
}

static void uio_close(struct uio_map *m) { if (m->base && m->base != MAP_FAILED) munmap((void*)m->base, m->size); if (m->fd>=0) close(m->fd); }
static uint32_t uio_rd32(struct uio_map *m, uint32_t off) { return *(volatile uint32_t*)(m->base + off); }
static void     uio_wr32(struct uio_map *m, uint32_t off, uint32_t v) { *(volatile uint32_t*)(m->base + off) = v; }

static int spi_open(const char *dev, uint32_t speed, uint8_t mode, uint8_t bits) {
    int fd = open(dev, O_RDWR); if (fd<0) { perror("open spi"); return -1; }
    if (ioctl(fd, SPI_IOC_WR_MODE, &mode) < 0) { perror("mode"); close(fd); return -1; }
    if (ioctl(fd, SPI_IOC_WR_BITS_PER_WORD, &bits) < 0) { perror("bits"); close(fd); return -1; }
    if (ioctl(fd, SPI_IOC_WR_MAX_SPEED_HZ, &speed) < 0) { perror("speed"); close(fd); return -1; }
    return fd;
}

static int spi_send_bytes(int fd, const uint8_t *b, size_t n) {
    struct spi_ioc_transfer tr = { .tx_buf=(unsigned long)b, .rx_buf=0, .len=(uint32_t)n };
    int r = ioctl(fd, SPI_IOC_MESSAGE(1), &tr); if (r<0) { perror("SPI_IOC_MESSAGE"); return -1; } return 0;
}

static int parse_hex_bytes(const char *s, uint8_t *out, size_t *n) {
    size_t i=0; const char *p=s; while (*p) {
        while (*p==' '||*p=='\t'||*p==',') p++;
        if (!*p) break; if (*p=='#') break;
        unsigned v; int c=0; if (sscanf(p, "0x%x%n", &v, &c)==1 || sscanf(p, "%x%n", &v, &c)==1) {
            if (v>0xFF) return -1; out[i++]=(uint8_t)v; p+=c; if (i>=512) break;
        } else return -1;
    }
    *n=i; return 0;
}

static void usage(void) {
    fprintf(stderr,
        "Usage:\n"
        "  fpega-cli spi-owner {ps|pl}\n"
        "  fpega-cli reg read <offset_hex>\n"
        "  fpega-cli reg write <offset_hex> <value_hex>\n"
        "  fpega-cli dac apply-default [A|B|both]\n"
        "  fpega-cli dac send {A|B} <hex-bytes...>\n");
}

int main(int argc, char **argv) {
    if (argc < 2) { usage(); return 1; }

    if (!strcmp(argv[1], "spi-owner")) {
        if (argc < 3) { usage(); return 1; }
        int to_ps = !strcmp(argv[2], "ps"); int to_pl = !strcmp(argv[2], "pl"); if (!to_ps && !to_pl) { usage(); return 1; }
        struct uio_map m={.fd=-1,.base=NULL,.size=0}; if (uio_open(&m)!=0) { fprintf(stderr, "UIO not found\n"); return 1; }
        uint32_t v = uio_rd32(&m, REG_SPI_CTRL);
        if (to_ps) v |= (1u<<12); else v &= ~(1u<<12);
        uio_wr32(&m, REG_SPI_CTRL, v); uio_close(&m); return 0;
    }

    if (!strcmp(argv[1], "reg")) {
        if (argc < 4) { usage(); return 1; }
        struct uio_map m={.fd=-1,.base=NULL,.size=0}; if (uio_open(&m)!=0) { fprintf(stderr, "UIO not found\n"); return 1; }
        uint32_t off = strtoul(argv[3], NULL, 0);
        if (!strcmp(argv[2], "read")) {
            uint32_t val = uio_rd32(&m, off); printf("0x%08X\n", val); uio_close(&m); return 0;
        } else if (!strcmp(argv[2], "write")) {
            if (argc < 5) { usage(); uio_close(&m); return 1; }
            uint32_t val = strtoul(argv[4], NULL, 0); uio_wr32(&m, off, val); uio_close(&m); return 0;
        } else { usage(); uio_close(&m); return 1; }
    }

    if (!strcmp(argv[1], "dac")) {
        if (argc < 3) { usage(); return 1; }
        if (!strcmp(argv[2], "apply-default")) {
            const char *which = (argc>=4)? argv[3] : "both";
            int doA = (!strcasecmp(which,"A")||!strcasecmp(which,"both"));
            int doB = (!strcasecmp(which,"B")||!strcasecmp(which,"both"));
            // Ensure PS owns SPI
            struct uio_map m={.fd:-1,.base:NULL,.size:0}; if (uio_open(&m)==0) { uint32_t v=uio_rd32(&m,REG_SPI_CTRL); v|=(1u<<12); uio_wr32(&m,REG_SPI_CTRL,v); uio_close(&m);}            
            uint32_t speed=10000000; uint8_t mode=0,bits=8;
            if (doA) {
                int fd = spi_open("/dev/spidev0.0", speed, mode, bits); if (fd<0) return 1; 
                FILE *f=fopen("/etc/dac/dac_a.hex","r"); if(!f){perror("open dac_a.hex"); close(fd); return 1;} char line[1024];
                while (fgets(line,sizeof(line),f)) { uint8_t buf[512]; size_t n; const char *p=line; while(*p==' '||*p=='\t')p++; if(*p=='#'||*p=='\n'||*p=='\0') continue; if(parse_hex_bytes(p,buf,&n)!=0){fprintf(stderr,"bad line: %s",line); continue;} if(n) spi_send_bytes(fd,buf,n); }
                fclose(f); close(fd);
            }
            if (doB) {
                int fd = spi_open("/dev/spidev0.1", speed, mode, bits); if (fd<0) return 1; 
                FILE *f=fopen("/etc/dac/dac_b.hex","r"); if(!f){perror("open dac_b.hex"); close(fd); return 1;} char line[1024];
                while (fgets(line,sizeof(line),f)) { uint8_t buf[512]; size_t n; const char *p=line; while(*p==' '||*p=='\t')p++; if(*p=='#'||*p=='\n'||*p=='\0') continue; if(parse_hex_bytes(p,buf,&n)!=0){fprintf(stderr,"bad line: %s",line); continue;} if(n) spi_send_bytes(fd,buf,n); }
                fclose(f); close(fd);
            }
            return 0;
        } else if (!strcmp(argv[2], "send")) {
            if (argc < 5) { usage(); return 1; }
            const char *dac = argv[3]; const char *hex = argv[4];
            const char *dev = (!strcasecmp(dac,"A"))? "/dev/spidev0.0" : (!strcasecmp(dac,"B"))? "/dev/spidev0.1" : NULL;
            if (!dev) { usage(); return 1; }
            struct uio_map m={.fd:-1,.base:NULL,.size:0}; if (uio_open(&m)==0) { uint32_t v=uio_rd32(&m,REG_SPI_CTRL); v|=(1u<<12); uio_wr32(&m,REG_SPI_CTRL,v); uio_close(&m);}            
            uint32_t speed=10000000; uint8_t mode=0,bits=8; int fd = spi_open(dev, speed, mode, bits); if (fd<0) return 1;
            uint8_t buf[512]; size_t n; if (parse_hex_bytes(hex, buf, &n)!=0) { fprintf(stderr, "bad hex bytes\n"); close(fd); return 1; }
            int rc = spi_send_bytes(fd, buf, n); close(fd); return rc;
        } else { usage(); return 1; }
    }

    usage(); return 1;
}