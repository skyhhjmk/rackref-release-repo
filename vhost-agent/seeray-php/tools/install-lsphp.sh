#!/usr/bin/env bash
# Build against the same PHP development headers as the target LSPHP binary.
set -euo pipefail
cd "$(dirname "$0")/.."
version=${1:?Usage: install-lsphp.sh 8.3}
[[ "$version" =~ ^8\.[0-9]+$ ]] || exit 2
suffix=${version/./}
store=${RACKREF_PHP_STORE_DIR:-/opt/php-store}/php$suffix
config=${PHP_CONFIG:-/usr/local/lsws/lsphp$suffix/bin/php-config}
if [[ ! -x "$config" ]]; then
  echo "Install lsphp$suffix-dev (or lsphp$suffix-devel) and a C compiler first" >&2
  exit 1
fi
[[ "$("$config" --version)" == "$version".* ]] || { echo "Wrong PHP headers" >&2; exit 1; }
dir=$store/lib/extensions
mkdir -p "$dir"
tmp=$(mktemp -d "$dir/.seeray-XXXXXX")
trap 'rm -rf "$tmp"' EXIT
read -ra includes <<< "$("$config" --includes)"
cc -O2 -std=gnu11 -shared -fPIC -DCOMPILE_DL_SEERAY=1 "${includes[@]}" -Iinclude \
  php_seeray.c src/seeray_control.c -lrt -o "$tmp/seeray.so"
printf 'extension="%s/seeray.so"\n' "$tmp" > "$tmp/php.ini"
PHP_INI_SCAN_DIR='' "$store/bin/lsphp" -c "$tmp/php.ini" -i | grep -F 'enabled (profile v1)' >/dev/null
chmod 755 "$tmp/seeray.so"
mv -f "$tmp/seeray.so" "$dir/seeray.so"
echo "Installed $dir/seeray.so"
