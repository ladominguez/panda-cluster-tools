#!/usr/bin/env bash
set -euo pipefail

# Resolve configuration paths relative to this script.
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
SLURM_DIR=/usr/local/slurm/etc
NODES=(shuanshuan tohui xinxin)

MODE="${1:---dry-run}"

if [[ $# -gt 1 ]]; then
    echo "Usage: $0 [--dry-run|--apply]" >&2
    exit 2
fi

case "$MODE" in
    --dry-run|--apply) ;;
    *)
        echo "Usage: $0 [--dry-run|--apply]" >&2
        exit 2
        ;;
esac

# Check every source before contacting or changing any node.
for node in "${NODES[@]}"; do
    for file in slurm.conf "cgroup/$node.conf" "gres/$node.conf"; do
        [[ -f "$SCRIPT_DIR/$file" ]] || {
            echo "Missing source: $SCRIPT_DIR/$file" >&2
            exit 1
        }
    done
done

if [[ "$MODE" == --dry-run ]]; then
    for node in "${NODES[@]}"; do
        printf '\n=== %s: preview only ===\n' "$node"
        printf '%s -> %s:%s/slurm.conf\n' \
            "$SCRIPT_DIR/slurm.conf" "$node" "$SLURM_DIR"
        printf '%s -> %s:%s/cgroup.conf\n' \
            "$SCRIPT_DIR/cgroup/$node.conf" "$node" "$SLURM_DIR"
        printf '%s -> %s:%s/gres.conf\n' \
            "$SCRIPT_DIR/gres/$node.conf" "$node" "$SLURM_DIR"
    done
    printf '\nNo files copied or services restarted.\n'
    exit 0
fi

# Stage an installer file so sudo reads passwords from the terminal,
# rather than competing with a script supplied through standard input.
INSTALLER="$(mktemp /tmp/panda-installer.XXXXXXXX)"
trap 'rm -f -- "$INSTALLER"' EXIT

cat > "$INSTALLER" <<'INSTALL'
#!/usr/bin/env bash
set -euo pipefail

stage="$1"
target="$2"

[[ "$stage" =~ ^/tmp/panda-config\.[[:alnum:]]+$ ]] || exit 2
[[ "$target" == /usr/local/slurm/etc ]] || exit 2
trap 'rm -rf -- "$stage"' EXIT

backup="$(mktemp -d "$target/panda-backup.XXXXXXXX")"
for file in slurm.conf cgroup.conf gres.conf; do
    if [[ -e "$target/$file" ]]; then
        cp -a "$target/$file" "$backup/$file"
    fi
done
printf 'Backup: %s\n' "$backup"

for file in slurm.conf cgroup.conf gres.conf; do
    install -o root -g root -m 0644 "$stage/$file" "$target/$file"
done

printf 'Configuration installed; no services restarted.\n'
INSTALL

LOCAL_NODE="$(hostname -s)"

for node in "${NODES[@]}"; do
    printf '\n=== Deploying to %s ===\n' "$node"

    if [[ "$node" == "$LOCAL_NODE" ]]; then
        stage="$(mktemp -d /tmp/panda-config.XXXXXXXX)"
    else
        stage="$(ssh "$node" 'mktemp -d /tmp/panda-config.XXXXXXXX')"
    fi

    [[ "$stage" =~ ^/tmp/panda-config\.[[:alnum:]]+$ ]] || {
        echo "Unexpected staging path; stopping." >&2
        exit 1
    }

    if [[ "$node" == "$LOCAL_NODE" ]]; then
        cp "$SCRIPT_DIR/slurm.conf" "$stage/slurm.conf"
        cp "$SCRIPT_DIR/cgroup/$node.conf" "$stage/cgroup.conf"
        cp "$SCRIPT_DIR/gres/$node.conf" "$stage/gres.conf"
        cp "$INSTALLER" "$stage/install-config.sh"

        sudo bash "$stage/install-config.sh" "$stage" "$SLURM_DIR"
    else
        scp "$SCRIPT_DIR/slurm.conf" "$node:$stage/slurm.conf"
        scp "$SCRIPT_DIR/cgroup/$node.conf" "$node:$stage/cgroup.conf"
        scp "$SCRIPT_DIR/gres/$node.conf" "$node:$stage/gres.conf"
        scp "$INSTALLER" "$node:$stage/install-config.sh"

        ssh -t "$node" \
            "sudo bash '$stage/install-config.sh' '$stage' '$SLURM_DIR'"
    fi
done

printf '\nFiles installed. Daemon reload/restart is a separate step.\n'
