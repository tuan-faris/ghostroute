#!/bin/sh
# GhostRoute updater — OpenWrt / BusyBox ash
set -eu
umask 077
fail() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
network=${GHOSTROUTE_DOWNLOAD_MODE:-auto}
case "${1:-}" in
 --direct) network=direct; shift;;
 --socks) network=socks; shift;;
esac
case "$network" in auto|direct|socks) ;; *) fail 'GHOSTROUTE_DOWNLOAD_MODE must be auto, direct or socks.';; esac
mode=install
local_package=
case "${1:-}" in
 '') [ "$#" -eq 0 ] || fail 'Unexpected arguments.';;
 --local)
  [ "$#" -eq 2 ] || fail 'Usage: --local /absolute/file.ipk'
  local_package=$2
  case "$local_package" in /*.ipk|/*.apk) ;; *) fail 'Choose an absolute .ipk or .apk path.';; esac
  [ -f "$local_package" ] && [ -r "$local_package" ] || fail 'Cannot read the local package.';;
 --check) [ "$#" -eq 1 ] || fail 'Usage: --check'; mode=check;;
 --download-only)
  [ "$#" -eq 2 ] || fail 'Usage: --download-only /absolute/file.ipk'
  mode=download; output=$2
  case "$output" in /*.ipk|/*.apk) ;; *) fail 'Choose an absolute .ipk or .apk output path.';; esac
  [ ! -e "$output" ] && [ ! -L "$output" ] || fail 'Output already exists.';;
 --help|-h)
  cat <<'HELP'
GhostRoute updater for OpenWrt / BusyBox ash
  sh update-ghostroute.sh                Verify and install from GitHub
  sh update-ghostroute.sh --local /tmp/ghostroute.ipk-or-apk
  sh update-ghostroute.sh --check        Detect compatibility without downloading
  sh update-ghostroute.sh --download-only /tmp/ghostroute.ipk-or-apk
  sh update-ghostroute.sh --direct       Use direct HTTPS only
  sh update-ghostroute.sh --socks        Use local SOCKS only
V1: aarch64_cortex-a53 with firewall4 and opkg
V3 APK: aarch64_cortex-a53 with firewall4 and apk
V2 legacy IPK: aarch64_cortex-a53 or aarch64_cortex-a55_neon-vfpv4 with firewall3 and opkg
IPK installation permanently removes legacy STRXWall packages and configuration.
Auto prefers SOCKS when GhostRoute listens on 127.0.0.1:10879, otherwise direct.
Up to three rounds, resuming partial downloads within this run.
Normal installs skip a matching installed version before downloading.
Set GHOSTROUTE_DOWNLOAD_MODE to auto, direct or socks.
GitHub release v2.5.89 assets are verified with built-in SHA-256 checksums.
For --local IPK packages, set GHOSTROUTE_SHA256 to the trusted SHA-256.
--local accepts the verified V3 APK and the earlier V2 APK builds.
HELP
  exit 0;;
 *) fail 'Unknown option. Use --help.';;
esac

kernel_arch=$(uname -m)
case "$kernel_arch" in aarch64|arm64) ;; *) fail 'These builds require an ARM64 kernel.';; esac
format=ipk
apk_version=2.5.89-r107
if command -v apk >/dev/null 2>&1; then
 format=apk
 arch=aarch64_cortex-a53
 required_firewall=firewall4
 [ "$(apk --print-arch)" = "$arch" ] || fail "The V3 APK requires APK architecture $arch."
 apk info -e firewall4 >/dev/null 2>&1 || fail 'The V3 APK requires firewall4.'
 asset=luci-app-ghostroute_v3.apk
 release_checksum=c6ef8a5e7b1354620cd0d100e8c4eed861e58c234942950e4095c3d42680d90c
else
 command -v opkg >/dev/null 2>&1 || fail 'Neither apk nor opkg is available.'
 installed=$(opkg list-installed) || fail 'Cannot read installed packages.'
 architectures=$(opkg print-architecture) || fail 'Cannot read opkg architectures.'
 has_package() {
  printf '%s\n' "$installed" | awk -v name="$1" '$1==name {found=1} END{exit !found}'
 }
 has_arch() {
  printf '%s\n' "$architectures" | awk -v name="$1" '$1=="arch" && $2==name {found=1} END{exit !found}'
 }
 if has_package firewall4; then
  required_firewall=firewall4
  arch=aarch64_cortex-a53
  target_version=2.5.89-117
  asset=luci-app-ghostroute_v1.ipk
  release_checksum=6c64d3219844a3a6cc57f16aee0ff9b3d852fac91a9c483e238ff3666d7cae5c
 else
  has_package firewall || fail 'Firewall3 or firewall4 is required.'
  required_firewall=firewall
  if has_arch aarch64_cortex-a53; then
   arch=aarch64_cortex-a53
   target_version=2.6.0-legacy62
   asset=luci-app-ghostroute_v2.ipk
   release_checksum=7b56148b11435b59e20f8189b5d25efd6d3db3f3002748a12bf10569c62079a9
  else
   # The current V2 release is A53. Retain the previous verified A55 asset.
   arch=aarch64_cortex-a55_neon-vfpv4
   target_version=2.6.0-legacy60
   asset=luci-app-ghostroute_v2bk5.ipk
   release_checksum=1d9e56b52f0b4561602e58ca7213866b2614acab52786d78b3d7d4511ff90db2
  fi
 fi
 has_arch "$arch" ||
  fail "The $required_firewall build needs opkg architecture $arch."
fi
if [ -n "$local_package" ]; then
 case "$format:$local_package" in apk:*.apk|ipk:*.ipk) ;; *) fail "This router requires a .$format package.";; esac
 asset=${local_package##*/}
