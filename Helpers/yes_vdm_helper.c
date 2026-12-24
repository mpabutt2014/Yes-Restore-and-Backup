/*
 * yes_vdm_helper.c
 * Yes Restore & Backup — Native Zero-Dependency Apple Silicon USB-PD VDM Helper
 *
 * Developed by Muhammad Muzammal Ashraf
 *
 * Uses Apple's built-in AppleHPM / AppleHPMLib.plugin IOKit interface
 * (AppleHPMARMI2C on M1/M2/M3 ACE2 and AppleHPMARMSPMI on M3 Pro/Max & M4 ACE3)
 * to inspect Host USB-C ports and send Apple USB-PD Vendor Defined Messages:
 *   - list              : Read-only JSON list of Host AppleHPM USB-C ports (no root required)
 *   - dfu [--rid N]     : Put connected target Mac into True DFU mode (root required, SIP ON)
 *   - reboot [--rid N]  : Reboot connected target Mac cleanly (root required, SIP ON)
 */

#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOCFPlugIn.h>
#include <IOKit/IOKitLib.h>
#include <signal.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/sysctl.h>
#include <unistd.h>

static volatile sig_atomic_t g_cancelled = 0;

static void handle_cancel_signal(int sig) {
    (void)sig;
    g_cancelled = 1;
}

static void install_signal_handlers(void) {
    struct sigaction sa;
    memset(&sa, 0, sizeof(sa));
    sa.sa_handler = handle_cancel_signal;
    sigemptyset(&sa.sa_mask);
    sa.sa_flags = 0;
    sigaction(SIGINT, &sa, NULL);
    sigaction(SIGTERM, &sa, NULL);
}

/* AppleHPMLib.plugin IOCFPlugIn UUIDs */
#define kAppleHPMLibType CFUUIDGetConstantUUIDWithBytes(NULL, \
    0x12, 0xA1, 0xDC, 0xCF, 0xCF, 0x7A, 0x47, 0x75, \
    0xBE, 0xE5, 0x9C, 0x43, 0x19, 0xF4, 0xCD, 0x2B)

#define kAppleHPMLibInterface CFUUIDGetConstantUUIDWithBytes(NULL, \
    0xC1, 0x3A, 0xCD, 0xD9, 0x20, 0x9E, 0x4B, 0x01, \
    0xB7, 0xBE, 0xE0, 0x5C, 0xD8, 0x83, 0xC7, 0xB1)

typedef struct AppleHPMLib {
    IUNKNOWN_C_GUTS;
    uint16_t version;
    uint16_t revision;

    IOReturn (*Read)(void *self, uint64_t chipAddr, uint8_t dataAddr,
                     void *buf, uint64_t len, uint32_t flags, uint64_t *rlen);
    IOReturn (*Write)(void *self, uint64_t chipAddr, uint8_t dataAddr,
                      const void *buf, uint64_t len, uint32_t flags);
    IOReturn (*Command)(void *self, uint64_t chipAddr, uint32_t cmd,
                        uint32_t flags);
} AppleHPMLib;

static bool is_apple_silicon_host(void) {
    int arm64 = 0;
    size_t sz = sizeof(arm64);
    if (sysctlbyname("hw.optional.arm64", &arm64, &sz, NULL, 0) == 0 && arm64 == 1) {
        return true;
    }
#if defined(__arm64__) || defined(__aarch64__)
    return true;
#else
    return false;
#endif
}

static bool get_host_board_name(char *outBuf, size_t outBufSize) {
    if (!outBuf || outBufSize < 8) return false;
    outBuf[0] = '\0';

    io_service_t service = IOServiceGetMatchingService(
        kIOMainPortDefault,
        IOServiceMatching("IOPlatformExpertDevice")
    );
    if (!service) return false;

    io_name_t name;
    memset(name, 0, sizeof(name));
    kern_return_t kr = IORegistryEntryGetName(service, name);
    IOObjectRelease(service);

    if (kr != KERN_SUCCESS || name[0] == '\0') {
        return false;
    }
    strncpy(outBuf, name, outBufSize - 1);
    outBuf[outBufSize - 1] = '\0';
    return true;
}

