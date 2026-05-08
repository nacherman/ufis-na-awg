# Remove on-target GCC/binutils dependencies from python3-ptest subpackage.
# python3-ptest is never installed or run on the AWG target board.
# In PetaLinux eSDK mode (WITHIN_EXT_SDK=1), all subpackages are added to the
# RPM feed. python3-ptest RDEPENDS on gcc which causes gcc-13.4.0:do_compile to
# be required — but the on-target gcc is absent from the PetaLinux sstate mirror
# and fails to link from source (GIMPLE undefined references on Cortex-A9 target).
RDEPENDS:${PN}-ptest:remove = "gcc g++ gcc-symlinks g++-symlinks binutils binutils-symlinks cpp cpp-symlinks python3-dev libstdc++ libstdc++-dev"
