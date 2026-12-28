# aros-compiler-docker

Cross-compile AROS software on Linux x86_64 hosts, including GitHub Actions runners. The i386 and x86_64 images use GCC. The Raspberry Pi image uses Clang 18 to compile and AROS' C `collect-aros` to link.

The image is published on Docker Hub: <https://hub.docker.com/r/midwan/aros-compiler>

## What's inside

- i386 and x86_64: AROS GCC/binutils cross-toolchain with the AROS SDK (libs + headers) baked into the GCC spec.
- aarch64: stock Ubuntu 24.04 Clang 18 (`clang-18`, also available as `clang`), plus the AROS SDK, target binutils, and C `collect-aros`. Clang emits AROS-targeted object code; `collect-aros` links it using the SDK and target binutils.
- **xadmaster.library headers** from [AROS-Contrib](https://github.com/aros-development-team/contrib) — sources that include `<proto/xadmaster.h>` (e.g. dopus5's `xadopus.module`) cross-compile out of the box.
- **Static [libssh2](ssh2/libssh2.pin) and [OpenSSL](ssh2/openssl.pin)** on `x86_64-aros-v1` and `aarch64-aros`. These are native AROS libraries, separate from the SDK's `libssh`.
- **LHa for UNIX 1.14i-ac** ([jca02266/lha](https://github.com/jca02266/lha)) — the full read/write LHA tool, so AROS makefiles that produce `.lha` release archives work without falling back to a separate "packager" image.
- `make`, `gawk`, `file` — the rest of the dopus5 makefile's runtime requirements.

## Tags

| Tag | AROS variant | Source | Compiler and linker |
|---|---|---|---|
| `i386-aros` | ABIv0 (legacy) | [`deadwood2/AROS` `alt-abiv0`](https://github.com/deadwood2/AROS/tree/alt-abiv0) | `i386-aros-gcc` |
| `x86_64-aros` | ABIv11 | [`deadwood2/AROS` `master`](https://github.com/deadwood2/AROS) | `x86_64-aros-gcc` |
| `x86_64-aros-v1` | ABIv1 (PC) | [Mainline snapshot 20261213-ac8f8469](https://github.com/tomaszstaniak/aros-snapshots/releases/tag/snapshot-20261213-ac8f8469) | `x86_64-aros-gcc` |
| `aarch64-aros` | ABIv1 (Raspberry Pi) | [`aros-development-team/AROS` `master`](https://github.com/aros-development-team/AROS) | `clang-18 --target=aarch64-aros` (or `clang --target=aarch64-aros`); `collect-aros` |

Use `x86_64-aros-v1` for native mainline PC applications. Both PC images use the same compiler command, but their library calling conventions differ. Clean the build tree when switching ABIs, or use separate object directories.

## Usage

Run an i386 or x86_64 image and invoke its GCC cross-compiler directly:

```bash
docker run --rm -it -v <dir-with-your-sources>:/work midwan/aros-compiler:i386-aros
i386-aros-gcc source.c -o program
```

For the native ABIv1 PC build:

```bash
docker run --rm -v "$PWD:/work" midwan/aros-compiler:x86_64-aros-v1 x86_64-aros-gcc source.c -o program
```

For an SSH or SFTP client on either ABIv1 target, include `<libssh2.h>` and `<libssh2_sftp.h>` and link in this order. On PC:

```sh
x86_64-aros-gcc client.c -o client -lssh2 -lcrypto -lnet
```

Pass a `bsdsocket.library` socket to libssh2, not a POSIX file descriptor. The default callbacks use AROSTCP's `MSG_DONTWAIT`. The client needs a running TCP/IP stack and the system entropy source, but no separate installation of OpenSSL or libssh2.

For aarch64, compile with `clang-18 --target=aarch64-aros` (or
`clang --target=aarch64-aros`):

```bash
docker run --rm -it -v <dir-with-your-sources>:/work midwan/aros-compiler:aarch64-aros
SDK=/opt/aros-build/bin/raspi-aarch64/AROS/Developer
clang-18 --target=aarch64-aros --sysroot="$SDK" \
  -fno-pic -fno-pie -mcmodel=large -D__AROS__ -O2 \
  -I./include -I"$SDK/include" \
  -idirafter "$SDK/include/aros/posixc" \
  -idirafter "$SDK/include/aros/stdc" -c source.c -o source.o
```

For an ARM64 SFTP client, compile `client.c` as above, then let the GCC driver invoke `collect-aros`:

```bash
aarch64-aros-gcc client.o -o client -lssh2 -lcrypto -lnet
```

Link the generated objects through `collect-aros`, passing the SDK startup
objects and the AROS libraries required by the project. `clang` is an alias for
`clang-18`. Keep project include directories before `-I"$SDK/include"` when
compiling with Clang. `collect-aros`, `lha`, `make`, `gawk`, and `file` are on
`PATH`.

## Runtime requirements

Every image installs `ca-certificates`, `make`, `gawk`, and `file`. Only `aarch64-aros` installs Ubuntu 24.04's `clang-18` and exposes it as `clang`; i386 and x86_64 retain their GCC toolchains.

## Building locally

```bash
docker build -t midwan/aros-compiler:i386-aros --build-arg aros_target=i386-aros .
docker build -t midwan/aros-compiler:x86_64-aros --build-arg aros_target=x86_64-aros .
docker build -t midwan/aros-compiler:x86_64-aros-v1 --build-arg aros_target=x86_64-aros-v1 .
docker build -t midwan/aros-compiler:aarch64-aros --build-arg aros_target=aarch64-aros .
```

The build:

1. Checks out AROS from the source listed above and the XAD subtree of AROS-Contrib under `AROS/contrib/`.
2. Builds LHa for UNIX 1.14i-ac from source.
3. Compiles the AROS GCC/binutils cross-toolchain (`make crosstools`).
4. Builds the AROS SDK (`make sdk` for ABIv0 and ABIv1; full AROS for ABIv11). The aarch64 C `collect-aros` linker comes from step 3.
5. Installs the xadmaster.library headers via `make xadmaster-includes`.
6. For both ABIv1 targets, `ssh2/build.sh` applies the AROS-Contrib OpenSSL port and DOpus5's libssh2 patches, installs the libraries and checks that an SFTP client links as ABI 1. On ARM64 it also checks the loader relocations.
7. For the aarch64 runtime image only, installs stock Ubuntu 24.04 `clang-18` and exposes it as `clang`.

Expect ~30-60 minutes per variant on a typical CI runner; longer under qemu emulation (e.g. amd64 build on Apple Silicon).

## CI/CD

GitHub Actions builds all four images on pull requests, pushes to `main`, manual runs and a weekly schedule. Only builds of `main` outside pull requests can publish, using the `DOCKER_USERNAME` and `DOCKER_PASSWORD` repository secrets. The `check_ssh2` manual option builds both ABIv1 images and never publishes.

### Updating the ABIv1 SSH libraries

**Check SSH dependencies** runs daily and on demand. It checks stable upstream releases and opens a separate PR for each library that needs updating. Maintenance releases on the current line take priority over a move to a newer line. Versions and SHA-256 digests live in `ssh2/*.pin`. The updater requires a digest from the upstream GitHub release for each new tarball. The build verifies the downloaded file before unpacking it. The AROS patches stay pinned for manual review.

The updater starts **Docker Image CI** on the proposed branch with `check_ssh2` enabled. Check the build and SFTP link results for both architectures before merging. If a patch no longer applies, review the port against the new sources. The workflow never merges PRs. Merging to `main` rebuilds and publishes the images. Rebuild and redistribute statically linked applications to deliver the fix to users.

## Image layout

| Path | Contents |
|---|---|
| `/opt/aros-toolchain/` | i386/x86_64 GCC and target binutils (`i386-aros-gcc`, `i386-aros-ld`, `i386-aros-as`, etc.); already on `PATH` |
| `/opt/aros-toolchain/aros-revision` | Full AROS source commit used to build the cross-compiler and SDK |
| `/opt/aros-toolchain/aarch64-aros/bin/collect-aros` | AROS' C linker for aarch64; on `PATH` before `/opt/aros-toolchain/` |
| `/opt/aros-build/bin/<target>/AROS/{Development,Developer}/include/` | AROS SDK headers (`exec/types.h`, `dos/dos.h`, …) plus the xadmaster headers (`proto/xadmaster.h`, `inline/xadmaster.h`, `clib/xadmaster_protos.h`, `libraries/xadmaster.h`); auto-discovered by GCC and supplied explicitly to Clang |
| `/opt/aros-build/bin/<target>/AROS/{Development,Developer}/lib/` | AROS link libraries (`libamiga.a`, `libautoinit.a`, etc.) used by the GCC driver or `collect-aros` |
| `/usr/bin/clang-18` and `/usr/local/bin/clang` | Ubuntu 24.04 Clang 18 and its `clang` alias; present only in `aarch64-aros` |
| `/opt/lha-bin/bin/lha` | LHa for UNIX 1.14i-ac binary; on `PATH` |

The toolchain include paths are baked into the cross-GCC spec, so `i386-aros-gcc foo.c -o foo` with no extra flags finds AROS headers (and the bundled xadmaster ones) and resolves standard AROS symbols. For aarch64, pass `--target=aarch64-aros` to Clang, place the SDK include directory after project include directories, and link with `collect-aros`.

## Build args

| Arg | Default | Notes |
|---|---|---|
| `aros_target` | `i386-aros` | One of the image tags above |
| `aros_repo` | *(per-target upstream)* | Override the AROS source URL with a fork or mirror containing the selected branch or revision |
| `x86_64_v1_revision` | `ac8f8469ba0c2a46f152dbffe4469bc22430d8a3` | Full AROS commit from the PC snapshot manifest, used only by `x86_64-aros-v1` |
| `aros_contrib_repo` | `https://github.com/aros-development-team/contrib.git` | AROS-Contrib (xadmaster lives here) |
| `lha_repo` | `https://github.com/jca02266/lha.git` | LHa for UNIX source repo |
| `lha_ref` | `release-20211125` | LHa for UNIX tag/branch (pinned for reproducibility) |
| `ubuntu_release` | `24.04` | Ubuntu base image tag |

## License

GPL-3.0. The Dockerfile and CI configuration are original; the AROS, AROS-Contrib, and LHa for UNIX sources cloned at build time are licensed by their respective upstreams.
