#!/bin/sh
# Run after make sdk. Keeping this separate lets us update the ports without rebuilding GCC.
set -eu
case "$1" in
    x86_64-aros-v1) arch=x86_64 ;;
    aarch64-aros) arch=aarch64 ;;
    *) echo "Unsupported SSH SDK: $1" >&2; exit 1 ;;
esac
target=$arch-aros
export PATH=/opt/aros-toolchain/$target/bin:/opt/aros-toolchain:$PATH
sdk=$("$target-gcc" -print-sysroot)
jobs=$(nproc)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cd "$work"

# On ARM64 use Clang's absolute address model for loadable AROS objects.
# Let the GCC driver supply the startup files, collect-aros and system libs
# for CMake link probes and the final client, never for compiling ARM64 C.
cc=$target-gcc
cflags=
if [ "$arch" = aarch64 ]; then
    cc=clang-18
    cflags="--target=$target --sysroot=$sdk -D__AROS__ -fno-pic -fno-pie -mcmodel=large \
-I$sdk/include -idirafter $sdk/include/aros/posixc -idirafter $sdk/include/aros/stdc"
fi
cat > toolchain.cmake <<EOF
set(CMAKE_SYSTEM_NAME Generic)
set(CMAKE_SYSTEM_PROCESSOR $arch)
set(CMAKE_C_COMPILER $cc)
set(CMAKE_AR $target-ar)
set(CMAKE_RANLIB $target-ranlib)
set(CMAKE_C_LINK_EXECUTABLE "$target-gcc <LINK_FLAGS> <OBJECTS> -o <TARGET> <LINK_LIBRARIES>")
EOF

fetch() {
    curl -fsSL --retry 3 -o "$1" "$2"
    echo "$3  $1" | sha256sum -c -
}

read -r openssl sha256 < /tmp/ssh2/openssl.pin
fetch openssl.tar.gz "https://github.com/openssl/openssl/releases/download/openssl-$openssl/openssl-$openssl.tar.gz" "$sha256"
fetch openssl.diff https://raw.githubusercontent.com/aros-development-team/contrib/ae57ac530e8995054da1a935f5e6918f8ab705c6/development/libs/openssl/openssl-4.0.1-aros.diff \
    31b1c9f2f654eef4d2b828cb58cd9517ea3936b65ae678d0fa8200d1ab69b578
tar xf openssl.tar.gz
cd "openssl-$openssl"
# OpenSSL 4.1 dropped the GCC 2 check just after the AROS getentropy hunk.
# Update only the unchanged context line, not the port's code.
case "$openssl" in
    4.1.*) sed -i '/^ #if defined(__GNUC__) .*defined(__ELF__) .*defined(__hpux)$/s/ __GNUC__ >= 2 &&//' ../openssl.diff ;;
esac
patch --batch --fuzz=0 -p1 < ../openssl.diff
AROS_CC=$cc AROS_CFLAGS="-O2 $cflags" AROS_RANLIB=$target-ranlib AR=$target-ar \
    ./Configure "aros-$arch-buildsys" --prefix=/Developer --openssldir=/Developer/etc/ssl \
    --libdir=lib threads no-asm no-shared no-tests no-apps
make -s -j "$jobs" build_libs
make -s install_dev DESTDIR="${sdk%/Developer}"
sed -i "s|^prefix=/Developer$|prefix=$sdk|" "$sdk"/lib/pkgconfig/libcrypto.pc \
    "$sdk"/lib/pkgconfig/libssl.pc "$sdk"/lib/pkgconfig/openssl.pc
cp LICENSE.txt "$sdk/lib/openssl-LICENSE.txt"

cd "$work"
read -r libssh2 sha256 < /tmp/ssh2/libssh2.pin
fetch libssh2.tar.gz "https://github.com/libssh2/libssh2/releases/download/libssh2-$libssh2/libssh2-$libssh2.tar.gz" "$sha256"
patches=https://raw.githubusercontent.com/BlitterStudio/dopus5/6fae55aafafa835385c27958e9b0737f03398391/source/Modules/ftp/third_party/libssh2/patches
fetch nonblocking.patch "$patches/amiga-nonblocking.patch" \
    f003b2893b28c354b026dcd6384aa4c95c5a2a455804465f575c59caa546dd3a