fi
firmware=unknown
target=unknown
if [ -r /etc/openwrt_release ]; then
 firmware=$(sed -n "s/^DISTRIB_RELEASE='\([^']*\)'$/\1/p" /etc/openwrt_release)
 target=$(sed -n "s/^DISTRIB_TARGET='\([^']*\)'$/\1/p" /etc/openwrt_release)
fi
printf 'GhostRoute updater\nFirmware: %s\nTarget: %s\nKernel: %s\nPackage architecture: %s\nFirewall: %s\nSelected: %s\n' \
 "${firmware:-unknown}" "${target:-unknown}" "$kernel_arch" "$arch" "$required_firewall" "$asset"
[ "$mode" != check ] || exit 0
if [ "$mode" = install ] && [ -z "$local_package" ]; then
 if [ "$format" = ipk ]; then
  current=$(opkg status luci-app-ghostroute) || fail 'Could not read package status.'
  current_version=$(printf '%s\n' "$current" | sed -n 's/^Version: *//p')
  if printf '%s\n' "$current" | grep -q '^Status: .* installed$'; then
   if [ "$current_version" = "$target_version" ]; then
    printf 'GhostRoute %s is already up to date.\n' "$target_version"
    exit 0
   fi
   if [ -n "$current_version" ] && opkg compare-versions "$current_version" '>' "$target_version"; then
    fail "Installed version $current_version is newer than $target_version."
   fi
  fi
 else
  current=$(apk list --installed luci-app-ghostroute) || fail 'Could not read APK package status.'
  if printf '%s\n' "$current" | awk -v name="luci-app-ghostroute-$apk_version" '$1==name {found=1} END{exit !found}'; then
   printf 'GhostRoute %s is already up to date.\n' "$apk_version"
   exit 0
  fi
 fi
fi
checksum=$release_checksum
if [ -n "$local_package" ] && [ "$format" = ipk ]; then
 checksum=${GHOSTROUTE_SHA256:-}
fi
case "$checksum" in
 ''|*[!0-9a-fA-F]*) fail 'Set GHOSTROUTE_SHA256 to the trusted SHA-256 of the selected IPK.';;
esac
[ "${#checksum}" -eq 64 ] || fail 'GHOSTROUTE_SHA256 must have 64 hexadecimal characters.'
checksum=$(printf '%s' "$checksum" | tr 'A-F' 'a-f')
if [ "$mode" = install ]; then
 [ "$(id -u)" = 0 ] || fail 'Run as root to install.'
