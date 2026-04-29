#!/usr/bin/env bash
set -euo pipefail

usage() {
  cat <<'EOF'
Usage: ./build-zaproxy-gost.sh [options]

Builds one Docker image with both GOST modes:
  --gost       GOST TLS without a client certificate
  --gost-mtls  GOST TLS with a PFX imported into CryptoPro CSP

Run this script from the directory that contains this file.

The script reuses existing directories and shallow-clones them if missing:
  zaproxy/
  zap-extensions/

This directory must also contain:
  .cryptopro-lib/

Options:
  --tag TAG             Main image tag. Default: zaproxy-gost:latest
  --zaproxy-repo URL    ZAP fork to clone if zaproxy/ is missing.
                        Default: git@github.com:vvvvvvvvvvel/zaproxy.git
  --zap-extensions-repo URL
                        ZAP add-ons fork to clone if zap-extensions/ is missing.
                        Default: git@github.com:vvvvvvvvvvel/zap-extensions.git
  --zaproxy-branch REF  Branch/tag to shallow-clone. Default: main
  --zap-extensions-branch REF
                        Branch/tag to shallow-clone. Default: main
  --csp-archive PATH    CryptoPro CSP linux-amd64_deb.tgz path.
                        Default lookup: ../linux-amd64_deb.tgz,
                        ../../linux-amd64_deb.tgz, then ./linux-amd64_deb.tgz
  --no-cache            Pass --no-cache to docker build.
  -h, --help            Show this help.
EOF
}

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$script_dir"

image_tag="${IMAGE_TAG:-zaproxy-gost:latest}"
zaproxy_repo="${ZAPROXY_REPO:-git@github.com:vvvvvvvvvvel/zaproxy.git}"
zap_extensions_repo="${ZAP_EXTENSIONS_REPO:-git@github.com:vvvvvvvvvvel/zap-extensions.git}"
zaproxy_branch="${ZAPROXY_BRANCH:-main}"
zap_extensions_branch="${ZAP_EXTENSIONS_BRANCH:-main}"
csp_archive="${CRYPTOPRO_CSP_ARCHIVE:-}"
no_cache=false

while [[ $# -gt 0 ]]; do
  case "$1" in
    --tag)
      image_tag="${2:?Missing value for --tag}"
      shift 2
      ;;
    --zaproxy-repo)
      zaproxy_repo="${2:?Missing value for --zaproxy-repo}"
      shift 2
      ;;
    --zap-extensions-repo)
      zap_extensions_repo="${2:?Missing value for --zap-extensions-repo}"
      shift 2
      ;;
    --zaproxy-branch)
      zaproxy_branch="${2:?Missing value for --zaproxy-branch}"
      shift 2
      ;;
    --zap-extensions-branch)
      zap_extensions_branch="${2:?Missing value for --zap-extensions-branch}"
      shift 2
      ;;
    --csp-archive)
      csp_archive="${2:?Missing value for --csp-archive}"
      shift 2
      ;;
    --no-cache)
      no_cache=true
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "Unknown option: $1" >&2
      usage >&2
      exit 2
      ;;
  esac
done

ensure_shallow_repo() {
  local dir="$1"
  local repo="$2"
  local branch="$3"

  if [[ -d "$dir" ]]; then
    echo "Using existing $dir/"
    return
  fi

  echo "Cloning $repo ($branch) into $dir/ ..."
  git clone --depth 1 --single-branch --branch "$branch" "$repo" "$dir"
}

ensure_shallow_repo "zaproxy" "$zaproxy_repo" "$zaproxy_branch"
ensure_shallow_repo "zap-extensions" "$zap_extensions_repo" "$zap_extensions_branch"

require_path() {
  local path="$1"
  local hint="$2"
  if [[ ! -e "$path" ]]; then
    echo "Missing: $path" >&2
    echo "$hint" >&2
    exit 1
  fi
}

require_path "zaproxy" "Clone or place zaproxy/ under this directory."
require_path "zap-extensions" "Clone or place zap-extensions/ under this directory."
require_path "zaproxy/docker/Dockerfile-gost" "The patched ZAP Dockerfile is missing."
require_path "zaproxy/docker/zap-gost-entrypoint.sh" "The GOST Docker entrypoint is missing."
require_path "zap-extensions/addOns/network/src/main/java/org/zaproxy/addon/network/internal/client/GostTlsSupport.java" "The patched network add-on is missing."
require_path ".cryptopro-lib/JCP.jar" "Extract CryptoPro Java jars into .cryptopro-lib/."
require_path ".cryptopro-lib/JCSP.jar" "Extract CryptoPro Java jars into .cryptopro-lib/."
require_path ".cryptopro-lib/cpSSL.jar" "Extract CryptoPro Java jars into .cryptopro-lib/."

if [[ -z "$csp_archive" ]]; then
  if [[ -f "../linux-amd64_deb.tgz" ]]; then
    csp_archive="../linux-amd64_deb.tgz"
  elif [[ -f "../../linux-amd64_deb.tgz" ]]; then
    csp_archive="../../linux-amd64_deb.tgz"
  elif [[ -f "linux-amd64_deb.tgz" ]]; then
    csp_archive="linux-amd64_deb.tgz"
  fi
fi

if [[ -z "$csp_archive" || ! -f "$csp_archive" ]]; then
  echo "Missing CryptoPro CSP archive: linux-amd64_deb.tgz" >&2
  echo "Put it at ../linux-amd64_deb.tgz, ../../linux-amd64_deb.tgz, ./linux-amd64_deb.tgz, or pass --csp-archive PATH." >&2
  exit 1
fi

command -v docker >/dev/null || {
  echo "docker is required." >&2
  exit 1
}

build_args=(-f "zaproxy/docker/Dockerfile-gost" -t "$image_tag")
if [[ "$no_cache" == "true" ]]; then
  build_args=(--no-cache "${build_args[@]}")
fi

parent_csp="$(cd "$(dirname "$csp_archive")" && pwd)/$(basename "$csp_archive")"
expected_parent_csp="$(cd .. && pwd)/linux-amd64_deb.tgz"

if [[ "$(basename "$script_dir")" == "zap" && "$parent_csp" == "$expected_parent_csp" ]]; then
  docker build "${build_args[@]}" ..
else
  tmp_context="$(mktemp -d)"
  trap 'rm -rf "$tmp_context"' EXIT

  mkdir -p "$tmp_context/zap"
  cp -a zaproxy "$tmp_context/zap/zaproxy"
  cp -a zap-extensions "$tmp_context/zap/zap-extensions"
  cp -a .cryptopro-lib "$tmp_context/zap/.cryptopro-lib"
  cp "$csp_archive" "$tmp_context/linux-amd64_deb.tgz"

  find "$tmp_context" -type d \( -name .gradle -o -name .kotlin -o -name build \) -prune -exec rm -rf {} +

  docker build "${build_args[@]}" "$tmp_context"
fi

cat <<EOF

Built:
  $image_tag

Examples:
  docker run --rm $image_tag --gost -version

  docker run --rm \\
    -v /home/certs:/certs:ro \\
    $image_tag \\
    --gost-mtls --gost-pfx /certs/test.pfx --gost-password 123456 \\
    -version
EOF