static bool get_unlock_key(uint32_t *outKey, char *outBoardName, size_t outBoardSize) {
    char board[128];
    if (!get_host_board_name(board, sizeof(board))) {
        return false;
    }
    if (outBoardName && outBoardSize > 0) {
        strncpy(outBoardName, board, outBoardSize - 1);
        outBoardName[outBoardSize - 1] = '\0';
    }
    if (strlen(board) < 4) {
        return false;
    }
    /* Intel Macs report "MacBookPro..." / "iMac..." rather than Apple Silicon "JxxxAP" */
    if (strncmp(board, "Mac", 3) == 0 || strncmp(board, "iMac", 4) == 0) {
        return false;
    }
    *outKey = ((uint32_t)(uint8_t)board[0] << 24) |
              ((uint32_t)(uint8_t)board[1] << 16) |
              ((uint32_t)(uint8_t)board[2] << 8)  |
              ((uint32_t)(uint8_t)board[3]);
    return true;
}

static bool read_cf_int_property(io_registry_entry_t entry, CFStringRef key, int *outVal) {
    CFTypeRef ref = IORegistryEntryCreateCFProperty(entry, key, kCFAllocatorDefault, 0);
    if (!ref) return false;
    bool ok = false;
    if (CFGetTypeID(ref) == CFNumberGetTypeID()) {
        int val = 0;
        if (CFNumberGetValue((CFNumberRef)ref, kCFNumberIntType, &val)) {
            *outVal = val;
            ok = true;
        }
    }
    CFRelease(ref);
    return ok;
}

static bool read_cf_bool_property(io_registry_entry_t entry, CFStringRef key, bool *outVal) {
    CFTypeRef ref = IORegistryEntryCreateCFProperty(entry, key, kCFAllocatorDefault, 0);
    if (!ref) return false;
    bool ok = false;
    if (CFGetTypeID(ref) == CFBooleanGetTypeID()) {
        *outVal = CFBooleanGetValue((CFBooleanRef)ref);
        ok = true;
    } else if (CFGetTypeID(ref) == CFNumberGetTypeID()) {
        int val = 0;
        if (CFNumberGetValue((CFNumberRef)ref, kCFNumberIntType, &val)) {
            *outVal = (val != 0);
            ok = true;
        }
    }
    CFRelease(ref);
    return ok;
}

static void read_cf_string_property(io_registry_entry_t entry, CFStringRef key, char *buf, size_t bufSize) {
    if (!buf || bufSize == 0) return;
    buf[0] = '\0';
    CFTypeRef ref = IORegistryEntryCreateCFProperty(entry, key, kCFAllocatorDefault, 0);
    if (!ref) return;
    if (CFGetTypeID(ref) == CFStringGetTypeID()) {
        CFStringGetCString((CFStringRef)ref, buf, (CFIndex)bufSize, kCFStringEncodingUTF8);
    }
    CFRelease(ref);
}

