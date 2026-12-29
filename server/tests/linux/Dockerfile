# A throwaway machine with systemd, to try install.sh. Used by run.sh.
ARG OS=debian:13
FROM $OS
RUN apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends \
    systemd systemd-sysv python3 sudo procps iproute2 >/dev/null && rm -rf /var/lib/apt/lists/*
RUN useradd -m tester; systemctl mask systemd-resolved systemd-logind getty.target console-getty.service || true
CMD ["/sbin/init"]
