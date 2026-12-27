#!/usr/bin/env bash
# Install one NTS probe. Only the per-site profiling flow enables the extension.
set -euo pipefail
fail() { echo "$*" >&2; exit 1; }
checksums() {
  cat <<'SHA256'
59c7cc4ce8531bd0d587b302e21fe3599ea9bc585bf866029ade09a537087ec0  seeray-php81-linux-x86_64.so
3e250d408c0222b4f1636bdb15fb1ad355e0e4d81f069ab9346c6b778027e8da  seeray-php82-linux-x86_64.so
155b4a9afb9fda983476f985db077bef73dec1403bdae4f1cdef4edaa72e4101  seeray-php83-linux-x86_64.so
bafd977e26f10c1f5b93a880aca13dc3bd0bb88295ffaaa94251de8accf387fb  seeray-php84-linux-x86_64.so
SHA256
}
if [[ ${1:-} == --checksums ]]; then checksums; exit 0; fi
[[ $# == 1 && $1 =~ ^8\.[1-4]$ ]] || fail '用法 install-seeray.sh 8.1|8.2|8.3|8.4'
[[ $(uname -sm) == 'Linux x86_64' ]] || fail '预编译探针仅支持 Linux x86_64'
suffix=${1/./}
store=${RACKREF_PHP_STORE_DIR:-/opt/php-store}/php$suffix
exe=$store/bin/lsphp
[[ -x $exe ]] || fail "请先安装 PHP $1"
base=${RACKREF_AGENT_RELEASE_BASE_URL:-https://raw.githubusercontent.com/skyhhjmk/rackref-release-repo/main/vhost-agent}
file=seeray-php$suffix-linux-x86_64.so
hash=$(checksums | awk -v f="$file" '$2 == f {print $1}')
[[ ${#hash} == 64 ]] || fail '缺少探针校验值'
dir=$store/lib/extensions
mkdir -p "$dir"
tmp=$(mktemp -d "$dir/.seeray-XXXXXX")
trap 'rm -rf "$tmp"' EXIT
candidate=$tmp/seeray.so
if [[ -f $dir/seeray.so && ! -L $dir/seeray.so && $(sha256sum "$dir/seeray.so") == "$hash  "* ]]; then
  candidate=$dir/seeray.so
else
  curl -q -fsSL --proto '=https,http,file' --proto-redir '=https,http' --max-filesize 1048576 \
    --connect-timeout 6 --max-time 20 --retry 1 -o "$candidate" \
    "${base%/}/seeray-php/bin/$file" || fail "下载 PHP $1 探针失败"
  [[ $(sha256sum "$candidate") == "$hash  "* ]] || fail '探针 SHA-256 校验失败'
fi
printf 'extension="%s"\nseeray.profile_socket="/nonexistent/seeray.sock"\n' "$candidate" > "$tmp/php.ini"
PHP_INI_SCAN_DIR='' timeout 6 "$exe" -c "$tmp/php.ini" -i > "$tmp/check" &&
  grep -qF "PHP Version => $1." "$tmp/check" &&
  grep -qF 'seeray support => enabled (profile v1)' "$tmp/check" || fail "PHP $1 无法加载该探针，请检查 LSPHP 版本与架构"
chmod 0644 "$candidate"
if [[ $candidate != "$dir/seeray.so" ]]; then
  mv -fT "$candidate" "$dir/seeray.so"
fi
echo "PHP $1 Seeray 探针已安装"
