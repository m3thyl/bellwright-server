FROM cm2network/steamcmd:root@sha256:e6b6b3503bf0e41feafe12dc709c90151afba193e1292cac55d28a7d470b1493

USER root

# Pure 64-bit Wine 11.0 Stable (wine-stable-amd64, zero i386/wine32, zero Xvfb) with
# mainline Linux /dev/ntsync kernel synchronization support (Linux 6.14+).
# Package installation stays above ARG BELLWRIGHT_UID/GID so custom UIDs reuse this layer.
RUN apt-get update && \
    DEBIAN_FRONTEND=noninteractive apt-get upgrade -y --no-install-recommends && \
    DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends --no-install-suggests \
      bash \
      ca-certificates \
      curl \
      gzip \
      jq \
      openssl \
      procps \
      tar && \
    mkdir -p /etc/apt/keyrings && \
    curl -fsSL https://dl.winehq.org/wine-builds/winehq.key -o /etc/apt/keyrings/winehq-archive.key && \
    echo "d965d646defe94b3dfba6d5b4406900ac6c81065428bf9d9303ad7a72ee8d1b8  /etc/apt/keyrings/winehq-archive.key" | sha256sum -c - && \
    chmod 0644 /etc/apt/keyrings/winehq-archive.key && \
    printf 'Types: deb\nURIs: https://dl.winehq.org/wine-builds/debian\nSuites: trixie\nComponents: main\nArchitectures: amd64\nSigned-By: /etc/apt/keyrings/winehq-archive.key\n' \
      > /etc/apt/sources.list.d/winehq-trixie.sources && \
    apt-get update && \
    DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends --no-install-suggests \
      libfontconfig1 \
      libfreetype6 \
      libgnutls30t64 \
      wine-stable-amd64 && \
    (cd /tmp && apt-get download wine-stable && dpkg-deb -x wine-stable_*.deb / && rm -f /tmp/wine-stable_*.deb) && \
    for b in wine wineboot wineserver regedit winecfg winepath; do \
      [ -e "/opt/wine-stable/bin/${b}" ] && ln -sf "/opt/wine-stable/bin/${b}" "/usr/local/bin/${b}"; \
    done && \
    ln -sf /opt/wine-stable/bin/wine /usr/local/bin/wine64 && \
    /usr/local/bin/wine --version | grep -q '^wine-11\.' && \
    [ -z "$(dpkg --print-foreign-architectures)" ] && \
    apt-get check && \
    rm -rf /var/lib/apt/lists/* /tmp/* /var/tmp/* && \
    if command -v getcap >/dev/null 2>&1 && command -v setcap >/dev/null 2>&1; then \
      getcap -r / 2>/dev/null | sed 's/ .*//' | while IFS= read -r cap_bin; do \
        [ -n "${cap_bin}" ] && setcap -r "${cap_bin}" || true; \
      done; \
    fi && \
    find / -xdev -perm /6000 -type f -exec chmod a-s {} + 2>/dev/null || true

ARG BELLWRIGHT_UID=1000
ARG BELLWRIGHT_GID=1000

RUN test "${BELLWRIGHT_UID}" -gt 0 && test "${BELLWRIGHT_GID}" -gt 0 && \
    if getent group "${BELLWRIGHT_GID}" >/dev/null; then \
      existing_grp="$(getent group "${BELLWRIGHT_GID}" | cut -d: -f1)"; \
      if [ "${existing_grp}" != "bellwright" ]; then groupmod -n bellwright "${existing_grp}"; fi; \
    else \
      groupadd -g "${BELLWRIGHT_GID}" bellwright; \
    fi && \
    if getent passwd "${BELLWRIGHT_UID}" >/dev/null; then \
      existing_usr="$(getent passwd "${BELLWRIGHT_UID}" | cut -d: -f1)"; \
      usermod -l bellwright -g "${BELLWRIGHT_GID}" -d /tmp/bellwright-home -s /usr/sbin/nologin "${existing_usr}"; \
    else \
      useradd -u "${BELLWRIGHT_UID}" -g "${BELLWRIGHT_GID}" -d /tmp/bellwright-home -s /usr/sbin/nologin -M bellwright; \
    fi && \
    mkdir -p /opt/bellwright /data && \
    chown "${BELLWRIGHT_UID}:${BELLWRIGHT_GID}" /opt/bellwright /data && \
    chmod 1777 /opt/bellwright /data && \
    chmod 0755 /home/steam && \
    chmod -R a+rX /home/steam/steamcmd

ENV HOME=/tmp/bellwright-home

COPY entrypoint.sh /usr/local/bin/entrypoint.sh
COPY healthcheck.sh /usr/local/bin/healthcheck.sh
COPY bellwright-ctl.sh /usr/local/bin/bellwright-ctl
RUN chmod 0755 /usr/local/bin/entrypoint.sh /usr/local/bin/healthcheck.sh /usr/local/bin/bellwright-ctl

ARG OCI_VERSION=dev
ARG OCI_REVISION=unknown
ARG OCI_CREATED=unknown

LABEL org.opencontainers.image.title="Bellwright Dedicated Server" \
      org.opencontainers.image.description="Hardened, non-root Bellwright Dedicated Server (Steam App ID 4664430) on Debian 13 + 64-bit Wine 11.0 (ntsync-ready) with built-in Mist admin CLI, Workshop mod sync, and L7 deadlock healthcheck." \
      org.opencontainers.image.url="https://github.com/m3thyl/bellwright-server" \
      org.opencontainers.image.source="https://github.com/m3thyl/bellwright-server" \
      org.opencontainers.image.documentation="https://github.com/m3thyl/bellwright-server#readme" \
      org.opencontainers.image.authors="m3thyl" \
      org.opencontainers.image.licenses="MIT" \
      org.opencontainers.image.version="${OCI_VERSION}" \
      org.opencontainers.image.revision="${OCI_REVISION}" \
      org.opencontainers.image.created="${OCI_CREATED}"

USER ${BELLWRIGHT_UID}:${BELLWRIGHT_GID}
WORKDIR /opt/bellwright

EXPOSE 7850/udp 27165/udp 27265/udp

HEALTHCHECK --interval=30s --timeout=10s --start-period=300s --retries=3 \
  CMD ["/usr/local/bin/healthcheck.sh"]

ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
