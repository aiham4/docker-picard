FROM docker.io/jlesage/baseimage-gui:debian-13-v4

# Picard release to build, e.g. `--build-arg PICARD_VERSION=3.0.6`.
# Leave empty to build the latest stable release.
ARG PICARD_VERSION=""

ENV URL_PICARD_REPO="https://github.com/metabrainz/picard.git"

SHELL ["/bin/bash", "-o", "pipefail", "-c"]

COPY rootfs/ /

RUN set -x && \
    export DEBIAN_FRONTEND=noninteractive && \
    # The base image creates /etc/passwd, /var/log etc. at runtime. Set up the
    # temporary environment that package install scripts need (same as add-pkg).
    . /opt/base/bin/cmn-pkg && \
    init_env && \
    # Define package arrays
    # TEMP_PACKAGES are packages that will only be present in the image during container build
    # KEPT_PACKAGES will remain in the image
    TEMP_PACKAGES=() && \
    KEPT_PACKAGES=() && \
    # Build tools
    TEMP_PACKAGES+=(build-essential) && \
    TEMP_PACKAGES+=(git) && \
    TEMP_PACKAGES+=(python3-dev) && \
    # msgfmt, used to compile Picard's translations
    TEMP_PACKAGES+=(gettext) && \
    # Python (Picard is installed into a venv in /opt/picard)
    KEPT_PACKAGES+=(python3) && \
    KEPT_PACKAGES+=(python3-venv) && \
    # Runtime libraries for Qt6 (Qt itself comes from the PyQt6 wheels)
    KEPT_PACKAGES+=(libdbus-1-3) && \
    KEPT_PACKAGES+=(libegl1) && \
    KEPT_PACKAGES+=(libfontconfig1) && \
    KEPT_PACKAGES+=(libgl1) && \
    KEPT_PACKAGES+=(libglib2.0-0t64) && \
    KEPT_PACKAGES+=(libssl3t64) && \
    KEPT_PACKAGES+=(libx11-xcb1) && \
    KEPT_PACKAGES+=(libxcb-cursor0) && \
    KEPT_PACKAGES+=(libxcb-icccm4) && \
    KEPT_PACKAGES+=(libxcb-image0) && \
    KEPT_PACKAGES+=(libxcb-keysyms1) && \
    KEPT_PACKAGES+=(libxcb-randr0) && \
    KEPT_PACKAGES+=(libxcb-render-util0) && \
    KEPT_PACKAGES+=(libxcb-shape0) && \
    KEPT_PACKAGES+=(libxcb-xinerama0) && \
    KEPT_PACKAGES+=(libxcb-xkb1) && \
    KEPT_PACKAGES+=(libxkbcommon-x11-0) && \
    # Picard media player (Qt Multimedia)
    KEPT_PACKAGES+=(libpulse0) && \
    # Package below fixes: issue #42
    KEPT_PACKAGES+=(libgtk-3-0t64) && \
    # Package below fixes: issue #77
    KEPT_PACKAGES+=(libhangul1) && \
    # Picard CD lookup / optical drive dependencies
    KEPT_PACKAGES+=(libdiscid0) && \
    KEPT_PACKAGES+=(lsscsi) && \
    # AcoustID fingerprinting (fpcalc)
    KEPT_PACKAGES+=(libchromaprint-tools) && \
    KEPT_PACKAGES+=(ffmpeg) && \
    # Picard plugin dependencies
    KEPT_PACKAGES+=(python3-aubio) && \
    KEPT_PACKAGES+=(aubio-tools) && \
    KEPT_PACKAGES+=(flac) && \
    KEPT_PACKAGES+=(vorbisgain) && \
    KEPT_PACKAGES+=(wavpack) && \
    KEPT_PACKAGES+=(mp3gain) && \
    KEPT_PACKAGES+=(rsgain) && \
    # Browser, so Picard can open MusicBrainz pages
    KEPT_PACKAGES+=(chromium) && \
    KEPT_PACKAGES+=(dbus) && \
    KEPT_PACKAGES+=(dbus-x11) && \
    KEPT_PACKAGES+=(uuid-runtime) && \
    # Fonts
    KEPT_PACKAGES+=(fonts-takao) && \
    KEPT_PACKAGES+=(fonts-takao-mincho) && \
    # Misc
    KEPT_PACKAGES+=(ca-certificates) && \
    KEPT_PACKAGES+=(locales) && \
    KEPT_PACKAGES+=(wget) && \
    # Install packages
    apt-get update && \
    apt-get install -y --no-install-recommends \
      "${KEPT_PACKAGES[@]}" \
      "${TEMP_PACKAGES[@]}" \
      && \
    # Security updates (issue #37): pick up fixes not yet in the base image
    apt-get upgrade -y && \
    update-ca-certificates -f && \
    # Generate locale
    sed -i '/^# *en_US.UTF-8 UTF-8/s/^# *//' /etc/locale.gen && \
    locale-gen && \
    # Work out which Picard release to build (latest stable unless pinned)
    if [ -z "$PICARD_VERSION" ]; then \
      PICARD_VERSION=$(git ls-remote --tags --refs "$URL_PICARD_REPO" 'release-*' | \
        sed 's#.*refs/tags/release-##' | \
        grep -E '^[0-9]+(\.[0-9]+)+$' | \
        sort -V | \
        tail -1); \
    fi && \
    test -n "$PICARD_VERSION" && \
    # Clone Picard
    git -c advice.detachedHead=false clone --depth 1 --branch "release-${PICARD_VERSION}" "$URL_PICARD_REPO" /src/picard && \
    # Create venv (with system site-packages so plugins can use python3-aubio)
    python3 -m venv --system-site-packages /opt/picard && \
    /opt/picard/bin/pip install --no-cache-dir --upgrade pip setuptools wheel && \
    # Install Picard's pinned requirements (PyQt6 etc.) and the optional plugin dependencies
    /opt/picard/bin/pip install --no-cache-dir -r /src/picard/requirements.txt && \
    /opt/picard/bin/pip install --no-cache-dir opencc zstandard && \
    # Build & install Picard (its build step needs PyQt6, hence no build isolation).
    # Updates come from rebuilding the image, so disable Picard's own update check.
    pushd /src/picard && \
    PICARD_DISABLE_AUTOUPDATE=1 /opt/picard/bin/pip install --no-cache-dir --no-build-isolation --no-deps . && \
    popd && \
    ln -s /opt/picard/bin/picard /usr/local/bin/picard && \
    # Test Picard
    mkdir -p /tmp/run/user/app && \
    chmod 0700 /tmp/run/user/app && \
    bash -c "if picard -v 2>&1 | grep -ci error; then exit 1; fi" && \
    QT_QPA_PLATFORM=offscreen /opt/picard/bin/python -c 'from PyQt6 import QtMultimedia; from PyQt6.QtNetwork import QSslSocket; assert QSslSocket.supportsSsl(), "Qt has no TLS support"' && \
    bash -c "if ldd /opt/picard/lib/python3*/site-packages/PyQt6/Qt6/plugins/platforms/libqxcb.so | grep 'not found'; then exit 1; fi" && \
    # Symlink for fpcalc (issue #32)
    ln -s /usr/bin/fpcalc /usr/local/bin/fpcalc && \
    fpcalc -version && \
    rsgain --version && \
    # Record versions
    echo "picard ${PICARD_VERSION}" >> /VERSIONS && \
    echo "chromaprint $(dpkg-query -W -f '${Version}' libchromaprint-tools)" >> /VERSIONS && \
    echo "rsgain $(dpkg-query -W -f '${Version}' rsgain)" >> /VERSIONS && \
    echo "${PICARD_VERSION}" > /CONTAINER_VERSION && \
    set-cont-env APP_VERSION "${PICARD_VERSION}" && \
    # Add optical drive script from jlesage/docker-handbrake
    wget \
      --progress=dot:giga \
      https://raw.githubusercontent.com/jlesage/docker-handbrake/6eb5567bcc29c2441507cb8cbd276293ec1790c8/rootfs/etc/cont-init.d/54-check-optical-drive.sh \
      -O /etc/cont-init.d/54-check-optical-drive.sh \
      && \
    chmod +x /etc/cont-init.d/54-check-optical-drive.sh && \
    # Install streaming_extractor_music
    wget \
      -O /tmp/essentia-extractor-linux-x86_64.tar.gz \
      --progress=dot:giga \
      'https://data.metabrainz.org/pub/musicbrainz/acousticbrainz/extractors/essentia-extractor-v2.1_beta2-linux-x86_64.tar.gz' \
      && \
    tar \
      xzvf \
      /tmp/essentia-extractor-linux-x86_64.tar.gz \
      -C /usr/local/sbin \
      && \
    # Install Chinese Fonts
    wget \
      --progress=dot:giga \
      -O /usr/share/fonts/SimSun.ttf \
      "https://github.com/micmro/Stylify-Me/blob/main/.fonts/SimSun.ttf?raw=true" && \
    fc-cache && \
    # Clean-up
    apt-get remove -y "${TEMP_PACKAGES[@]}" && \
    apt-get autoremove -y && \
    cleanup_env && \
    rm -rf /src /tmp/* /root/.cache

ENV APP_NAME="MusicBrainz Picard" \
    LC_ALL="en_US.UTF-8" \
    LANG="en_US.UTF-8" \
    LANGUAGE="en_US.UTF-8"