static void inspect_port_children(io_service_t hpmService, int *outAddress, bool *outConnected, char *outDesc, size_t descSize) {
    *outAddress = -1;
    *outConnected = false;
    if (outDesc && descSize > 0) outDesc[0] = '\0';

    io_iterator_t childIter = IO_OBJECT_NULL;
    if (IORegistryEntryGetChildIterator(hpmService, kIOServicePlane, &childIter) != KERN_SUCCESS) {
        return;
    }

    io_registry_entry_t child;
    while ((child = IOIteratorNext(childIter)) != IO_OBJECT_NULL) {
        int addr = -1;
        if (*outAddress < 0 && read_cf_int_property(child, CFSTR("Address"), &addr)) {
            *outAddress = addr;
        }
        bool conn = false;
        if (read_cf_bool_property(child, CFSTR("ConnectionActive"), &conn) && conn) {
            *outConnected = true;
        }

        /* Also walk grandchildren (e.g., Port-USB-C@N under AppleHPMDevice) */
        io_iterator_t grandIter = IO_OBJECT_NULL;
        if (IORegistryEntryGetChildIterator(child, kIOServicePlane, &grandIter) == KERN_SUCCESS) {
            io_registry_entry_t grand;
            while ((grand = IOIteratorNext(grandIter)) != IO_OBJECT_NULL) {
                bool gConn = false;
                if (read_cf_bool_property(grand, CFSTR("ConnectionActive"), &gConn) && gConn) {
                    *outConnected = true;
                }
                if (outDesc && descSize > 0 && outDesc[0] == '\0') {
                    read_cf_string_property(grand, CFSTR("PortDescription"), outDesc, descSize);
                    if (outDesc[0] == '\0') {
                        read_cf_string_property(grand, CFSTR("Description"), outDesc, descSize);
                    }
                }
                IOObjectRelease(grand);
            }
            IOObjectRelease(grandIter);
        }

        IOObjectRelease(child);
    }
    IOObjectRelease(childIter);
}

static void print_json_escaped(const char *s) {
    putchar('"');
    if (s) {
        for (const unsigned char *p = (const unsigned char *)s; *p; ++p) {
            unsigned char c = *p;
            if (c == '"' || c == '\\') {
                putchar('\\');
                putchar(c);
            } else if (c < 0x20u) {
                printf("\\u00%02x", (unsigned int)c);
            } else if (c == 0x7fu) {
                printf("\\u007f");
            } else {
                /* Printable ASCII (0x20..0x7e) and valid UTF-8 bytes (>= 0x80) */
                putchar(c);
            }
        }
    }
    putchar('"');
}

/* Read-only JSON inventory of Host AppleHPM USB-C ports (no root required). */
static int cmd_list(void) {
    bool isArm = is_apple_silicon_host();
    char board[128] = {0};
    get_host_board_name(board, sizeof(board));

    printf("{\n");
    printf("  \"isAppleSiliconHost\": %s,\n", isArm ? "true" : "false");
    printf("  \"hostBoard\": ");
    print_json_escaped(board);
    printf(",\n");
    printf("  \"ports\": [\n");

    io_iterator_t iter = IO_OBJECT_NULL;
    kern_return_t kr = IOServiceGetMatchingServices(
        kIOMainPortDefault,
        IOServiceMatching("AppleHPM"),
        &iter
    );

    bool first = true;
    if (kr == KERN_SUCCESS) {
        io_service_t service;
        while ((service = IOIteratorNext(iter)) != IO_OBJECT_NULL) {
            int rid = -1;
            if (!read_cf_int_property(service, CFSTR("RID"), &rid)) {
                IOObjectRelease(service);
                continue;
            }
            char ioClass[128] = {0};
            read_cf_string_property(service, CFSTR("IOClass"), ioClass, sizeof(ioClass));
            if (ioClass[0] == '\0') {
                IOObjectGetClass(service, ioClass);
            }

            int address = -1;
            bool connected = false;
            char desc[128] = {0};
            inspect_port_children(service, &address, &connected, desc, sizeof(desc));

            if (!first) printf(",\n");
            first = false;
            printf("    { \"rid\": %d, \"ioClass\": ", rid);
            print_json_escaped(ioClass);
            printf(", \"address\": %d, \"connected\": %s, \"description\": ",
                   address, connected ? "true" : "false");
            print_json_escaped(desc);
            printf(" }");

            IOObjectRelease(service);
        }
        IOObjectRelease(iter);
    }

    printf("\n  ]\n}\n");
    return 0;
}

