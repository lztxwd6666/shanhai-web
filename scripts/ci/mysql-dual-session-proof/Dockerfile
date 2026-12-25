# Linux amd64 Noble distribution packages; record resolved versions in the log.
ARG BASE_IMAGE
FROM ${BASE_IMAGE}
SHELL ["/bin/bash", "-euo", "pipefail", "-c"]
RUN test "$(dpkg --print-architecture)" = amd64 \
    && printf '#!/bin/sh\nexit 101\n' > /usr/sbin/policy-rc.d \
    && chmod 0755 /usr/sbin/policy-rc.d \
    && apt-get update \
    && v='1:10.11.14-0ubuntu0.24.04.1' \
    && if ! apt-cache madison libmariadb-dev | awk -v v="$v" '$3==v {ok=1} END {exit !ok}'; then \
         echo 'deb [signed-by=/usr/share/keyrings/ubuntu-archive-keyring.gpg] http://snapshot.ubuntu.com/ubuntu/20260201T000000Z/ noble-updates main universe' > /etc/apt/sources.list.d/fixture-historical.list; apt-get update; \
       fi \
    && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
       build-essential "libmariadb-dev=$v" "libmariadb3=$v" "mariadb-server=$v" "mariadb-client=$v" "mariadb-server-core=$v" "mariadb-client-core=$v" "mariadb-common=$v" \
    && test "$(dpkg-query -W -f='${Version}' libmariadb-dev)" = "$v" \
    && test "$(dpkg-query -W -f='${Version}' libmariadb3)" = "$v" \
    && dpkg-query -W libmariadb-dev libmariadb3 mariadb-server mariadb-client \
    && useradd --system --shell /usr/sbin/nologin shanhai_fixture \
    && rm -rf /var/lib/apt/lists/*
COPY --chown=shanhai_fixture:shanhai_fixture source/ /proof/source/
COPY moon/ /proof/moon/
COPY run.sh preflight.sh /proof/
RUN /proof/moon/bin/moon version --all \
    && test -e /proof/source/db/mysql/moon.pkg
ENTRYPOINT ["/bin/bash","/proof/run.sh"]
