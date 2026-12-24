/*
 * yes_apfs_efi_embed.c — Native Zero-Dependency APFS EFI Jumpstart Driver Embedder
 * Yes Restore & Backup (v2.6.1)
 * Developed by Muhammad Muzammal Ashraf
 *
 * Purpose:
 *   On Apple Silicon macOS 26/27 Hosts, Apple stubbed out APFS.framework's
 *   APFSContainerEFIEmbed() to always return 49197 (0xC02D / ENOTSUP).
 *   While T2 Intel Macs (2018-2020) can boot via native iBridge/BootROM firmware,
 *   2013-2017 Non-T2 Intel Macs (e.g. MacBookPro14,2) require Apple's signed
 *   apfs.efi driver embedded in the APFS Container Superblock (nx_efi_jumpstart)
 *   so EFI BootROM can discover and boot APFS volumes in Startup Manager (Option).
 *
 *   This standalone pure-C helper implements Apple's official APFS File System
 *   Reference specification for nx_efi_jumpstart_t ("JSDR") + spaceman allocation
 *   with full Fletcher-64 checksums, CAB+CIB support (64 MB to 16 TB+ containers),
 *   multi-extent support, reserved-range exclusion (nx_keylocker / xp_desc / xp_data /
 *   omap), in-memory metadata snapshot rollback, and baseline-aware verification
 *   via Apple's /sbin/fsck_apfs -n -l.
 *
 * Usage:
 *   yes-apfs-efi-embed --device /dev/rdiskXsY --efi /path/to/apfs.efi [--force]
 *   yes-apfs-efi-embed --check /dev/rdiskXsY
 */

#include <errno.h>
#include <fcntl.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>

/* Official Apple APFS On-Disk Constants (Apple File System Reference) */
#define APFS_BLOCK_SIZE               4096u
#define NX_MAGIC                      0x4253584Eu /* "NXSB" */
#define NX_EFI_JUMPSTART_MAGIC        0x5244534Au /* "JSDR" */
#define NX_EFI_JUMPSTART_VERSION      1u

#define OBJECT_TYPE_MASK              0x0000FFFFu
#define OBJECT_TYPE_NX_SUPERBLOCK     0x00000001u
#define OBJECT_TYPE_SPACEMAN          0x00000005u
#define OBJECT_TYPE_SPACEMAN_CAB      0x00000006u
#define OBJECT_TYPE_SPACEMAN_CIB      0x00000007u
#define OBJECT_TYPE_CHECKPOINT_MAP    0x0000000Cu
#define OBJECT_TYPE_EFI_JUMPSTART     0x00000014u

#define OBJ_PHYSICAL                  0x40000000u
#define OBJ_EPHEMERAL                 0x80000000u

#define NX_EFI_JUMPSTART_OFFSET       0x4F8u
#define NX_KEYLOCKER_OFFSET           0x510u /* prange_t after 16-byte nx_fusion_uuid at 0x500 */
#define MAX_JUMPSTART_EXTENTS         240u
#define MAX_ROLLBACK_BLOCKS           64u
#define MAX_MODIFIED_META_BLOCKS      24u
#define MAX_RESERVED_RANGES           16u
#define MAX_SANE_CIB_COUNT            1048576u
#define FSCK_INITIAL_CAPTURE_BYTES    (16u * 1024u)
#define FSCK_MAX_CAPTURE_BYTES        (1024u * 1024u)

typedef struct {
    uint64_t o_cksum;
    uint64_t o_oid;
    uint64_t o_xid;
    uint32_t o_type;
    uint32_t o_subtype;
} __attribute__((packed)) obj_phys_t;

typedef struct {
    uint64_t start_paddr;
    uint64_t block_count;
} __attribute__((packed)) prange_t;

typedef struct {
    obj_phys_t nej_o;
    uint32_t   nej_magic;
    uint32_t   nej_version;
    uint32_t   nej_efi_file_len;
    uint32_t   nej_num_extents;
    uint64_t   nej_reserved[16];
    prange_t   nej_rec_extents[1];
} __attribute__((packed)) nx_efi_jumpstart_t;

typedef struct {
    uint32_t cpm_type;
    uint32_t cpm_subtype;
    uint32_t cpm_size;
    uint32_t cpm_pad;
    uint64_t cpm_fs_oid;
    uint64_t cpm_oid;
    uint64_t cpm_paddr;
} __attribute__((packed)) checkpoint_mapping_t;

typedef struct {
    obj_phys_t cpm_o;
    uint32_t   cpm_flags;
    uint32_t   cpm_count;
    checkpoint_mapping_t cpm_map[1];
} __attribute__((packed)) checkpoint_map_phys_t;

typedef struct {
    uint64_t sm_block_count;
    uint64_t sm_chunk_count;
    uint32_t sm_cib_count;
    uint32_t sm_cab_count;
    uint64_t sm_free_count;
    uint32_t sm_addr_offset;
    uint32_t sm_reserved;
    uint64_t sm_reserved2;
} __attribute__((packed)) spaceman_device_t;

typedef struct {
    uint64_t ci_xid;
    uint64_t ci_addr;
    uint32_t ci_block_count;
    uint32_t ci_free_count;
    uint64_t ci_bitmap_addr;
} __attribute__((packed)) chunk_info_t;

typedef struct {
    obj_phys_t   cib_o;
    uint32_t     cib_index;
    uint32_t     cib_chunk_info_count;
    chunk_info_t cib_chunk_info[1];
} __attribute__((packed)) chunk_info_block_t;

typedef struct {
    obj_phys_t cib_addr_o;
    uint32_t   cib_addr_index;
    uint32_t   cib_addr_cib_count;
    uint64_t   cib_addr_cib_addrs[1];
} __attribute__((packed)) cib_addr_block_t;

typedef struct {
    uint64_t paddr;
    uint8_t  orig[APFS_BLOCK_SIZE];
} rollback_entry_t;

typedef struct {
    rollback_entry_t entries[MAX_ROLLBACK_BLOCKS];
    size_t count;
} rollback_log_t;

typedef struct {
    prange_t ranges[MAX_RESERVED_RANGES];
    size_t   count;
} reserved_ranges_t;

static void add_reserved_range(reserved_ranges_t *rr, uint64_t start, uint64_t len) {
    if (!rr || len == 0 || rr->count >= MAX_RESERVED_RANGES) return;
    rr->ranges[rr->count].start_paddr = start;
    rr->ranges[rr->count].block_count = len;
    rr->count++;
}

static bool is_paddr_reserved(const reserved_ranges_t *rr, uint64_t paddr) {
    if (!rr) return false;
    for (size_t i = 0; i < rr->count; i++) {
        uint64_t s = rr->ranges[i].start_paddr;
        uint64_t n = rr->ranges[i].block_count;
        if (paddr >= s && (paddr - s) < n) {
            return true;
        }
    }
    return false;
}