/* Low-level AppleHPM helpers */
static IOReturn hpm_read_reg(AppleHPMLib **dev, uint8_t reg, uint8_t *buf, uint64_t bufLen, uint64_t *outLen) {
    uint64_t rlen = 0;
    memset(buf, 0, (size_t)bufLen);
    IOReturn ret = (*dev)->Read(dev, 0, reg, buf, bufLen, 0, &rlen);
    if (outLen) *outLen = rlen;
    return ret;
}

static IOReturn hpm_command(AppleHPMLib **dev, uint32_t cmd, const void *args, uint64_t argsLen) {
    if (args && argsLen > 0) {
        IOReturn wret = (*dev)->Write(dev, 0, 9, args, argsLen, 0);
        if (wret != kIOReturnSuccess) {
            return wret;
        }
    }
    return (*dev)->Command(dev, 0, cmd, 0);
}

static bool hpm_read_mode(AppleHPMLib **dev, char modeOut[5]) {
    uint8_t buf[64];
    uint64_t rlen = 0;
    if (hpm_read_reg(dev, 0x03, buf, sizeof(buf), &rlen) != kIOReturnSuccess) {
        modeOut[0] = '\0';
        return false;
    }
    memcpy(modeOut, buf, 4);
    modeOut[4] = '\0';
    return true;
}

static bool hpm_unlock_ace(AppleHPMLib **dev, uint32_t key) {
    printf("[VDM] Unlocking USB-C Ace controller...\n");
    fflush(stdout);
    if (hpm_command(dev, 'LOCK', &key, sizeof(key)) == kIOReturnSuccess) {
        printf("[VDM] Unlock succeeded.\n");
        fflush(stdout);
        return true;
    }

    printf("[VDM] Controller locked; issuing single soft reset (Gaid) and retrying unlock...\n");
    fflush(stdout);
    if (hpm_command(dev, 'Gaid', NULL, 0) != kIOReturnSuccess) {
        fprintf(stderr, "[ERROR] Failed to reset HPM controller (Gaid).\n");
        return false;
    }
    usleep(500000);
    if (g_cancelled) {
        fprintf(stderr, "[VDM] Interrupted by signal during Ace unlock.\n");
        return false;
    }
    if (hpm_command(dev, 'LOCK', &key, sizeof(key)) != kIOReturnSuccess) {
        fprintf(stderr, "[ERROR] Failed to unlock HPM controller after reset.\n");
        return false;
    }
    printf("[VDM] Unlock succeeded after reset.\n");
    fflush(stdout);
    return true;
}

static bool hpm_send_vdm(AppleHPMLib **dev, const uint32_t *words, size_t count, bool *outAcked) {
    if (outAcked) *outAcked = false;
    if (!words || count == 0 || count > 7) return false;

    uint8_t initialRx[64];
    uint64_t rlen = 0;
    uint8_t rxSeqBefore = 0;
    if (hpm_read_reg(dev, 0x4d, initialRx, sizeof(initialRx), &rlen) == kIOReturnSuccess) {
        rxSeqBefore = initialRx[0];
    }

    uint8_t payload[64];
    memset(payload, 0, sizeof(payload));
    payload[0] = (uint8_t)((3u << 4) | (uint8_t)count);
    memcpy(payload + 1, words, count * sizeof(uint32_t));

    IOReturn ret = hpm_command(dev, 'VDMs', payload, 1 + count * sizeof(uint32_t));
    if (ret != kIOReturnSuccess) {
        fprintf(stderr, "[ERROR] HPM VDMs transmit command failed (IOReturn=0x%08x).\n", (unsigned int)ret);
        return false;
    }

    /* Poll register 0x4d up to 1.5s for VDM reply.
     * Emit explicit [VDM_ACK] vs [VDM_NO_ACK] telemetry so the host app can distinguish
     * a confirmed peer ACK from an unacknowledged transmit (M3/M4 instant reboot OR wrong port/cable). */
    for (int attempt = 0; attempt < 15; ++attempt) {
        if (g_cancelled) {
            fprintf(stderr, "[VDM] Interrupted by signal while awaiting VDM ACK; cleaning up.\n");
            return false;
        }
        usleep(100000);
        if (g_cancelled) {
            fprintf(stderr, "[VDM] Interrupted by signal while awaiting VDM ACK; cleaning up.\n");
            return false;
        }
        uint8_t rx[64];
        if (hpm_read_reg(dev, 0x4d, rx, sizeof(rx), &rlen) == kIOReturnSuccess && rx[0] != rxSeqBefore) {
            uint32_t replyHdr = 0;
            memcpy(&replyHdr, rx + 1, sizeof(replyHdr));
            if (outAcked) *outAcked = true;
            if (replyHdr == (words[0] | 0x40u)) {
                printf("[VDM_ACK] Target acknowledged VDM (reply=0x%08x).\n", replyHdr);
                fflush(stdout);
                return true;
            }
            printf("[VDM_ACK] Target responded with VDM header 0x%08x.\n", replyHdr);
            fflush(stdout);
            return true;
        }
    }

    printf("[VDM_NO_ACK] VDM transmitted without peer ACK within 1.5s (target either rebooted immediately or port/cable does not forward Apple debug VDM).\n");
    fflush(stdout);
    return true;
}

