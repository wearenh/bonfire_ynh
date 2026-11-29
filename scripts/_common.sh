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
# Ready means the unit is active and $port is accepting connections.
# Do not wait on a log line: 1.1.0~ynh1 did that for
# "Running Bonfire.Web.Endpoint with Bandit" and aborted a boot that was
# already serving pages. ynh_systemctl --length only trims the failure
# excerpt; the match itself never saw that sentence, so the port check
# never ran.
bonfire_start_or_die() {
    ynh_script_progression "Starting Bonfire and waiting until it is listening on port ${port}..."

    systemctl reset-failed "$app" 2>/dev/null || true
    # An explicit migrate leaves Erlang processes holding the node name.
    pkill -u "$app" -f beam.smp 2>/dev/null || true
    pkill -u "$app" epmd 2>/dev/null || true
    pkill -u "$app" erl_child_setup 2>/dev/null || true
    sleep 2

    # Type=simple returns once the process is forked. Listening comes later,
    # after startup migrations.
    if ! ynh_systemctl --service="$app" --action="start" --log_path="systemd"; then
        ynh_die "Bonfire failed to start. See: journalctl -u ${app} --no-pager -n 80"
    fi

    # Wall-clock bound. A unit that has hit its start limit is failed and
    # will not open the port, so that case stops early.
    local deadline=$(( $(date +%s) + 900 ))
    while [ "$(date +%s)" -lt "$deadline" ]; do
        if systemctl is-active --quiet "$app" && bonfire_port_is_open; then
            ynh_print_info "Bonfire is listening on port ${port}."
            return 0
        fi
        if systemctl is-failed --quiet "$app"; then
            ynh_die "Bonfire failed while starting and is not listening on port ${port}. See: journalctl -u ${app} --no-pager -n 80"
        fi
        sleep 3
    done

    ynh_die "Bonfire did not listen on port ${port} within 15 minutes. See: journalctl -u ${app} --no-pager -n 80"
}
