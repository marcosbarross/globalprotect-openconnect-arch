#!/usr/bin/env bash
set -euo pipefail

# Build script intended to run inside an official `archlinux:base-devel` container.
# Produces:
#   /out/pkg/    -> .pkg.tar.zst, .sha256 (and .sig if GPG_PRIVATE_KEY is set)
#   /out/site/   -> GitHub Pages pacman repository (x86_64/ + index.html)

: "${PKGVER:?PKGVER must be set}"
: "${PKGREL:=1}"
: "${REPO_NAME:=globalprotect-openconnect}"
: "${PACKAGER:=Self-Built CI <noreply@localhost>}"
: "${GITHUB_REPOSITORY:=owner/repo}"
: "${GITHUB_REPOSITORY_OWNER:=owner}"

REPO_SLUG="${GITHUB_REPOSITORY#*/}"
PAGES_URL="https://${GITHUB_REPOSITORY_OWNER}.github.io/${REPO_SLUG}"

echo "==> Updating Arch Linux container and installing build prerequisites..."
pacman -Syu --noconfirm
pacman -S --needed --noconfirm rust git sudo

echo "==> Preparing non-root builder user..."
if ! id -u builder >/dev/null 2>&1; then
  useradd -m -s /bin/bash builder
fi
printf 'builder ALL=(ALL) NOPASSWD: /usr/bin/pacman\n' > /etc/sudoers.d/builder
chmod 0440 /etc/sudoers.d/builder

BUILD_DIR="/home/builder/build"
rm -rf "${BUILD_DIR}"
mkdir -p "${BUILD_DIR}"
cp /workspace/PKGBUILD /workspace/gp.install "${BUILD_DIR}/"

sed -i "s/^pkgver=.*/pkgver=${PKGVER}/" "${BUILD_DIR}/PKGBUILD"
sed -i "s/^pkgrel=.*/pkgrel=${PKGREL}/" "${BUILD_DIR}/PKGBUILD"
chown -R builder:builder "${BUILD_DIR}"

echo "==> Building package ${REPO_NAME} ${PKGVER}-${PKGREL} from upstream tag v${PKGVER}..."
export PACKAGER
su --whitelist-environment=PACKAGER - builder -c "cd '${BUILD_DIR}' && makepkg -s --noconfirm --clean"

mapfile -t PKGS < <(find "${BUILD_DIR}" -maxdepth 1 -type f -name "${REPO_NAME}-*.pkg.tar.*" ! -name "*.sig")
if [ "${#PKGS[@]}" -ne 1 ]; then
  echo "ERROR: Expected exactly 1 built package, found ${#PKGS[@]}:" >&2
  printf '  %s\n' "${PKGS[@]}" >&2
  exit 1
fi

PKG_PATH="${PKGS[0]}"
PKG_FILE="$(basename "${PKG_PATH}")"
echo "==> Built package: ${PKG_FILE}"

echo "==> Verifying expected binaries inside package..."
PKG_LIST="$(bsdtar -tf "${PKG_PATH}")"
for bin in usr/bin/gpclient usr/bin/gpservice usr/bin/gpauth usr/bin/gpgui-helper; do
  if ! grep -qx "${bin}" <<< "${PKG_LIST}"; then
    echo "ERROR: Missing expected file in package: ${bin}" >&2
    exit 1
  fi
done
echo "==> Package contents verified."

OUT_PKG="/out/pkg"
OUT_SITE="/out/site"
OUT_ARCH="${OUT_SITE}/x86_64"
rm -rf "${OUT_PKG}" "${OUT_SITE}"
mkdir -p "${OUT_PKG}" "${OUT_ARCH}"

cp -a "${PKG_PATH}" "${OUT_PKG}/${PKG_FILE}"
cp -a "${PKG_PATH}" "${OUT_ARCH}/${PKG_FILE}"

(
  cd "${OUT_PKG}"
  sha256sum "${PKG_FILE}" > "${PKG_FILE}.sha256"
)

REPO_ADD_ARGS=()
SIG_LEVEL_SNIPPET="Optional TrustAll"