fi
for tool in curl awk sed tar gzip sha256sum mktemp df; do
 command -v "$tool" >/dev/null 2>&1 || fail "Missing tool: $tool"
done

free_space() {
 df -Pk "$1" | awk 'NR==2 && $4~/^[0-9]+$/ {print $4; found=1} END {exit !found}'
}
tmp_free=$(free_space /tmp) || fail 'Cannot determine free space in /tmp.'
tmp_min=24576
case "$asset" in
 luci-app-ghostroute_v1.ipk) tmp_min=36864;;
 luci-app-ghostroute_v2.ipk) tmp_min=26624;;
esac
[ "$tmp_free" -ge "$tmp_min" ] || fail "At least $tmp_min KiB free in /tmp is required."
stage=
lock=
cleanup() {
 [ -z "$stage" ] || rm -rf "$stage"
 [ -z "$lock" ] || rmdir "$lock" 2>/dev/null || :
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
if [ "$mode" = install ]; then
 mkdir /tmp/ghostroute-updater.lock 2>/dev/null || fail 'Another GhostRoute updater may be running.'
 lock=/tmp/ghostroute-updater.lock
fi
stage=$(mktemp -d /tmp/ghostroute.XXXXXX) || fail 'Cannot create staging directory.'
release_url=https://github.com/tuan-faris/ghostroute/releases/download/v2.5.89
fetch() {
 connection=$1; destination=$2; source_url=$3
 if [ "$connection" = socks ]; then
  set -- --noproxy '' --socks5-hostname 127.0.0.1:10879
 else
  set -- --noproxy '*'
 fi
 if [ "$round" -gt 1 ]; then set -- "$@" --http1.1; fi
 if [ -s "$destination" ]; then
  printf 'Resuming partial download via %s...\n' "$connection"
  set -- "$@" -C -
 fi
 curl -q "$@" --proto '=https' --proto-redir '=https' -fsSL \
  --connect-timeout 15 --max-time 180 --max-filesize 41943040 \
  -o "$destination" "$source_url"
}
download() {
 routes=$network
 if [ "$network" = auto ]; then
  routes='direct socks'
  if [ -x /usr/libexec/ghostroute-listening ] && /usr/libexec/ghostroute-listening 2A7F 2>/dev/null; then
   routes='socks direct'
  fi
 fi
 for round in 1 2 3; do
  if [ "$round" -gt 1 ]; then sleep 2; fi
  for route in $routes; do
   printf 'Download round %s/3 via %s...\n' "$round" "$route"
   rc=0
   fetch "$route" "$1" "$2" || rc=$?
   # A complete file may be present even if the connection closed late.
   if [ -s "$1" ]; then
    received=$(sha256sum "$1") || return 1
    if [ "${received%% *}" = "$checksum" ]; then return 0; fi
   fi
   case "$rc" in
    0|22|33|36)
     # Invalid complete file, HTTP error or unsupported byte ranges.
     printf '%s\n' 'Restarting download from byte zero.' >&2
     : > "$1" || return 1;;
    23|63) return 1;;
   esac
  done
 done
 return 1
}
if [ -n "$local_package" ]; then
 cp "$local_package" "$stage/package.$format" || fail 'Could not stage the local package.'
else
 download "$stage/package.$format" "$release_url/$asset" ||
  fail "Could not download $asset from GitHub release v2.5.89."
fi
actual=$(sha256sum "$stage/package.$format")
# Match the local APK by its pinned digest, independent of its filename.
if [ "$format" = apk ] && [ -n "$local_package" ]; then
 case "${actual%% *}" in
  d0fc0d23c1184e4878a316474dda86dd7dc6633272efd811cf18b2b70a1acfcb)
   checksum=${actual%% *}
   apk_version=2.5.89-r106;;
  4c9be77de01ba6c5bd66611fcfdece1d5a86c04046d4d59aba6fe7e4114caffd)
   checksum=${actual%% *}
   apk_version=2.5.89-r105;;
 esac
