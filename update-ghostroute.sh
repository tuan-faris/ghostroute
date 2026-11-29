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
local_ipk=
case "${1:-}" in
 '') [ "$#" -eq 0 ] || fail 'Unexpected arguments.';;
 --local)
  [ "$#" -eq 2 ] || fail 'Usage: --local /absolute/file.ipk'
  local_ipk=$2
  case "$local_ipk" in /*.ipk) ;; *) fail 'Choose an absolute .ipk path.';; esac
  [ -f "$local_ipk" ] && [ -r "$local_ipk" ] || fail 'Cannot read the local package.';;
 --check) [ "$#" -eq 1 ] || fail 'Usage: --check'; mode=check;;
 --download-only)
  [ "$#" -eq 2 ] || fail 'Usage: --download-only /absolute/file.ipk'
  mode=download; output=$2
  case "$output" in /*.ipk) ;; *) fail 'Choose an absolute .ipk output path.';; esac
  [ ! -e "$output" ] && [ ! -L "$output" ] || fail 'Output already exists.';;
 --help|-h)
  cat <<'HELP'
GhostRoute updater for OpenWrt / BusyBox ash
  sh update-ghostroute.sh                Verify and install from GitHub
  sh update-ghostroute.sh --local /tmp/ghostroute.ipk
  sh update-ghostroute.sh --check        Detect compatibility without downloading
  sh update-ghostroute.sh --download-only /tmp/ghostroute.ipk
  sh update-ghostroute.sh --direct       Use direct HTTPS only
  sh update-ghostroute.sh --socks        Use local SOCKS only
V1: aarch64_cortex-a53 with firewall4 and opkg
V2: aarch64_cortex-a55_neon-vfpv4 with firewall3 and opkg
Install permanently removes legacy STRXWall packages and configuration.
Downloads try direct HTTPS then SOCKS at 127.0.0.1:10879.
Set GHOSTROUTE_DOWNLOAD_MODE to auto, direct or socks.
GitHub release v2.5.89 is verified with built-in SHA-256 checksums.
For --local packages, set GHOSTROUTE_SHA256 to the trusted SHA-256.
HELP
  exit 0;;
 *) fail 'Unknown option. Use --help.';;
esac

command -v opkg >/dev/null 2>&1 || fail 'These V1 and V2 packages require opkg.'
kernel_arch=$(uname -m)
case "$kernel_arch" in aarch64|arm64) ;; *) fail 'These builds require an ARM64 kernel.';; esac
installed=$(opkg list-installed) || fail 'Cannot read installed packages.'
architectures=$(opkg print-architecture) || fail 'Cannot read opkg architectures.'
has_package() {
 printf '%s\n' "$installed" | awk -v name="$1" '$1==name {found=1} END{exit !found}'
}
if has_package firewall4; then
 required_firewall=firewall4
 arch=aarch64_cortex-a53
 asset=luci-app-ghostroute_v1.ipk
 release_checksum=9ae5a8c34dea7e20a5079ac8094b0b84b9498a657430275ac9273c7ba62a97d5
else
 has_package firewall || fail 'Firewall3 or firewall4 is required.'
 required_firewall=firewall
 arch=aarch64_cortex-a55_neon-vfpv4
 asset=luci-app-ghostroute_v2.ipk
 release_checksum=8e23ce50a6dae3a86a44fe78c027d70e858027d333d0b197e42cce60d8545b44
fi
printf '%s\n' "$architectures" | awk -v name="$arch" '$1=="arch" && $2==name {found=1} END{exit !found}' ||
 fail "The $required_firewall build needs opkg architecture $arch."
if [ -n "$local_ipk" ]; then
 asset=${local_ipk##*/}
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
checksum=$release_checksum
if [ -n "$local_ipk" ]; then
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
[ "$tmp_free" -ge 24576 ] || fail 'At least 24 MiB free in /tmp is required.'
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
url="https://github.com/tuan-faris/ghostroute/releases/download/v2.5.89/$asset"
fetch() {
 if [ "$1" = socks ]; then
  set -- --noproxy '' --socks5-hostname 127.0.0.1:10879
 else
  set -- --noproxy '*'
 fi
 curl -q "$@" --proto '=https' --proto-redir '=https' -fL \
  --connect-timeout 15 --max-time 180 --max-filesize 16777216 \
  -o "$stage/package.ipk" "$url"
}
if [ -n "$local_ipk" ]; then
 cp "$local_ipk" "$stage/package.ipk" || fail 'Could not stage the local package.'
