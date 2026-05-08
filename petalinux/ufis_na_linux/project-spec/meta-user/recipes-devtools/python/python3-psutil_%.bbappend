# Remove on-target GCC/binutils/libstdc++ dependencies from python3-psutil-tests
# subpackage. The tests subpackage is never installed on the AWG target board —
# all Python testing is done during cross-compilation on the host.
#
# Without this, psutil's tests RDEPENDS pulls gcc-13.4.0 into the RPM feed
# (PetaLinux eSDK mode builds ALL subpackages of every installed recipe).
# The on-target gcc is absent from the PetaLinux sstate mirror so it must be
# compiled from source, which fails with linker errors on undefined GIMPLE
# symbols when cross-compiled for the Cortex-A9 target.
RDEPENDS:${PN}-tests:remove = "gcc gcc-symlinks g++ g++-symlinks binutils binutils-symlinks libstdc++ libstdc++-dev"
