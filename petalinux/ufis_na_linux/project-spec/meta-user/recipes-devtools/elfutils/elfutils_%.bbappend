# Remove on-target GCC symlink dependency from elfutils-ptest subpackage.
# elfutils-ptest is never installed on the AWG target board.
# In PetaLinux eSDK mode the ptest subpackage is added to the RPM feed;
# its RDEPENDS on gcc-symlinks forces gcc-13.4.0:do_compile which is not
# available in the PetaLinux sstate mirror for Cortex-A9 target.
RDEPENDS:${PN}-ptest:remove = "gcc-symlinks g++-symlinks binutils-symlinks cpp-symlinks gcc g++"
