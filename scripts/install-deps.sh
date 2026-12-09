#!/usr/bin/env bash
# "npm install" for this project: system libraries + the C++ packages.
#
#   1. put the package zips in deps/ (or clone the repos there, one folder per package):
#        nevla expresspp axiospp nodemailerpp socketiopp bullmqpp cpp-telegram-bot-api nodemonpp
#   2. sudo ./scripts/install-deps.sh
#
# Ubuntu 24.04+: Drogon and the MongoDB C driver come from apt.
# Ubuntu 22.04:  apt has no Drogon (and a too old MongoDB C driver), so they are built from source,
#                with g++-13 from the ubuntu-toolchain-r PPA (Ubuntu's g++ 11 is too old for this code).
#                Your own project must then use g++-13 as well:  cmake -S . -B build -DCMAKE_CXX_COMPILER=g++-13
#
# Options (environment variables):
#   PREFIX=/usr/local      where everything is installed
#   FORCE_SOURCE=1         build Drogon / MongoDB drivers from source even on 24.04
#   APT_IPV4=1             force apt to use IPv4 (helps on networks where IPv6 to the Ubuntu mirror fails)
#   SKIP_APT=1             don't run apt at all (you installed the libraries yourself)
set -euo pipefail
cd "$(dirname "$0")/.."
PROJECT_DIR=$(pwd)
PREFIX=${PREFIX:-/usr/local}
JOBS=$(nproc)
SUDO=""
if [ "$(id -u)" -ne 0 ]; then SUDO="sudo"; fi

DROGON_VERSION=v1.8.7        # the version Express++ is tested with
MONGOC_VERSION=1.27.6
MONGOCXX_VERSION=r3.10.2

. /etc/os-release
UBU=${VERSION_ID:-0}
echo "==> ${PRETTY_NAME:-Linux} (prefix: $PREFIX)"

SOURCE=0
if [ "${FORCE_SOURCE:-0}" = 1 ] || dpkg --compare-versions "$UBU" lt 24.04; then SOURCE=1; fi

APT_OPTS=()
if [ "${APT_IPV4:-0}" = 1 ]; then APT_OPTS+=(-o Acquire::ForceIPv4=true); fi

# ------------------------------------------------------------------ apt
if [ "${SKIP_APT:-0}" != 1 ]; then
  echo "==> system libraries (apt)"
  $SUDO apt-get "${APT_OPTS[@]}" update || echo "!! apt-get update had errors, trying to continue"
  COMMON=(build-essential cmake pkg-config git curl unzip ca-certificates
          libjsoncpp-dev uuid-dev zlib1g-dev libbrotli-dev libc-ares-dev
          libssl-dev libsodium-dev libcrypt-dev libcurl4-openssl-dev libhiredis-dev)
  if [ "$SOURCE" = 1 ]; then
    if ! command -v g++-13 >/dev/null; then
      $SUDO apt-get "${APT_OPTS[@]}" install -y --no-install-recommends software-properties-common
      $SUDO add-apt-repository -y ppa:ubuntu-toolchain-r/test
      $SUDO apt-get "${APT_OPTS[@]}" update || true
    fi
    $SUDO apt-get "${APT_OPTS[@]}" install -y --no-install-recommends "${COMMON[@]}" gcc-13 g++-13
  else
    $SUDO apt-get "${APT_OPTS[@]}" install -y --no-install-recommends "${COMMON[@]}" \
      libdrogon-dev libtrantor-dev libpq-dev libmariadb-dev libsqlite3-dev libyaml-cpp-dev \
      libmongoc-dev libbson-dev
  fi
fi

if [ "$SOURCE" = 1 ]; then
  export CC=${CC:-gcc-13} CXX=${CXX:-g++-13}
  command -v "$CXX" >/dev/null || { echo "!! $CXX not found (the ubuntu-toolchain-r PPA could not be added?)"; exit 1; }
fi
CMAKE_COMMON=(-DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX="$PREFIX" -DCMAKE_PREFIX_PATH="$PREFIX")

