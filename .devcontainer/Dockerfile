FROM debian:bookworm-slim

# Avoid warnings by switching to noninteractive for the install
ENV DEBIAN_FRONTEND=noninteractive
ENV BD_DISABLE_METRICS=1

USER root

ARG USERNAME=developer
ARG USER_UID=1000
ARG USER_GID=$USER_UID
ARG YQ_VERSION=v4.54.3
ARG GLOW_VERSION=v3.0.0
# Glow: https://github.com/charmbracelet/glow/releases/download/v3.0.0/checksums.txt
ARG GLOW_SHA256_AMD64=13e05e4b2acc18d2aee44291aefe6325b077ec321b631a0cfa780e8e3bc33f78
ARG GLOW_SHA256_ARM64=810c39f4691feb75e675a5f5f54b9fa091354e7599d9cf9c9fc9b97e47a99759
ARG OPENCODE_VERSION=2.4.5
ARG NVIM_VERSION=v0.12.6
ARG STARSHIP_VERSION=v1.27.0
ARG TZ=America/Los_Angeles

# nvm: https://raw.githubusercontent.com/nvm-sh/nvm/v0.41.0/install.sh
ARG NVM_VERSION=v0.41.0
ARG NODE_VERSION=26.13.1
ARG NVM_INSTALL_SHA256=045932fe05f0d4247c946f2ec0ec4026dbfd8ce88a5f67ea28d8ea833227f48b

# OpenSpec: https://github.com/Fission-AI/OpenSpec/releases/download/v2.1.1/SHA256SUMS
ARG OPENSPEC_VERSION=v2.1.1
ARG OPENSPEC_SHA256_AMD64=22f0c7c96cc14138becb42aa98e589050c94cda793cbefd7e7ac2d7dee78b6d5
ARG OPENSPEC_SHA256_ARM64=b7ab16e4138e88df2d2ddc13e687bf20f6fe22751db68492d48e00d77b0183da

# bd (Beads): https://github.com/gastownhall/beads/releases/download/v1.3.4/beads_1.3.4_linux_{amd64,arm64}.tar.gz
ARG BD_VERSION=v1.3.4
ARG BD_SHA256_AMD64=175c26904bde3ff9168d2282ff6b56f17b17f60c22fa5acb3dacc9fb3465303a
ARG BD_SHA256_ARM64=f4ee6eb3ec79bb2d7eb9d717c73efbcb6fa763cc70f726b4d055b72afdd68ad5

# kubectl: https://dl.k8s.io/release/v1.37.2/bin/linux/{amd64,arm64}/kubectl.sha256
# Helm:   https://get.helm.sh/helm-v4.3.1-linux-{amd64,arm64}.tar.gz.sha256sum
ARG KUBECTL_VERSION=v1.37.2
ARG KUBECTL_SHA256_AMD64=c04487523e7aa7d1493f7808174c899db93d7a9cf57531420cd76b9bd415f8f4
ARG KUBECTL_SHA256_ARM64=fcc16f63186659d9722014b7e02d5fdd2d4e669cb8c0ab66365d7d3b8ba03509
ARG HELM_VERSION=v4.3.1
ARG HELM_SHA256_AMD64=0403a88ae20913d11b10a2467b50087721fea7581736da6b9d3992f5357fe54b
ARG HELM_SHA256_ARM64=8cf8f66ecbc252ac8f7f06cca68aba88508ddfde3a6a34feb1678ad1694b4f88

