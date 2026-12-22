# Real VNC servers for OpenScreens to be tried against. See README.md here.
FROM debian:trixie-slim

ENV DEBIAN_FRONTEND=noninteractive
RUN apt-get update && apt-get install -y --no-install-recommends \
        tigervnc-standalone-server tigervnc-tools \
        x11vnc xvfb \
        wayvnc sway foot wl-clipboard \
        xterm xdotool xclip x11-utils x11-xserver-utils xfonts-base \
        krfb libxcb-cursor0 dbus \
        openssl ca-certificates procps \
    && rm -rf /var/lib/apt/lists/*

# TurboVNC, from its own packages, for this machine's architecture.
ARG TURBOVNC=3.3.2
RUN apt-get update && apt-get install -y --no-install-recommends curl \
    && curl -fsSL -o /tmp/turbovnc.deb \
        "https://github.com/TurboVNC/turbovnc/releases/download/${TURBOVNC}/turbovnc_${TURBOVNC}_$(dpkg --print-architecture).deb" \
    && apt-get install -y --no-install-recommends /tmp/turbovnc.deb \
    && rm -rf /tmp/turbovnc.deb /var/lib/apt/lists/*

# Someone to sign in as, for the servers that ask for a user name.
RUN useradd --create-home --shell /bin/bash demo \
    && echo 'demo:demo-secret' | chpasswd

COPY start.sh moving-text.sh /usr/local/bin/
RUN chmod +x /usr/local/bin/start.sh /usr/local/bin/moving-text.sh
ENTRYPOINT ["/usr/local/bin/start.sh"]