have_cmake_pkg() { ls "$PREFIX"/lib*/cmake/"$1"* >/dev/null 2>&1 || ls "$PREFIX"/lib/*/cmake/"$1"* >/dev/null 2>&1; }

build_from_git() {  # name url tag [cmake args...]
  local name=$1 url=$2 tag=$3; shift 3
  local tmp; tmp=$(mktemp -d)
  echo "==> $name $tag (from source)"
  git clone -q --depth 1 --branch "$tag" --recurse-submodules --shallow-submodules "$url" "$tmp/src"
  cmake -S "$tmp/src" -B "$tmp/build" "${CMAKE_COMMON[@]}" "$@" >/dev/null
  cmake --build "$tmp/build" -j"$JOBS"
  $SUDO cmake --install "$tmp/build" >/dev/null
  rm -rf "$tmp"
}

# ------------------------------------------------------------------ Drogon + MongoDB drivers from source (22.04)
if [ "$SOURCE" = 1 ]; then
  if ! have_cmake_pkg Drogon; then
    build_from_git Drogon https://github.com/drogonframework/drogon.git "$DROGON_VERSION" \
      -DBUILD_EXAMPLES=OFF -DBUILD_CTL=OFF -DBUILD_ORM=OFF -DBUILD_TESTING=OFF -DBUILD_SHARED_LIBS=ON
  fi
  if ! have_cmake_pkg mongoc; then
    build_from_git mongo-c-driver https://github.com/mongodb/mongo-c-driver.git "$MONGOC_VERSION" \
      -DENABLE_TESTS=OFF -DENABLE_EXAMPLES=OFF -DENABLE_AUTOMATIC_INIT_AND_CLEANUP=OFF -DBUILD_TESTING=OFF
  fi
fi

if ! have_cmake_pkg mongocxx; then
  build_from_git mongo-cxx-driver https://github.com/mongodb/mongo-cxx-driver.git "$MONGOCXX_VERSION" \
    -DCMAKE_CXX_STANDARD=20 -DBUILD_SHARED_LIBS=ON -DENABLE_TESTS=OFF -DBUILD_TESTING=OFF -DMONGOCXX_OVERRIDE_DEFAULT_INSTALL_PREFIX=OFF
fi

# ------------------------------------------------------------------ our packages
echo "==> C++ packages from deps/ (order matters: nevla before expresspp, expresspp before the rest)"
for pkg in nevla expresspp axiospp nodemailerpp socketiopp bullmqpp cpp-telegram-bot-api nodemonpp; do
  src=""
  if [ -f "deps/$pkg/CMakeLists.txt" ]; then
    src="$PROJECT_DIR/deps/$pkg"                       # cloned / unzipped folder
  elif [ -f "deps/$pkg.zip" ]; then
    tmp=$(mktemp -d)
    unzip -q "deps/$pkg.zip" -d "$tmp"
    src=$(dirname "$(find "$tmp" -maxdepth 3 -name CMakeLists.txt | head -1)")
  else
    echo "   skip $pkg (no deps/$pkg.zip or deps/$pkg/)"
    continue
  fi
  echo "   building $pkg"
  bdir=$(mktemp -d)
  cmake -S "$src" -B "$bdir" "${CMAKE_COMMON[@]}" -DBUILD_TESTING=OFF \
        -D$(echo "$pkg" | tr 'a-z-' 'A-Z_')_BUILD_TESTS=OFF -D$(echo "$pkg" | tr 'a-z-' 'A-Z_')_BUILD_EXAMPLES=OFF \
        -DEXPRESSPP_BUILD_TESTS=OFF -DEXPRESSPP_BUILD_EXAMPLES=OFF -DTGBOT_BUILD_TESTS=OFF -DTGBOT_BUILD_EXAMPLES=OFF \
        -DNEVLA_BUILD_TESTS=OFF -DNEVLA_BUILD_EXAMPLES=OFF >/dev/null
  cmake --build "$bdir" -j"$JOBS"
  $SUDO cmake --install "$bdir" >/dev/null
  rm -rf "$bdir"
done
$SUDO ldconfig || true

echo
echo "==> done."
if [ "$SOURCE" = 1 ]; then
  echo "    Build your project with g++-13:"
  echo "      cmake -S . -B build -DCMAKE_CXX_COMPILER=g++-13 && cmake --build build -j"
else
  echo "    Next: cp .env.example .env && cmake -S . -B build && cmake --build build -j && ./build/server"
fi