fi
[ "${actual%% *}" = "$checksum" ] || fail 'Package SHA-256 mismatch.'
if [ "$format" = apk ]; then
 apk_build=V3
 [ "$apk_version" = 2.5.89-r107 ] || apk_build=V2
 printf 'Verified GhostRoute %s APK %s (%s).\n' "$apk_build" "$apk_version" "$arch"
 if [ "$mode" = download ]; then
  case "$output" in *.apk) ;; *) fail 'Use a .apk output path for this router.';; esac
  (set -C; cat "$stage/package.apk" > "$output") || fail 'Could not write output file.'
  printf 'Saved %s\n' "$output"
  exit 0
 fi
 current=$(apk list --installed luci-app-ghostroute) || fail 'Could not read APK package status.'
 current_version=$(printf '%s\n' "$current" | sed -n 's/^luci-app-ghostroute-\([^ ]*\) .*/\1/p')
 if [ -n "$current_version" ]; then
  comparison=$(apk version -t "$current_version" "$apk_version") || fail 'Cannot compare APK package versions.'
  [ "$comparison" != '>' ] || fail "Installed version $current_version is newer than $apk_version."
 fi
 if apk add --simulate --no-network --no-cache --repositories-file /dev/null --allow-untrusted "$stage/package.apk"; then
  printf '%s\n' 'APK dependencies are already available locally. Skipping apk update.'
 else
  apk update || printf '%s\n' 'APK feed refresh was incomplete. Checking available packages.' >&2
  apk add --simulate --allow-untrusted "$stage/package.apk" ||
   fail 'APK dependency check failed. Review the apk output above.'
 fi
 apk add --allow-untrusted "$stage/package.apk" || fail 'APK installation failed.'
 current=$(apk list --installed luci-app-ghostroute) || fail 'Could not verify APK installation.'
 printf '%s\n' "$current" | awk -v name="luci-app-ghostroute-$apk_version" '$1==name {found=1} END{exit !found}' ||
  fail 'APK installation was not confirmed.'
 printf 'GhostRoute %s installed. Open LuCI > Services > GhostRoute.\n' "$apk_version"
 exit 0
fi
# OpenWrt's gzip/tar IPK layout. Only read exact metadata members; no archive
# extraction into the router filesystem and no package scripts before validation.
gzip -t "$stage/package.$format" 2>/dev/null || fail 'Downloaded file is not a supported gzip/tar IPK.'
tar -tzf "$stage/package.$format" > "$stage/members" || fail 'Invalid IPK archive.'
member=$(awk '$0=="./control.tar.gz" || $0=="control.tar.gz" {print; n++} END {if(n!=1)exit 1}' "$stage/members") || fail 'Missing/duplicate IPK control archive.'
tar -xOzf "$stage/package.$format" "$member" > "$stage/control.tar.gz" || fail 'Cannot read IPK control archive.'
tar -tzf "$stage/control.tar.gz" > "$stage/control-members" || fail 'Invalid control archive.'
member=$(awk '$0=="./control" || $0=="control" {print; n++} END {if(n!=1)exit 1}' "$stage/control-members") || fail 'Missing/duplicate package metadata.'
tar -xOzf "$stage/control.tar.gz" "$member" > "$stage/control" || fail 'Cannot read package metadata.'
field() { sed -n "s/^$1: *//p" "$stage/control"; }
[ "$(field Package)" = luci-app-ghostroute ] || fail 'Unexpected package name.'
[ "$(field Architecture)" = "$arch" ] || fail 'Downloaded package architecture does not match this router.'
version=$(field Version)
if [ -z "$local_package" ]; then
 [ "$version" = "$target_version" ] || fail "Expected $target_version, received $version."
fi
case "$version" in ''|*[!a-zA-Z0-9.+:~_-]*) fail 'Invalid package version.';; esac
depends=$(field Depends)
printf '%s\n' "$depends" | tr ',' '\n' | awk -v p="$required_firewall" '$1==p {ok=1} END {exit !ok}' || fail 'Downloaded package is for a different firewall backend.'

printf 'Verified GhostRoute %s (%s).\n' "$version" "$arch"
if [ "$mode" = download ]; then
 case "$output" in *.ipk) ;; *) fail 'Use an .ipk output path for this router.';; esac
 (set -C; cat "$stage/package.$format" > "$output") || fail 'Could not write output file.'
 printf 'Saved %s\n' "$output"
 exit 0
