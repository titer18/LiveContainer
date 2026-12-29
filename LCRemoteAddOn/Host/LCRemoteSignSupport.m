//
//  LCRemoteSignSupport.m
//  LCRemoteAddOn
//
//  Kernel-side "is this Mach-O slice already validly signed?" check, mirroring checkCodeSignature()
//  from LiveContainer/LCMachOUtils.m (which is not an exported symbol). Used by LCTweakManager.sign
//  when force=false to skip dylibs that are already valid.
//

#import <Foundation/Foundation.h>
#import <fcntl.h>
#import <unistd.h>
#import <mach-o/fat.h>
#import <mach-o/loader.h>

static off_t LCRemoteArm64SliceOffset(int fd) {
    uint32_t magic = 0;
    if (pread(fd, &magic, sizeof(magic), 0) != (ssize_t)sizeof(magic)) return -1;
    if (magic == MH_MAGIC_64) return 0;
    if (magic == FAT_MAGIC || magic == FAT_CIGAM) {
        struct fat_header fh;
        if (pread(fd, &fh, sizeof(fh), 0) != (ssize_t)sizeof(fh)) return -1;
        uint32_t n = (magic == FAT_CIGAM) ? OSSwapBigToHostInt32(fh.nfat_arch) : fh.nfat_arch;
        for (uint32_t i = 0; i < n && i < 32; i++) {
            struct fat_arch fa;
            off_t pos = (off_t)sizeof(fh) + (off_t)i * (off_t)sizeof(fa);
            if (pread(fd, &fa, sizeof(fa), pos) != (ssize_t)sizeof(fa)) break;
            cpu_type_t cpu = (magic == FAT_CIGAM) ? OSSwapBigToHostInt32(fa.cputype) : fa.cputype;
            off_t off = (magic == FAT_CIGAM) ? (off_t)OSSwapBigToHostInt32(fa.offset) : (off_t)fa.offset;
            if (cpu == CPU_TYPE_ARM64) return off;
        }
    }
    return -1;
}

bool LCRemoteCheckCodeSignature(const char *path) {
    int fd = open(path, O_RDONLY);
    if (fd < 0) return false;
    bool ans = false;
    @try {
        off_t sliceOffset = LCRemoteArm64SliceOffset(fd);
        if (sliceOffset < 0) return false;
        struct mach_header_64 mh;
        if (pread(fd, &mh, sizeof(mh), sliceOffset) != (ssize_t)sizeof(mh)) return false;
        if (mh.magic != MH_MAGIC_64) return false;
        uint32_t dataoff = 0, datasize = 0;
        off_t pos = sliceOffset + (off_t)sizeof(mh);
        for (uint32_t i = 0; i < mh.ncmds; i++) {
            struct load_command lc;
            if (pread(fd, &lc, sizeof(lc), pos) != (ssize_t)sizeof(lc)) break;
            if (lc.cmdsize < sizeof(lc)) break;
            if (lc.cmd == LC_CODE_SIGNATURE) {
                struct linkedit_data_command ldc;
                if (pread(fd, &ldc, sizeof(ldc), pos) == (ssize_t)sizeof(ldc)) {
                    dataoff = ldc.dataoff;
                    datasize = ldc.datasize;
                }
                break;
            }
            pos += lc.cmdsize;
        }
        if (datasize == 0) return false;

        fsignatures_t siginfo;
        memset(&siginfo, 0, sizeof(siginfo));
        siginfo.fs_file_start = sliceOffset;
        siginfo.fs_blob_start = (void *)(long)dataoff;
        siginfo.fs_blob_size = datasize;
        if (fcntl(fd, F_ADDFILESIGS_RETURN, &siginfo) == -1) return false;

        fchecklv_t checkInfo;
        char messageBuffer[512];
        messageBuffer[0] = '\0';
        memset(&checkInfo, 0, sizeof(checkInfo));
        checkInfo.lv_error_message_size = sizeof(messageBuffer);
        checkInfo.lv_error_message = messageBuffer;
        checkInfo.lv_file_start = sliceOffset;
        ans = (fcntl(fd, F_CHECK_LV, &checkInfo) == 0);
    } @finally {
        close(fd);
    }
    return ans;
}