else
case "$network" in
 direct) fetch direct || fail 'Direct download failed.';;
 socks) fetch socks || fail 'SOCKS download failed.';;
 auto)
  if ! fetch direct; then
   printf '%s\n' 'Direct download failed. Trying local SOCKS…'
   fetch socks || fail 'Direct and SOCKS downloads failed.'
  fi;;
esac
fi
actual=$(sha256sum "$stage/package.ipk")
[ "${actual%% *}" = "$checksum" ] || fail 'Package SHA-256 mismatch.'
# OpenWrt's gzip/tar IPK layout. Only read exact metadata members; no archive
# extraction into the router filesystem and no package scripts before validation.
gzip -t "$stage/package.ipk" 2>/dev/null || fail 'Downloaded file is not a supported gzip/tar IPK.'
tar -tzf "$stage/package.ipk" > "$stage/members" || fail 'Invalid IPK archive.'
member=$(awk '$0=="./control.tar.gz" || $0=="control.tar.gz" {print; n++} END {if(n!=1)exit 1}' "$stage/members") || fail 'Missing/duplicate IPK control archive.'
tar -xOzf "$stage/package.ipk" "$member" > "$stage/control.tar.gz" || fail 'Cannot read IPK control archive.'
tar -tzf "$stage/control.tar.gz" > "$stage/control-members" || fail 'Invalid control archive.'
member=$(awk '$0=="./control" || $0=="control" {print; n++} END {if(n!=1)exit 1}' "$stage/control-members") || fail 'Missing/duplicate package metadata.'
tar -xOzf "$stage/control.tar.gz" "$member" > "$stage/control" || fail 'Cannot read package metadata.'
field() { sed -n "s/^$1: *//p" "$stage/control"; }
[ "$(field Package)" = luci-app-ghostroute ] || fail 'Unexpected package name.'
[ "$(field Architecture)" = "$arch" ] || fail 'Downloaded package architecture does not match this router.'
version=$(field Version)
case "$version" in ''|*[!a-zA-Z0-9.+:~_-]*) fail 'Invalid package version.';; esac
depends=$(field Depends)
printf '%s\n' "$depends" | tr ',' '\n' | awk -v p="$required_firewall" '$1==p {ok=1} END {exit !ok}' || fail 'Downloaded package is for a different firewall backend.'

printf 'Verified GhostRoute %s (%s).\n' "$version" "$arch"
if [ "$mode" = download ]; then
 (set -C; cat "$stage/package.ipk" > "$output") || fail 'Could not write output file.'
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
  opkg_wait update || fail 'opkg update failed. Check the configured firmware feeds and network connection.'
  opkg_wait --noaction install "$stage/package.ipk" || fail 'Dependency check failed before STRXWall removal. Review the opkg output above.'
  remove_strxwall
  exit 0
 fi
fi
storage=/
[ ! -d /overlay ] || storage=/overlay
size=$(field Installed-Size)
case "$size" in ''|*[!0-9]*) fail 'Invalid package installed size.';; esac
free_kb=$(free_space "$storage") || fail 'Cannot determine installation storage.'
needed_kb=$((size + 4096))
[ "$free_kb" -ge "$needed_kb" ] || fail "At least $needed_kb KiB of installation storage is required."
printf '%s\n' 'Refreshing opkg package lists…'
opkg_wait update || fail 'opkg update failed. Check the configured firmware feeds and network connection.'
opkg_wait --noaction install "$stage/package.ipk" || fail 'Dependency check failed before STRXWall removal. Review the opkg output above.'
remove_strxwall
opkg_wait --noaction install "$stage/package.ipk" || fail 'Dependency check failed after STRXWall removal.'
opkg_wait install "$stage/package.ipk" || fail 'Installation failed. Review the opkg output above.'
status=$(opkg status luci-app-ghostroute) || fail 'Could not verify the installation.'
[ "$(printf '%s\n' "$status" | sed -n 's/^Version: *//p')" = "$version" ] &&
 printf '%s\n' "$status" | grep -q '^Status: .* installed$' || fail 'Installation was not confirmed.'
printf 'GhostRoute %s installed. Open LuCI > Services > GhostRoute.\n' "$version"
