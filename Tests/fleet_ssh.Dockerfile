FROM ubuntu:24.04

# Extract the packaged sshd binary without installing a service, running its
# post-install scripts, or generating host keys in an image or build cache.
RUN set -eu; \
    apt-get update; \
    libs="$(apt-cache depends openssh-server | awk '$1 == "Depends:" && $2 ~ /^lib/ { print $2 }')"; \
    test -n "$libs"; \
    DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
        openssh-client openssl passwd python3 libsqlite3-0 libatomic1 libstdc++6 libxml2 \
        libglib2.0-0t64 libpcre2-16-0 libdouble-conversion3 libb2-1 libzstd1 $libs; \
    cd /tmp; apt-get download openssh-server; \
    dpkg-deb --extract openssh-server_*.deb server; \
    install -m 0755 server/usr/sbin/sshd /usr/sbin/sshd; \
    ldd /usr/sbin/sshd > dependencies; \
    if grep -q 'not found' dependencies; then cat dependencies; exit 1; fi; \
    rm -rf server openssh-server_*.deb dependencies /var/lib/apt/lists/*; \
    useradd --system --no-create-home --home-dir /run/sshd --shell /usr/sbin/nologin sshd; \
    useradd --user-group --no-create-home --home-dir /home/controller --shell /bin/sh --password '*NP*' controller; \
    useradd --user-group --no-create-home --home-dir /home/reporter --shell /bin/sh --password '*NP*' reporter; \
    mkdir /opt/AgentMeter-CLI

COPY fleet_ssh.py fleet_transport_benchmark.py /opt/
RUN chmod 0644 /opt/fleet_transport_benchmark.py /opt/fleet_ssh.py
ENTRYPOINT ["/usr/bin/python3", "-I", "-S", "/opt/fleet_ssh.py"]