static io_service_t find_hpm_service_for_rid(int targetRID, char *outClass, size_t outClassSize) {
    io_iterator_t iter = IO_OBJECT_NULL;
    kern_return_t kr = IOServiceGetMatchingServices(
        kIOMainPortDefault,
        IOServiceMatching("AppleHPM"),
        &iter
    );
    if (kr != KERN_SUCCESS) return IO_OBJECT_NULL;

    io_service_t matched = IO_OBJECT_NULL;
    io_service_t service;
    while ((service = IOIteratorNext(iter)) != IO_OBJECT_NULL) {
        int rid = -1;
        if (read_cf_int_property(service, CFSTR("RID"), &rid) && rid == targetRID) {
            if (outClass && outClassSize > 0) {
                read_cf_string_property(service, CFSTR("IOClass"), outClass, outClassSize);
                if (outClass[0] == '\0') {
                    IOObjectGetClass(service, outClass);
                }
            }
            matched = service;
            break;
        }
        IOObjectRelease(service);
    }
    IOObjectRelease(iter);
    return matched;
}

static int cmd_send_action(const char *action, int targetRID, bool keepDBMa) {
    install_signal_handlers();

    if (!is_apple_silicon_host()) {
        fprintf(stderr, "[ERROR] Native USB-PD VDM DFU requires an Apple Silicon (M1–M4) Host Mac. Intel Host Macs do not expose AppleHPMARM USB-PD controllers.\n");
        return 2;
    }

    if (geteuid() != 0) {
        fprintf(stderr, "[ERROR] Root privileges are required to open AppleHPMUserClient.\n");
        return 13;
    }

    uint32_t unlockKey = 0;
    char boardName[128] = {0};
    if (!get_unlock_key(&unlockKey, boardName, sizeof(boardName))) {
        fprintf(stderr, "[ERROR] Unable to derive Apple Silicon unlock key from IOPlatformExpertDevice ('%s').\n", boardName);
        return 2;
    }

    printf("[VDM] Host board: %s | Target Host Port RID: %d | Action: %s\n", boardName, targetRID, action);
    fflush(stdout);

    char ioClass[128] = {0};
    io_service_t service = find_hpm_service_for_rid(targetRID, ioClass, sizeof(ioClass));
    if (service == IO_OBJECT_NULL) {
        fprintf(stderr, "[ERROR] No AppleHPM controller found for RID %d.\n", targetRID);
        return 4;
    }
    printf("[VDM] Matched HPM controller: %s (RID %d)\n", ioClass, targetRID);
    fflush(stdout);

    IOCFPlugInInterface **plugin = NULL;
    AppleHPMLib **device = NULL;
    SInt32 score = 0;
    int exitCode = 1;
    bool touchedDBMa = false;

    IOReturn kr = IOCreatePlugInInterfaceForService(
        service,
        kAppleHPMLibType,
        kIOCFPlugInInterfaceID,
        &plugin,
        &score
    );
    IOObjectRelease(service);

    if (kr != kIOReturnSuccess || !plugin) {
        fprintf(stderr, "[ERROR] IOCreatePlugInInterfaceForService failed (IOReturn=0x%08x).\n", (unsigned int)kr);
        return 5;
    }

    HRESULT hr = (*plugin)->QueryInterface(
        plugin,
        CFUUIDGetUUIDBytes(kAppleHPMLibInterface),
        (LPVOID *)&device
    );
    if (hr != S_OK || !device) {
        fprintf(stderr, "[ERROR] QueryInterface(kAppleHPMLibInterface) failed (HRESULT=0x%08x).\n", (unsigned int)hr);
        IODestroyPlugInInterface(plugin);
        return 6;
    }

    /* Check register 0x3f (Power Status) to verify a USB-C peer is physically attached on this RID */
    uint8_t pwr[64];
    uint64_t rlen = 0;
    IOReturn pwrRet = hpm_read_reg(device, 0x3f, pwr, sizeof(pwr), &rlen);
    if (pwrRet != kIOReturnSuccess || rlen < 1) {
        fprintf(stderr, "[ERROR] Failed to read Port RID %d Power Status register 0x3f (IOReturn=0x%08x, len=%llu).\n",
                targetRID, (unsigned int)pwrRet, (unsigned long long)rlen);
        exitCode = 5;
        goto cleanup;
    }
    {
        bool connected = (pwr[0] & 0x01u) != 0;
        const char *role = (pwr[0] & 0x02u) ? "Source" : "Sink";
        printf("[VDM] Port RID %d Power Status: %s (%s)\n", targetRID, connected ? "Connected" : "Disconnected", role);
        fflush(stdout);
        if (!connected) {
            fprintf(stderr, "[ERROR] No USB-C cable/device detected on Host Port RID %d. Connect a direct USB-C cable (no hub) to the target Mac's DFU port or select a different Host Port RID.\n", targetRID);
            exitCode = 3;
            goto cleanup;
        }
    }

    char mode[5] = {0};
    if (hpm_read_mode(device, mode)) {
        printf("[VDM] Current controller mode: %s\n", mode);
        fflush(stdout);
    }

    if (strncmp(mode, "DBMa", 4) != 0) {
        if (!hpm_unlock_ace(device, unlockKey)) {
            exitCode = g_cancelled ? 130 : 7;
            goto cleanup;
        }

        uint8_t enableFlag = 0x01;
        printf("[VDM] Entering DBMa debug mode...\n");
        fflush(stdout);
        IOReturn dbmRet = hpm_command(device, 'DBMa', &enableFlag, 1);
        if (dbmRet != kIOReturnSuccess) {
            fprintf(stderr, "[ERROR] Failed entering DBMa mode (IOReturn=0x%08x).\n", (unsigned int)dbmRet);
            exitCode = 8;
            goto cleanup;
        }
        touchedDBMa = true;
        usleep(100000);
        if (g_cancelled) {
            fprintf(stderr, "[VDM] Interrupted by signal after entering DBMa mode; cleaning up.\n");
            exitCode = 130;
            goto cleanup;
        }
        if (hpm_read_mode(device, mode)) {
            printf("[VDM] Active controller mode: %s\n", mode);
            fflush(stdout);
        }
    } else {
        /* Ace controller was already in DBMa (e.g. from a prior interrupted run).
         * Always exit DBMa in cleanup unless --keep-dbma was explicitly requested. */
        touchedDBMa = true;
    }

    if (g_cancelled) {
        fprintf(stderr, "[VDM] Interrupted by signal before sending VDM; cleaning up.\n");
        exitCode = 130;
        goto cleanup;
    }

    if (strcmp(action, "dfu") == 0) {
        const uint32_t dfuVDM[3] = { 0x05ac8012u, 0x00000106u, 0x80010000u };
        bool acked = false;
        printf("[VDM] Sending Apple USB-PD DFU trigger to target Mac...\n");
        fflush(stdout);
        if (!hpm_send_vdm(device, dfuVDM, 3, &acked)) {
            exitCode = g_cancelled ? 130 : 9;
            goto cleanup;
        }
        if (acked) {
            printf("[OK] DFU VDM acknowledged by target Mac. Entering True DFU mode.\n");
        } else {
            printf("[OK] DFU VDM sent (no peer ACK — verifying via USB DFU enumeration).\n");
        }
        exitCode = 0;
    } else if (strcmp(action, "reboot") == 0) {
        const uint32_t rebootVDM[3] = { 0x05ac8012u, 0x00000105u, 0x80000000u };
        bool acked = false;
        printf("[VDM] Sending Apple USB-PD Reboot trigger to target Mac...\n");
        fflush(stdout);
        if (!hpm_send_vdm(device, rebootVDM, 3, &acked)) {
            exitCode = g_cancelled ? 130 : 9;
            goto cleanup;
        }
        if (acked) {
            printf("[OK] Reboot VDM acknowledged by target Mac. Target is restarting.\n");
        } else {
            printf("[OK] Reboot VDM sent (no peer ACK — check target Mac screen/port).\n");
        }
        exitCode = 0;
    } else {
        fprintf(stderr, "[ERROR] Unknown action: %s\n", action);
        exitCode = 64;
    }

cleanup:
    if (touchedDBMa && !keepDBMa && device) {
        uint8_t disableFlag = 0x00;
        printf("[VDM] Exiting DBMa mode cleanly...\n");
        fflush(stdout);
        IOReturn exitRet = hpm_command(device, 'DBMa', &disableFlag, 1);
        if (exitRet != kIOReturnSuccess) {
            fprintf(stderr, "[WARN] Failed exiting DBMa mode (IOReturn=0x%08x).\n", (unsigned int)exitRet);
        }
    }
    if (device) {
        (*device)->Release(device);
    }
    if (plugin) {
        IODestroyPlugInInterface(plugin);
    }
    return exitCode;
}

