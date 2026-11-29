# One-click Goost: a C++20 toolchain and a Goose compiler, already built.
#
# The point of this file is the Goose compiler. Everything else a C++ container
# image already has; there is no portable Goose release binary to download, so
# without this a new contributor spends their first fifteen minutes building a
# compiler before they can run a single test.
FROM mcr.microsoft.com/devcontainers/cpp:1-ubuntu-24.04

# The compiler branch to bake in. Change it here to try a newer Goose.
ARG GOOSE_REF=main

# No -DGOOSE_BUILTIN_LIBS: the gfx and physics packages are not used by Goost
# and would drag SDL and Vulkan into the image.
RUN git clone --depth 1 --branch "${GOOSE_REF}" https://github.com/aardappel/goose /opt/goose-src \
 && cmake -S /opt/goose-src -B /opt/goose-src/build -DCMAKE_BUILD_TYPE=Release \
 && cmake --build /opt/goose-src/build --config Release -j"$(nproc)" \
 && /opt/goose-src/build/goose --version

ENV PATH="/opt/goose-src/build:${PATH}"

# Boost headers, for the C++ side of the benchmarks. The benchmarks build their
# C++ half against the system Boost.
RUN apt-get update && apt-get install -y --no-install-recommends \
        libboost-dev python3-venv \
 && rm -rf /var/lib/apt/lists/*