static uint64_t read_u64_le(const uint8_t *p) {
    uint64_t v = 0;
    memcpy(&v, p, sizeof(v));
    return v;
}

static uint32_t read_u32_le(const uint8_t *p) {
    uint32_t v = 0;
    memcpy(&v, p, sizeof(v));
    return v;
}

static void write_u64_le(uint8_t *p, uint64_t v) {
    memcpy(p, &v, sizeof(v));
}

/* Official Apple APFS Fletcher-64 Checksum over bytes [8..len) */
static uint64_t apfs_fletcher64(const uint8_t *block, size_t len) {
    uint64_t sum1 = 0;
    uint64_t sum2 = 0;
    const uint64_t mod = 0xFFFFFFFFULL;
    size_t words = len / 4;
    for (size_t i = 2; i < words; i++) {
        uint32_t w = read_u32_le(block + i * 4);
        sum1 = (sum1 + (uint64_t)w) % mod;
        sum2 = (sum2 + sum1) % mod;
    }
    uint64_t c1 = mod - ((sum1 + sum2) % mod);
    uint64_t c2 = mod - ((sum1 + c1) % mod);
    return (c2 << 32) | c1;
}

static bool verify_block_checksum(const uint8_t *block, size_t len) {
    uint64_t stored = read_u64_le(block);
    uint64_t computed = apfs_fletcher64(block, len);
    return stored == computed;
}

static void stamp_block_checksum(uint8_t *block, size_t len) {
    uint64_t cksum = apfs_fletcher64(block, len);
    write_u64_le(block, cksum);
}

static bool read_block(int fd, uint64_t base_offset, uint64_t paddr, uint8_t *buf) {
    off_t off = (off_t)(base_offset + paddr * (uint64_t)APFS_BLOCK_SIZE);
    ssize_t n;
    do {
        n = pread(fd, buf, APFS_BLOCK_SIZE, off);
    } while (n < 0 && errno == EINTR);
    if (n != (ssize_t)APFS_BLOCK_SIZE) {
        fprintf(stderr, "ERROR: pread failed at paddr %llu (offset %lld): %s\n",
                (unsigned long long)paddr, (long long)off, strerror(errno));
        return false;
    }
    return true;
}

static bool write_block(int fd, uint64_t base_offset, uint64_t paddr, const uint8_t *buf) {
    off_t off = (off_t)(base_offset + paddr * (uint64_t)APFS_BLOCK_SIZE);
    ssize_t n;
    do {
        n = pwrite(fd, buf, APFS_BLOCK_SIZE, off);
    } while (n < 0 && errno == EINTR);
    if (n != (ssize_t)APFS_BLOCK_SIZE) {
        fprintf(stderr, "ERROR: pwrite failed at paddr %llu (offset %lld): %s\n",
                (unsigned long long)paddr, (long long)off, strerror(errno));
        return false;
    }
    return true;
}

static bool record_rollback(rollback_log_t *log, uint64_t paddr, const uint8_t *orig_block) {
    for (size_t i = 0; i < log->count; i++) {
        if (log->entries[i].paddr == paddr) {
            return true; /* already snapshotted */
        }
    }
    if (log->count >= MAX_ROLLBACK_BLOCKS) {
        fprintf(stderr, "ERROR: rollback log capacity exceeded\n");
        return false;
    }
    log->entries[log->count].paddr = paddr;
    memcpy(log->entries[log->count].orig, orig_block, APFS_BLOCK_SIZE);
    log->count++;
    return true;
}

static void apply_rollback(int fd, uint64_t base_offset, const rollback_log_t *log) {
    fprintf(stderr, "WARN: Rolling back %zu modified APFS metadata block(s)...\n", log->count);
    for (size_t i = 0; i < log->count; i++) {
        (void)write_block(fd, base_offset, log->entries[i].paddr, log->entries[i].orig);
    }
    fsync(fd);
}

/* Locate the latest valid NXSB in the checkpoint descriptor area */
static bool find_latest_nxsb(
    int fd,
    uint64_t base_offset,
    uint8_t *out_nxsb,
    uint64_t *out_nxsb_paddr
) {
    uint8_t blk0[APFS_BLOCK_SIZE];
    if (!read_block(fd, base_offset, 0, blk0)) {
        return false;
    }
    if (!verify_block_checksum(blk0, APFS_BLOCK_SIZE)) {
        fprintf(stderr, "ERROR: Block 0 APFS superblock checksum invalid.\n");
        return false;
    }
    if (read_u32_le(blk0 + 32) != NX_MAGIC) {
        fprintf(stderr, "ERROR: Target is not an APFS container (missing NXSB magic).\n");
        return false;
    }
    uint32_t blk_sz = read_u32_le(blk0 + 36);
    if (blk_sz != APFS_BLOCK_SIZE) {
        fprintf(stderr, "ERROR: Unsupported APFS block size %u (expected 4096).\n", blk_sz);
        return false;
    }

    uint32_t xp_desc_blocks = read_u32_le(blk0 + 104);
    uint64_t xp_desc_base   = read_u64_le(blk0 + 112);

    /* Reject tree-based checkpoint descriptors (high bit set) for safety */
    if ((xp_desc_blocks & 0x80000000u) != 0 || xp_desc_blocks == 0 || xp_desc_blocks > 4096) {
        fprintf(stderr, "ERROR: Unsupported checkpoint descriptor layout (xp_desc_blocks=0x%x).\n", xp_desc_blocks);
        return false;
    }

    bool found = false;
    uint64_t best_xid = 0;
    uint64_t best_paddr = 0;
    uint8_t best_blk[APFS_BLOCK_SIZE];
    uint8_t cur[APFS_BLOCK_SIZE];

    for (uint32_t i = 0; i < xp_desc_blocks; i++) {
        uint64_t p = xp_desc_base + i;
        if (!read_block(fd, base_offset, p, cur)) {
            return false;
        }
        uint32_t o_type = read_u32_le(cur + 24);
        if ((o_type & OBJECT_TYPE_MASK) != OBJECT_TYPE_NX_SUPERBLOCK) {
            continue;
        }
        if (read_u32_le(cur + 32) != NX_MAGIC) {
            continue;
        }
        if (!verify_block_checksum(cur, APFS_BLOCK_SIZE)) {
            continue;
        }
        uint64_t xid = read_u64_le(cur + 16);
        if (!found || xid > best_xid) {
            found = true;
            best_xid = xid;
            best_paddr = p;
            memcpy(best_blk, cur, APFS_BLOCK_SIZE);
        }
    }

    if (!found) {
        fprintf(stderr, "ERROR: Could not locate latest valid NXSB in checkpoint descriptor area.\n");
        return false;
    }

    memcpy(out_nxsb, best_blk, APFS_BLOCK_SIZE);
    *out_nxsb_paddr = best_paddr;
    return true;
}