static void print_usage(void) {
    fprintf(stderr,
        "Usage:\n"
        "  yes-vdm-helper list\n"
        "  yes-vdm-helper dfu [--rid <N>] [--keep-dbma]\n"
        "  yes-vdm-helper reboot [--rid <N>] [--keep-dbma]\n"
    );
}

int main(int argc, char **argv) {
    if (argc < 2) {
        print_usage();
        return 64;
    }

    const char *cmd = argv[1];
    if (strcmp(cmd, "--help") == 0 || strcmp(cmd, "-h") == 0) {
        print_usage();
        return 0;
    }
    if (strcmp(cmd, "list") == 0) {
        return cmd_list();
    }

    if (strcmp(cmd, "dfu") == 0 || strcmp(cmd, "reboot") == 0) {
        int rid = 0;
        bool keepDBMa = false;
        for (int i = 2; i < argc; ++i) {
            if (strcmp(argv[i], "--rid") == 0 && i + 1 < argc) {
                char *endp = NULL;
                long val = strtol(argv[++i], &endp, 10);
                if (!endp || *endp != '\0' || val < 0 || val > 32) {
                    fprintf(stderr, "[ERROR] Invalid --rid value.\n");
                    return 64;
                }
                rid = (int)val;
            } else if (strcmp(argv[i], "--keep-dbma") == 0) {
                keepDBMa = true;
            } else if (strcmp(argv[i], "--help") == 0 || strcmp(argv[i], "-h") == 0) {
                print_usage();
                return 0;
            } else {
                fprintf(stderr, "[ERROR] Unknown argument: %s\n", argv[i]);
                print_usage();
                return 64;
            }
        }
        return cmd_send_action(cmd, rid, keepDBMa);
    }

    print_usage();
    return 64;
}
