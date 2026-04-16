#!/bin/bash

echo "[i] GitLab License Generator"
echo "[i] Copyright (c) 2023 Tim Cook, All Rights Not Reserved"
LICENSE_NAME="${LICENSE_NAME:-"Tim Cook"}"
LICENSE_COMPANY="${LICENSE_COMPANY:-"Apple Computer, Inc."}"
LICENSE_EMAIL="${LICENSE_EMAIL:-"tcook@apple.com"}"
LICENSE_PLAN="${LICENSE_PLAN:-ultimate}"
LICENSE_USER_COUNT="${LICENSE_USER_COUNT:-2147483647}"
LICENSE_EXPIRE_YEAR="${LICENSE_EXPIRE_YEAR:-2500}"
LICENSE_ACTIVE_USER_COUNT="${LICENSE_ACTIVE_USER_COUNT:-}"
LICENSE_DUO_SEATS="${LICENSE_DUO_SEATS:-0}"
LICENSE_DUO_STARTED_ON="${LICENSE_DUO_STARTED_ON:-2026-01-01}"
LICENSE_DUO_EXPIRES_ON="${LICENSE_DUO_EXPIRES_ON:-2030-01-01}"
LICENSE_DUO_PURCHASE_XID="${LICENSE_DUO_PURCHASE_XID:-A-S00000001}"
LICENSE_ENABLE_CLOUD_LICENSING="${LICENSE_ENABLE_CLOUD_LICENSING:-false}"
LICENSE_ENABLE_OFFLINE_CLOUD_LICENSING="${LICENSE_ENABLE_OFFLINE_CLOUD_LICENSING:-false}"
set -e

cd "$(dirname "$0")"
if [ ! -f ".root" ]; then
    echo "[!] failed to locate project directory, aborting..."
    exit 1
fi
WORKING_DIR=$(pwd)

mkdir temp 2>/dev/null || true

echo "[*] fetching ruby gem version..."
RB_GEM_NAME="gitlab-license"
RB_GEM_LIST_OUTPUT=$(gem list --remote $RB_GEM_NAME)

RB_GEM_VERSION=""
while IFS= read -r line; do
    if [[ $line == "gitlab-license ("* ]]; then
        RB_GEM_VERSION=${line#"gitlab-license ("}
        RB_GEM_VERSION=${RB_GEM_VERSION%")"}
        break
    fi
done <<<"$RB_GEM_LIST_OUTPUT"

echo "[*] gitlab-license version: $RB_GEM_VERSION"
RB_GEM_DOWNLOAD_URL="https://rubygems.org/downloads/gitlab-license-$RB_GEM_VERSION.gem"
RB_GEM_DOWNLOAD_PATH=$(pwd)/temp/gem/gitlab-license.gem
mkdir -p "$(dirname "$RB_GEM_DOWNLOAD_PATH")"
curl -L "$RB_GEM_DOWNLOAD_URL" -o "$RB_GEM_DOWNLOAD_PATH" 1>/dev/null 2>/dev/null
pushd "$(dirname "$RB_GEM_DOWNLOAD_PATH")" >/dev/null
tar -xf gitlab-license.gem
tar -xf data.tar.gz

if [ ! -f "./lib/gitlab/license.rb" ]; then
    echo "[!] failed to locate gem file, aborting..."
    exit 1
fi

echo "[*] copying gem..."
rm -rf "${WORKING_DIR:?}/lib" || true
mkdir -p "$WORKING_DIR/lib"
cp -r ./lib/gitlab/* "$WORKING_DIR/lib"
popd >/dev/null

pushd lib >/dev/null
echo "[*] patching lib requirements gem..."

# Determine the operating system
OS_TYPE="$(uname -s)"

case "$OS_TYPE" in
Linux*)
    sed_i_cmd="sed -i"
    ;;
Darwin*)
    sed_i_cmd="sed -i ''"
    ;;
*)
    echo "Unsupported OS: $OS_TYPE"
    exit 1
    ;;
esac

# replace `require 'gitlab/license/` with `require 'license/` to make it work
find . -type f -exec $sed_i_cmd 's/require '\''gitlab\/license\//require_relative '\''license\//g' {} \;

popd >/dev/null

echo "[*] updated gem"

echo "[*] fetching gitlab source code..."
GITLAB_SOURCE_CODE_DIR=$(pwd)/temp/src

mkdir -p "$GITLAB_SOURCE_CODE_DIR"
echo "[*] downloading features file..."
curl -L https://gitlab.com/gitlab-org/gitlab/-/raw/master/ee/app/models/gitlab_subscriptions/features.rb?inline=false -o "$GITLAB_SOURCE_CODE_DIR/features.rb"

BUILD_DIR=$(pwd)/build
mkdir -p "$BUILD_DIR"

echo "[*] scanning features..."
FEATURE_LIST_FILE=$BUILD_DIR/features.json
rm -f "${FEATURE_LIST_FILE:?}" || true
./src/scan.features.rb \
    -o "$FEATURE_LIST_FILE" \
    -f "$GITLAB_SOURCE_CODE_DIR/features.rb"

echo "[*] preparing key pair..."
PUBLIC_KEY_FILE=$BUILD_DIR/public.key
PRIVATE_KEY_FILE=$BUILD_DIR/private.key
mkdir -p ./keys
if [ ! -f "./keys/public.key" ] || [ ! -f "./keys/private.key" ]; then
    echo "[*] no existing keypair, generating new RSA 2048 pair in ./keys/..."
    rm -f ./keys/public.key ./keys/private.key
    ./src/generator.keys.rb \
        --public-key ./keys/public.key \
        --private-key ./keys/private.key
fi
cp -f ./keys/public.key "$PUBLIC_KEY_FILE"
cp -f ./keys/private.key "$PRIVATE_KEY_FILE"

echo "[*] generating license..."
LICENSE_FILE=$BUILD_DIR/result.gitlab-license
LICENSE_JSON_FILE=$BUILD_DIR/license.json

GEN_ARGS=(
    -f "$FEATURE_LIST_FILE"
    --public-key "$PUBLIC_KEY_FILE"
    --private-key "$PRIVATE_KEY_FILE"
    -o "$LICENSE_FILE"
    --license-name "$LICENSE_NAME"
    --license-company "$LICENSE_COMPANY"
    --license-email "$LICENSE_EMAIL"
    --license-plan "$LICENSE_PLAN"
    --license-user-count "$LICENSE_USER_COUNT"
    --license-expire-year "$LICENSE_EXPIRE_YEAR"
    --plain-license "$LICENSE_JSON_FILE"
)

if [ -n "$LICENSE_ACTIVE_USER_COUNT" ]; then
    GEN_ARGS+=(--active-user-count "$LICENSE_ACTIVE_USER_COUNT")
fi

if [ "$LICENSE_DUO_SEATS" != "0" ]; then
    GEN_ARGS+=(
        --duo-addon-seats "$LICENSE_DUO_SEATS"
        --duo-addon-started "$LICENSE_DUO_STARTED_ON"
        --duo-addon-expires "$LICENSE_DUO_EXPIRES_ON"
        --duo-addon-xid "$LICENSE_DUO_PURCHASE_XID"
    )
fi

if [ "$LICENSE_ENABLE_CLOUD_LICENSING" = "true" ]; then
    GEN_ARGS+=(--enable-cloud-licensing)
fi

if [ "$LICENSE_ENABLE_OFFLINE_CLOUD_LICENSING" = "true" ]; then
    GEN_ARGS+=(--enable-offline-cloud-licensing)
fi

./src/generator.license.rb "${GEN_ARGS[@]}"

echo "[*] done $(basename "$0")"