/* Locate spaceman_phys_t block via checkpoint_map_phys_t entries for the latest NXSB */
static bool find_spaceman_paddr(
    int fd,
    uint64_t base_offset,
    const uint8_t *nxsb,
    uint64_t *out_sm_paddr
) {
    uint32_t xp_desc_blocks = read_u32_le(nxsb + 104);
    uint64_t xp_desc_base   = read_u64_le(nxsb + 112);
    uint32_t xp_desc_index  = read_u32_le(nxsb + 136);
    uint32_t xp_desc_len    = read_u32_le(nxsb + 140);
    uint64_t sm_oid         = read_u64_le(nxsb + 152);

    if ((xp_desc_blocks & 0x80000000u) != 0 || xp_desc_blocks == 0 || xp_desc_blocks > 4096u) {
        fprintf(stderr, "ERROR: Invalid checkpoint descriptor block count (xp_desc_blocks=0x%x).\n", xp_desc_blocks);
        return false;
    }
    if (xp_desc_len == 0 || xp_desc_len > xp_desc_blocks) {
        fprintf(stderr, "ERROR: Invalid checkpoint descriptor length (xp_desc_len=%u, xp_desc_blocks=%u).\n",
                xp_desc_len, xp_desc_blocks);
        return false;
    }

    uint8_t cur[APFS_BLOCK_SIZE];
    for (uint32_t i = 0; i < xp_desc_len; i++) {
        uint64_t p = xp_desc_base + (((uint64_t)xp_desc_index + (uint64_t)i) % (uint64_t)xp_desc_blocks);
        if (!read_block(fd, base_offset, p, cur)) {
            return false;
        }
        uint32_t o_type = read_u32_le(cur + 24);
        if ((o_type & OBJECT_TYPE_MASK) != OBJECT_TYPE_CHECKPOINT_MAP) {
            continue;
        }
        if (!verify_block_checksum(cur, APFS_BLOCK_SIZE)) {
            continue;
        }
        const checkpoint_map_phys_t *cpm = (const checkpoint_map_phys_t *)cur;
        uint32_t max_entries = (APFS_BLOCK_SIZE - 40u) / (uint32_t)sizeof(checkpoint_mapping_t);
        uint32_t count = cpm->cpm_count;
        if (count > max_entries) count = max_entries;

        for (uint32_t j = 0; j < count; j++) {
            if (cpm->cpm_map[j].cpm_oid == sm_oid &&
                (cpm->cpm_map[j].cpm_type & OBJECT_TYPE_MASK) == OBJECT_TYPE_SPACEMAN) {
                *out_sm_paddr = cpm->cpm_map[j].cpm_paddr;
                return true;
            }
        }
    }
    fprintf(stderr, "ERROR: Could not locate spaceman_phys_t (oid=%llu) in checkpoint map.\n",
            (unsigned long long)sm_oid);
    return false;
}

typedef struct {
    uint64_t cib_paddr;
    uint32_t chunk_index;
    uint64_t chunk_addr;
    uint64_t bitmap_paddr;
    uint32_t chunk_block_count;
    uint32_t bit_start;
    uint32_t bit_count;
} alloc_chunk_run_t;

/* Scan a single CIB for a chunk with an existing bitmap containing at least `need` free blocks,
 * strictly avoiding all container-reserved physical blocks (nx_keylocker, xp_desc, xp_data, omap, etc.).
 */
static bool try_find_free_in_cib(
    int fd,
    uint64_t base_offset,
    uint64_t cib_paddr,
    uint64_t container_block_count,
    const reserved_ranges_t *reserved,
    uint32_t need_blocks,
    bool contiguous_only,
    alloc_chunk_run_t *runs,
    size_t max_runs,
    size_t *out_run_count
) {
    uint8_t cib_buf[APFS_BLOCK_SIZE];
    if (!read_block(fd, base_offset, cib_paddr, cib_buf)) {
        return false;
    }
    if (!verify_block_checksum(cib_buf, APFS_BLOCK_SIZE)) {
        return false;
    }
    const chunk_info_block_t *cib = (const chunk_info_block_t *)cib_buf;
    uint32_t max_chunks = (APFS_BLOCK_SIZE - 40u) / (uint32_t)sizeof(chunk_info_t);
    uint32_t nchunks = cib->cib_chunk_info_count;
    if (nchunks > max_chunks) nchunks = max_chunks;

    uint8_t bmap[APFS_BLOCK_SIZE];

    /* Prefer scanning chunks from highest index downward to avoid low metadata/volume hot blocks */
    for (int64_t idx = (int64_t)nchunks - 1; idx >= 0; idx--) {
        const chunk_info_t *ci = &cib->cib_chunk_info[idx];
        if (ci->ci_bitmap_addr == 0 || ci->ci_free_count < need_blocks) {
            continue;
        }
        if (ci->ci_block_count == 0 || ci->ci_block_count > 32768u) {
            continue;
        }
        if (ci->ci_addr > container_block_count || ci->ci_block_count > container_block_count - ci->ci_addr) {
            continue;
        }
        if (!read_block(fd, base_offset, ci->ci_bitmap_addr, bmap)) {
            continue;
        }

        if (contiguous_only) {
            uint32_t run_start = 0;
            uint32_t run_len = 0;
            uint32_t min_bit = (ci->ci_addr == 0) ? 1024u : 0u;
            for (uint32_t b = min_bit; b < ci->ci_block_count; b++) {
                uint64_t paddr = ci->ci_addr + b;
                bool used = (((bmap[b >> 3] >> (b & 7u)) & 1u) != 0) || is_paddr_reserved(reserved, paddr);
                if (!used) {
                    if (run_len == 0) run_start = b;
                    run_len++;
                    if (run_len == need_blocks) {
                        runs[0].cib_paddr = cib_paddr;
                        runs[0].chunk_index = (uint32_t)idx;
                        runs[0].chunk_addr = ci->ci_addr;
                        runs[0].bitmap_paddr = ci->ci_bitmap_addr;
                        runs[0].chunk_block_count = ci->ci_block_count;
                        runs[0].bit_start = run_start;
                        runs[0].bit_count = need_blocks;
                        *out_run_count = 1;
                        return true;
                    }
                } else {
                    run_len = 0;
                }
            }
        } else {
            size_t rc = 0;
            uint32_t remaining = need_blocks;
            uint32_t min_bit = (ci->ci_addr == 0) ? 1024u : 0u;
            uint32_t b = min_bit;
            while (b < ci->ci_block_count && remaining > 0 && rc < max_runs) {
                uint64_t paddr = ci->ci_addr + b;
                bool used = (((bmap[b >> 3] >> (b & 7u)) & 1u) != 0) || is_paddr_reserved(reserved, paddr);
                if (used) {
                    b++;
                    continue;
                }
                uint32_t start = b;
                uint32_t len = 0;
                while (b < ci->ci_block_count && len < remaining) {
                    uint64_t cur_p = ci->ci_addr + b;
                    if ((((bmap[b >> 3] >> (b & 7u)) & 1u) != 0) || is_paddr_reserved(reserved, cur_p)) break;
                    b++;
                    len++;
                }
                if (len > 0) {
                    runs[rc].cib_paddr = cib_paddr;
                    runs[rc].chunk_index = (uint32_t)idx;
                    runs[rc].chunk_addr = ci->ci_addr;
                    runs[rc].bitmap_paddr = ci->ci_bitmap_addr;
                    runs[rc].chunk_block_count = ci->ci_block_count;
                    runs[rc].bit_start = start;
                    runs[rc].bit_count = len;
                    rc++;
                    remaining -= len;
                }
            }
            if (remaining == 0) {
                *out_run_count = rc;
                return true;
            }
        }
    }
    return false;
}

