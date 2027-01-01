#!/bin/zsh
# The file generated here is build-local. Keep it out of version control.
set -euo pipefail
cd "${0:A:h}"
umask 077
mkdir -p .local
target=.local/ArchiveMaterial.swift
if [[ ! -e "$target" ]]; then
    temp=$(mktemp .local/material.XXXXXX)
    trap 'rm -f "$temp"' EXIT
    material=$(/usr/bin/openssl rand -base64 32)
    [[ ${#material} == 44 ]] || exit 1
    printf '%s\n' 'import CryptoKit' 'import Foundation' 'enum LocalArchiveMaterial {' \
        "    static let value = SymmetricKey(data: Data(base64Encoded: \"$material\")!)" '}' > "$temp"
    ln "$temp" "$target" || [[ -s "$target" ]]
fi
[[ -f "$target" && -s "$target" && ! -L "$target" ]] || { echo "Restore .local/ArchiveMaterial.swift from your backup." >&2; exit 1; }
