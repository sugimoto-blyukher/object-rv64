#!/usr/bin/env bash
set -euo pipefail
revision=1201cfe408c1e4f149aed64a793f611ad153eeff
destination=build/vendor/openxc7-demos
if [[ ! -d "$destination/.git" ]]; then
    mkdir -p build/vendor
    git clone https://github.com/openXC7/demo-projects.git "$destination"
fi
if [[ $(git -C "$destination" rev-parse HEAD) != "$revision" ]]; then
    git -C "$destination" checkout --detach "$revision"
fi
