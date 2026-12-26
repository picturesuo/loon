#!/bin/bash
# SPDX-License-Identifier: MPL-2.0
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

# Makes Loon's self-made code signing certificate, once, and writes its encrypted backup.
#
#   LOON_SIGNING_BACKUP_PASSPHRASE=... scripts/make-signing-certificate.sh --backup FILE.p12 [--name NAME] [--keychain KEYCHAIN]
#
# Makes a 3072-bit RSA key and a certificate for code signing named NAME (default "Loon Release Signing"),
# valid for 30 years, adds both to KEYCHAIN (default: your login keychain) so that /usr/bin/codesign may use
# the key without asking, and writes FILE.p12, a PKCS #12 backup of both encrypted with the passphrase in
# LOON_SIGNING_BACKUP_PASSPHRASE (read from the environment, never from the command line). It refuses a
# keychain that already holds a certificate named NAME and a FILE that exists, so it never makes a second
# certificate. It changes no trust settings: codesign signs with a certificate macOS does not trust. codesign
# finds identities only in keychains on your search list (security list-keychains), so KEYCHAIN must be on it.
#
# Keep FILE.p12 and its passphrase somewhere other than this Mac. macOS ties people's camera, microphone and
# folder permissions to this certificate (see docs/release.md); a release signed with any other certificate
# asks everyone again. Restore it on another Mac by opening FILE.p12 in Keychain Access.
set -euo pipefail

name="Loon Release Signing"
backup=""
keychain=""
days=10958

say() { echo "make-signing-certificate.sh: $*" >&2; }
die() { local status="$1"; shift; say "$*"; exit "$status"; }

while [ $# -gt 0 ]; do
  case "$1" in
    --backup|--name|--keychain)
      [ $# -ge 2 ] && [ -n "$2" ] || die 64 "$1 needs a value"
      case "$1" in --backup) backup="$2" ;; --name) name="$2" ;; --keychain) keychain="$2" ;; esac
      shift ;;
    -h|--help) sed -n '7,21p' "$0"; exit 0 ;;
    *) die 64 "unknown argument $1" ;;
  esac
  shift
done

[ -n "$backup" ] || die 64 "--backup FILE.p12 is required: losing the certificate resets everyone's permissions"
[ ! -e "$backup" ] && [ ! -L "$backup" ] || die 73 "$backup already exists; choose another --backup"
[ -d "$(dirname "$backup")" ] || die 66 "no folder for the backup: $(dirname "$backup")"
[ ${#LOON_SIGNING_BACKUP_PASSPHRASE} -ge 12 ] 2>/dev/null \
  || die 64 "set LOON_SIGNING_BACKUP_PASSPHRASE in the environment to the backup's passphrase, 12 characters or more"
if [ -z "$keychain" ]; then
  keychain="$(security default-keychain -d user | sed -e 's/^[[:space:]]*"//' -e 's/"[[:space:]]*$//')"
fi
[ -f "$keychain" ] || die 66 "no keychain at $keychain"
if security find-certificate -c "$name" "$keychain" >/dev/null 2>&1; then
  die 73 "$keychain already holds a certificate named '$name'; keep using it, since a second one would not keep people's permissions"
fi

work="$(mktemp -d "${TMPDIR:-/tmp}/loon-signing.XXXXXX")"
chmod 700 "$work"
trap 'rm -rf "$work"' EXIT
umask 077

# LibreSSL's openssl, which ships with macOS: its PKCS #12 files use the encryption Keychain Access reads.
openssl=/usr/bin/openssl
cat > "$work/openssl.cnf" <<EOF
[req]
distinguished_name = subject
x509_extensions = codesigning
prompt = no
[subject]
CN = $name
[codesigning]
basicConstraints = critical, CA:false
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
subjectKeyIdentifier = hash
EOF
# genrsa writes the PKCS #1 PEM that security import reads; it refuses req -newkey's PKCS #8 as an unknown format.
"$openssl" genrsa -out "$work/key.pem" 3072 2>/dev/null
"$openssl" req -new -x509 -key "$work/key.pem" -sha256 -days "$days" -config "$work/openssl.cnf" -out "$work/certificate.pem"
"$openssl" pkcs12 -export -name "$name" -inkey "$work/key.pem" -in "$work/certificate.pem" \
  -keypbe PBE-SHA1-3DES -certpbe PBE-SHA1-3DES -passout env:LOON_SIGNING_BACKUP_PASSPHRASE -out "$work/backup.p12"
# security import reads a PKCS #12 passphrase only from -P, so the key goes in as PEM, which needs none.
security import "$work/key.pem" -k "$keychain" -t priv -f openssl -T /usr/bin/codesign >/dev/null
security import "$work/certificate.pem" -k "$keychain" -t cert -f pemseq >/dev/null
security find-identity -p codesigning "$keychain" | grep -Fq "\"$name\"" \
  || die 70 "$keychain holds the certificate and key but no signing identity named '$name'"

cp "$work/backup.p12" "$backup"
fingerprint="$("$openssl" x509 -in "$work/certificate.pem" -noout -fingerprint -sha256 | sed 's/^.*=//')"
expires="$("$openssl" x509 -in "$work/certificate.pem" -noout -enddate | sed 's/^notAfter=//')"
say "added the signing identity '$name' to $keychain"
say "SHA-256 fingerprint $fingerprint, valid until $expires"
say "wrote the encrypted backup $backup; keep it and its passphrase somewhere other than this Mac"
echo "$name"