fi
opkg_wait() {
 attempt=0
 while :; do
  result=0
  opkg "$@" > "$stage/opkg.log" 2>&1 || result=$?
  cat "$stage/opkg.log"
  # Some vendor opkg builds return success even with unresolved dependencies.
  if [ "$result" = 0 ]; then
   if grep -Eq 'pkg_hash_check_unresolved:|satisfy_dependencies_for:|opkg_install_cmd:|opkg_download:|Could not lock /var/lock/opkg.lock|^ERROR:' "$stage/opkg.log" ||
    awk '
     /^Collected errors:/ {collected=1; next}
     /^[[:space:]]*\*/ {
      if ($0 ~ /^[[:space:]]*\* resolve_conffiles: Existing conffile / &&
          $0 ~ /is different from the conffile in the new package\. The new conffile will be placed at /) {preserved=1; next}
      bad=1
     }
     END {exit !(bad || (collected && !preserved))}
    ' "$stage/opkg.log"; then
    result=1
   fi
  fi
  [ "$result" != 0 ] || return 0
  if grep -q 'Could not lock /var/lock/opkg.lock' "$stage/opkg.log"; then
   attempt=$((attempt + 1))
   [ "$attempt" -lt 25 ] || { echo 'opkg remained locked for 120 seconds.' >&2;return "$result"; }
   sleep 5
  else
   return "$result"
  fi
 done
}

ipk_dependencies_installed() {
 # opkg list-installed supplies the installed version of each concrete package.
 # Leave virtual providers and unrecognized expressions to opkg's resolver.
 printf '%s\n' "$depends" | awk -F ',' '{
  for (i=1; i<=NF; i++) if ($i ~ /[^[:space:]]/) print $i
 }' > "$stage/dependencies" || return 1
 while IFS= read -r dependency; do
  alternatives=$(printf '%s\n' "$dependency" | tr '|' '\n')
  matched=0
  while IFS= read -r alternative; do
   name=$(printf '%s\n' "$alternative" | sed -n 's/^[[:space:]]*\([a-zA-Z0-9][a-zA-Z0-9+._-]*\)[[:space:]]*\(([^)]*)\)\{0,1\}[[:space:]]*$/\1/p')
   [ -n "$name" ] || continue
   installed_version=$(printf '%s\n' "$installed" | awk -v name="$name" '$1==name && $2=="-" {print $3; exit}')
   [ -n "$installed_version" ] || continue
   case "$alternative" in
    *'('*)
     constraint=$(printf '%s\n' "$alternative" | sed 's/^[^(]*(//; s/)[[:space:]]*$//')
     operator=$(printf '%s\n' "$constraint" | sed -n 's/^[[:space:]]*\([<>=][<>=]*\).*/\1/p')
     required_version=$(printf '%s\n' "$constraint" | sed 's/^[[:space:]]*[<>=]*[[:space:]]*//; s/[[:space:]]*$//')
     [ -n "$operator" ] && [ -n "$required_version" ] &&
      opkg compare-versions "$installed_version" "$operator" "$required_version" || continue
     ;;
   esac
   matched=1
   break
  done <<EOF
$alternatives
EOF
  [ "$matched" = 1 ] || return 1
 done < "$stage/dependencies"
}

prepare_ipk_dependencies() {
 if ipk_dependencies_installed; then
  printf '%s\n' 'IPK dependencies are already installed. Skipping opkg update.'
 else
  printf '%s\n' 'Refreshing opkg package lists…'
  opkg_wait update || printf '%s\n' 'opkg feed refresh was incomplete. Checking available packages.' >&2
 fi
 opkg_wait --noaction install "$stage/package.ipk" ||
  fail 'Dependency check failed before STRXWall removal. Review the opkg output above.'
 if ! ipk_dependencies_installed; then
  opkg_wait --download-only install "$stage/package.ipk" ||
   fail 'Could not download dependencies before STRXWall removal. Review the opkg output above.'
 fi
}