static bool find_allocation_in_spaceman(
    int fd,
    uint64_t base_offset,
    const uint8_t *sm_blk,
    uint64_t container_block_count,
    const reserved_ranges_t *reserved,
    uint32_t need_blocks,
    alloc_chunk_run_t *runs,
    size_t max_runs,
    size_t *out_run_count
) {
    spaceman_device_t sd_main;
    memcpy(&sd_main, sm_blk + 48, sizeof(sd_main));

    if (sd_main.sm_free_count < need_blocks) {
        fprintf(stderr, "ERROR: Insufficient free blocks in APFS container (%llu free, need %u).\n",
                (unsigned long long)sd_main.sm_free_count, need_blocks);
        return false;
    }

    /* Gather CIB physical addresses (supports both direct CIB table and CAB -> CIB indirection) */
    uint64_t *cib_addrs = NULL;
    size_t cib_total = 0;

    if (sd_main.sm_cab_count == 0) {
        uint32_t count = sd_main.sm_cib_count;
        if (count == 0 ||
            sd_main.sm_addr_offset > APFS_BLOCK_SIZE ||
            (size_t)count > (APFS_BLOCK_SIZE - (size_t)sd_main.sm_addr_offset) / 8u) {
            fprintf(stderr, "ERROR: Invalid spaceman CIB address table offset or count.\n");
            return false;
        }
        cib_addrs = (uint64_t *)calloc(count, sizeof(uint64_t));
        if (!cib_addrs) return false;
        for (uint32_t i = 0; i < count; i++) {
            cib_addrs[i] = read_u64_le(sm_blk + sd_main.sm_addr_offset + i * 8u);
        }
        cib_total = count;
    } else {
        uint32_t cab_count = sd_main.sm_cab_count;
        if (sd_main.sm_addr_offset > APFS_BLOCK_SIZE ||
            (size_t)cab_count > (APFS_BLOCK_SIZE - (size_t)sd_main.sm_addr_offset) / 8u) {
            fprintf(stderr, "ERROR: Invalid spaceman CAB address table offset.\n");
            return false;
        }
        if (sd_main.sm_cib_count == 0 || sd_main.sm_cib_count > MAX_SANE_CIB_COUNT) {
            fprintf(stderr, "ERROR: Invalid spaceman CIB count (%u).\n", sd_main.sm_cib_count);
            return false;
        }
        uint32_t max_cibs_per_cab = (APFS_BLOCK_SIZE - 40u) / 8u;
        size_t max_from_cabs = (size_t)cab_count * (size_t)max_cibs_per_cab;
        size_t cap = (size_t)sd_main.sm_cib_count + 16u;
        if (cap > max_from_cabs) {
            cap = max_from_cabs;
        }
        if (cap == 0 || cap > MAX_SANE_CIB_COUNT) {
            fprintf(stderr, "ERROR: Invalid bounded spaceman CIB capacity (%zu).\n", cap);
            return false;
        }
        cib_addrs = (uint64_t *)calloc(cap, sizeof(uint64_t));
        if (!cib_addrs) return false;
        uint8_t cab_buf[APFS_BLOCK_SIZE];
        for (uint32_t c = 0; c < cab_count; c++) {
            uint64_t cab_paddr = read_u64_le(sm_blk + sd_main.sm_addr_offset + c * 8u);
            if (!read_block(fd, base_offset, cab_paddr, cab_buf)) {
                free(cib_addrs);
                return false;
            }
            if (!verify_block_checksum(cab_buf, APFS_BLOCK_SIZE)) {
                continue;
            }
            const cib_addr_block_t *cab = (const cib_addr_block_t *)cab_buf;
            uint32_t nc = cab->cib_addr_cib_count;
            if (nc > max_cibs_per_cab) nc = max_cibs_per_cab;
            for (uint32_t j = 0; j < nc && cib_total < cap; j++) {
                cib_addrs[cib_total++] = cab->cib_addr_cib_addrs[j];
            }
        }
    }

    /* Pass 1: Single contiguous run in one chunk (ideal for EFI Jumpstart)
     * Pass 2: Multi-extent within a single initialized chunk */
    for (int pass = 0; pass < 2; pass++) {
        bool contiguous = (pass == 0);
        for (size_t i = 0; i < cib_total; i++) {
            if (try_find_free_in_cib(fd, base_offset, cib_addrs[i], container_block_count,
                                     reserved, need_blocks, contiguous, runs, max_runs, out_run_count)) {
                free(cib_addrs);
                return true;
            }
        }
    }

    /* Pass 3: Span across multiple initialized chunks (ci_bitmap_addr != 0 invariant preserved) */
    {
        size_t rc = 0;
        uint32_t remaining = need_blocks;
        size_t distinct_chunks = 0;
        uint8_t cib_buf[APFS_BLOCK_SIZE];
        uint8_t bmap[APFS_BLOCK_SIZE];
        for (size_t i = 0; i < cib_total && remaining > 0 && rc < max_runs && distinct_chunks < MAX_MODIFIED_META_BLOCKS; i++) {
            if (cib_addrs[i] == 0) continue;
            if (!read_block(fd, base_offset, cib_addrs[i], cib_buf)) continue;
            if (!verify_block_checksum(cib_buf, APFS_BLOCK_SIZE)) continue;
            const chunk_info_block_t *cib = (const chunk_info_block_t *)cib_buf;
            uint32_t max_chunks = (APFS_BLOCK_SIZE - 40u) / (uint32_t)sizeof(chunk_info_t);
            uint32_t count = cib->cib_chunk_info_count;
            if (count > max_chunks) count = max_chunks;
            for (uint32_t idx = 0; idx < count && remaining > 0 && rc < max_runs && distinct_chunks < MAX_MODIFIED_META_BLOCKS; idx++) {
                const chunk_info_t *ci = &cib->cib_chunk_info[idx];
                if (ci->ci_bitmap_addr == 0 || ci->ci_free_count == 0 || ci->ci_block_count == 0) continue;
                if (ci->ci_block_count > APFS_BLOCK_SIZE * 8u) continue;
                if (ci->ci_addr > container_block_count || ci->ci_block_count > container_block_count - ci->ci_addr) continue;
                if (!read_block(fd, base_offset, ci->ci_bitmap_addr, bmap)) continue;
                uint32_t min_bit = (ci->ci_addr == 0) ? 1024u : 0u;
                uint32_t b = min_bit;
                uint32_t chunk_free_budget = ci->ci_free_count;
                bool used_this_chunk = false;
                while (b < ci->ci_block_count && remaining > 0 && chunk_free_budget > 0 && rc < max_runs) {
                    uint64_t paddr = ci->ci_addr + b;
                    bool used = (((bmap[b >> 3] >> (b & 7u)) & 1u) != 0) || is_paddr_reserved(reserved, paddr);
                    if (used) { b++; continue; }
                    uint32_t start = b;
                    uint32_t len = 0;
                    uint32_t max_take = (remaining < chunk_free_budget) ? remaining : chunk_free_budget;
                    while (b < ci->ci_block_count && len < max_take) {
                        uint64_t cur_p = ci->ci_addr + b;
                        if ((((bmap[b >> 3] >> (b & 7u)) & 1u) != 0) || is_paddr_reserved(reserved, cur_p)) break;
                        b++;
                        len++;
                    }
                    if (len > 0) {
                        runs[rc].cib_paddr = cib_addrs[i];
                        runs[rc].chunk_index = idx;
                        runs[rc].chunk_addr = ci->ci_addr;
                        runs[rc].bitmap_paddr = ci->ci_bitmap_addr;
                        runs[rc].chunk_block_count = ci->ci_block_count;
                        runs[rc].bit_start = start;
                        runs[rc].bit_count = len;
                        rc++;
                        remaining -= len;
                        chunk_free_budget -= len;
                        used_this_chunk = true;
                    }
                }
                if (used_this_chunk) {
                    distinct_chunks++;
                }
            }
        }
        if (remaining == 0 && rc > 0) {
            *out_run_count = rc;
            free(cib_addrs);
            return true;
        }
    }

    free(cib_addrs);
    fprintf(stderr, "ERROR: Could not find %u free blocks in any initialized APFS chunk bitmap.\n", need_blocks);
    return false;
}