fetch packets.patch "$patches/aes-gcm-whole-packets.patch" \
    430f70f1082e0b2cb950359e0dbe48d98bed2a2a72fbc8da6736e4e86c9487d7
tar xf libssh2.tar.gz
cd "libssh2-$libssh2"
# Only the reviewed 1.11.1 sftp.c hunk needs fuzzy context.
fuzz=0
if [ "$libssh2" = 1.11.1 ]; then fuzz=2; fi
patch --batch --fuzz="$fuzz" -p1 < ../nonblocking.patch
patch --batch --fuzz=0 -p1 < ../packets.patch
patch --batch --fuzz=0 -p1 < /tmp/ssh2/aros.patch

# AROSTCP uses MSG_DONTWAIT and WaitSelect via libnet. A posixc fcntl or
# ioctl would act on an unrelated descriptor with the same number.
cmake -S . -B build --toolchain "$work/toolchain.cmake" \
    -DCMAKE_C_FLAGS="$cflags -D__BSD_VISIBLE=1" \
    -DCMAKE_INSTALL_PREFIX="$sdk" -DCMAKE_FIND_ROOT_PATH="$sdk" \
    -DCMAKE_FIND_ROOT_PATH_MODE_LIBRARY=ONLY -DCMAKE_FIND_ROOT_PATH_MODE_INCLUDE=ONLY \
    -DCMAKE_DISABLE_FIND_PACKAGE_ZLIB=ON -DCRYPTO_BACKEND=OpenSSL -DOPENSSL_ROOT_DIR="$sdk" \
    -DCMAKE_BUILD_TYPE=Release -DBUILD_SHARED_LIBS=OFF -DBUILD_STATIC_LIBS=ON \
    -DBUILD_TESTING=OFF -DBUILD_EXAMPLES=OFF -DHAVE_SYS_UN_H=OFF -DHAVE_POLL=OFF \
    -DHAVE_O_NONBLOCK=OFF -DHAVE_FIONBIO=OFF -DHAVE_IOCTLSOCKET_CASE=OFF -DHAVE_SO_NONBLOCK=OFF
cmake --build build --parallel "$jobs"
cmake --install build
cp COPYING "$sdk/lib/libssh2-COPYING"
sed -i '/^Libs:/s/$/ -lnet/' "$sdk/lib/pkgconfig/libssh2.pc"

# Force both the SFTP and crypto objects into the link. An archive alone can
# build successfully with unresolved host socket functions.
"$cc" $cflags -x c - -c -o "$work/client.o" <<'EOF'
#include <libssh2.h>
#include <libssh2_sftp.h>
int main(void) {
    if (libssh2_init(0)) return 1;
    LIBSSH2_SESSION *s = libssh2_session_init();
    if (!s) return 1;
    LIBSSH2_SFTP *ftp = libssh2_sftp_init(s);
    if (ftp) libssh2_sftp_shutdown(ftp);
    libssh2_session_free(s);
    libssh2_exit();
    return 0;
}
EOF
"$target-gcc" "$work/client.o" -o "$work/client" -lssh2 -lcrypto -lnet
"$target-readelf" -h "$work/client" | grep -Eq 'ABI Version:[[:space:]]+1$'
if [ "$arch" = aarch64 ]; then
    "$target-readelf" -rW "$work/client" > "$work/relocs"
    for suffix in G0_NC G1_NC G2_NC G3; do
        grep -qw "R_AARCH64_MOVW_UABS_$suffix" "$work/relocs"
    done
    if grep -Eq 'R_AARCH64_(ADR_GOT_PAGE|LD64_GOT_LO12_NC)' "$work/relocs"; then
        echo 'ARM64 SFTP client uses loader-incompatible GOT relocations' >&2
        exit 1
    fi
fi
