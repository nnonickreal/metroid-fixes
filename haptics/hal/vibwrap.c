// vibwrap: bind-mounted over /vendor/bin/hw/vendor.qti.hardware.vibrator.service.
// Starts the untouched stock HAL (a copy under /data/nativetest64/vendor/, a path the
// linker maps to the vendor namespace) with LD_PRELOAD=phmvib shim. If anything is missing,
// it starts the stock binary without the shim.
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>

#define STOCK "/data/nativetest64/vendor/phm/vendor.qti.hardware.vibrator.service"
#define SHIM  "/vendor/dsp/lost+found/libphmvib.so"

int main(int argc, char **argv) {
    (void)argc;
    if (access(SHIM, R_OK) == 0 && access("/data/nativetest64/vendor/phm/disable", F_OK) != 0)
        setenv("LD_PRELOAD", SHIM, 1);
    argv[0] = (char *)STOCK;
    execv(STOCK, argv);
    perror("vibwrap: exec stock HAL");
    return 1;
}
