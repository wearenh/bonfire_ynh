#!/bin/bash

# Shared by install and upgrade. Helpers must already be sourced.
# YunoHost sets app, port, and the other settings before sourcing this file.
# shellcheck disable=SC2154

# Render a template onto a throwaway file, then merge it onto the live env.
# ynh_config_add on the live file would print a diff of the previous copy,
# and that diff contains secrets. The throwaway file is new, so the helper
# has nothing to diff. Extra args go to scripts/_merge_env.py.
bonfire_merge_env() {
    local template="$1"
    local destination="$2"
    shift 2

    local tmp
    tmp="$(mktemp)"
    chmod 600 "$tmp"

    # Subshell so a helper's exit still returns here and the rendered file,
    # which contains secrets, is removed.
    local rc=0
    (
        ynh_config_add --template="$template" --destination="$tmp"
        python3 "$YNH_APP_BASEDIR/scripts/_merge_env.py" \
            --live "$destination" \
            --rendered "$tmp" \
            "$@"
    ) || rc=$?

    ynh_delete_file_checksum "$tmp" >/dev/null 2>&1 || true
    rm -f "$tmp"

    if [ "$rc" -ne 0 ]; then
        ynh_die "Could not merge $template onto $destination (see the log above)"
    fi

    chmod 640 "$destination"
    chown "$app:$app" "$destination"
    ynh_store_file_checksum "$destination"
}

bonfire_port_is_open() {
    if command -v ss >/dev/null 2>&1; then
        ss -ltn | grep -qE ":${port}([^0-9]|$)"
    else
        netstat -ltn | grep -qE ":${port}([^0-9]|$)"
    fi
}

# Migrations run while Bonfire boots and can take several minutes on 1.1.
# Fail the install or upgrade if the endpoint never listens, so YunoHost
# can roll the operation back instead of reporting success.
bonfire_start_or_die() {
    ynh_script_progression "Starting Bonfire and waiting until it is actually listening..."

    systemctl reset-failed "$app" 2>/dev/null || true
    # An explicit migrate leaves Erlang processes holding the node name.
    pkill -u "$app" -f beam.smp 2>/dev/null || true
    pkill -u "$app" epmd 2>/dev/null || true
    pkill -u "$app" erl_child_setup 2>/dev/null || true
    sleep 2

    # Phoenix 1.8 logs "Running Bonfire.Web.Endpoint with Bandit ...".
    # stdout goes to the journal; the app log file is not that stream.
    if ! ynh_systemctl --service="$app" --action="start" \
        --wait_until="Running Bonfire\\.Web\\.Endpoint with Bandit" \
        --log_path="systemd" \
        --timeout=900 \
        --length=100; then
        ynh_die "Bonfire did not become ready within 15 minutes. The operation was aborted so it can roll back. See: journalctl -u ${app} --no-pager"
    fi

    local attempt=1
    while [ "$attempt" -le 30 ]; do
        if ! systemctl is-active --quiet "$app"; then
            ynh_die "Bonfire exited after logging that its endpoint had started. See: journalctl -u ${app} --no-pager"
        fi
        if bonfire_port_is_open; then
            ynh_print_info "Bonfire is listening on port ${port}."
            return 0
        fi
        attempt=$((attempt + 1))
        sleep 2
    done

    ynh_die "Bonfire did not bind to port ${port}. See: journalctl -u ${app} --no-pager"
}