static int run_fsck_apfs_capture(const char *dev_path, char **out_buf) {
    if (out_buf) *out_buf = NULL;

    /* Convert /dev/rdiskXsY -> /dev/diskXsY for fsck_apfs if needed */
    char clean_dev[256];
    if (strncmp(dev_path, "/dev/rdisk", 10) == 0) {
        snprintf(clean_dev, sizeof(clean_dev), "/dev/disk%s", dev_path + 10);
    } else {
        snprintf(clean_dev, sizeof(clean_dev), "%s", dev_path);
    }

    int pfd[2];
    if (pipe(pfd) != 0) {
        return -1;
    }

    pid_t pid = fork();
    if (pid < 0) {
        close(pfd[0]);
        close(pfd[1]);
        return -1;
    }
    if (pid == 0) {
        close(pfd[0]);
        dup2(pfd[1], STDOUT_FILENO);
        dup2(pfd[1], STDERR_FILENO);
        close(pfd[1]);
        execl("/sbin/fsck_apfs", "fsck_apfs", "-n", "-l", clean_dev, (char *)NULL);
        _exit(127);
    }

    close(pfd[1]);
    size_t cap = FSCK_INITIAL_CAPTURE_BYTES;
    size_t used = 0;
    char *buf = (char *)malloc(cap);
    if (buf) buf[0] = '\0';

    char tmp[4096];
    for (;;) {
        ssize_t r = read(pfd[0], tmp, sizeof(tmp));
        if (r < 0) {
            if (errno == EINTR) continue;
            break;
        }
        if (r == 0) break;
        if (buf && used < FSCK_MAX_CAPTURE_BYTES - 1u) {
            size_t want = (size_t)r;
            size_t max_add = (FSCK_MAX_CAPTURE_BYTES - 1u) - used;
            if (want > max_add) want = max_add;
            if (used + want + 1u > cap) {
                size_t new_cap = cap;
                while (new_cap < used + want + 1u && new_cap < FSCK_MAX_CAPTURE_BYTES) {
                    new_cap *= 2u;
                }
                if (new_cap > FSCK_MAX_CAPTURE_BYTES) new_cap = FSCK_MAX_CAPTURE_BYTES;
                char *grown = (char *)realloc(buf, new_cap);
                if (grown) {
                    buf = grown;
                    cap = new_cap;
                } else {
                    want = (cap > used + 1u) ? (cap - 1u - used) : 0u;
                }
            }
            if (want > 0) {
                memcpy(buf + used, tmp, want);
                used += want;
                buf[used] = '\0';
            }
        }
    }
    close(pfd[0]);

    int status = 0;
    pid_t wp;
    do {
        wp = waitpid(pid, &status, 0);
    } while (wp < 0 && errno == EINTR);
    if (wp < 0) {
        free(buf);
        return -1;
    }

    if (out_buf) {
        *out_buf = buf;
    } else {
        free(buf);
    }

    if (WIFEXITED(status)) {
        return WEXITSTATUS(status);
    }
    return -1;
}

/* Returns true if fsck_apfs verified the container superblock, EFI jumpstart record,
 * space manager, and object map with ZERO errors, and only stopped on the encryption
 * keybag section (expected on unmounted cross-arch / T2 TDM containers where the Host
 * Mac cannot unwrap the target hardware keybag offline).
 */
static bool fsck_failure_is_preexisting_keybag_only(const char *fsck_output) {
    if (!fsck_output || fsck_output[0] == '\0') return false;
    const char *enc_section = strstr(fsck_output, "Checking the encryption key structures.");
    if (!enc_section) return false;
    if (!strstr(fsck_output, "container keybag") && !strstr(fsck_output, "Encryption key structures")) {
        return false;
    }
    /* Every section we modify (superblock, EFI jumpstart, space manager, object map)
     * runs BEFORE "Checking the encryption key structures." and must have ZERO errors.
     */
    if (!strstr(fsck_output, "Checking the container superblock.") ||
        !strstr(fsck_output, "Checking the space manager.") ||
        !strstr(fsck_output, "Checking the object map.")) {
        return false;
    }
    const char *first_err = strstr(fsck_output, "error:");
    if (first_err && first_err < enc_section) {
        return false;
    }
    const char *first_warn_js = strstr(fsck_output, "jumpstart");
    if (first_warn_js && strstr(first_warn_js, "invalid") && strstr(first_warn_js, "invalid") < enc_section) {
        return false;
    }
    return true;
}

static void print_usage(void) {
    fprintf(stderr,
            "Usage:\n"
            "  yes-apfs-efi-embed --device /dev/rdiskXsY --efi /path/to/apfs.efi [--skip-fsck] [--force]\n"
            "  yes-apfs-efi-embed --check /dev/rdiskXsY\n");
}

