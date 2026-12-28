#!/usr/bin/env bash
# Called by GitHub Actions or an explicit source install in an unprivileged
# temporary checkout. Only the package stream may be written to stdout.
set -euo pipefail
[[ $EUID != 0 ]] || { echo 'Do not build the panel as root.' >&2; exit 1; }
exec 3>&1 1>&2

platform=$1
case "$platform" in
    amd64)
        node_arch=x64
        core_arch=64
        go_hash=174b28eaedab04ef98bf14ee72d24122d14f66fcde618c76028b61d9f88fff91
        node_hash=382e7f8a496c242fcfa2063d23d7904cb5b0629a6cb059e26548f047511e41ae
        core_hash=70d9c5eaee8950b117c1a00ee118ae1e65d3bfd4217c7447a4b37b0cb9d7d34e
        mtg_hash=583eeb93790e60c6b8472aabce7256a2f24d944e7a774bb023eab123bb4b8c1d
        ;;
    arm64)
        node_arch=arm64
        core_arch=arm64-v8a
        go_hash=6646f0fca41f88090aef3ebbfc2b93a80b33c329f16f8a140302809eea0ebbdb
        node_hash=47740c479c839dec174bfffccda8207540211c4d33031759fa168472f2fa6420
        core_hash=8285bb6947cd549abdee391ec022860bdf1230a410b4fc57bd2ecbedbe9c4bd6
        mtg_hash=1f5d62e78a421dd38339e985667500144b056dd938c3101409d05db5ab4f42e3
        ;;
    *) echo "Unsupported source build architecture: $platform"; exit 1 ;;
esac

fetch() {
    curl --proto '=https' --proto-redir '=https' -fsSL --retry 4 --connect-timeout 20 --max-time 900 "$1" -o "$2"
    printf '%s  %s\n' "$3" "$2" | sha256sum -c -
}

# Run inside the checkout. Toolchains and caches live outside the source tree.
[[ "$PWD" == "$HOME/src" && -f ./go.mod && ! -e "$HOME/go" ]] || {
    echo 'Expected a disposable build directory with a fresh checkout under HOME/src.'
    exit 1
}
mkdir -p "$HOME/node" "$HOME/package/x-ui/bin"
dest="$HOME/package/x-ui"
fetch "https://go.dev/dl/go1.27.5.linux-$platform.tar.gz" "$HOME/go.tar.gz" "$go_hash"
fetch "https://nodejs.org/dist/v26.15.1/node-v26.15.1-linux-$node_arch.tar.xz" "$HOME/node.tar.xz" "$node_hash"
tar -xzf "$HOME/go.tar.gz" -C "$HOME"
tar -xJf "$HOME/node.tar.xz" --strip-components=1 -C "$HOME/node"
export PATH="$HOME/go/bin:$HOME/node/bin:/usr/bin:/bin"
mkdir -p "$HOME/tmp"
export GOPATH="$HOME/gopath" TMPDIR="$HOME/tmp"
export GOTOOLCHAIN=local GOENV=off GOTELEMETRY=off GOMAXPROCS=2 GOMEMLIMIT=768MiB
export RAYON_NUM_THREADS=2 NODE_OPTIONS=--max-old-space-size=1100
export STORYBOOK_DISABLE_TELEMETRY=1
(
    cd frontend
    npm ci --ignore-scripts --no-audit --no-fund
    npm run build
)
go mod download
go mod verify
ldflags='-s -w'
if [[ "${CC:-}" == musl-gcc ]]; then
    ldflags+=' -linkmode external -extldflags -static'
fi
CGO_ENABLED=1 go build -p 2 -mod=readonly -trimpath -ldflags="$ldflags" -o "$dest/x-ui" .
cp x-ui.sh x-ui.service.debian x-ui.service.arch x-ui.service.rhel "$dest/"
mkdir -p "$dest/deploy/postgres-maintenance" "$dest/scripts"
cp deploy/postgres-maintenance/3x-ui-pg-maintenance.{service,timer} "$dest/deploy/postgres-maintenance/"
cp scripts/install-postgres-maintenance.sh "$dest/scripts/"

# Use the geo data included in the verified Xray archive, not floating assets.
fetch "https://github.com/XTLS/Xray-core/releases/download/v26.12.22/Xray-linux-$core_arch.zip" "$HOME/core.zip" "$core_hash"
unzip -qo "$HOME/core.zip" xray geoip.dat geosite.dat LICENSE -d "$dest/bin"
mv "$dest/bin/LICENSE" "$dest/bin/LICENSE-xray"
mv "$dest/bin/xray" "$dest/bin/xray-linux-$platform"
mtg="mtg-multi-1.17.0-linux-$platform"
fetch "https://github.com/MHSanaei/mtg-multi/releases/download/v1.17.0/$mtg.tar.gz" "$HOME/mtg.tar.gz" "$mtg_hash"
tar -xzOf "$HOME/mtg.tar.gz" "$mtg/mtg-multi" > "$dest/bin/mtg-linux-$platform"
tar -xzOf "$HOME/mtg.tar.gz" "$mtg/LICENSE" > "$dest/bin/LICENSE-mtg"
cp LICENSE "$dest/"
chmod 755 "$dest/x-ui" "$dest/x-ui.sh" "$dest/bin/xray-linux-$platform" "$dest/bin/mtg-linux-$platform"
for f in x-ui x-ui.sh x-ui.service.debian bin/geoip.dat bin/geosite.dat "bin/xray-linux-$platform" "bin/mtg-linux-$platform"; do
    [[ -s "$dest/$f" && ! -L "$dest/$f" ]] || { echo "Missing package file: $f"; exit 1; }
done
tar --owner=0 --group=0 -C "$HOME/package" -czf - x-ui >&3