if [ -n "${GPG_PRIVATE_KEY:-}" ]; then
  echo "==> GPG_PRIVATE_KEY provided; signing package and pacman repository database..."
  pacman -S --needed --noconfirm gnupg
  export GNUPGHOME="/tmp/gnupg"
  rm -rf "${GNUPGHOME}"
  mkdir -p "${GNUPGHOME}"
  chmod 700 "${GNUPGHOME}"

  printf '%s' "${GPG_PRIVATE_KEY}" | gpg --batch --import
  GPG_KEY_ID="$(gpg --list-secret-keys --with-colons | awk -F: '/^fpr:/ {print $10; exit}')"
  if [ -z "${GPG_KEY_ID}" ]; then
    echo "ERROR: Failed to extract GPG key fingerprint from GPG_PRIVATE_KEY" >&2
    exit 1
  fi

  GPG_SIGN_ARGS=(--batch --yes --pinentry-mode loopback --detach-sign --default-key "${GPG_KEY_ID}")
  if [ -n "${GPG_PASSPHRASE:-}" ]; then
    GPG_SIGN_ARGS+=(--passphrase "${GPG_PASSPHRASE}")
  fi

  gpg "${GPG_SIGN_ARGS[@]}" -o "${OUT_PKG}/${PKG_FILE}.sig" "${OUT_PKG}/${PKG_FILE}"
  cp -a "${OUT_PKG}/${PKG_FILE}.sig" "${OUT_ARCH}/${PKG_FILE}.sig"
  gpg --armor --export "${GPG_KEY_ID}" > "${OUT_SITE}/pubkey.asc"

  if [ -n "${GPG_PASSPHRASE:-}" ]; then
    # Pre-seed gpg-agent or wrap gpg for repo-add
    mkdir -p /tmp/gpg-bin
    cat > /tmp/gpg-bin/gpg <<'EOF'
#!/usr/bin/env bash
exec /usr/bin/gpg --batch --yes --pinentry-mode loopback --passphrase "${GPG_PASSPHRASE}" "$@"
EOF
    chmod +x /tmp/gpg-bin/gpg
    export PATH="/tmp/gpg-bin:${PATH}"
  fi

  REPO_ADD_ARGS=(-s -k "${GPG_KEY_ID}")
  SIG_LEVEL_SNIPPET="Required DatabaseOptional"
fi

echo "==> Generating pacman repository database (${REPO_NAME}.db.tar.zst)..."
repo-add "${REPO_ADD_ARGS[@]}" "${OUT_ARCH}/${REPO_NAME}.db.tar.zst" "${OUT_ARCH}/${PKG_FILE}"

# GitHub Pages does not reliably serve relative symlinks created by repo-add;
# replace symlinks with regular files so pacman always resolves .db and .files.
(
  cd "${OUT_ARCH}"
  for ext in db files db.sig files.sig; do
    if [ -L "${REPO_NAME}.${ext}" ]; then
      target="$(readlink "${REPO_NAME}.${ext}")"
      rm -f "${REPO_NAME}.${ext}"
      cp -a "${target}" "${REPO_NAME}.${ext}"
    fi
  done
)

BUILD_DATE_UTC="$(date -u '+%Y-%m-%d %H:%M:%S UTC')"
SHA256_VAL="$(cut -d' ' -f1 "${OUT_PKG}/${PKG_FILE}.sha256")"

cat > "${OUT_SITE}/index.html" <<EOF
<!DOCTYPE html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>${REPO_NAME} — Arch Linux x86_64 Repository</title>
  <style>
    body { font-family: system-ui, -apple-system, sans-serif; max-width: 780px; margin: 2.5rem auto; padding: 0 1rem; line-height: 1.6; color: #1f2328; }
    pre { background: #f6f8fa; padding: 1rem; border-radius: 8px; overflow-x: auto; border: 1px solid #d0d7de; }
    code { font-family: ui-monospace, SFMono-Regular, Menlo, monospace; font-size: 0.92em; }
    .meta { background: #f6f8fa; padding: 0.85rem 1rem; border-radius: 8px; border: 1px solid #d0d7de; }
  </style>
</head>
<body>
  <h1>${REPO_NAME} (Arch Linux x86_64)</h1>
  <p>Automated source-built Arch Linux repository tracking upstream releases from
     <a href="https://github.com/yuezk/GlobalProtect-openconnect">yuezk/GlobalProtect-openconnect</a>.</p>

  <div class="meta">
    <strong>Current version:</strong> <code>${PKGVER}-${PKGREL}</code><br>
    <strong>Package:</strong> <a href="x86_64/${PKG_FILE}"><code>${PKG_FILE}</code></a><br>
    <strong>SHA-256:</strong> <code>${SHA256_VAL}</code><br>
    <strong>Built at:</strong> <code>${BUILD_DATE_UTC}</code>
  </div>

  <h2>Configure in <code>/etc/pacman.conf</code></h2>
  <p>Add this block <strong>above</strong> <code>[extra]</code> so pacman prefers this repository over <code>extra/globalprotect-openconnect</code>:</p>
  <pre><code>[${REPO_NAME}]
SigLevel = ${SIG_LEVEL_SNIPPET}
Server = ${PAGES_URL}/\$arch</code></pre>

  <h2>Install / Upgrade</h2>
  <pre><code>sudo pacman -Syu ${REPO_NAME}</code></pre>
</body>
</html>
EOF

# Ensure GitHub Pages does not invoke Jekyll on static repo files
touch "${OUT_SITE}/.nojekyll"

echo "==> Build and pacman repository generation complete!"
ls -lh "${OUT_PKG}" "${OUT_ARCH}"