int main(int argc, char **argv) {
    const char *device_path = NULL;
    const char *efi_path = NULL;
    bool check_only = false;
    bool force_embed = false;
    bool skip_fsck = false;

    for (int i = 1; i < argc; i++) {
        if (strcmp(argv[i], "--help") == 0 || strcmp(argv[i], "-h") == 0) {
            print_usage();
            return 0;
        } else if (strcmp(argv[i], "--device") == 0 && i + 1 < argc) {
            device_path = argv[++i];
        } else if (strcmp(argv[i], "--efi") == 0 && i + 1 < argc) {
            efi_path = argv[++i];
        } else if (strcmp(argv[i], "--check") == 0 && i + 1 < argc) {
            device_path = argv[++i];
            check_only = true;
        } else if (strcmp(argv[i], "--force") == 0) {
            force_embed = true;
        } else if (strcmp(argv[i], "--skip-fsck") == 0) {
            skip_fsck = true;
        } else {
            print_usage();
            return 2;
        }
    }

    if (!device_path || (!check_only && !efi_path)) {
        print_usage();
        return 2;
    }

    /* Auto-normalize /dev/diskXsY -> /dev/rdiskXsY to bypass kernel buffer cache & EBUSY on APFS stores */
    char resolved_dev[512];
    const char *open_path = device_path;
    if (strncmp(device_path, "/dev/disk", 9) == 0) {
        snprintf(resolved_dev, sizeof(resolved_dev), "/dev/rdisk%s", device_path + 9);
        struct stat rst;
        if (stat(resolved_dev, &rst) == 0) {
            open_path = resolved_dev;
        }
    }

    int open_flags = check_only ? O_RDONLY : O_RDWR;
    int fd = -1;
    int last_errno = 0;
    for (int attempt = 0; attempt < 12; attempt++) {
        fd = open(open_path, open_flags);
        if (fd >= 0) break;
        last_errno = errno;
        if (last_errno != EBUSY && last_errno != EAGAIN) break;
        usleep(250000); /* 250ms backoff while apfs.kext finishes flushing */
    }
    if (fd < 0) {
        fprintf(stderr, "ERROR: Failed to open %s: %s\n", open_path, strerror(last_errno ? last_errno : errno));
        return 1;
    }

    uint64_t base_offset = 0;
    uint8_t nxsb[APFS_BLOCK_SIZE];
    uint64_t nxsb_paddr = 0;
    if (!find_latest_nxsb(fd, base_offset, nxsb, &nxsb_paddr)) {
        close(fd);
        return 1;
    }

    uint64_t existing_js = read_u64_le(nxsb + NX_EFI_JUMPSTART_OFFSET);
    uint64_t container_blocks = read_u64_le(nxsb + 40);
    uint64_t latest_xid = read_u64_le(nxsb + 16);

    if (check_only) {
        printf("APFS_CONTAINER=%s XID=%llu BLOCKS=%llu NX_EFI_JUMPSTART=0x%llx STATUS=%s\n",
               device_path,
               (unsigned long long)latest_xid,
               (unsigned long long)container_blocks,
               (unsigned long long)existing_js,
               existing_js != 0 ? "EMBEDDED" : "MISSING");
        close(fd);
        return existing_js != 0 ? 0 : 3;
    }

    if (existing_js != 0 && !force_embed) {
        printf("OK: APFS EFI Jumpstart driver is already embedded (paddr=0x%llx) on %s.\n",
               (unsigned long long)existing_js, device_path);
        close(fd);
        return 0;
    }

    /* Read apfs.efi binary */
    struct stat st;
    if (stat(efi_path, &st) != 0) {
        fprintf(stderr, "ERROR: Failed to stat apfs.efi file '%s': %s\n",
                efi_path, strerror(errno));
        close(fd);
        return 1;
    }
    if (st.st_size < 4096 || st.st_size > 16 * 1024 * 1024) {
        fprintf(stderr, "ERROR: Invalid apfs.efi file '%s' (size=%lld).\n",
                efi_path, (long long)st.st_size);
        close(fd);
        return 1;
    }
    size_t efi_len = (size_t)st.st_size;
    uint8_t *efi_data = (uint8_t *)calloc(1, ((efi_len + APFS_BLOCK_SIZE - 1) / APFS_BLOCK_SIZE) * APFS_BLOCK_SIZE);
    if (!efi_data) {
        fprintf(stderr, "ERROR: Out of memory loading apfs.efi.\n");
        close(fd);
        return 1;
    }
    int efi_fd = open(efi_path, O_RDONLY);
    if (efi_fd < 0) {
        fprintf(stderr, "ERROR: Failed to open %s: %s\n", efi_path, strerror(errno));
        free(efi_data);
        close(fd);
        return 1;
    }
    size_t got = 0;
    while (got < efi_len) {
        ssize_t r = read(efi_fd, efi_data + got, efi_len - got);
        if (r < 0) {
            if (errno == EINTR) continue;
            break;
        }
        if (r == 0) break;
        got += (size_t)r;
    }
    close(efi_fd);
    if (got != efi_len) {
        fprintf(stderr, "ERROR: Short read of apfs.efi (%zu/%zu bytes).\n", got, efi_len);
        free(efi_data);
        close(fd);
        return 1;
    }
    /* Verify PE/COFF MZ signature of valid UEFI apfs.efi driver */
    if (efi_data[0] != 'M' || efi_data[1] != 'Z') {
        fprintf(stderr, "ERROR: '%s' is not a valid PE/COFF UEFI apfs.efi binary (missing MZ header).\n", efi_path);
        free(efi_data);
        close(fd);
        return 1;
    }

    uint32_t data_blocks = (uint32_t)((efi_len + APFS_BLOCK_SIZE - 1) / APFS_BLOCK_SIZE);
    uint32_t total_blocks = data_blocks + 1u; /* 1 block for nx_efi_jumpstart_t + data_blocks for apfs.efi */

    /* Locate spaceman_phys_t */
    uint64_t sm_paddr = 0;
    if (!find_spaceman_paddr(fd, base_offset, nxsb, &sm_paddr)) {
        free(efi_data);
        close(fd);
        return 1;
    }
    uint8_t sm_blk[APFS_BLOCK_SIZE];
    if (!read_block(fd, base_offset, sm_paddr, sm_blk) || !verify_block_checksum(sm_blk, APFS_BLOCK_SIZE)) {
        fprintf(stderr, "ERROR: Failed to read/verify spaceman_phys_t at paddr %llu.\n",
                (unsigned long long)sm_paddr);
        free(efi_data);
        close(fd);
        return 1;
    }

    /* Build strict reserved physical range table so we NEVER collide with keylocker, checkpoints, or omap */
    reserved_ranges_t reserved;
    memset(&reserved, 0, sizeof(reserved));
    add_reserved_range(&reserved, 0, 1024);
    uint32_t xp_desc_blocks = read_u32_le(nxsb + 104);
    uint32_t xp_data_blocks = read_u32_le(nxsb + 108);
    uint64_t xp_desc_base   = read_u64_le(nxsb + 112);
    uint64_t xp_data_base   = read_u64_le(nxsb + 120);
    if ((xp_desc_blocks & 0x80000000u) == 0 && xp_desc_blocks > 0) {
        add_reserved_range(&reserved, xp_desc_base, xp_desc_blocks);
    }
    if ((xp_data_blocks & 0x80000000u) == 0 && xp_data_blocks > 0) {
        add_reserved_range(&reserved, xp_data_base, xp_data_blocks);
    }
    uint64_t omap_oid   = read_u64_le(nxsb + 160);
    uint64_t reaper_oid = read_u64_le(nxsb + 168);
    if (omap_oid > 0)   add_reserved_range(&reserved, omap_oid, 1);
    if (reaper_oid > 0) add_reserved_range(&reserved, reaper_oid, 1);
    add_reserved_range(&reserved, sm_paddr, 1);
    uint64_t keylocker_start  = read_u64_le(nxsb + NX_KEYLOCKER_OFFSET);
    uint64_t keylocker_blocks = read_u64_le(nxsb + NX_KEYLOCKER_OFFSET + 8);
    if (keylocker_start > 0 && keylocker_blocks > 0 && keylocker_blocks <= 1024) {
        add_reserved_range(&reserved, keylocker_start, keylocker_blocks);
    }

    /* Capture pre-embed fsck_apfs baseline so pre-existing cross-arch keybag warnings never cause false rollbacks */
    bool baseline_had_keybag_only = false;
    if (!skip_fsck) {
        char *base_fsck_buf = NULL;
        int base_rc = run_fsck_apfs_capture(device_path, &base_fsck_buf);
        if (base_rc != 0 && fsck_failure_is_preexisting_keybag_only(base_fsck_buf)) {
            baseline_had_keybag_only = true;
        }
        free(base_fsck_buf);
    }

    /* Find free blocks inside a single initialized chunk (supports contiguous or multi-extent) */
    alloc_chunk_run_t runs[MAX_JUMPSTART_EXTENTS];
    size_t run_count = 0;
    if (!find_allocation_in_spaceman(fd, base_offset, sm_blk, container_blocks, &reserved,
                                     total_blocks, runs, MAX_JUMPSTART_EXTENTS, &run_count)) {
        free(efi_data);
        close(fd);
        return 1;
    }

    /* Collect all distinct CIB and bitmap blocks touched by runs[] (supports single- and multi-chunk Pass 3) */
    uint8_t blk0[APFS_BLOCK_SIZE];
    if (!read_block(fd, base_offset, 0, blk0)) {
        free(efi_data);
        close(fd);
        return 1;
    }

    typedef struct {
        uint64_t paddr;
        uint8_t  data[APFS_BLOCK_SIZE];
    } meta_block_t;

    meta_block_t mod_cibs[MAX_MODIFIED_META_BLOCKS];
    size_t mod_cib_count = 0;
    meta_block_t mod_bmaps[MAX_MODIFIED_META_BLOCKS];
    size_t mod_bmap_count = 0;

    rollback_log_t rlog;
    memset(&rlog, 0, sizeof(rlog));
    if (!record_rollback(&rlog, 0, blk0) ||
        !record_rollback(&rlog, nxsb_paddr, nxsb) ||
        !record_rollback(&rlog, sm_paddr, sm_blk)) {
        free(efi_data);
        close(fd);
        return 1;
    }

    for (size_t r = 0; r < run_count; r++) {
        size_t ci_pos = mod_cib_count;
        for (size_t j = 0; j < mod_cib_count; j++) {
            if (mod_cibs[j].paddr == runs[r].cib_paddr) { ci_pos = j; break; }
        }
        if (ci_pos == mod_cib_count) {
            if (mod_cib_count >= MAX_MODIFIED_META_BLOCKS ||
                !read_block(fd, base_offset, runs[r].cib_paddr, mod_cibs[mod_cib_count].data) ||
                !record_rollback(&rlog, runs[r].cib_paddr, mod_cibs[mod_cib_count].data)) {
                free(efi_data);
                close(fd);
                return 1;
            }
            mod_cibs[mod_cib_count].paddr = runs[r].cib_paddr;
            mod_cib_count++;
        }

        size_t bm_pos = mod_bmap_count;
        for (size_t j = 0; j < mod_bmap_count; j++) {
            if (mod_bmaps[j].paddr == runs[r].bitmap_paddr) { bm_pos = j; break; }
        }
        if (bm_pos == mod_bmap_count) {
            if (mod_bmap_count >= MAX_MODIFIED_META_BLOCKS ||
                !read_block(fd, base_offset, runs[r].bitmap_paddr, mod_bmaps[mod_bmap_count].data) ||
                !record_rollback(&rlog, runs[r].bitmap_paddr, mod_bmaps[mod_bmap_count].data)) {
                free(efi_data);
                close(fd);
                return 1;
            }
            mod_bmaps[mod_bmap_count].paddr = runs[r].bitmap_paddr;
            mod_bmap_count++;
        }
    }

    /* Phase 1: Validate all runs and apply in-memory bitmap/CIB updates BEFORE writing any raw blocks */
    uint64_t js_paddr = runs[0].chunk_addr + runs[0].bit_start;
    prange_t extents[MAX_JUMPSTART_EXTENTS];
    uint32_t extent_count = 0;
    uint32_t planned_data_blocks = 0;
    uint32_t max_cib_chunks = (APFS_BLOCK_SIZE - 40u) / (uint32_t)sizeof(chunk_info_t);

    for (size_t r = 0; r < run_count; r++) {
        uint32_t start_bit = runs[r].bit_start;
        uint32_t count_bits = runs[r].bit_count;
        /* Locate this run's bitmap and CIB block */
        uint8_t *run_bmap = NULL;
        for (size_t j = 0; j < mod_bmap_count; j++) {
            if (mod_bmaps[j].paddr == runs[r].bitmap_paddr) { run_bmap = mod_bmaps[j].data; break; }
        }
        uint8_t *run_cib = NULL;
        for (size_t j = 0; j < mod_cib_count; j++) {
            if (mod_cibs[j].paddr == runs[r].cib_paddr) { run_cib = mod_cibs[j].data; break; }
        }
        if (!run_bmap || !run_cib || count_bits == 0 ||
            start_bit > APFS_BLOCK_SIZE * 8u ||
            count_bits > (APFS_BLOCK_SIZE * 8u) - start_bit) {
            fprintf(stderr, "ERROR: Internal allocation run validation failed (run=%zu).\n", r);
            free(efi_data);
            close(fd);
            return 1;
        }
        chunk_info_block_t *cib_mut = (chunk_info_block_t *)run_cib;
        if (runs[r].chunk_index >= max_cib_chunks ||
            runs[r].chunk_index >= cib_mut->cib_chunk_info_count) {
            fprintf(stderr, "ERROR: Invalid chunk index %u in CIB.\n", runs[r].chunk_index);
            free(efi_data);
            close(fd);
            return 1;
        }
        chunk_info_t *ci_mut = &cib_mut->cib_chunk_info[runs[r].chunk_index];
        if (count_bits > ci_mut->ci_free_count) {
            fprintf(stderr, "ERROR: Allocation count (%u) exceeds chunk ci_free_count (%u) — aborting before disk write.\n",
                    count_bits, ci_mut->ci_free_count);
            free(efi_data);
            close(fd);
            return 1;
        }

        /* Mark ALL bits in this run allocated in bitmap & decrement chunk free count */
        for (uint32_t k = 0; k < count_bits; k++) {
            uint32_t b = start_bit + k;
            run_bmap[b >> 3] |= (uint8_t)(1u << (b & 7u));
        }
        ci_mut->ci_free_count -= count_bits;

        uint32_t data_start_bit = (r == 0) ? (start_bit + 1u) : start_bit;
        uint32_t data_count = (r == 0) ? (count_bits - 1u) : count_bits;
        if (data_count == 0) continue;

        uint64_t ext_paddr = runs[r].chunk_addr + data_start_bit;
        extents[extent_count].start_paddr = ext_paddr;
        extents[extent_count].block_count = data_count;
        extent_count++;
        planned_data_blocks += data_count;
    }

    if (planned_data_blocks != data_blocks || extent_count == 0) {
        fprintf(stderr, "ERROR: Internal extent allocation mismatch (%u != %u) — aborting before disk write.\n",
                planned_data_blocks, data_blocks);
        free(efi_data);
        close(fd);
        return 1;
    }

    spaceman_device_t sd_main;
    memcpy(&sd_main, sm_blk + 48, sizeof(sd_main));
    if (sd_main.sm_free_count < (uint64_t)total_blocks) {
        fprintf(stderr, "ERROR: Spaceman free count (%llu) < total_blocks (%u) — aborting before disk write.\n",
                (unsigned long long)sd_main.sm_free_count, total_blocks);
        free(efi_data);
        close(fd);
        return 1;
    }

    /* Phase 2: Write apfs.efi payload blocks to validated extents */
    uint32_t written_data_blocks = 0;
    for (uint32_t e = 0; e < extent_count; e++) {
        for (uint64_t k = 0; k < extents[e].block_count; k++) {
            const uint8_t *src = efi_data + (size_t)written_data_blocks * APFS_BLOCK_SIZE;
            if (!write_block(fd, base_offset, extents[e].start_paddr + k, src)) {
                apply_rollback(fd, base_offset, &rlog);
                free(efi_data);
                close(fd);
                return 1;
            }
            written_data_blocks++;
        }
    }

    /* Construct nx_efi_jumpstart_t block ("JSDR" v1) */
    uint8_t js_blk[APFS_BLOCK_SIZE];
    memset(js_blk, 0, sizeof(js_blk));
    nx_efi_jumpstart_t *js = (nx_efi_jumpstart_t *)js_blk;
    js->nej_o.o_oid     = js_paddr;
    js->nej_o.o_xid     = latest_xid;
    js->nej_o.o_type    = OBJ_PHYSICAL | OBJECT_TYPE_EFI_JUMPSTART;
    js->nej_o.o_subtype = 0;
    js->nej_magic       = NX_EFI_JUMPSTART_MAGIC;
    js->nej_version     = NX_EFI_JUMPSTART_VERSION;
    js->nej_efi_file_len = (uint32_t)efi_len;
    js->nej_num_extents  = extent_count;
    for (uint32_t e = 0; e < extent_count; e++) {
        js->nej_rec_extents[e] = extents[e];
    }
    stamp_block_checksum(js_blk, APFS_BLOCK_SIZE);

    /* Re-stamp Fletcher-64 checksum on every modified CIB */
    for (size_t j = 0; j < mod_cib_count; j++) {
        stamp_block_checksum(mod_cibs[j].data, APFS_BLOCK_SIZE);
    }

    /* Update spaceman SD_MAIN free count & checksum */
    sd_main.sm_free_count -= (uint64_t)total_blocks;
    memcpy(sm_blk + 48, &sd_main, sizeof(sd_main));
    stamp_block_checksum(sm_blk, APFS_BLOCK_SIZE);

    /* Update latest checkpoint NXSB AND Block 0 NXSB with nx_efi_jumpstart = js_paddr */
    write_u64_le(nxsb + NX_EFI_JUMPSTART_OFFSET, js_paddr);
    stamp_block_checksum(nxsb, APFS_BLOCK_SIZE);
    memcpy(blk0, nxsb, APFS_BLOCK_SIZE);

    /* Commit blocks in safe order: JSDR -> bitmaps -> CIBs -> spaceman -> checkpoint NXSB -> block 0 NXSB */
    bool ok = write_block(fd, base_offset, js_paddr, js_blk);
    for (size_t j = 0; ok && j < mod_bmap_count; j++) {
        ok = write_block(fd, base_offset, mod_bmaps[j].paddr, mod_bmaps[j].data);
    }
    for (size_t j = 0; ok && j < mod_cib_count; j++) {
        ok = write_block(fd, base_offset, mod_cibs[j].paddr, mod_cibs[j].data);
    }
    ok = ok
      && write_block(fd, base_offset, sm_paddr, sm_blk)
      && write_block(fd, base_offset, nxsb_paddr, nxsb)
      && write_block(fd, base_offset, 0, blk0)
      && (fsync(fd) == 0);
    if (ok) {
        (void)fcntl(fd, F_FULLFSYNC);
    }

    if (!ok) {
        apply_rollback(fd, base_offset, &rlog);
        free(efi_data);
        close(fd);
        return 1;
    }

    const char *fsck_note = "";
    if (!skip_fsck) {
        char *fsck_buf = NULL;
        int fsck_rc = run_fsck_apfs_capture(device_path, &fsck_buf);
        if (fsck_rc == 0) {
            fsck_note = " (fsck_apfs -n PASSED)";
        } else if (baseline_had_keybag_only &&
                   fsck_buf != NULL &&
                   strstr(fsck_buf, "Checking the EFI jumpstart record.") != NULL &&
                   fsck_failure_is_preexisting_keybag_only(fsck_buf)) {
            fsck_note = " (EFI Jumpstart, Superblock & Space Manager PASSED; pre-existing cross-arch keybag note ignored)";
        } else {
            if (fsck_buf && fsck_buf[0] != '\0') {
                fprintf(stderr, "%s", fsck_buf);
            }
            free(fsck_buf);
            fprintf(stderr, "ERROR: fsck_apfs verification failed (rc=%d) after embedding apfs.efi — rolling back!\n", fsck_rc);
            apply_rollback(fd, base_offset, &rlog);
            free(efi_data);
            close(fd);
            return 1;
        }
        free(fsck_buf);
    }

    printf("OK: Embedded apfs.efi (%zu bytes, %u extent(s)) at nx_efi_jumpstart=0x%llx on %s%s.\n",
           efi_len, extent_count, (unsigned long long)js_paddr, device_path, fsck_note);
    free(efi_data);
    close(fd);
    return 0;
}