# Install core development tools stripped out of the slim image.
# libatomic1 is required by the official Node.js arm64 binaries; openssh-client
# is needed for SSH git remotes; ripgrep avoids OpenCode's arm64 fallback path;
# less backs Glow's --pager mode.
# python3/python3-venv/pipx are retained for general Python tooling.
# make/gcc/g++/libc6-dev keep the node-gyp native-addon toolchain, including the
# C library headers, after the Node feature is removed.
RUN apt-get update && apt-get install -y --no-install-recommends \
  git \
  curl \
  ca-certificates \
  sudo \
  libatomic1 \
  openssh-client \
  openssl \
  firefox-esr \
  ripgrep \
  less \
  bash-completion \
  locales \
  tzdata \
  unzip \
  zip \
  python3 \
  python3-venv \
  pipx \
  make \
  gcc \
  g++ \
  libc6-dev \
  && apt-get clean \
  && rm -rf /var/lib/apt/lists/*

# Trust the fixed workspace path in the system configuration (/etc/gitconfig) so
# root, cron, and clean-environment shells do not reject a bind mount owned by
# the host UID. The fixed path only; never a wildcard.
RUN git config --system --add safe.directory /workspace && git config --system --get-all safe.directory | grep -qxF /workspace

# Create a non-root user to avoid running everything as root. The shell must be
# bash: the user-level nvm install and the remaining lifecycle snippets rely on
# bash builtins, and `nvm.sh` is bash-only.
RUN groupadd --gid $USER_GID $USERNAME \
  && useradd --uid $USER_UID --gid $USER_GID -m --shell /bin/bash $USERNAME \
  # Add sudo support for the non-root user
  && echo $USERNAME ALL=\(root\) NOPASSWD:ALL > /etc/sudoers.d/$USERNAME \
  && chmod 0440 /etc/sudoers.d/$USERNAME

# Generate the UTF-8 locale used by the dev container.
RUN sed -i 's/^# *en_US.UTF-8 UTF-8/en_US.UTF-8 UTF-8/' /etc/locale.gen \
  && locale-gen en_US.UTF-8
ENV LANG=en_US.UTF-8 \
  LC_ALL=en_US.UTF-8

# Pre-create every named-volume mount target so a fresh volume inherits
# developer ownership instead of initializing as root-owned. Chown the parent
# directories too; otherwise .local and .config are left root-owned.
RUN mkdir -p \
  /home/$USERNAME/.local/share/opencode \
  /home/$USERNAME/.local/state/opencode \
  /home/$USERNAME/.local/share/opentui \
  /home/$USERNAME/.local/share/uv \
  /home/$USERNAME/.local/state/nvim \
  /home/$USERNAME/.local/share/nvim \
  /home/$USERNAME/.config/opencode \
  /home/$USERNAME/.kube \
  && chown -R $USERNAME:$USERNAME \
  /home/$USERNAME/.local \
  /home/$USERNAME/.config \
  /home/$USERNAME/.kube \
  && ln -s /workspace/repos /worktrees


# Install yq (mikefarah/yq v4) at a pinned version. dpkg's arch names match
# the release asset names for the platforms devcontainers run on (amd64/arm64).
RUN arch="$(dpkg --print-architecture)" \
  && curl -fsSL "https://github.com/mikefarah/yq/releases/download/${YQ_VERSION}/yq_linux_${arch}" \
  -o /usr/local/bin/yq \
  && chmod +x /usr/local/bin/yq \
  && yq --version

# Install Glow (pinned) for rendering Markdown in the terminal. The release
# asset uses x86_64/arm64 names rather than dpkg's amd64/arm64.
RUN set -eu; \
  arch="$(dpkg --print-architecture)"; \
  case "$arch" in \
    amd64) glow_arch=x86_64; glow_sha256="${GLOW_SHA256_AMD64}" ;; \
    arm64) glow_arch=arm64; glow_sha256="${GLOW_SHA256_ARM64}" ;; \
    *) echo "Unsupported architecture for Glow: $arch" >&2; exit 1 ;; \
  esac; \
  glow_version="${GLOW_VERSION#v}"; \
  glow_asset="glow_${glow_version}_Linux_${glow_arch}.tar.gz"; \
  tmp="$(mktemp -d)"; \
  trap 'rm -rf "$tmp"' 0; \
  curl -fsSL --retry 3 --retry-delay 2 --retry-connrefused \
    -o "$tmp/$glow_asset" "https://github.com/charmbracelet/glow/releases/download/${GLOW_VERSION}/$glow_asset"; \
  printf '%s  %s\n' "$glow_sha256" "$glow_asset" | (cd "$tmp" && sha256sum --strict -c -); \
  tar -xzf "$tmp/$glow_asset" -C "$tmp"; \
  install -m 0755 "$tmp/glow_${glow_version}_Linux_${glow_arch}/glow" /usr/local/bin/glow; \
  glow --version

# Install Neovim from the official release tarball. The tarball is
# self-contained apart from libc/libm/libgcc, which bookworm already provides.
RUN arch="$(dpkg --print-architecture)" \
  && case "$arch" in \
  amd64) nvim_arch=x86_64 ;; \
  arm64) nvim_arch=arm64 ;; \
  *) echo "Unsupported architecture for Neovim: $arch" >&2; exit 1 ;; \
  esac \
  && curl -fsSL "https://github.com/neovim/neovim/releases/download/${NVIM_VERSION}/nvim-linux-${nvim_arch}.tar.gz" \
  -o /tmp/nvim.tar.gz \
  && tar -xzf /tmp/nvim.tar.gz -C /opt \
  && mv "/opt/nvim-linux-${nvim_arch}" /opt/nvim \
  && ln -sf /opt/nvim/bin/nvim /usr/local/bin/nvim \
  && rm /tmp/nvim.tar.gz \
  && nvim --version | head -1

# Install Starship (pinned) for the interactive bash prompt.
RUN curl -fsSL https://starship.rs/install.sh -o /tmp/starship-install.sh \
  && sh /tmp/starship-install.sh -y --bin-dir /usr/local/bin --version "${STARSHIP_VERSION}" \
  && rm /tmp/starship-install.sh \
  && starship --version | head -1

# Install kubectl and Helm from official release artifacts. Digests are pinned
# per architecture in the ARGs above; source URLs are recorded with the ARGs.
RUN set -eu; \
  arch="$(dpkg --print-architecture)"; \
  case "$arch" in \
    amd64) kubectl_sha256="${KUBECTL_SHA256_AMD64}"; helm_sha256="${HELM_SHA256_AMD64}" ;; \
    arm64) kubectl_sha256="${KUBECTL_SHA256_ARM64}"; helm_sha256="${HELM_SHA256_ARM64}" ;; \
    *) echo "Unsupported architecture for kubectl/Helm: $arch" >&2; exit 1 ;; \
  esac; \
  tmp="$(mktemp -d)"; \
  trap 'rm -rf "$tmp"' 0; \
  curl -fsSL --retry 3 --retry-delay 2 --retry-connrefused \
    -o "$tmp/kubectl" "https://dl.k8s.io/release/${KUBECTL_VERSION}/bin/linux/${arch}/kubectl"; \
  printf '%s  kubectl\n' "$kubectl_sha256" | (cd "$tmp" && sha256sum --strict -c -); \
  install -m 0755 "$tmp/kubectl" /usr/local/bin/kubectl; \
  helm_asset="helm-${HELM_VERSION}-linux-${arch}.tar.gz"; \
  curl -fsSL --retry 3 --retry-delay 2 --retry-connrefused \
    -o "$tmp/$helm_asset" "https://get.helm.sh/$helm_asset"; \
  printf '%s  %s\n' "$helm_sha256" "$helm_asset" | (cd "$tmp" && sha256sum --strict -c -); \
  tar -xzf "$tmp/$helm_asset" -C "$tmp"; \
  install -m 0755 "$tmp/linux-${arch}/helm" /usr/local/bin/helm; \
  kubectl version --client; \
  helm version --template '{{.Version}}'; \
  echo

# Set the system time zone. ARG TZ is the image baseline; a project can override
# it at runtime with containerEnv.TZ, and post-create reconciles /etc/localtime.
# Validate before linking so a typo fails the build instead of producing a
# dangling symlink or linking to a directory.
ENV TZ=${TZ}
RUN set -eu; \
  printf '%s' "$TZ" | grep -Eq '^[A-Za-z][A-Za-z0-9_+-]*(/[A-Za-z0-9_+-]+)*$' \
    || { echo "Invalid TZ '$TZ': expected an IANA zone such as America/Los_Angeles" >&2; exit 1; }; \
  [ "$(printf '%s' "$TZ" | wc -l)" -eq 0 ] \
    || { echo "Invalid TZ '$TZ': must be a single line" >&2; exit 1; }; \
  case "$TZ" in localtime|leapseconds|posixrules) \
    echo "Invalid TZ '$TZ': not an IANA zone" >&2; exit 1 ;; \
  esac; \
  zone="/usr/share/zoneinfo/$TZ"; \
  test -f "$zone" \
    || { echo "Invalid TZ '$TZ': $zone is not a zone file" >&2; exit 1; }; \
  resolved="$(readlink -f -- "$zone")" \
    || { echo "Invalid TZ '$TZ': cannot resolve $zone" >&2; exit 1; }; \
  case "$resolved" in /usr/share/zoneinfo/*) ;; \
    *) echo "Invalid TZ '$TZ': $zone does not resolve inside /usr/share/zoneinfo" >&2; exit 1 ;; \
  esac; \
  head -c 4 "$resolved" | grep -q '^TZif' \
    || { echo "Invalid TZ '$TZ': $resolved is not a TZif zone file" >&2; exit 1; }; \
  ln -snf "$zone" /etc/localtime; \
  printf '%s\n' "$TZ" > /etc/timezone

# Install the pinned OpenSpec CLI from its official standalone release so it
# does not depend on the nvm-managed Node.js. The per-architecture digest is
# verified before extraction, and the version check suppresses telemetry so the
# build does not emit an event or create root-owned config state.
RUN set -eu; \
  arch="$(dpkg --print-architecture)"; \
  case "$arch" in \
    amd64) openspec_arch=x64; openspec_sha256="${OPENSPEC_SHA256_AMD64}" ;; \
    arm64) openspec_arch=arm64; openspec_sha256="${OPENSPEC_SHA256_ARM64}" ;; \
    *) echo "Unsupported architecture for OpenSpec: $arch" >&2; exit 1 ;; \
  esac; \
  openspec_asset="openspec-linux-${openspec_arch}.tar.gz"; \
  tmp="$(mktemp -d)"; \
  trap 'rm -rf "$tmp"' 0; \
  curl -fsSL --retry 3 --retry-delay 2 --retry-connrefused \
    -o "$tmp/$openspec_asset" "https://github.com/Fission-AI/OpenSpec/releases/download/${OPENSPEC_VERSION}/$openspec_asset"; \
  printf '%s  %s\n' "$openspec_sha256" "$openspec_asset" | (cd "$tmp" && sha256sum --strict -c -); \
  tar -xzf "$tmp/$openspec_asset" -C "$tmp" openspec; \
  install -m 0755 "$tmp/openspec" /usr/local/bin/openspec; \
  env OPENSPEC_TELEMETRY=0 DO_NOT_TRACK=1 openspec --version

# Install bd (Beads) from the official standalone release with a verified
# checksum. Only the bd binary is extracted; the bundled docs stay in the temp
# directory. The build-time version gate is the loud stop if the pinned release
# needs a runtime library this image does not provide; add that library only
# after the gate fails. Metrics are disabled for the gate so the build emits no
# event and creates no root-owned config state.
RUN set -eu; \
  arch="$(dpkg --print-architecture)"; \
  case "$arch" in \
    amd64) bd_sha256="${BD_SHA256_AMD64}" ;; \
    arm64) bd_sha256="${BD_SHA256_ARM64}" ;; \
    *) echo "Unsupported architecture for bd: $arch" >&2; exit 1 ;; \
  esac; \
  bd_version="${BD_VERSION#v}"; \
  bd_asset="beads_${bd_version}_linux_${arch}.tar.gz"; \
  tmp="$(mktemp -d)"; \
  trap 'rm -rf "$tmp"' 0; \
  curl -fsSL --retry 3 --retry-delay 2 --retry-connrefused \
    -o "$tmp/$bd_asset" "https://github.com/gastownhall/beads/releases/download/${BD_VERSION}/beads_${bd_version}_linux_${arch}.tar.gz"; \
  printf '%s  %s\n' "$bd_sha256" "$bd_asset" | (cd "$tmp" && sha256sum --strict -c -); \
  tar -xzf "$tmp/$bd_asset" -C "$tmp" bd; \
  install -m 0755 "$tmp/bd" /usr/local/bin/bd; \
  BD_DISABLE_METRICS=1 DO_NOT_TRACK=1 bd version | grep -q "bd version ${bd_version}"

# Install nvm and Node.js as the developer user so global npm packages write
# under $HOME without sudo. nvm.sh is bash-only, so switch the build shell
# before the install and keep it for the remaining steps. The installer is
# verified against its pinned digest before execution, and
# NVM_NO_SOURCE_FALLBACK stops a binary download failure from silently
# compiling Node from source.
ENV HOME=/home/${USERNAME}
ENV NVM_DIR=/home/${USERNAME}/.nvm
ENV NVM_SYMLINK_CURRENT=true
SHELL ["/bin/bash", "-c"]
USER $USERNAME
RUN set -eu; \
  curl -fsSL --retry 3 --retry-delay 2 --retry-connrefused \
    -o /tmp/nvm-install.sh "https://raw.githubusercontent.com/nvm-sh/nvm/${NVM_VERSION}/install.sh"; \
  printf '%s  %s\n' "$NVM_INSTALL_SHA256" /tmp/nvm-install.sh | sha256sum --strict -c -; \
  PROFILE=/dev/null bash /tmp/nvm-install.sh; \
  rm -f /tmp/nvm-install.sh; \
  . "$NVM_DIR/nvm.sh" --no-use; \
  NVM_NO_SOURCE_FALLBACK=1 nvm install "$NODE_VERSION"; \
  nvm alias default "$NODE_VERSION"; \
  nvm use default; \
  test -L "$NVM_DIR/current"; \
  node --version; \
  npm --version; \
  npx --version
ENV PATH="$NVM_DIR/current/bin:$PATH"

# Expose the nvm-managed Node.js to login and interactive bash. Debian's
# /etc/profile resets PATH, so profile.d restores the current/bin entry for
# login shells; the bashrc blocks cover interactive bash. Every source uses
# --no-use so an .nvmrc naming an uninstalled version cannot fail the shell,
# and the nvm check keeps an interactive login shell from sourcing nvm twice.
USER root
RUN set -eu; \
  printf '%s\n' \
    '# --- nvm ---' \
    'export NVM_DIR="/home/developer/.nvm"' \
    'case ":$PATH:" in' \
    '  *":$NVM_DIR/current/bin:"*) ;;' \
    '  *) export PATH="$NVM_DIR/current/bin:$PATH" ;;' \
    'esac' \
    'if [ -n "${BASH_VERSION:-}" ]; then' \
    '  command -v nvm >/dev/null 2>&1 || . "$NVM_DIR/nvm.sh" --no-use' \
    'fi' \
    > /etc/profile.d/00-nvm.sh; \
  printf '%s\n' \
    '# --- nvm ---' \
    'export NVM_DIR="/home/developer/.nvm"' \
    'command -v nvm >/dev/null 2>&1 || . "$NVM_DIR/nvm.sh" --no-use' \
    >> /etc/bash.bashrc; \
  printf '%s\n' \
    '# --- nvm ---' \
    'export NVM_DIR="/home/developer/.nvm"' \
    'command -v nvm >/dev/null 2>&1 || . "$NVM_DIR/nvm.sh" --no-use' \
    >> /home/developer/.bashrc
USER $USERNAME

# Install OpenCode V2 as the developer user.
RUN curl -fsSL https://opencode.ai/v2/install | \
  bash -s -- --version "${OPENCODE_VERSION}" --no-modify-path \
  && /home/${USERNAME}/.opencode/bin/opencode --version

# Revert frontend status back to default
ENV DEBIAN_FRONTEND=dialog
