# Build environment for Samsung Galaxy A41 (SM-A415F) native Linux kernel.
# Usage:
#   docker build -t a41-builder -f Dockerfile.builder .
#   docker run --rm -it -v "$PWD":/work -w /work a41-builder bash
FROM ubuntu:22.04

ENV DEBIAN_FRONTEND=noninteractive
ENV LC_ALL=C.UTF-8

RUN apt-get update && apt-get install -y --no-install-recommends \
        build-essential \
        bc bison flex \
        libssl-dev libelf-dev \
        python3 python3-pip perl \
        cpio kmod rsync \
        git curl wget ca-certificates \
        xz-utils lz4 zip unzip file bzip2 \
        gcc-aarch64-linux-gnu binutils-aarch64-linux-gnu libc6-dev-arm64-cross \
        device-tree-compiler \
        ccache lzop \
        debootstrap \
    && rm -rf /var/lib/apt/lists/*

# Convenience env for kernel make invocations (overridable at runtime).
ENV ARCH=arm64
ENV CROSS_COMPILE=aarch64-linux-gnu-

WORKDIR /work