remove_strxwall() {
 legacy_packages=$(printf '%s\n' "$installed" | awk '
  $1 == "luci-app-strxwall" {base=$1; next}
  $1 ~ /^(luci-app-strxwall-|luci-i18n-strxwall-|strxwall($|-))[a-z0-9+.-]*$/ {print $1}
  END {if (base) print base}
 ')
 if [ -n "$legacy_packages" ]; then
  printf '%s\n' 'Removing legacy STRXWall packages…'
  # Package names above are restricted to safe characters and split on newlines.
  opkg_wait --noaction remove $legacy_packages || fail 'STRXWall removal is blocked by a package dependency.'
  opkg_wait remove $legacy_packages || fail 'STRXWall removal failed. Review the opkg output above.'
  remaining=$(opkg list-installed) || fail 'Could not verify STRXWall removal.'
  for package in $legacy_packages; do
   if printf '%s\n' "$remaining" | awk -v name="$package" '$1==name {found=1} END{exit !found}'; then
    fail "STRXWall package $package is still installed."
   fi
  done
 fi
 if [ -x /etc/init.d/strxwall ]; then
  /etc/init.d/strxwall stop || fail 'Could not stop the remaining STRXWall service.'
  /etc/init.d/strxwall disable || fail 'Could not disable the remaining STRXWall service.'
 fi
 rm -rf /etc/config/strxwall /etc/config/strxwall-* /etc/config/strxwall.* \
  /etc/strxwall /etc/strxwall.* /etc/init.d/strxwall /etc/rc.d/[SK][0-9][0-9]strxwall \
  /usr/libexec/strxwall /usr/libexec/strxwall-* /usr/lib/lua/strxwall \
  /usr/lib/lua/luci/controller/strxwall.lua /usr/lib/lua/luci/view/strxwall \
  /usr/share/doc/strxwall /usr/share/luci/menu.d/luci-app-strxwall*.json \
  /usr/share/rpcd/acl.d/luci-app-strxwall*.json /www/luci-static/resources/strxwall \
  /www/luci-static/resources/view/strxwall /var/run/strxwall /var/run/strxwall-* \
  /tmp/strxwall /tmp/strxwall-* /tmp/strxwall.* || fail 'Could not delete remaining STRXWall files.'
}

current=$(opkg status luci-app-ghostroute) || fail 'Could not read package status.'
current_version=$(printf '%s\n' "$current" | sed -n 's/^Version: *//p')
if [ -n "$current_version" ]; then
 if opkg compare-versions "$current_version" '>' "$version"; then
  fail "Installed version $current_version is newer than $version."
 fi
 if [ "$current_version" = "$version" ] && printf '%s\n' "$current" | grep -q '^Status: .* installed$'; then
  printf 'GhostRoute %s is already installed.\n' "$version"
  exit 0
 fi
fi
storage=/
[ ! -d /overlay ] || storage=/overlay
size=$(field Installed-Size)
case "$size" in ''|*[!0-9]*) fail 'Invalid package installed size.';; esac
free_kb=$(free_space "$storage") || fail 'Cannot determine installation storage.'
# These exact releases store Installed-Size in bytes. Older IPKs use KiB.
case "${actual%% *}" in
 6c64d3219844a3a6cc57f16aee0ff9b3d852fac91a9c483e238ff3666d7cae5c|7b56148b11435b59e20f8189b5d25efd6d3db3f3002748a12bf10569c62079a9)
  size=$(((size + 1023) / 1024));;
esac
needed_kb=$((size + 4096))
[ "$free_kb" -ge "$needed_kb" ] || fail "At least $needed_kb KiB of installation storage is required."
prepare_ipk_dependencies
remove_strxwall
opkg_wait --noaction install "$stage/package.$format" || fail 'Dependency check failed after STRXWall removal.'
opkg_wait install "$stage/package.$format" || fail 'Installation failed. Review the opkg output above.'
status=$(opkg status luci-app-ghostroute) || fail 'Could not verify the installation.'
[ "$(printf '%s\n' "$status" | sed -n 's/^Version: *//p')" = "$version" ] &&
 printf '%s\n' "$status" | grep -q '^Status: .* installed$' || fail 'Installation was not confirmed.'
printf 'GhostRoute %s installed. Open LuCI > Services > GhostRoute.\n' "$version"
